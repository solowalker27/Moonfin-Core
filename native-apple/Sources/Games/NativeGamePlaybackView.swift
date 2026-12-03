import SwiftUI

struct NativeGamePlaybackView: View {
    let client: MoonbaseGamesClient
    let libraryID: String
    let game: MoonbaseGame
    let core: URL
    let launchMode: NativeGameLaunchMode
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var runner = NativeGameRunner()
    @State private var frame: CGImage?
    @State private var aspect = 4.0 / 3
    @State private var paused = false
    @State private var failure: String?
    @State private var attempt = 0
    @State private var saveStore: NativeGameSaveStore?
    @State private var savesBusy = false
    @State private var saveMessage: String?
    @State private var showsSaveOptions = false
    @State private var hasManualCheckpoint = false
    @State private var freshIntentResolved = false
    @State private var showsFreshCloseOptions = false
    @State private var closing = false
    @State private var diskState: NativeGameDiskState?
    @State private var showsDiskOptions = false
    @State private var diskBusy = false
    @State private var diskMessage: String?
    @State private var coreOptions: [NativeGameCoreOption] = []
    @State private var coreSettings: NativeGameCoreSettingsStore?
    @State private var showsCoreOptions = false
    @State private var coreOptionSaving = false
    @State private var coreOptionMessage: String?
    @State private var showsRestartConfirmation = false
    @State private var showsControllerMappings = false

    private var controllerPresets: GameControllerPresetStore {
        GameControllerPresetStore(accountID: client.identity.account.accountID)
    }

    private var playbackSuspended: Bool {
        paused || gameplayUnavailable
    }

    private var gameplayUnavailable: Bool {
        scenePhase != .active || showsSaveOptions || savesBusy || saveMessage != nil
            || showsDiskOptions || diskBusy || diskMessage != nil || showsFreshCloseOptions || closing || showsCoreOptions
            || showsRestartConfirmation || coreOptionSaving || showsControllerMappings
    }

    var body: some View {
        NavigationStack {
            GameAccess {
                Group {
                    if let failure {
                        ContentUnavailableView {
                            Label("Game Unavailable", systemImage: "gamecontroller")
                        } description: {
                            Text(failure)
                        } actions: {
                            Button("Try Again") { attempt += 1 }
                        }
                    } else if let frame {
                        VStack {
                            Image(frame, scale: 1, label: Text("Game Screen"))
                                .resizable()
                                .interpolation(.none)
                                .aspectRatio(aspect, contentMode: .fit)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .background(.black)
                                .accessibilityIdentifier("games.frame")
                            #if os(iOS)
                            iPhoneGameControls(runner: runner)
                                .disabled(playbackSuspended)
                                .padding([.horizontal, .bottom])
                            #endif
                        }
                    } else {
                        ProgressView("Loading Game")
                    }
                }
                .navigationTitle(game.title)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        closeControl
                    }
                    ToolbarItem(placement: .primaryAction) {
                        Button(paused ? "Resume" : "Pause", systemImage: paused ? "play.fill" : "pause.fill") {
                            paused.toggle()
                        }
                        .disabled(frame == nil || closing)
                        .accessibilityIdentifier("games.pause")
                    }
                    ToolbarItem(placement: .primaryAction) {
                        Button("Game Saves", systemImage: "tray.full") { showsSaveOptions = true }
                            .disabled(frame == nil || savesBusy || closing)
                            .accessibilityIdentifier("games.saves")
                    }
                    ToolbarItem(placement: .primaryAction) {
                        diskControls
                    }
                    ToolbarItem(placement: .primaryAction) {
                        coreControls
                    }
                    ToolbarItem(placement: .primaryAction) {
                        Button("Controller Mapping", systemImage: "gamecontroller") { showsControllerMappings = true }
                            .disabled(frame == nil || gameplayUnavailable)
                            .accessibilityIdentifier("games.controllerMappings")
                    }
                    #if os(tvOS)
                    ToolbarItem(placement: .primaryAction) {
                        Menu("Game Controls", systemImage: "gamecontroller") {
                            Button("Start") { pulseTelevisionInput(.start) }
                            Button("Select") { pulseTelevisionInput(.select) }
                        }
                        .disabled(frame == nil || gameplayUnavailable)
                        .accessibilityIdentifier("games.buttons")
                    }
                    #endif
                }
                .confirmationDialog("Game Saves", isPresented: $showsSaveOptions) {
                    Button("Save State", systemImage: "square.and.arrow.down") { Task { await saveState() } }
                    Button("Load State", systemImage: "arrow.counterclockwise") { Task { await loadState() } }
                    if hasManualCheckpoint {
                        Button("Load Manual Checkpoint", systemImage: "clock.arrow.circlepath") {
                            Task { await loadState(checkpoint: true) }
                        }
                    }
                }
                .alert("Game Saves", isPresented: Binding(get: { saveMessage != nil }, set: { if !$0 { saveMessage = nil } })) {
                    Button("OK", role: .cancel) { saveMessage = nil }
                } message: {
                    Text(saveMessage ?? "")
                }
                .sheet(isPresented: $showsCoreOptions) {
                    NativeGameCoreOptionsView(options: coreOptions, saving: coreOptionSaving,
                        message: coreOptionMessage, apply: applyCoreOption, restart: restartCore)
                }
                .sheet(isPresented: $showsControllerMappings) {
                    NativeGameControllerMappingsView(runner: runner, store: controllerPresets, gameID: game.id)
                }
                .task(id: attempt) { await play() }
                .task(id: playbackSuspended) {
                    await runner.setPaused(playbackSuspended)
                }
                #if os(tvOS)
                .onPlayPauseCommand {
                    if frame != nil, !gameplayUnavailable { paused.toggle() }
                }
                #endif
            }
        }
    }

    #if os(tvOS)
    private func pulseTelevisionInput(_ button: NativeGameButton) {
        guard !gameplayUnavailable else { return }
        paused = false
        Task {
            await runner.setPaused(false)
            await runner.pulseInput(button)
        }
    }
    #endif

    private var closeControl: some View {
        Button("Close", systemImage: "xmark") { requestClose() }
            .disabled(closing || savesBusy || diskBusy || coreOptionSaving)
            .accessibilityIdentifier("games.close")
            .confirmationDialog("Close Game?", isPresented: $showsFreshCloseOptions, titleVisibility: .visible) {
                Button("Save and Close") { Task { await closeGame(.saveAndClose) } }
                Button("Close Without Saving", role: .destructive) { Task { await closeGame(.closeWithoutSaving) } }
                Button("Keep Playing", role: .cancel) {}
            } message: {
                Text("Save this session’s progress or keep your earlier save.")
            }
    }

    @ViewBuilder
    private var coreControls: some View {
        if !coreOptions.isEmpty {
            Button("Core Settings", systemImage: "slider.horizontal.3") { showsCoreOptions = true }
                .disabled(frame == nil || closing)
                .accessibilityIdentifier("games.coreSettings")
        } else if frame != nil, failure == nil {
            Button("Restart Game", systemImage: "arrow.counterclockwise") { showsRestartConfirmation = true }
                .disabled(closing || coreOptionSaving)
                .accessibilityIdentifier("games.restartCore")
                .alert("Restart Game?", isPresented: $showsRestartConfirmation) {
                    Button("Restart", role: .destructive) { Task { await restartCore(false) } }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("Restarting will end the current run.")
                }
        }
    }

    @ViewBuilder
    private var diskControls: some View {
        if let diskState, diskState.discs.count > 1 {
            Button("Discs", systemImage: "opticaldisc") { showsDiskOptions = true }
                .disabled(frame == nil || diskBusy || savesBusy || closing)
                .accessibilityIdentifier("games.discs")
                .confirmationDialog("Discs", isPresented: $showsDiskOptions, titleVisibility: .visible) {
                    if diskState.ejected {
                        ForEach(diskState.discs) { disc in
                            Button("Insert \(disc.name)") { Task { await changeDisk(to: disc.id) } }
                        }
                    } else {
                        Button("Eject Disc") { Task { await changeDisk(to: nil) } }
                    }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    if diskState.ejected {
                        Text("The disc tray is open.")
                    } else if let inserted = diskState.discs.first(where: { $0.id == diskState.selectedIndex }) {
                        Text("\(inserted.name) is inserted.")
                    } else {
                        Text("The disc tray is empty.")
                    }
                }
                .alert("Discs", isPresented: Binding(get: { diskMessage != nil }, set: { if !$0 { diskMessage = nil } })) {
                    Button("OK", role: .cancel) { diskMessage = nil }
                } message: {
                    Text(diskMessage ?? "")
                }
        }
    }

    private func play() async {
        failure = nil
        frame = nil
        paused = false
        saveStore = nil
        saveMessage = nil
        hasManualCheckpoint = false
        freshIntentResolved = false
        diskState = nil
        diskMessage = nil
        coreOptions = []
        coreSettings = nil
        coreOptionMessage = nil
        let downloads = NativeGameDownloads.shared
        var downloadLease: NativeGameDownloadLease?
        var batteryStore: NativeGameSaveStore?
        do {
            let account = client.identity.account
            let source = client.identity.companion?.baseURL ?? account.baseURL
            let key = NativeGameDownloadKey(accountID: account.accountID, source: source, libraryID: libraryID, game: game)
            let lease = try await downloads.acquire(key) { [client, libraryID, game] directory in
                try await NativeGameContent.prepare(client: client, libraryID: libraryID, game: game, in: directory)
            }
            downloadLease = lease
            let content = lease.content
            let location = try NativeGameSaveLocation(applicationSupportFor: account.accountID,
                libraryID: libraryID, gameID: game.id, core: game.core ?? core.lastPathComponent)
            let store = NativeGameSaveStore(location: location, remote: client.saveRemote)
            _ = try? await store.synchronize(.sram)
            let initialState = try await launchMode.initialState(using: store)
            let settings = BundledGameCore.identifier(for: game.core).map {
                NativeGameCoreSettingsStore(coreID: $0, gameID: game.id, deviceID: account.deviceID, remote: client.saveRemote)
            }
            let savedOptions = (try? await settings?.load()) ?? [:]
            try await runner.open(core: core, rom: content.rom, directory: location.directory, gameID: location.gameIdentifier,
                systemDirectory: content.systemDirectory, options: savedOptions, initialState: initialState,
                controllerBindings: controllerPresets.bindings(for: game.id))
            batteryStore = store
            saveStore = store
            hasManualCheckpoint = (try? await store.manualCheckpoint()) != nil
            diskState = await runner.diskState()
            coreSettings = settings
            coreOptions = await runner.coreOptions()
            await runner.setPaused(playbackSuspended)
            while !Task.isCancelled {
                if await runner.takeControllerMenuRequest(), frame != nil, !gameplayUnavailable {
                    paused.toggle()
                }
                if let latest = try await runner.frame(), let image = latest.image {
                    frame = image
                    aspect = latest.aspect
                }
                try await Task.sleep(for: .milliseconds(16))
            }
        } catch {
            if !Task.isCancelled { failure = error.localizedDescription }
        }
        await runner.close()
        if let downloadLease { await downloads.release(downloadLease) }
        if let batteryStore {
            // Leaving the view cancels play(), but the core has just flushed its battery save.
            Task { _ = try? await batteryStore.synchronize(.sram) }
        }
    }

    private func applyCoreOption(_ id: String, _ value: String) async {
        guard !coreOptionSaving else { return }
        coreOptionSaving = true
        coreOptionMessage = nil
        defer { coreOptionSaving = false }
        do {
            coreOptions = try await runner.setCoreOption(id: id, value: value)
        } catch {
            coreOptionMessage = error.localizedDescription
            return
        }
        await persistCoreOptions()
    }

    private func restartCore(_ resetOptions: Bool) async {
        guard !coreOptionSaving else { return }
        coreOptionSaving = true
        coreOptionMessage = nil
        defer { coreOptionSaving = false }
        do {
            coreOptions = try await runner.restart(resetOptions: resetOptions)
            diskState = await runner.diskState()
            if resetOptions { await persistCoreOptions() }
        } catch {
            coreOptionMessage = error.localizedDescription
        }
    }

    private func persistCoreOptions() async {
        do {
            guard let coreSettings else { throw NativeGameCoreSettingsError.unreadable }
            let values = Dictionary(coreOptions.map { ($0.id, $0.current) }, uniquingKeysWith: { _, newest in newest })
            try await coreSettings.save(values)
        } catch NativeGameCoreSettingsError.unreadable {
            coreOptionMessage = NativeGameCoreSettingsError.unreadable.localizedDescription
        } catch {
            coreOptionMessage = "This change applies to the current game session. Moonbase couldn’t save it."
        }
    }

    private func requestClose() {
        guard frame != nil, failure == nil, saveStore != nil else {
            dismiss()
            return
        }
        if launchMode == .fresh, !freshIntentResolved {
            showsFreshCloseOptions = true
        } else {
            Task { await closeGame(.close) }
        }
    }

    private func closeGame(_ action: NativeGameCloseAction) async {
        guard let saveStore, !closing else { return }
        closing = true
        defer { closing = false }
        let runner = runner
        switch await action.persist(using: saveStore, capture: { try await runner.saveState() }) {
        case .leave:
            dismiss()
        case .saved:
            Task { _ = try? await saveStore.synchronize(.state, preserveRemoteCheckpoint: true) }
            dismiss()
        case .stay:
            saveMessage = "Moonfin couldn’t save this game state. Still playing."
        }
    }

    private func changeDisk(to index: Int?) async {
        guard !diskBusy else { return }
        diskBusy = true
        defer { diskBusy = false }
        do {
            if let index { try await runner.insertDisk(index) } else { try await runner.ejectDisk() }
        } catch {
            diskMessage = error.localizedDescription
        }
        diskState = await runner.diskState()
    }

    private func saveState() async {
        guard let saveStore, !savesBusy else { return }
        savesBusy = true
        defer { savesBusy = false }
        do {
            let state = try await runner.saveState()
            try await saveStore.storeManualState(state)
            hasManualCheckpoint = true
            freshIntentResolved = true
        } catch {
            saveMessage = "Moonfin couldn’t save this game state."
            return
        }
        do {
            switch try await saveStore.synchronize(.state) {
            case .synchronized: saveMessage = "Game state saved to Moonbase."
            case .conflict: saveMessage = "Game state saved on this device. Moonbase has a different copy."
            case .deviceOnly, .empty: saveMessage = "Game state saved on this device."
            }
        } catch {
            saveMessage = "Game state saved on this device. Moonbase is unavailable."
        }
    }

    private func loadState(checkpoint: Bool = false) async {
        guard let saveStore, !savesBusy else { return }
        savesBusy = true
        defer { savesBusy = false }
        do {
            let state = try await (checkpoint ? saveStore.manualCheckpoint() : saveStore.stateForRestoring())
            guard let state else {
                saveMessage = "There’s no saved state for this game yet."
                return
            }
            try await runner.restoreState(state)
            diskState = await runner.diskState()
            freshIntentResolved = true
            saveMessage = checkpoint ? "Manual checkpoint loaded." : "Game state loaded."
        } catch {
            saveMessage = "Moonfin couldn’t load this game state."
        }
    }
}

#if os(iOS)
private struct iPhoneGameControls: View {
    let runner: NativeGameRunner

    var body: some View {
        HStack {
            VStack(spacing: 4) {
                direction(.up, name: "Up")
                HStack(spacing: 20) {
                    direction(.left, name: "Left")
                    direction(.right, name: "Right")
                }
                direction(.down, name: "Down")
            }
            Spacer()
            VStack(spacing: 6) {
                control(.start, name: "Start")
                control(.select, name: "Select")
            }
            Spacer()
            VStack(spacing: 4) {
                HStack(spacing: 4) {
                    control(.l, name: "L")
                    control(.r, name: "R")
                }
                HStack(spacing: 4) {
                    control(.y, name: "Y")
                    control(.x, name: "X")
                }
                HStack(spacing: 4) {
                    control(.b, name: "B")
                    control(.a, name: "A")
                }
            }
        }
        .frame(maxWidth: 430)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Game Controls")
    }

    private func direction(_ input: NativeGameButton, name: String) -> some View {
        control(input, name: name, symbol: "chevron.\(name.lowercased())")
    }

    private func control(_ input: NativeGameButton, name: String, symbol: String? = nil) -> some View {
        Group {
            if let symbol { Image(systemName: symbol) } else { Text(name) }
        }
        .font(.callout.weight(.semibold))
        .frame(minWidth: 44, minHeight: 44)
        .padding(.horizontal, 3)
        .background(.thinMaterial, in: Capsule())
        .contentShape(Capsule())
        .onLongPressGesture(minimumDuration: 0, maximumDistance: 18, perform: {}) { pressed in
            Task { try? await runner.setInput(input, pressed: pressed) }
        }
        .accessibilityLabel(name)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction {
            Task {
                try? await runner.setInput(input, pressed: true)
                try? await Task.sleep(for: .milliseconds(100))
                try? await runner.setInput(input, pressed: false)
            }
        }
    }
}
#endif
