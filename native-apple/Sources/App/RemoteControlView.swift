import Observation
import SwiftUI

@MainActor @Observable
private final class RemoteControlModel {
    let client: RemoteControlClient
    let profileRevision: UUID
    var devices: [RemoteDevice]?
    var listError: String?
    var commandError: String?
    var sending = false
    private var fetching = false

    init(session: ServerSession, profileRevision: UUID) {
        client = RemoteControlClient(server: MediaServer(session: session))
        self.profileRevision = profileRevision
    }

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
    @Environment(\.scenePhase) private var scenePhase
    @State private var model: RemoteControlModel

    init(accounts: Accounts, session: ServerSession) {
        self.accounts = accounts
        _model = State(initialValue: RemoteControlModel(session: session, profileRevision: accounts.activeProfileRevision))
    }

    private var allowed: Bool {
        !accounts.kidsMode.isEnabled && accounts.active == model.client.server.session
            && accounts.activeProfileRevision == model.profileRevision
    }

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
    #if os(iOS)
    @State private var remoteSearch: RemoteSearchSelection?
    #endif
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
                    #if os(iOS)
                    if let mode = device.searchMode {
                        Section {
                            Button("Search on Device", systemImage: "magnifyingglass") {
                                guard allowed, !model.sending else { return }
                                remoteSearch = .init(id: device.id, name: device.name, mode: mode)
                            }
                            .disabled(!allowed || model.sending)
                            .accessibilityIdentifier("remote.search.open")
                        }
                    }
                    #endif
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
        #if os(iOS)
        .sheet(item: $remoteSearch) { target in
            RemoteSearchSheet(target: target, client: model.client) {
                allowed && model.devices?.contains(where: { $0.id == target.id && $0.searchMode == target.mode }) == true
            }
        }
        #endif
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

#if os(iOS)
private struct RemoteSearchSelection: Identifiable {
    let id: RemoteDevice.ID
    let name: String
    let mode: RemoteSearchMode
}

private struct RemoteSearchSheet: View {
    let target: RemoteSearchSelection
    let client: RemoteControlClient
    let permitted: () -> Bool

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @FocusState private var focused: Bool
    @State private var text = ""
    @State private var sender: RemoteSearchSender?
    @State private var debounce: Task<Void, Never>?
    @State private var finishing = false
    @State private var retryFinishes = false
    @State private var failed = false
    @State private var unavailable = false

    private var connected: Bool { scenePhase == .active && permitted() }
    private var canFinish: Bool {
        connected && !finishing && sender?.attemptedExplicitText != true
            && (target.mode == .replacement || !text.isEmpty)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack {
                        TextField("Search", text: $text)
                            .focused($focused)
                            .textInputAutocapitalization(.never)
                            .submitLabel(.search)
                            .onSubmit { begin(finish: true) }
                            .accessibilityIdentifier("remote.search.text")
                        if !text.isEmpty {
                            Button("Clear", systemImage: "xmark.circle.fill") { text = "" }
                                .labelStyle(.iconOnly)
                                .buttonStyle(.borderless)
                                .accessibilityIdentifier("remote.search.clear")
                        }
                    }
                    .disabled(!connected || finishing || sender?.attemptedExplicitText == true)
                } header: {
                    Label(target.name, systemImage: "tv")
                }
                if !connected || unavailable {
                    Text("Device Disconnected").foregroundStyle(.secondary)
                } else if failed {
                    Section {
                        Text("Couldn’t send search text.").foregroundStyle(.secondary)
                        if sender?.attemptedExplicitText != true {
                            Button("Retry") { begin(finish: retryFinishes) }
                        }
                    }
                }
            }
            .navigationTitle("Search on Device")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(target.mode == .replacement ? "Done" : "Send") { begin(finish: true) }
                        .disabled(!canFinish)
                        .accessibilityIdentifier("remote.search.finish")
                }
            }
        }
        .task {
            guard connected else { return }
            connect()
            await Task.yield()
            guard !Task.isCancelled, connected else { return }
            focused = true
            begin()
        }
        .onChange(of: connected) { _, current in
            reset()
            if current { connect() }
        }
        .onChange(of: text) { _, current in
            guard connected, target.mode == .replacement, let sender else { return }
            sender.setText(current)
            debounce?.cancel()
            guard !failed, !unavailable, !finishing else { return }
            debounce = Task {
                do { try await Task.sleep(for: .milliseconds(200)) }
                catch { return }
                begin()
            }
        }
        .onDisappear { reset() }
    }

    private func connect() {
        sender = RemoteSearchSender(mode: target.mode) { command in
            try await client.sendSearch(command, to: target.id, mode: target.mode, allowed: { connected })
        }
    }

    private func reset() {
        debounce?.cancel()
        debounce = nil
        sender?.close()
        sender = nil
        finishing = false
        retryFinishes = false
        failed = false
        unavailable = false
    }

    private func begin(finish: Bool = false) {
        guard connected, !finishing, let sender, !finish || canFinish else { return }
        debounce?.cancel()
        debounce = nil
        if finish {
            finishing = true
            focused = false
        }
        failed = false
        unavailable = false
        Task {
            if finish { await Task.yield() }
            guard connected, self.sender === sender else { return }
            do {
                if finish { try await sender.finish(text: text) }
                else { try await sender.flush() }
                guard connected, self.sender === sender, !Task.isCancelled else { return }
                retryFinishes = false
                if finish { dismiss() }
            } catch where connected && self.sender === sender && !(error is CancellationError) {
                unavailable = error is RemoteSearchError
                failed = !unavailable
                retryFinishes = retryFinishes || finish
                if finish { finishing = false }
            } catch {}
        }
    }
}
#endif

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
