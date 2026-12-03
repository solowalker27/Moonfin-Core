import Observation
import SwiftUI

@MainActor @Observable
private final class RemoteControlModel {
    let client: RemoteControlClient
    var devices: [RemoteDevice]?
    var listError: String?
    var commandError: String?
    var sending = false
    private var fetching = false

    init(session: ServerSession) { client = RemoteControlClient(server: MediaServer(session: session)) }

    func monitor() async {
        while !Task.isCancelled {
            await refresh()
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
        }
    }

    func refresh() async {
        guard !fetching else { return }
        fetching = true
        defer { fetching = false }
        do {
            let result = try await client.devices()
            try Task.checkCancellation()
            devices = result
            listError = nil
        } catch where !Task.isCancelled {
            devices = nil
            listError = error.localizedDescription
        } catch {}
    }

    func send(_ command: RemoteControlCommand, id: RemoteDevice.ID, allowed: () -> Bool) async -> Bool {
        guard allowed(), !sending, let device = devices?.first(where: { $0.id == id }), device.supports(command) else {
            return false
        }
        sending = true
        defer { sending = false }
        do {
            try await client.send(command, to: device)
            try Task.checkCancellation()
            if allowed() { await refresh() }
            return true
        } catch where !Task.isCancelled && allowed() {
            commandError = error.localizedDescription
            return false
        } catch { return false }
    }
}

struct RemoteControlView: View {
    let accounts: Accounts
    let session: ServerSession
    @Environment(\.scenePhase) private var scenePhase
    @State private var model: RemoteControlModel

    init(accounts: Accounts, session: ServerSession) {
        self.accounts = accounts
        self.session = session
        _model = State(initialValue: RemoteControlModel(session: session))
    }

    private var allowed: Bool { !accounts.kidsMode.isEnabled && accounts.active == session }

    var body: some View {
        Group {
            if !allowed {
                ContentUnavailableView("Remote Control Unavailable", systemImage: "lock")
            } else if let devices = model.devices {
                if devices.isEmpty {
                    ContentUnavailableView("No Remote Devices", systemImage: "tv",
                                           description: Text("Open a compatible client on this server."))
                } else {
                    List(devices) { device in
                        NavigationLink {
                            RemoteDeviceControls(model: model, id: device.id, name: device.name, permitted: { allowed })
                        } label: {
                            VStack(alignment: .leading) {
                                Label(device.name, systemImage: "tv")
                                if let status = device.nowPlaying?.name ?? device.clientName {
                                    Text(status).font(.subheadline).foregroundStyle(.secondary)
                                }
                            }
                        }
                        .accessibilityIdentifier("remote.device.\(device.sessionID)")
                    }
                }
            } else if let error = model.listError {
                ContentUnavailableView {
                    Label("Remote Devices Unavailable", systemImage: "wifi.exclamationmark")
                } description: {
                    Text(error)
                } actions: {
                    Button("Try Again") { Task { await model.refresh() } }
                }
            } else {
                ProgressView("Finding Devices")
            }
        }
        .navigationTitle("Remote Control")
        .task(id: scenePhase == .active && allowed) {
            if scenePhase == .active && allowed { await model.monitor() }
        }
    }
}

private struct RemoteDeviceControls: View {
    let model: RemoteControlModel
    let id: RemoteDevice.ID
    let name: String
    let permitted: () -> Bool
    @Environment(\.scenePhase) private var scenePhase
    @State private var seekPreview: Double?
    @State private var volumePreview: Double?
    #if os(tvOS)
    private var playbackSkips = PlaybackSkipPreferences()
    #endif

    private var allowed: Bool { scenePhase == .active && permitted() }

    var body: some View {
        Group {
            if let device = model.devices?.first(where: { $0.id == id }), permitted() {
                List {
                    if device.canControlPlayback {
                        if let playing = device.nowPlaying { playback(device, playing: playing) }
                        Section {
                            NavigationLink {
                                RemoteTitleSearch(server: model.client.server, enabled: permitted) { item in
                                    await model.send(.play(item.id), id: id, allowed: { allowed })
                                }
                            } label: {
                                Label("Play on \(name)", systemImage: "magnifyingglass")
                            }
                        }
                    }
                    if RemoteControlCommand.Direction.allCases.contains(where: { device.supports(.navigate($0)) }) {
                        Section("Navigation") {
                            HStack {
                                direction(.left, title: "Left", symbol: "chevron.left", device: device)
                                VStack {
                                    direction(.up, title: "Up", symbol: "chevron.up", device: device)
                                    direction(.select, title: "Select", symbol: "circle", device: device)
                                    direction(.down, title: "Down", symbol: "chevron.down", device: device)
                                }
                                direction(.right, title: "Right", symbol: "chevron.right", device: device)
                            }
                            direction(.back, title: "Back", symbol: "arrow.uturn.backward", device: device)
                            direction(.home, title: "Home", symbol: "house", device: device)
                        }
                    }
                    if [.volume(0), .volumeDown, .volumeUp, .mute, .unmute].contains(where: device.supports) {
                        volume(device)
                    }
                    if let message = model.commandError {
                        Section { Label(message, systemImage: "exclamationmark.circle").foregroundStyle(.secondary) }
                    }
                }
            } else {
                ContentUnavailableView("Device Disconnected", systemImage: "tv.slash")
            }
        }
        .navigationTitle(name)
        .task(id: allowed) { if allowed { await model.monitor() } }
    }

    private func playback(_ device: RemoteDevice, playing: RemoteDevice.NowPlaying) -> some View {
        Section("Now Playing") {
            if let title = playing.name { Text(title).font(.headline) }
            HStack {
                command(.previous, title: "Previous", symbol: "backward.end.fill", device: device)
                if device.state?.paused == true {
                    command(.resume, title: "Resume", symbol: "play.fill", device: device)
                } else {
                    command(.pause, title: "Pause", symbol: "pause.fill", device: device)
                }
                command(.next, title: "Next", symbol: "forward.end.fill", device: device)
                command(.stop, title: "Stop", symbol: "stop.fill", device: device)
            }
            if let duration = device.runtime, device.supports(.seek(0)) {
                let position = min(duration, max(0, device.state?.position ?? 0))
                #if os(iOS)
                Slider(value: Binding(get: { seekPreview ?? Double(position) }, set: { seekPreview = $0 }),
                       in: 0...Double(duration), onEditingChanged: { editing in
                    if !editing, let preview = seekPreview {
                        send(.seek(min(duration, Int64(exactly: preview.rounded()) ?? duration)))
                        seekPreview = nil
                    }
                }) { Text("Playback Position") }
                .disabled(model.sending || !allowed)
                #else
                let backwardTicks = Int64(playbackSkips.backward.rawValue) * 10_000_000
                let forwardTicks = Int64(playbackSkips.forward.rawValue) * 10_000_000
                Button(playbackSkips.backward.title(for: .backward), systemImage: playbackSkips.backward.symbol(for: .backward)) {
                    send(.seek(max(0, position - backwardTicks)))
                }
                Button(playbackSkips.forward.title(for: .forward), systemImage: playbackSkips.forward.symbol(for: .forward)) {
                    send(.seek(position + min(forwardTicks, duration - position)))
                }
                #endif
            }
        }
    }

    private func volume(_ device: RemoteDevice) -> some View {
        Section("Volume") {
            #if os(iOS)
            if let level = device.state?.volume, device.supports(.volume(0)) {
                Slider(value: Binding(get: { volumePreview ?? Double(min(100, max(0, level))) }, set: { volumePreview = $0 }),
                       in: 0...100, onEditingChanged: { editing in
                    if !editing, let preview = volumePreview {
                        send(.volume(Int(preview.rounded())))
                        volumePreview = nil
                    }
                }) { Text("Device Volume") }
                .disabled(model.sending || !allowed)
            }
            #endif
            #if os(tvOS)
            if let level = device.state?.volume, device.supports(.volume(0)) {
                let safeLevel = min(100, max(0, level))
                if !device.supports(.volumeDown) {
                    command(.volume(safeLevel - 5), title: "Volume Down", symbol: "speaker.minus", device: device)
                }
                if !device.supports(.volumeUp) {
                    command(.volume(safeLevel + 5), title: "Volume Up", symbol: "speaker.plus", device: device)
                }
            }
            #endif
            HStack {
                command(.volumeDown, title: "Volume Down", symbol: "speaker.minus", device: device)
                command(.volumeUp, title: "Volume Up", symbol: "speaker.plus", device: device)
                if device.state?.muted == true {
                    command(.unmute, title: "Unmute", symbol: "speaker.wave.2", device: device)
                } else {
                    command(.mute, title: "Mute", symbol: "speaker.slash", device: device)
                }
            }
        }
    }

    private func direction(_ direction: RemoteControlCommand.Direction, title: String, symbol: String, device: RemoteDevice) -> some View {
        command(.navigate(direction), title: title, symbol: symbol, device: device)
    }

    @ViewBuilder private func command(_ command: RemoteControlCommand, title: String, symbol: String, device: RemoteDevice) -> some View {
        if device.supports(command) {
            Button(title, systemImage: symbol) { send(command) }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .disabled(!allowed || model.sending)
        }
    }

    private func send(_ command: RemoteControlCommand) {
        Task { _ = await model.send(command, id: id, allowed: { allowed }) }
    }
}

private struct RemoteTitleSearch: View {
    let server: MediaServer
    let enabled: () -> Bool
    let play: (MediaItem) async -> Bool
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""
    @State private var matches: [MediaItem] = []
    @State private var loading = false
    @State private var failed = false
    @State private var sending = false

    var body: some View {
        List {
            if loading { ProgressView("Searching") }
            else if failed { ContentUnavailableView("Search Unavailable", systemImage: "magnifyingglass") }
            else if matches.isEmpty && !search.isEmpty { ContentUnavailableView.search(text: search) }
            ForEach(matches) { item in
                Button(item.name, systemImage: "play") {
                    sending = true
                    Task {
                        if await play(item) { dismiss() }
                        else { sending = false }
                    }
                }
                .disabled(!enabled() || sending)
            }
        }
        .navigationTitle("Find a Title to Play")
        .searchable(text: $search, prompt: "Movies, episodes, or music")
        .task(id: search) {
            matches = []
            failed = false
            let term = search.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !term.isEmpty, enabled() else { loading = false; return }
            loading = true
            do {
                try await Task.sleep(for: .milliseconds(250))
                let result = try await server.page(.search(term)).items
                try Task.checkCancellation()
                matches = result.filter { ["Movie", "Episode", "Audio", "Video"].contains($0.type) }
            } catch where !Task.isCancelled { failed = true }
            catch {}
            if !Task.isCancelled { loading = false }
        }
    }
}
