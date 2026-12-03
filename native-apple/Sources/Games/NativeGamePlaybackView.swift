import CryptoKit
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
                }
                .task(id: attempt) { await play() }
                .task(id: paused || scenePhase != .active) {
                    await runner.setPaused(paused || scenePhase != .active)
                }
            }
        }
    }

    private func play() async {
        failure = nil
        frame = nil
        paused = false
        let rom = temporaryROM()
        defer { try? FileManager.default.removeItem(at: rom) }
        do {
            try await client.downloadROM(in: libraryID, gameID: game.id, to: rom)
            let account = client.identity.account
            let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                appropriateFor: nil, create: true)
            let directory = support.appending(path: "Moonbase Games", directoryHint: .isDirectory)
                .appending(path: fileIdentifier([account.accountID]), directoryHint: .isDirectory)
            try await runner.open(core: core, rom: rom, directory: directory, gameID: fileIdentifier([libraryID, game.id]))
            await runner.setPaused(paused || scenePhase != .active)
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
    }

    private func temporaryROM() -> URL {
        let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .notDirectory)
        guard let suffix = NativeGameRunner.romExtension(for: game.fileName) else { return file }
        return file.appendingPathExtension(suffix)
    }

    private func fileIdentifier(_ components: [String]) -> String {
        let input = components.map { "\($0.utf8.count):\($0)" }.joined()
        return SHA256.hash(data: Data(input.utf8)).map { String(format: "%02x", $0) }.joined()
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
