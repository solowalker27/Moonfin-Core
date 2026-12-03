import SwiftUI

struct NativeGameCoreOptionsView: View {
    let options: [NativeGameCoreOption]
    let saving: Bool
    let message: String?
    let apply: (String, String) async -> Void
    let restart: (Bool) async -> Void
    var controllerModes: [NativeTouchControllerMode] = [.standard]
    var selectedControllerMode: NativeTouchControllerMode = .standard
    var selectControllerMode: (NativeTouchControllerMode) async -> Void = { _ in }
    @Environment(\.dismiss) private var dismiss
    @State private var path: [String] = []
    @State private var pendingRestart: Restart?
    @State private var showsRestartConfirmation = false

    private enum Restart { case restart, reset }

    var body: some View {
        NavigationStack(path: $path) {
            List {
                if controllerModes.count > 1 {
                    Section("Controller Type") {
                        ForEach(controllerModes, id: \.self) { mode in
                            Button {
                                Task { await selectControllerMode(mode) }
                            } label: {
                                HStack {
                                    if mode == .dualShock { Text("DualShock") } else { Text("Standard") }
                                    Spacer()
                                    if mode == selectedControllerMode {
                                        Image(systemName: "checkmark").accessibilityHidden(true)
                                    }
                                }
                            }
                            .accessibilityAddTraits(mode == selectedControllerMode ? .isSelected : [])
                            .accessibilityIdentifier("games.touchControllerMode.\(mode.rawValue)")
                        }
                    }
                }
                Section {
                    ForEach(options) { option in
                        NavigationLink(value: option.id) {
                            LabeledContent(option.label, value: option.current)
                        }
                        .accessibilityValue(option.current)
                        .accessibilityIdentifier("games.coreOption.\(option.id)")
                    }
                } footer: {
                    if let message {
                        Text(message)
                    } else {
                        Text("Restart the game to apply settings that require it.")
                    }
                }
                Section {
                    Button("Restart Game", systemImage: "arrow.counterclockwise") { confirmRestart(.restart) }
                        .accessibilityIdentifier("games.restartCore")
                    Button("Reset Core Settings", systemImage: "arrow.uturn.backward", role: .destructive) { confirmRestart(.reset) }
                        .accessibilityIdentifier("games.resetCoreSettings")
                }
                .disabled(saving)
            }
            .navigationTitle("Core Settings")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .disabled(saving)
                        .accessibilityIdentifier("games.closeCoreSettings")
                }
            }
            .navigationDestination(for: String.self) { id in
                if let option = options.first(where: { $0.id == id }) { choices(for: option) }
            }
            .alert("Restart Game?", isPresented: $showsRestartConfirmation, presenting: pendingRestart) { action in
                if action == .reset {
                    Button("Reset and Restart", role: .destructive) { Task { await restart(true) } }
                } else {
                    Button("Restart", role: .destructive) { Task { await restart(false) } }
                }
                Button("Cancel", role: .cancel) {}
            } message: { action in
                if action == .reset {
                    Text("Restore this emulator’s default settings and restart the game?")
                } else {
                    Text("Restarting will end the current run.")
                }
            }
        }
        .interactiveDismissDisabled(saving)
    }

    private func confirmRestart(_ action: Restart) {
        pendingRestart = action
        showsRestartConfirmation = true
    }

    private func choices(for option: NativeGameCoreOption) -> some View {
        List(option.choices, id: \.self) { value in
            Button {
                Task {
                    await apply(option.id, value)
                    if path.last == option.id { path.removeLast() }
                }
            } label: {
                HStack {
                    Text(value)
                    Spacer()
                    if value == option.current { Image(systemName: "checkmark") }
                }
            }
            .accessibilityAddTraits(value == option.current ? .isSelected : [])
            .accessibilityIdentifier("games.coreChoice.\(value)")
            .disabled(saving)
        }
        .navigationTitle(option.label)
    }
}
