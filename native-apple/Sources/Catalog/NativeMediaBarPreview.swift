import AVFoundation
import SwiftUI

struct NativeMediaBarPreviewPreferences: Codable, Equatable, Sendable {
    var enabled: Bool
    var playsAudio: Bool
    var volumePercent: Int
    var showsCaptions: Bool

    private enum CodingKeys: String, CodingKey { case enabled, playsAudio, volumePercent, showsCaptions }

    init(enabled: Bool = false, playsAudio: Bool = false, volumePercent: Int = 100, showsCaptions: Bool = false) {
        self.enabled = enabled
        self.playsAudio = playsAudio
        self.volumePercent = min(100, max(0, volumePercent))
        self.showsCaptions = showsCaptions
    }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        self.init(enabled: (try? fields.decode(Bool.self, forKey: .enabled)) ?? false,
                  playsAudio: (try? fields.decode(Bool.self, forKey: .playsAudio)) ?? false,
                  volumePercent: (try? fields.decode(Int.self, forKey: .volumePercent)) ?? 100,
                  showsCaptions: (try? fields.decode(Bool.self, forKey: .showsCaptions)) ?? false)
    }
}

@MainActor
enum NativeMediaBarPreviewOutput {
    static func applyAudio(_ options: NativeMediaBarPreviewPreferences, to player: AVPlayer) {
        player.isMuted = !options.playsAudio
        player.volume = Float(min(100, max(0, options.volumePercent))) / 100
    }

    static func selectCaptions(_ enabled: Bool, on item: AVPlayerItem,
                               preferredLanguages: [String] = Locale.preferredLanguages) async {
        guard let group = try? await item.asset.loadMediaSelectionGroup(for: .legible), !Task.isCancelled else { return }
        if !enabled {
            if group.allowsEmptySelection { item.select(nil, in: group) }
            return
        }

        let playable = AVMediaSelectionGroup.playableMediaSelectionOptions(from: group.options)
        let full = playable.filter { !$0.hasMediaCharacteristic(.containsOnlyForcedSubtitles) }
        let options = full.isEmpty ? playable : full
        let preferred = AVMediaSelectionGroup.mediaSelectionOptions(from: options,
            filteredAndSortedAccordingToPreferredLanguages: preferredLanguages)
        let defaultOption = group.defaultOption.flatMap { options.contains($0) ? $0 : nil }
        if let option = preferred.first ?? defaultOption ?? options.first {
            item.select(option, in: group)
        }
    }
}

@MainActor
final class NativeMediaBarCaptionOutput: NSObject, AVPlayerItemLegibleOutputPushDelegate {
    let output = AVPlayerItemLegibleOutput()
    private let receive: (String?) -> Void

    init(receive: @escaping (String?) -> Void) {
        self.receive = receive
        super.init()
        output.suppressesPlayerRendering = true
        output.setDelegate(self, queue: .main)
    }

    nonisolated func legibleOutput(_ output: AVPlayerItemLegibleOutput, didOutputAttributedStrings strings: [NSAttributedString],
                                   nativeSampleBuffers: [Any], forItemTime itemTime: CMTime) {
        let text = strings.map(\.string).joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        Task { @MainActor [weak self] in self?.receive(text.isEmpty ? nil : text) }
    }

    nonisolated func outputSequenceWasFlushed(_ output: AVPlayerItemOutput) {
        Task { @MainActor [weak self] in self?.receive(nil) }
    }
}

struct NativeMediaBarPreviewPolicy {
    static let settleDelay: Duration = .milliseconds(500)
    static let maxPreparation: Duration = .seconds(20)
    private static let revealDelay: Duration = .seconds(3)

    var visible: Bool
    var browsingHome: Bool
    var foreground: Bool
    var interactionPaused: Bool
    var reduceMotion: Bool
    var assistiveNavigation: Bool

    var allowsPreview: Bool {
        visible && browsingHome && foreground && !interactionPaused && !reduceMotion && !assistiveNavigation
    }

    static func supports(_ mode: NativeMediaBarMode, mobile: Bool) -> Bool {
        switch mode {
        case .moonfin, .gallery, .banner: true
        case .makd, .aya: !mobile
        case .bookshelf, .off: false
        }
    }

    static func waitBeforeReveal(elapsed: Duration) -> Duration {
        max(.zero, revealDelay - elapsed)
    }
}

enum NativeMediaBarPreviewRequest {
    static func make(title: MediaItem, localTrailers: [MediaItem], session: ServerSession) -> PlaybackRequest? {
        guard !session.token.isEmpty, !title.id.isEmpty, ["Movie", "Series"].contains(title.type),
              let trailer = localTrailers.first(where: {
                  !$0.id.isEmpty && $0.id != title.id && ["Trailer", "Video", "Movie"].contains($0.type)
              })
        else { return nil }
        return PlaybackRequest(title: trailer.name, itemID: trailer.id, serverURL: session.baseURL,
                               userID: session.userID, authorization: session.authorization, accessToken: session.token,
                               usesJellyfinEDL: false, runtimeTicks: trailer.runtimeTicks, deviceID: session.deviceID,
                               serverKind: session.kind, accountID: session.accountID)
    }
}

@MainActor @Observable
final class NativeMediaBarPreviewPlayback {
    struct Selection: Equatable {
        let session: ServerSession
        let titleID: String
        let mode: NativeMediaBarMode
        let options: NativeMediaBarPreviewPreferences
    }

    let player = AVPlayer()
    private(set) var opening: Selection?
    private(set) var playing: Selection?
    private(set) var caption: String?
    private var generation: UUID?

    func show(_ selection: Selection, title: MediaItem, catalog: CatalogModel) async -> Bool {
        guard let server = catalog.server, server.session == selection.session, title.id == selection.titleID else { return false }
        stop()
        let generation = UUID()
        self.generation = generation
        opening = selection
        let started = ContinuousClock.now
        let preparationTimeout = Task { [weak self] in
            do { try await Task.sleep(for: NativeMediaBarPreviewPolicy.maxPreparation) }
            catch { return }
            guard let self, self.generation == generation, self.opening == selection else { return }
            self.stop()
        }
        var stream: (PlaybackServer, PlaybackServer.Stream)?
        var certificate: CertificateProgressivePlayback?
        var hls: ProtectedHLSPlayback?
        defer {
            preparationTimeout.cancel()
            if self.generation == generation { stop() }
            certificate?.cancelRequests()
            hls?.close()
            if let stream { Task { await stream.0.release(stream.1) } }
        }
        do {
            try await Task.sleep(for: NativeMediaBarPreviewPolicy.settleDelay)
            try ensureCurrent(generation)
            let trailers = try await server.page(.localTrailers(title.id), timeout: 8).items
            try ensureCurrent(generation)
            guard let request = NativeMediaBarPreviewRequest.make(title: title, localTrailers: trailers, session: server.session) else {
                return false
            }
            let playbackServer = PlaybackServer(request: request, baseURL: server.session.baseURL)
            let resolved = try await playbackServer.resolve(timeout: 8)
            stream = (playbackServer, resolved)
            try ensureCurrent(generation)
            hls = try await ProtectedHLSPlayback.prepare(url: resolved.url, request: request)
            if hls == nil {
                certificate = try CertificateProgressivePlayback(url: resolved.url, method: resolved.method,
                                                                 isLive: false, serverURL: request.serverURL)
            }
            let item = hls?.item ?? certificate?.item ?? AVPlayerItem(url: resolved.url)
            try ensureCurrent(generation)
            let remaining = NativeMediaBarPreviewPolicy.waitBeforeReveal(elapsed: started.duration(to: .now))
            let captionOutput: NativeMediaBarCaptionOutput? = if selection.options.showsCaptions {
                NativeMediaBarCaptionOutput { [weak self] text in
                    guard let self, self.generation == generation else { return }
                    self.caption = text
                }
            } else {
                nil
            }
            if let captionOutput { item.add(captionOutput.output) }
            defer {
                if let captionOutput {
                    captionOutput.output.setDelegate(nil, queue: nil)
                    item.remove(captionOutput.output)
                }
            }
            NativeMediaBarPreviewOutput.applyAudio(selection.options, to: player)
            player.allowsExternalPlayback = false
            player.replaceCurrentItem(with: item)
            let captions = Task {
                await NativeMediaBarPreviewOutput.selectCaptions(selection.options.showsCaptions, on: item)
            }
            defer { captions.cancel() }
            try await Task.sleep(for: remaining)
            try ensureCurrent(generation)
            player.play()
            return try await observePlayback(item, selection: selection, generation: generation)
        } catch {
            return false
        }
    }

    func stop(unless selection: Selection? = nil) {
        if let selection, opening == selection || playing == selection { return }
        generation = nil
        opening = nil
        playing = nil
        caption = nil
        player.pause()
        player.replaceCurrentItem(with: nil)
    }

    private func ensureCurrent(_ generation: UUID) throws {
        try Task.checkCancellation()
        guard self.generation == generation else { throw CancellationError() }
    }

    private func observePlayback(_ item: AVPlayerItem, selection: Selection,
                                 generation: UUID) async throws -> Bool {
        var lastPosition = 0.0
        var lastMotion = ContinuousClock.now
        while true {
            try ensureCurrent(generation)
            guard player.currentItem === item, item.status != .failed else { return false }
            let position = item.currentTime().seconds
            if position.isFinite, position > lastPosition {
                lastPosition = position
                lastMotion = .now
            }
            if playing != selection && item.status == .readyToPlay && position.isFinite && position > 0 {
                opening = nil
                playing = selection
            }
            let duration = item.duration.seconds
            if duration.isFinite, duration > 0, position >= duration - 0.05, playing == selection { return true }
            if lastMotion.duration(to: .now) >= .seconds(10) { return false }
            try await Task.sleep(for: playing == selection ? .milliseconds(250) : .milliseconds(100))
        }
    }
}

extension View {
    func mediaBarPreviewVideo(_ player: AVPlayer?) -> some View {
        overlay {
            if let player {
                NativeMediaBarVideoSurface(player: player)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }
}

/// AVPlayerLayer supplies a control-free video layer inside the SwiftUI artwork button.
private struct NativeMediaBarVideoSurface: UIViewRepresentable {
    let player: AVPlayer

    func makeUIView(context: Context) -> Surface {
        let surface = Surface()
        surface.playerLayer.videoGravity = .resizeAspectFill
        return surface
    }

    func updateUIView(_ view: Surface, context: Context) {
        if view.playerLayer.player !== player { view.playerLayer.player = player }
    }

    static func dismantleUIView(_ view: Surface, coordinator: Void) {
        view.playerLayer.player = nil
    }

    final class Surface: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    }
}
