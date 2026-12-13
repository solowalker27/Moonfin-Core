import AVKit
import SwiftUI

@MainActor @Observable
final class SiloWatchTogetherPlayback: Identifiable {
    struct Epoch: Equatable {
        let roomID: UUID
        let revision: Int
        let contentID: String
        let fileID: String

        init?(_ room: SiloWatchTogetherRoom) {
            guard room.phase == .playing, let selection = room.selection,
                  let file = selection.fileID, !file.isEmpty else { return nil }
            roomID = room.id
            revision = room.selectionRevision
            contentID = selection.contentID
            fileID = file
        }
    }

    nonisolated let id = UUID()
    let epoch: Epoch
    let player = AVPlayer()
    private(set) var title = String(localized: "Watch Together")
    private(set) var status = String(localized: "Preparing Room Playback")
    private(set) var failure: String?
    private(set) var transportFailure: String?

    @ObservationIgnored private let client: SiloWatchTogetherClient
    @ObservationIgnored private let send: @MainActor (SiloRoomPlaybackFrame) async throws -> Void
    private var room: SiloWatchTogetherRoom
    @ObservationIgnored private var opening: Task<Bool, Never>?
    @ObservationIgnored private var teardown: Task<Bool, Never>?
    @ObservationIgnored private var commanding: Task<Void, Never>?
    @ObservationIgnored private var reporting: Task<Void, Never>?
    @ObservationIgnored private var session: SiloPlaybackSession?
    @ObservationIgnored private var sessionID: String?
    @ObservationIgnored private var requestedCommand: String?
    private var applied: SiloRoomTransportCommand?
    private var pendingTransport: PendingTransport?
    @ObservationIgnored private var requesting: Task<Void, Never>?
    @ObservationIgnored private var lastReport = Date.distantPast
    @ObservationIgnored private var lastSessionReport = Date.distantPast
    @ObservationIgnored private var stopped = false

    private struct PendingTransport {
        let id = UUID()
        let action: SiloRoomTransportCommand.Action
    }

    init(epoch: Epoch, room: SiloWatchTogetherRoom, client: SiloWatchTogetherClient,
         send: @escaping @MainActor (SiloRoomPlaybackFrame) async throws -> Void) {
        self.epoch = epoch
        self.room = room
        self.client = client
        self.send = send
    }

    deinit {
        opening?.cancel()
        commanding?.cancel()
        reporting?.cancel()
        requesting?.cancel()
        if let session {
            Task { try? await session.stop(playerSeconds: nil) }
        }
    }

    func begin() {
        guard opening == nil, !stopped else { return }
        let initial = room.anchorPosition ?? 0
        opening = Task { [weak self, client, epoch] in
            do {
                let title = try await client.silo.detail(id: epoch.contentID, fresh: true, forProfile: client.profile)
                guard title.id.utf8.elementsEqual(epoch.contentID.utf8), [.movie, .episode].contains(title.kind),
                      self?.stopped == false, !Task.isCancelled else { throw CancellationError() }
                let lease = try await client.silo.startPlayback(title, startSeconds: initial, selectedFileID: epoch.fileID,
                                                               forProfile: client.profile, watchTogether: true)
                guard let self, !self.stopped, !Task.isCancelled else {
                    return await Self.release(lease)
                }
                self.session = lease
                let id = try await lease.roomAttachmentID(forProfile: client.profile)
                guard !self.stopped, !Task.isCancelled else { return true }
                self.sessionID = id
                self.title = title.title
                self.player.replaceCurrentItem(with: AVPlayerItem(url: lease.plan.url))
                self.status = String(localized: "Waiting for Room")
                try await self.send(.attach(id))
                self.beginReports()
            } catch is CancellationError {
                self?.stop()
            } catch {
                self?.fail(error)
            }
            return true
        }
    }

    func update(_ snapshot: SiloWatchTogetherRoom) {
        guard !stopped, Epoch(snapshot) == epoch else { return }
        room = snapshot
    }

    var isPlaying: Bool { applied?.playbackState == .playing }
    var isRequestingTransport: Bool { pendingTransport != nil }
    var showsTransport: Bool { room.canControlTransport == true }
    var transportToggle: SiloRoomTransportCommand.Action { room.playback == .playing ? .pause : .play }

    var sourcePosition: Double? {
        guard let session else { return nil }
        let elapsed = player.currentTime().seconds
        return elapsed.isFinite ? session.plan.sourcePosition(elapsed) : nil
    }

    var sourceSeekRange: ClosedRange<Double>? {
        guard room.role == .host, showsTransport, let session, let item = player.currentItem,
              item.status == .readyToPlay else { return nil }
        let ranges: [ClosedRange<Double>] = item.seekableTimeRanges.compactMap { value in
            let range = value.timeRangeValue
            let start = range.start.seconds
            let end = range.end.seconds
            guard start.isFinite, end.isFinite, start < end else { return nil }
            return start...end
        }
        guard let timeline = session.plan.videoTimeline(playerSeconds: player.currentTime().seconds,
                                                        playerDuration: item.duration.seconds,
                                                        seekableRanges: ranges, rate: Double(player.rate)) else { return nil }
        let end = min(timeline.seekRange.upperBound, timeline.duration - 1.0 / 600)
        guard end > timeline.seekRange.lowerBound else { return nil }
        return timeline.seekRange.lowerBound...end
    }

    func allowsTransport(_ action: SiloRoomTransportCommand.Action) -> Bool {
        pendingTransport == nil && authorizesTransport(action)
    }

    func maySendTransport(_ action: SiloRoomTransportCommand.Action, at position: Double) -> Bool {
        guard pendingTransport?.action == action, authorizesTransport(action) else { return false }
        return action != .seek || sourceSeekRange?.contains(position) == true
    }

    func requestTransport(_ action: SiloRoomTransportCommand.Action, to target: Double? = nil) {
        guard allowsTransport(action) else { return }
        let position: Double?
        switch action {
        case .play: position = room.anchorPosition ?? sourcePosition
        case .pause: position = sourcePosition
        case .seek:
            guard let target, let sourceSeekRange, sourceSeekRange.contains(target) else { return }
            position = target
        }
        guard let position, position.isFinite, position >= 0 else { return }
        let request = PendingTransport(action: action)
        let wasPaused = room.playback == .paused
        transportFailure = nil
        pendingTransport = request
        requesting = Task { [weak self] in
            do {
                guard let self, await self.client.isCurrent(), !Task.isCancelled,
                      self.pendingTransport?.id == request.id, self.authorizesTransport(action) else { throw CancellationError() }
                try await self.send(.transport(action, position: position, paused: wasPaused))
                try await Task.sleep(for: .seconds(8))
                guard !Task.isCancelled, self.pendingTransport?.id == request.id else { return }
                self.rejectTransport()
            } catch is CancellationError {
                if self?.pendingTransport?.id == request.id { self?.clearTransportRequest() }
            } catch {
                if self?.pendingTransport?.id == request.id { self?.rejectTransport() }
            }
        }
    }

    func rejectTransport() {
        guard pendingTransport != nil else { return }
        clearTransportRequest()
        transportFailure = String(localized: "Silo couldn’t confirm that room command.")
    }

    private func authorizesTransport(_ action: SiloRoomTransportCommand.Action) -> Bool {
        guard !stopped, showsTransport, let sessionID, room.attachedSessionID == sessionID,
              let applied, applied.id == requestedCommand, applied.playbackState == room.playback,
              player.currentItem?.status == .readyToPlay else { return false }
        switch action {
        case .play: return room.playback == .paused
        case .pause: return room.playback == .playing
        case .seek:
            return (room.playback == .paused || room.playback == .playing) && sourceSeekRange != nil
        }
    }

    private func clearTransportRequest() {
        pendingTransport = nil
        requesting?.cancel()
        requesting = nil
    }

    func receive(_ command: SiloRoomTransportCommand, clockOffset: TimeInterval) {
        guard !stopped, let sessionID, room.attachedSessionID == sessionID, command.selectionRevision == epoch.revision,
              command.sessionID == nil || command.sessionID == sessionID, command.id != requestedCommand,
              !command.id.isEmpty, command.position.isFinite, command.position >= 0, let executeAt = command.date else { return }
        if pendingTransport?.action == command.action {
            clearTransportRequest()
            transportFailure = nil
        }
        requestedCommand = command.id
        applied = nil
        commanding?.cancel()
        player.cancelPendingPrerolls()
        commanding = Task { [weak self] in
            do {
                let localExecution = executeAt.addingTimeInterval(-clockOffset)
                let delay = localExecution.timeIntervalSinceNow
                if delay > 0 { try await Task.sleep(for: .seconds(delay)) }
                guard let self else { return }
                try await self.apply(command, executeAt: localExecution)
            } catch is CancellationError {
            } catch {
                guard !Task.isCancelled else { return }
                self?.fail(error)
            }
        }
    }

    @discardableResult
    func stop() -> Task<Bool, Never> {
        if let teardown { return teardown }
        stopped = true
        clearTransportRequest()
        let opening = opening
        opening?.cancel()
        commanding?.cancel()
        reporting?.cancel()
        player.cancelPendingPrerolls()
        player.pause()
        let position = player.currentTime().seconds
        player.replaceCurrentItem(with: nil)
        let session = session
        self.session = nil
        let teardown = Task {
            // A dispatched start may still return a session after the room moves to the lobby.
            guard await opening?.value != false else { return false }
            guard let session else { return true }
            return await Self.release(session, at: position)
        }
        self.teardown = teardown
        return teardown
    }

    private static func release(_ session: SiloPlaybackSession, at position: Double? = nil) async -> Bool {
        do {
            try await session.stop(playerSeconds: position, plan: session.plan)
            return true
        } catch {
            return false
        }
    }

    private func apply(_ command: SiloRoomTransportCommand, executeAt: Date) async throws {
        guard !stopped, requestedCommand == command.id, let session, let item = player.currentItem else {
            throw CancellationError()
        }
        for _ in 0..<80 where item.status == .unknown {
            try await Task.sleep(for: .milliseconds(200))
        }
        guard !stopped, !Task.isCancelled, requestedCommand == command.id else { throw CancellationError() }
        guard item.status == .readyToPlay else { throw SiloClientError.playbackUnavailable }

        let playing = command.playbackState == .playing
        let late = playing ? max(0, -executeAt.timeIntervalSinceNow) : 0
        let target = command.position + late
        let playerTime = target - session.plan.timelineOffset
        guard playerTime.isFinite, playerTime >= 0,
              item.duration.seconds.isFinite, playerTime < item.duration.seconds else {
            throw SiloClientError.incompatibleStream
        }
        player.pause()
        let done = await player.seek(to: CMTime(seconds: playerTime, preferredTimescale: 600),
                                     toleranceBefore: .zero, toleranceAfter: .zero)
        guard !stopped, !Task.isCancelled, requestedCommand == command.id else { throw CancellationError() }
        guard done else { throw SiloClientError.playbackUnavailable }

        let buffered = await withCheckedContinuation { (reply: CheckedContinuation<Bool, Never>) in
            player.preroll(atRate: 1) { reply.resume(returning: $0) }
        }
        guard !stopped, !Task.isCancelled, requestedCommand == command.id else { throw CancellationError() }
        guard buffered, await client.isCurrent() else { throw SiloClientError.playbackUnavailable }

        applied = command
        if playing {
            status = String(localized: "Room Playback")
            player.play()
        } else {
            status = command.playbackState == .waiting ? String(localized: "Waiting for Room") : String(localized: "Room Paused")
        }
        try await report()
    }

    private func beginReports() {
        reporting = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: .milliseconds(500))
                    guard let self else { return }
                    try await self.report()
                } catch is CancellationError {
                    return
                } catch {
                    guard !Task.isCancelled else { return }
                    self?.fail(error)
                    return
                }
            }
        }
    }

    private func report() async throws {
        guard !stopped, let session, let sessionID, let applied, applied.id == requestedCommand,
              room.attachedSessionID == sessionID, await client.isCurrent() else { return }
        let media = player.currentTime().seconds
        guard media.isFinite else { return }
        let position = session.plan.sourcePosition(media)
        let waiting = room.playback == .waiting
        if waiting {
            guard applied.playbackState == .waiting,
                  !(room.members ?? []).contains(where: { $0.isSelf && $0.isPlaybackReady }),
                  abs(position - applied.position) <= 1 else { return }
        } else {
            guard applied.playbackState != .waiting, Date.now.timeIntervalSince(lastReport) >= 1.3 else { return }
            if applied.playbackState == .playing && player.timeControlStatus != .playing { return }
        }
        try await send(.report(session: sessionID, command: applied.id, position: position,
                               paused: player.rate == 0, ready: waiting))
        lastReport = .now
        if Date.now.timeIntervalSince(lastSessionReport) >= 5 {
            lastSessionReport = .now
            try await session.progress(playerSeconds: media, paused: player.rate == 0, timeout: 5)
        }
    }

    private func fail(_ error: any Error) {
        failure = error.localizedDescription
        stop()
    }
}

struct SiloWatchTogetherPlaybackView: View {
    let playback: SiloWatchTogetherPlayback
    let lobby: SiloWatchTogetherLobby?
    let close: () -> Void
    #if os(iOS)
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
    @State private var chrome = PlaybackChromeVisibility()
    @State private var seekDraft: Double?
    @State private var isScrubbing = false
    #endif

    var body: some View {
        #if os(iOS)
        surface
            .playbackChromeAutoHide($chrome, while: playback.isPlaying && !keepsControlsVisible)
            .onChange(of: playback.isPlaying) { _, _ in chrome.reveal() }
        #else
        surface.onPlayPauseCommand { playback.requestTransport(playback.transportToggle) }
        #endif
    }

    private var surface: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VideoPlayer(player: playback.player)
                .disabled(true)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
                .ignoresSafeArea()
            #if os(iOS)
            Color.clear.contentShape(Rectangle())
                .onTapGesture {
                    if keepsControlsVisible { chrome.reveal() }
                    else { chrome.toggle() }
                }
                .accessibilityHidden(true)
            #endif
            if let failure = playback.failure {
                ContentUnavailableView("Couldn’t Play the Room", systemImage: "exclamationmark.circle",
                                       description: Text(failure))
                    .environment(\.colorScheme, .dark)
            }
        }
        .safeAreaInset(edge: .top) { roomChrome(header) }
        .safeAreaInset(edge: .bottom) {
            if playback.showsTransport, playback.failure == nil {
                roomChrome(transportControls)
            }
        }
    }

    private var header: some View {
        HStack(spacing: 14) {
            Button("Close Player", systemImage: "xmark", action: close)
                .labelStyle(.iconOnly)
                .buttonStyle(.bordered)
                .controlSize(.large)
                .accessibilityIdentifier("silo.watchTogether.player.close")
            VStack(alignment: .leading, spacing: 2) {
                Text(playback.title).font(.headline).accessibilityAddTraits(.isHeader)
                Text(playback.status).font(.caption)
                    .accessibilityIdentifier("silo.watchTogether.player.status")
            }
            Spacer()
            if let lobby, lobby.playback?.id == playback.id, lobby.mayStopPlayback {
                Button("Back to Lobby", systemImage: "stop.fill") { lobby.stopRoomPlayback() }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                    .disabled(lobby.busy)
                    .accessibilityIdentifier("silo.watchTogether.player.stop")
            }
        }
        .foregroundStyle(.white)
        .padding()
        .background(.black.opacity(0.72))
    }

    private var transportControls: some View {
        let toggle = playback.transportToggle
        return VStack(spacing: 8) {
            if let failure = playback.transportFailure {
                Text(failure).font(.caption)
            }
            HStack(spacing: 18) {
                Button(toggle == .pause ? LocalizedStringKey("Pause") : LocalizedStringKey("Play"),
                       systemImage: toggle == .pause ? "pause.fill" : "play.fill") {
                    playback.requestTransport(toggle)
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.bordered)
                .controlSize(.large)
                .disabled(!playback.allowsTransport(toggle))
                .accessibilityIdentifier("silo.watchTogether.player.transport")
                if let range = playback.sourceSeekRange {
                    #if os(iOS)
                    scrubber(in: range)
                    #else
                    seekButtons(in: range)
                    #endif
                }
            }
        }
        .frame(maxWidth: .infinity)
        .foregroundStyle(.white)
        .padding()
        .background(.black.opacity(0.72))
    }

    private func roomChrome<Content: View>(_ content: Content) -> some View {
        #if os(iOS)
        content.playbackChromeVisibility(keepsControlsVisible || chrome.isVisible)
            .simultaneousGesture(TapGesture().onEnded { chrome.reveal() })
        #else
        content
        #endif
    }

    #if os(iOS)
    private var keepsControlsVisible: Bool {
        voiceOverEnabled || !playback.isPlaying || playback.isRequestingTransport || isScrubbing
            || seekDraft != nil || playback.failure != nil || playback.transportFailure != nil
    }

    private func scrubber(in range: ClosedRange<Double>) -> some View {
        HStack(spacing: 12) {
            TimelineView(.periodic(from: .now, by: 0.25)) { _ in
                let position = min(range.upperBound, max(range.lowerBound, seekDraft ?? playback.sourcePosition ?? range.lowerBound))
                Slider(value: Binding(get: { position }, set: { seekDraft = $0 }), in: range, onEditingChanged: { editing in
                    isScrubbing = editing
                    chrome.reveal()
                }) { Text("Playback Position") }
                    .disabled(!playback.allowsTransport(.seek))
                    .accessibilityValue(Duration.seconds(position).formatted(.time(pattern: .hourMinuteSecond)))
                    .accessibilityIdentifier("silo.watchTogether.player.position")
            }
            Button("Jump to Position", systemImage: "location") {
                guard let seekDraft else { return }
                self.seekDraft = nil
                isScrubbing = false
                chrome.reveal()
                playback.requestTransport(.seek, to: seekDraft)
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.bordered)
            .controlSize(.large)
            .disabled(seekDraft == nil || !playback.allowsTransport(.seek))
            .accessibilityIdentifier("silo.watchTogether.player.jump")
        }
        .onDisappear {
            seekDraft = nil
            isScrubbing = false
        }
    }
    #else
    private func seekButtons(in range: ClosedRange<Double>) -> some View {
        let skips = PlaybackSkipPreferences()
        return HStack {
            Button(skips.backward.title(for: .backward), systemImage: skips.backward.symbol(for: .backward)) {
                guard let position = playback.sourcePosition else { return }
                playback.requestTransport(.seek, to: max(range.lowerBound, position + skips.offset(for: .backward)))
            }
            Button(skips.forward.title(for: .forward), systemImage: skips.forward.symbol(for: .forward)) {
                guard let position = playback.sourcePosition else { return }
                playback.requestTransport(.seek, to: min(range.upperBound, position + skips.offset(for: .forward)))
            }
        }
        .buttonStyle(.bordered)
        .disabled(!playback.allowsTransport(.seek))
    }
    #endif
}
