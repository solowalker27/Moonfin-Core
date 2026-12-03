import Foundation

struct GameControllerPresetStore {
    let accountID: String
    var defaults: UserDefaults = .standard

    func preset(for controller: GameControllerKey) -> GameControllerPreset {
        presets()[controller] ?? GameControllerPreset()
    }

    func bindings(for game: String) -> [GameControllerKey: GameControllerBindings] {
        presets().mapValues { $0.bindings(for: game) }
    }

    func save(_ preset: GameControllerPreset, for controller: GameControllerKey) {
        var updated = presets()
        updated[controller] = preset == GameControllerPreset() ? nil : preset
        if let data = try? JSONEncoder().encode(updated) { defaults.set(data, forKey: storageKey) }
    }

    private var storageKey: String {
        "moonfin.games.controllerPresets." + Data(accountID.utf8).base64EncodedString()
    }

    private func presets() -> [GameControllerKey: GameControllerPreset] {
        guard let data = defaults.data(forKey: storageKey) else { return [:] }
        return (try? JSONDecoder().decode([GameControllerKey: GameControllerPreset].self, from: data)) ?? [:]
    }
}
