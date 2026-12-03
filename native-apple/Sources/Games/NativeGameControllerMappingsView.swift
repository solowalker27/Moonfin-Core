import SwiftUI

struct NativeGameControllerMappingsView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var devices: [GameControllerDevice] = []
    let runner: NativeGameRunner
    let store: GameControllerPresetStore
    let gameID: String

    var body: some View {
        NavigationStack {
            Group {
                if devices.isEmpty {
                    ContentUnavailableView("No Game Controller", systemImage: "gamecontroller",
                                           description: Text("Connect a game controller to change its button mappings."))
                        .accessibilityIdentifier("games.controllerMappings.empty")
                } else {
                    List(devices) { device in
                        NavigationLink {
                            GameControllerPresetEditor(device: device, gameID: gameID, store: store, runner: runner)
                        } label: {
                            LabeledContent {
                                Text("Player \(device.port + 1)")
                            } label: {
                                Text(device.key.model.displayName)
                            }
                        }
                        .accessibilityIdentifier("games.controllerMappings.device.\(device.port)")
                    }
                }
            }
            .navigationTitle("Controller Mapping")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                        .accessibilityIdentifier("games.controllerMappings.done")
                }
            }
        }
        .task {
            while !Task.isCancelled {
                let connected = await runner.controllerDevices()
                if devices != connected { devices = connected }
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
    }
}

private struct GameControllerPresetEditor: View {
    private enum Scope { case game, defaultPreset }

    let device: GameControllerDevice
    let gameID: String
    let store: GameControllerPresetStore
    let runner: NativeGameRunner
    @State private var preset: GameControllerPreset
    @State private var scope: Scope = .game

    init(device: GameControllerDevice, gameID: String, store: GameControllerPresetStore, runner: NativeGameRunner) {
        self.device = device
        self.gameID = gameID
        self.store = store
        self.runner = runner
        _preset = State(initialValue: store.preset(for: device.key))
    }

    var body: some View {
        List {
            Section {
                Picker("Apply To", selection: $scope) {
                    Text("This Game").tag(Scope.game)
                    Text("Default").tag(Scope.defaultPreset)
                }
                Button("Reset Controls", systemImage: "arrow.counterclockwise") {
                    preset.reset(for: selectedGame)
                    store.save(preset, for: device.key)
                }
                .accessibilityIdentifier("games.controllerMappings.reset")
            } footer: {
                Text("Presets are saved on this Apple device. Identical controllers use separate slots.")
            }

            ForEach(GameControllerPhysicalButton.allCases, id: \.self) { button in
                let current = preset.bindings(for: selectedGame).action(for: button)
                Menu {
                    Button("Remove Override") { bind(nil, to: button) }
                    ForEach(GameControllerAction.allCases, id: \.self) { action in
                        Button { bind(action, to: button) } label: {
                            if current == action {
                                Label(action.label, systemImage: "checkmark")
                            } else {
                                Text(action.label)
                            }
                        }
                        .accessibilityIdentifier("games.controllerMappings.action.\(action.rawValue)")
                    }
                } label: {
                    LabeledContent {
                        if let action = current {
                            Text(action.label)
                        } else {
                            Text("Unassigned")
                        }
                    } label: {
                        Text(button.label)
                    }
                }
                .accessibilityLabel(Text(button.label))
                .accessibilityValue(Text(current?.label ?? "Unassigned"))
                .accessibilityIdentifier("games.controllerMappings.button.\(button.rawValue)")
            }
        }
        .navigationTitle(device.key.model.displayName)
        .task(id: preset) {
            guard !Task.isCancelled else { return }
            await runner.applyControllerBindings(store.bindings(for: gameID))
        }
    }

    private var selectedGame: String? { scope == .game ? gameID : nil }

    private func bind(_ action: GameControllerAction?, to button: GameControllerPhysicalButton) {
        preset.bind(action, to: button, for: selectedGame)
        store.save(preset, for: device.key)
    }
}

private extension GameControllerModel {
    var displayName: String {
        if !vendor.isEmpty { return vendor }
        if !category.isEmpty { return category }
        return String(localized: "Game Controller")
    }
}

private extension GameControllerPhysicalButton {
    var label: LocalizedStringKey {
        switch self {
        case .south: "Bottom Face Button"
        case .east: "Right Face Button"
        case .west: "Left Face Button"
        case .north: "Top Face Button"
        case .leftShoulder: "Left Shoulder"
        case .rightShoulder: "Right Shoulder"
        case .leftTrigger: "Left Trigger"
        case .rightTrigger: "Right Trigger"
        case .leftStick: "Left Stick Button"
        case .rightStick: "Right Stick Button"
        case .up: "D-pad Up"
        case .down: "D-pad Down"
        case .left: "D-pad Left"
        case .right: "D-pad Right"
        }
    }
}

private extension GameControllerAction {
    var label: LocalizedStringKey {
        switch self {
        case .a: "A"
        case .b: "B"
        case .x: "X"
        case .y: "Y"
        case .up: "D-pad Up"
        case .down: "D-pad Down"
        case .left: "D-pad Left"
        case .right: "D-pad Right"
        case .l1: "L1"
        case .r1: "R1"
        case .l2: "L2"
        case .r2: "R2"
        case .l3: "L3"
        case .r3: "R3"
        }
    }
}
