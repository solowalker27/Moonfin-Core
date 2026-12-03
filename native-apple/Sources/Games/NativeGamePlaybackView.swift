import SwiftUI

struct NativeGamePlaybackView: View {
    let client: MoonbaseGamesClient
    let libraryID: String
    let game: MoonbaseGame
    let core: URL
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

    private var playbackSuspended: Bool {
        paused || scenePhase != .active || showsSaveOptions || savesBusy || saveMessage != nil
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
                                .disabled(paused)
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
                        Button("Close", systemImage: "xmark") { dismiss() }
                            .accessibilityIdentifier("games.close")
                    }
                    ToolbarItem(placement: .primaryAction) {
                        Button(paused ? "Resume" : "Pause", systemImage: paused ? "play.fill" : "pause.fill") {
                            paused.toggle()
                        }
                        .disabled(frame == nil)
                        .accessibilityIdentifier("games.pause")
                    }
                    ToolbarItem(placement: .primaryAction) {
                            Button("Game Saves", systemImage: "tray.full") { showsSaveOptions = true }
                        .disabled(frame == nil || savesBusy)
                        .accessibilityIdentifier("games.saves")
                    }
                }
                .confirmationDialog("Game Saves", isPresented: $showsSaveOptions) {
                    Button("Save State", systemImage: "square.and.arrow.down") { Task { await saveState() } }
                    Button("Load State", systemImage: "arrow.counterclockwise") { Task { await loadState() } }
                }
                .alert("Game Saves", isPresented: Binding(get: { saveMessage != nil }, set: { if !$0 { saveMessage = nil } })) {
                    Button("OK", role: .cancel) { saveMessage = nil }
                } message: {
                    Text(saveMessage ?? "")
                }
                .task(id: attempt) { await play() }
                .task(id: playbackSuspended) {
                    await runner.setPaused(playbackSuspended)
                }
            }
        }
    }

    private func play() async {
        failure = nil
        frame = nil
        paused = false
        saveStore = nil
        saveMessage = nil
        let rom = temporaryROM()
        defer { try? FileManager.default.removeItem(at: rom) }
        var batteryStore: NativeGameSaveStore?
        do {
            try await client.downloadROM(in: libraryID, gameID: game.id, to: rom)
            let account = client.identity.account
            let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                appropriateFor: nil, create: true)
            let location = NativeGameSaveLocation(root: support.appending(path: "Moonbase Games", directoryHint: .isDirectory),
                profileID: account.accountID, libraryID: libraryID, gameID: game.id, core: game.core ?? core.lastPathComponent)
            let store = NativeGameSaveStore(location: location, remote: client.saveRemote)
            _ = try? await store.synchronize(.sram)
            try await runner.open(core: core, rom: rom, directory: location.directory, gameID: location.gameIdentifier)
            batteryStore = store
            saveStore = store
            await runner.setPaused(playbackSuspended)
            while !Task.isCancelled {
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
        if let batteryStore {
            // Leaving the view cancels play(), but the core has just flushed its battery save.
            Task { _ = try? await batteryStore.synchronize(.sram) }
        }
    }

    private func temporaryROM() -> URL {
        let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .notDirectory)
        guard let suffix = NativeGameRunner.romExtension(for: game.fileName) else { return file }
        return file.appendingPathExtension(suffix)
    }

    private func saveState() async {
        guard let saveStore, !savesBusy else { return }
        savesBusy = true
        defer { savesBusy = false }
        do {
            let state = try await runner.saveState()
            try await saveStore.storeState(state)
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

    private func loadState() async {
        guard let saveStore, !savesBusy else { return }
        savesBusy = true
        defer { savesBusy = false }
        do {
            guard let state = try await saveStore.stateForRestoring() else {
                saveMessage = "There’s no saved state for this game yet."
                return
            }
            try await runner.restoreState(state)
            saveMessage = "Game state loaded."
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
