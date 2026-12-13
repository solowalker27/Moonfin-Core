#if os(iOS)
import SwiftUI

struct GoogleCastReceiver: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let model: String?
}

struct GoogleCastSound: Sendable {
    let volume: Double
    let muted: Bool

    init?(volume: Double, muted: Bool) {
        guard let volume = Self.normalized(volume) else { return nil }
        self.volume = volume
        self.muted = muted
    }

    static func normalized(_ volume: Double) -> Double? {
        guard volume.isFinite else { return nil }
        return min(1, max(0, volume))
    }
}

struct GoogleCastProgress: Sendable {
    var playing: Bool
    var position: Double
    var sound: GoogleCastSound? = nil
}

enum GoogleCastCommand: Equatable, Sendable {
    case pause, play, seek(Double), stop, volume(Double), mute(Bool)
}

@MainActor protocol GoogleCastSessionAdapter: AnyObject {
    var receivers: [GoogleCastReceiver] { get }
    var connectedReceiverID: String? { get }
    var progress: GoogleCastProgress? { get }
    func beginDiscovery()
    func endDiscovery()
    func load(_ media: GoogleCastMedia, receiver: GoogleCastReceiver, isCurrent: @escaping @MainActor () -> Bool) async throws
    func command(_ action: GoogleCastCommand, receiver: GoogleCastReceiver) async throws
}

@MainActor @Observable final class GoogleCastCoordinator {
    struct Selection: Hashable, Identifiable {
        let accountID: String
        let itemID: String
        let revision: UUID
        var id: Self { self }
    }

    private struct Active {
        let id = UUID()
        let owner: Selection
        let receiver: GoogleCastReceiver
        let lease: Lease
    }

    @MainActor private enum Lease {
        case library(PlaybackServer, GoogleCastPlayback)
        case silo(SiloCastReporting)

        var media: GoogleCastMedia {
            switch self {
            case .library(_, let playback): playback.media
            case .silo(let reporting): reporting.media
            }
        }

        var runtime: Double? {
            if case .library(_, let playback) = self { return playback.stream.runtime }
            return nil
        }

        func isAuthorized() async -> Bool {
            if case .silo(let reporting) = self { return await reporting.session.authorizesReceiverPlayback() }
            return true
        }

        func observe(_ progress: GoogleCastProgress) {
            if case .silo(let reporting) = self { reporting.observe(progress) }
        }

        func release(position: Double? = nil) async {
            switch self {
            case .library(let server, let playback): await server.release(playback.stream)
            case .silo(let reporting): await reporting.finish(position: position)
            }
        }
    }

    static let shared: GoogleCastCoordinator? = {
        #if DEBUG
        if let fixture = ProcessInfo.processInfo.environment["MOONFIN_CHROMECAST_FIXTURE_URL"],
           let url = URL(string: fixture), url.scheme == "http", url.host == "127.0.0.1" {
            return GoogleCastCoordinator(adapter: GoogleCastFixtureAdapter(url: url))
        }
        #endif
        #if canImport(GoogleCast)
        return GoogleCastCoordinator(adapter: GoogleCastSDKAdapter())
        #else
        return nil
        #endif
    }()

    private let adapter: any GoogleCastSessionAdapter
    private let serverFactory: NativePlayerSession.ServerFactory
    private var active: Active?
    private(set) var receivers: [GoogleCastReceiver] = []
    private(set) var progress = GoogleCastProgress(playing: false, position: 0)
    private(set) var busy = false
    var failure: String?

    init(adapter: any GoogleCastSessionAdapter,
         serverFactory: @escaping NativePlayerSession.ServerFactory = { PlaybackServer(request: $0, baseURL: $1) }) {
        self.adapter = adapter
        self.serverFactory = serverFactory
    }

    func receiver(for owner: Selection) -> GoogleCastReceiver? {
        guard active?.owner == owner else { return nil }
        return active?.receiver
    }

    var hasActiveReceiver: Bool { active != nil }

    func observe(isCurrent: @escaping @MainActor () -> Bool) async {
        guard isCurrent() else { return }
        adapter.beginDiscovery()
        defer { adapter.endDiscovery() }
        while !Task.isCancelled, isCurrent() {
            receivers = adapter.receivers
            if let active { await refreshPlayback(active) }
            do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
        }
    }

    func observePlayback(for owner: Selection, isCurrent: @escaping @MainActor () -> Bool) async {
        while !Task.isCancelled, isCurrent(), let active, active.owner == owner {
            await refreshPlayback(active)
            guard self.active?.owner == owner else { return }
            do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
        }
    }

    private func refreshPlayback(_ active: Active) async {
        guard !busy, self.active?.id == active.id else { return }
        if case .silo = active.lease {
            let authorized = await active.lease.isAuthorized()
            guard !busy, self.active?.id == active.id else { return }
            guard authorized else {
                self.active = nil
                return
            }
        }
        if adapter.connectedReceiverID != active.receiver.id {
            self.active = nil
            await active.lease.release()
        } else if let current = adapter.progress {
            progress = current
            active.lease.observe(current)
        }
    }

    func start(_ receiver: GoogleCastReceiver, request: PlaybackRequest, time: Double, owner: Selection,
               isCurrent: @escaping @MainActor () -> Bool) async -> Bool {
        guard request.itemID == owner.itemID, request.accountID == owner.accountID, let url = request.serverURL else { return false }
        return await start(receiver, owner: owner, isCurrent: isCurrent, prepare: {
            let server = self.serverFactory(request, url)
            return .library(server, try await server.resolveGoogleCast(at: time))
        })
    }

    func startSilo(_ receiver: GoogleCastReceiver, client: SiloClient, profile: SiloClient.ProfileIdentity,
                   title: SiloTitle, fileID: String, sourceSeconds: Double, owner: Selection,
                   isCurrent: @escaping @MainActor () -> Bool, releaseLocal: () async throws -> Void) async -> Bool {
        guard owner.itemID == title.id, owner.revision == profile.selection else { return false }
        return await start(receiver, owner: owner, isCurrent: isCurrent, prepare: {
            let session = try await client.startPlayback(title, startSeconds: sourceSeconds, selectedFileID: fileID,
                                                         forProfile: profile, chromecast: true)
            guard let contentType = await session.receiverContentType() else {
                try? await session.stop(playerSeconds: nil)
                throw SiloClientError.incompatibleStream
            }
            let media = GoogleCastMedia(url: session.plan.url, contentType: contentType, title: title.title,
                                        position: session.plan.startSeconds)
            return .silo(SiloCastReporting(session: session, media: media))
        }, releaseLocal: releaseLocal)
    }

    private func start(_ receiver: GoogleCastReceiver, owner: Selection, isCurrent: @escaping @MainActor () -> Bool,
                       prepare: () async throws -> Lease, releaseLocal: () async throws -> Void = {}) async -> Bool {
        guard isCurrent(), !Task.isCancelled, !busy, active == nil,
              adapter.receivers.contains(where: { $0.id == receiver.id }) else { return false }
        busy = true
        defer { busy = false }
        failure = nil
        var opened: Lease?
        var loaded = false
        do {
            let lease = try await prepare()
            opened = lease
            guard await lease.isAuthorized(), isCurrent(), !Task.isCancelled else { throw CancellationError() }
            guard adapter.receivers.contains(where: { $0.id == receiver.id }) else {
                throw PlaybackFailure("The selected Chromecast receiver is no longer available.")
            }
            try await adapter.load(lease.media, receiver: receiver, isCurrent: isCurrent)
            loaded = true
            guard await lease.isAuthorized(), isCurrent(), !Task.isCancelled else { throw CancellationError() }
            try await releaseLocal()
            guard await lease.isAuthorized(), isCurrent(), !Task.isCancelled else { throw CancellationError() }
            active = Active(owner: owner, receiver: receiver, lease: lease)
            progress = adapter.progress ?? GoogleCastProgress(playing: true, position: lease.media.position)
            return true
        } catch {
            if loaded { try? await adapter.command(.stop, receiver: receiver) }
            if let opened { await opened.release() }
            if isCurrent(), !Task.isCancelled, !(error is CancellationError) { failure = error.localizedDescription }
            return false
        }
    }

    func command(_ action: GoogleCastCommand, owner: Selection, isCurrent: @escaping @MainActor () -> Bool) async {
        guard isCurrent(), !Task.isCancelled, !busy, let active, active.owner == owner,
              adapter.connectedReceiverID == active.receiver.id else { return }
        let allowed: GoogleCastCommand
        switch action {
        case .seek(let position):
            let bounded = position.isFinite ? max(0, position) : 0
            allowed = .seek(min(bounded, active.lease.runtime ?? bounded))
        case .volume(let value):
            guard let volume = GoogleCastSound.normalized(value), adapter.progress?.sound != nil else { return }
            allowed = .volume(volume)
        case .mute:
            guard adapter.progress?.sound != nil else { return }
            allowed = action
        default:
            allowed = action
        }
        busy = true
        defer { busy = false }
        guard await active.lease.isAuthorized(), isCurrent(), !Task.isCancelled,
              self.active?.id == active.id, adapter.connectedReceiverID == active.receiver.id else { return }
        failure = nil
        do {
            let receiverPosition = adapter.progress?.position
            try await adapter.command(allowed, receiver: active.receiver)
            if case .stop = action {
                if case .library = active.lease { self.active = nil }
                await active.lease.release(position: receiverPosition)
                self.active = nil
            } else if isCurrent(), !Task.isCancelled, let current = adapter.progress {
                progress = current
                active.lease.observe(current)
            }
        } catch where isCurrent() && !Task.isCancelled { failure = error.localizedDescription }
        catch {}
    }
}

@MainActor private final class SiloCastReporting {
    let session: SiloPlaybackSession
    let media: GoogleCastMedia
    private var lastPosition: Double?
    private var lastSample: ContinuousClock.Instant?
    private var pending: Task<Void, Never>?
    private var isFinished = false

    init(session: SiloPlaybackSession, media: GoogleCastMedia) {
        self.session = session
        self.media = media
    }

    func observe(_ progress: GoogleCastProgress) {
        guard !isFinished, progress.position.isFinite, progress.position >= 0 else { return }
        lastPosition = progress.position
        let now = ContinuousClock().now
        guard pending == nil, lastSample.map({ now - $0 >= .seconds(10) }) ?? true else { return }
        lastSample = now
        pending = Task {
            defer { pending = nil }
            guard await session.authorizesReceiverPlayback() else { return }
            try? await session.progress(playerSeconds: progress.position, paused: !progress.playing, timeout: 5)
        }
    }

    func finish(position: Double?) async {
        guard !isFinished else { return }
        isFinished = true
        await pending?.value
        try? await session.stop(playerSeconds: position ?? lastPosition)
    }
}

struct GoogleCastControls: View {
    let controller: GoogleCastCoordinator
    let owner: GoogleCastCoordinator.Selection
    let isCurrent: @MainActor () -> Bool
    let canConnect: @MainActor () -> Bool
    let connect: @MainActor (GoogleCastReceiver) async -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var operation: Task<Void, Never>?
    @State private var volumeDraft: Double?

    init(controller: GoogleCastCoordinator, owner: GoogleCastCoordinator.Selection,
         input: @escaping () -> (PlaybackRequest, Double), isCurrent: @escaping @MainActor () -> Bool,
         onCast: @escaping () -> Void) {
        self.init(controller: controller, owner: owner, isCurrent: isCurrent) { receiver in
            let (request, position) = input()
            if await controller.start(receiver, request: request, time: position, owner: owner, isCurrent: isCurrent) {
                onCast()
            }
        }
    }

    init(controller: GoogleCastCoordinator, owner: GoogleCastCoordinator.Selection,
         isCurrent: @escaping @MainActor () -> Bool, canConnect: @escaping @MainActor () -> Bool = { true },
         connect: @escaping @MainActor (GoogleCastReceiver) async -> Void) {
        self.controller = controller
        self.owner = owner
        self.isCurrent = isCurrent
        self.canConnect = canConnect
        self.connect = connect
    }

    var body: some View {
        NavigationStack {
            List {
                if isCurrent() {
                    if let receiver = controller.receiver(for: owner) {
                        playback(receiver)
                        if let sound = controller.progress.sound { receiverSound(sound) }
                    } else if controller.hasActiveReceiver {
                        ContentUnavailableView("Another Video Is Casting", systemImage: "tv")
                    } else {
                        devices
                    }
                    if let failure = controller.failure {
                        Text(failure).foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle("Chromecast")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }.disabled(controller.busy)
                }
            }
        }
        .interactiveDismissDisabled(controller.busy && isCurrent())
        .task { await controller.observe(isCurrent: isCurrent) }
        .onChange(of: controller.receiver(for: owner)?.id) { volumeDraft = nil }
        .onDisappear { operation?.cancel() }
    }

    private var devices: some View {
        Section("Receivers") {
            if controller.receivers.isEmpty { ProgressView("Looking for Chromecast Receivers…") }
            ForEach(controller.receivers) { receiver in
                Button {
                    guard operation == nil, isCurrent(), canConnect() else { return }
                    operation = Task {
                        defer { operation = nil }
                        await connect(receiver)
                    }
                } label: {
                    VStack(alignment: .leading) {
                        Text(receiver.name)
                        if let model = receiver.model, !model.isEmpty { Text(model).font(.caption).foregroundStyle(.secondary) }
                    }
                }
                .disabled(controller.busy || !canConnect())
                .accessibilityIdentifier("cast.receiver.\(receiver.id)")
            }
            if controller.busy { ProgressView("Connecting…") }
        }
    }

    private func playback(_ receiver: GoogleCastReceiver) -> some View {
        Section {
            Text("Casting to \(receiver.name)").font(.headline)
            if controller.progress.playing {
                control("Pause", symbol: "pause", id: "pause", action: .pause)
            } else {
                control("Play", symbol: "play", id: "play", action: .play)
            }
            control("Back 10 Seconds", symbol: "gobackward.10", id: "backward",
                    action: .seek(max(0, controller.progress.position - 10)))
            control("Forward 30 Seconds", symbol: "goforward.30", id: "forward",
                    action: .seek(controller.progress.position + 30))
            control("Stop Casting", symbol: "stop", id: "stop", action: .stop)
        }
    }

    private func receiverSound(_ sound: GoogleCastSound) -> some View {
        Section("Receiver Audio") {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Receiver Volume").accessibilityHidden(true)
                    Spacer()
                    Text((volumeDraft ?? sound.volume).formatted(.percent.precision(.fractionLength(0))))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .accessibilityIdentifier("cast.volume.value")
                }
                Slider(value: Binding(get: { volumeDraft ?? sound.volume }, set: { volume in
                    if volumeDraft != nil { volumeDraft = volume }
                    else { send(.volume(volume)) }
                }), in: 0...1, step: 0.01, onEditingChanged: { editing in
                    if editing { volumeDraft = sound.volume }
                    else if let volume = volumeDraft {
                        volumeDraft = nil
                        if volume != sound.volume { send(.volume(volume)) }
                    }
                }) {
                    Text("Receiver Volume")
                }
                .disabled(controller.busy)
                .accessibilityIdentifier("cast.volume")
            }
            control(sound.muted ? "Unmute Receiver" : "Mute Receiver",
                    symbol: sound.muted ? "speaker.wave.2" : "speaker.slash", id: "mute", action: .mute(!sound.muted))
        }
    }

    private func control(_ title: String, symbol: String, id: String, action: GoogleCastCommand) -> some View {
        Button(title, systemImage: symbol) {
            send(action)
        }
        .disabled(controller.busy)
        .accessibilityIdentifier("cast.\(id)")
    }

    private func send(_ action: GoogleCastCommand) {
        guard operation == nil, isCurrent() else { return }
        operation = Task {
            defer { operation = nil }
            await controller.command(action, owner: owner, isCurrent: isCurrent)
        }
    }
}

struct GoogleCastPlaybackCover: View {
    let receiver: GoogleCastReceiver
    let title: String
    let showControls: () -> Void

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "tv").font(.largeTitle).accessibilityHidden(true)
            Text("Casting to \(receiver.name)")
                .font(.title2.bold())
                .accessibilityIdentifier("cast.cover.receiver")
            Text(title).foregroundStyle(.secondary)
            Button("Chromecast Controls", systemImage: "slider.horizontal.3", action: showControls)
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("cast.cover.controls")
        }
        .multilineTextAlignment(.center)
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black.ignoresSafeArea())
        .foregroundStyle(.white)
    }
}

#if DEBUG
@MainActor private final class GoogleCastFixtureAdapter: GoogleCastSessionAdapter {
    let url: URL
    let receivers = [GoogleCastReceiver(id: "fixture-receiver", name: "Fixture Receiver", model: "Synthetic Chromecast")]
    private(set) var connectedReceiverID: String?
    private(set) var progress: GoogleCastProgress?

    init(url: URL) { self.url = url }

    func beginDiscovery() {}
    func endDiscovery() {}

    func load(_ media: GoogleCastMedia, receiver: GoogleCastReceiver, isCurrent: @escaping @MainActor () -> Bool) async throws {
        guard isCurrent(), PlaybackHTTP.sameOrigin(url, media.url), receivers.contains(receiver) else { throw CancellationError() }
        var probe = URLRequest(url: media.url, timeoutInterval: 5)
        probe.httpMethod = "HEAD"
        let (_, response) = try await URLSession.shared.data(for: probe)
        guard (response as? HTTPURLResponse)?.statusCode == 200, isCurrent(), !Task.isCancelled else { throw CancellationError() }
        try await record("cast-load", payload: ["receiver": receiver.id, "contentType": media.contentType, "position": media.position])
        connectedReceiverID = receiver.id
        progress = GoogleCastProgress(playing: true, position: media.position, sound: GoogleCastSound(volume: 0.4, muted: false))
    }

    func command(_ action: GoogleCastCommand, receiver: GoogleCastReceiver) async throws {
        guard receiver.id == connectedReceiverID else { throw CancellationError() }
        switch action {
        case .pause:
            try await record("cast-command", payload: ["command": "pause"])
            progress?.playing = false
        case .play:
            try await record("cast-command", payload: ["command": "play"])
            progress?.playing = true
        case .seek(let position):
            try await record("cast-command", payload: ["command": "seek", "position": position])
            progress?.position = position
        case .stop:
            try await record("cast-command", payload: ["command": "stop"])
            progress = nil
            connectedReceiverID = nil
        case .volume(let volume):
            guard let sound = progress?.sound else { throw CancellationError() }
            try await record("cast-command", payload: ["command": "volume", "receiver": receiver.id, "volume": volume])
            progress?.sound = GoogleCastSound(volume: volume, muted: sound.muted)
        case .mute(let muted):
            guard let sound = progress?.sound else { throw CancellationError() }
            try await record("cast-command", payload: ["command": "mute", "receiver": receiver.id, "muted": muted])
            progress?.sound = GoogleCastSound(volume: sound.volume, muted: muted)
        }
    }

    private func record(_ endpoint: String, payload: [String: Any]) async throws {
        var request = URLRequest(url: url.appending(path: "fixture").appending(component: endpoint), timeoutInterval: 5)
        request.httpMethod = "POST"
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let (_, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 204 else { throw PlaybackFailure("The synthetic receiver declined the request.") }
    }
}
#endif
#endif
