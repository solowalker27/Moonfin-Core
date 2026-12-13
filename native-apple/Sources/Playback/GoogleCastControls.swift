#if os(iOS)
import SwiftUI

struct GoogleCastReceiver: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let model: String?
}

struct GoogleCastProgress: Sendable {
    var playing: Bool
    var position: Double
}

enum GoogleCastCommand: Sendable {
    case pause, play, seek(Double), stop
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
        let owner: Selection
        let receiver: GoogleCastReceiver
        let server: PlaybackServer
        let playback: GoogleCastPlayback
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
    private var active: Active?
    private(set) var receivers: [GoogleCastReceiver] = []
    private(set) var progress = GoogleCastProgress(playing: false, position: 0)
    private(set) var busy = false
    var failure: String?

    init(adapter: any GoogleCastSessionAdapter) { self.adapter = adapter }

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
            if !busy, let active {
                if adapter.connectedReceiverID != active.receiver.id {
                    self.active = nil
                    await active.server.release(active.playback.stream)
                } else if let current = adapter.progress {
                    progress = current
                }
            }
            do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
        }
    }

    func start(_ receiver: GoogleCastReceiver, request: PlaybackRequest, time: Double, owner: Selection,
               isCurrent: @escaping @MainActor () -> Bool) async -> Bool {
        guard isCurrent(), !Task.isCancelled, !busy, active == nil, request.itemID == owner.itemID,
              request.accountID == owner.accountID, let url = request.serverURL,
              adapter.receivers.contains(where: { $0.id == receiver.id }) else { return false }
        busy = true
        defer { busy = false }
        failure = nil
        let server = PlaybackServer(request: request, baseURL: url)
        var opened: GoogleCastPlayback?
        do {
            let playback = try await server.resolveGoogleCast(at: time)
            opened = playback
            guard isCurrent(), !Task.isCancelled else { throw CancellationError() }
            guard adapter.receivers.contains(where: { $0.id == receiver.id }) else {
                throw PlaybackFailure("The selected Chromecast receiver is no longer available.")
            }
            try await adapter.load(playback.media, receiver: receiver, isCurrent: isCurrent)
            guard isCurrent(), !Task.isCancelled else {
                try? await adapter.command(.stop, receiver: receiver)
                throw CancellationError()
            }
            active = Active(owner: owner, receiver: receiver, server: server, playback: playback)
            progress = adapter.progress ?? GoogleCastProgress(playing: true, position: playback.media.position)
            return true
        } catch {
            if let opened { await server.release(opened.stream) }
            if isCurrent(), !Task.isCancelled, !(error is CancellationError) { failure = error.localizedDescription }
            return false
        }
    }

    func command(_ action: GoogleCastCommand, owner: Selection, isCurrent: @escaping @MainActor () -> Bool) async {
        guard isCurrent(), !Task.isCancelled, !busy, let active, active.owner == owner,
              adapter.connectedReceiverID == active.receiver.id else { return }
        busy = true
        defer { busy = false }
        failure = nil
        do {
            let allowed: GoogleCastCommand
            if case .seek(let position) = action {
                let bounded = position.isFinite ? max(0, position) : 0
                allowed = .seek(min(bounded, active.playback.stream.runtime ?? bounded))
            } else {
                allowed = action
            }
            try await adapter.command(allowed, receiver: active.receiver)
            if case .stop = action {
                self.active = nil
                await active.server.release(active.playback.stream)
            } else if isCurrent(), !Task.isCancelled, let current = adapter.progress {
                progress = current
            }
        } catch where isCurrent() && !Task.isCancelled { failure = error.localizedDescription }
        catch {}
    }
}

struct GoogleCastControls: View {
    let controller: GoogleCastCoordinator
    let owner: GoogleCastCoordinator.Selection
    let input: () -> (PlaybackRequest, Double)
    let isCurrent: @MainActor () -> Bool
    let onCast: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var operation: Task<Void, Never>?

    var body: some View {
        NavigationStack {
            List {
                if isCurrent() {
                    if let receiver = controller.receiver(for: owner) {
                        playback(receiver)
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
        .onDisappear { operation?.cancel() }
    }

    private var devices: some View {
        Section("Receivers") {
            if controller.receivers.isEmpty { ProgressView("Looking for Chromecast Receivers…") }
            ForEach(controller.receivers) { receiver in
                Button {
                    guard operation == nil, isCurrent() else { return }
                    let (request, position) = input()
                    operation = Task {
                        defer { operation = nil }
                        if await controller.start(receiver, request: request, time: position, owner: owner, isCurrent: isCurrent) {
                            onCast()
                        }
                    }
                } label: {
                    VStack(alignment: .leading) {
                        Text(receiver.name)
                        if let model = receiver.model, !model.isEmpty { Text(model).font(.caption).foregroundStyle(.secondary) }
                    }
                }
                .disabled(controller.busy)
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

    private func control(_ title: String, symbol: String, id: String, action: GoogleCastCommand) -> some View {
        Button(title, systemImage: symbol) {
            guard operation == nil, isCurrent() else { return }
            operation = Task {
                defer { operation = nil }
                await controller.command(action, owner: owner, isCurrent: isCurrent)
            }
        }
        .disabled(controller.busy)
        .accessibilityIdentifier("cast.\(id)")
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
        progress = GoogleCastProgress(playing: true, position: media.position)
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
