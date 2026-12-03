import Foundation

struct GameControllerModel: Codable, Hashable, Sendable {
    let category: String
    let vendor: String
}

struct GameControllerKey: Codable, Hashable, Sendable {
    let model: GameControllerModel
    let slot: Int
}

struct GameControllerDevice: Equatable, Identifiable, Sendable {
    let key: GameControllerKey
    let port: Int

    var id: GameControllerKey { key }
}

enum GameControllerAction: Int, CaseIterable, Sendable {
    case b = 0, y = 1, up = 4, down = 5, left = 6, right = 7
    case a = 8, x = 9, l1 = 10, r1 = 11, l2 = 12, r2 = 13, l3 = 14, r3 = 15

    var mask: UInt16 { 1 << rawValue }
}

enum GameControllerPhysicalButton: Int, CaseIterable, Sendable {
    // Moonfin's normalized controller wire codes. Menu and Options are reserved.
    case south = 1000, east = 1001, west = 1002, north = 1003
    case leftShoulder = 1004, rightShoulder = 1005, leftTrigger = 1006, rightTrigger = 1007
    case leftStick = 1011, rightStick = 1012, up = 1013, down = 1014, left = 1015, right = 1016

    var defaultAction: GameControllerAction {
        switch self {
        case .south: .b
        case .east: .a
        case .west: .y
        case .north: .x
        case .leftShoulder: .l1
        case .rightShoulder: .r1
        case .leftTrigger: .l2
        case .rightTrigger: .r2
        case .leftStick: .l3
        case .rightStick: .r3
        case .up: .up
        case .down: .down
        case .left: .left
        case .right: .right
        }
    }
}

struct GameControllerBindings: Equatable, Sendable {
    private(set) var overrides: [GameControllerPhysicalButton: GameControllerAction] = [:]

    func action(for button: GameControllerPhysicalButton) -> GameControllerAction? {
        if let assigned = overrides[button] { return assigned }
        let fallback = button.defaultAction
        return overrides.values.contains(fallback) ? nil : fallback
    }

    mutating func bind(_ action: GameControllerAction?, to button: GameControllerPhysicalButton) {
        if let action { overrides = overrides.filter { $0.value != action } }
        overrides[button] = action
    }

    func remap(_ mask: UInt16) -> UInt16 {
        guard !overrides.isEmpty else { return mask }
        let reserved: UInt16 = (1 << 2) | (1 << 3)
        var remapped = mask & reserved
        for button in GameControllerPhysicalButton.allCases where mask & button.defaultAction.mask != 0 {
            if let action = action(for: button) { remapped |= action.mask }
        }
        return remapped
    }
}

struct GameControllerPreset: Codable, Equatable, Sendable {
    private var defaults = GameControllerBindings()
    private var games: [String: GameControllerBindings] = [:]

    init() {}

    func bindings(for game: String?) -> GameControllerBindings {
        game.flatMap { games[$0] } ?? defaults
    }

    mutating func bind(_ action: GameControllerAction?, to button: GameControllerPhysicalButton, for game: String?) {
        if let game, !game.isEmpty {
            var bindings = bindings(for: game)
            bindings.bind(action, to: button)
            games[game] = bindings
        } else {
            defaults.bind(action, to: button)
        }
    }

    mutating func reset(for game: String?) {
        if let game, !game.isEmpty {
            games[game] = nil
        } else {
            defaults = GameControllerBindings()
        }
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: Key.self)
        let legacy = try? values.nestedContainer(keyedBy: Key.self, forKey: Key("bindings"))
        defaults = Self.decodeBindings(legacy ?? values)
        if let savedGames = try? values.nestedContainer(keyedBy: Key.self, forKey: Key("bindingsByGame")) {
            for game in savedGames.allKeys where !game.stringValue.isEmpty {
                if let bindings = try? savedGames.nestedContainer(keyedBy: Key.self, forKey: game) {
                    games[game.stringValue] = Self.decodeBindings(bindings)
                }
            }
        }
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: Key.self)
        try Self.encode(defaults, into: &values)
        if !games.isEmpty {
            var savedGames = values.nestedContainer(keyedBy: Key.self, forKey: Key("bindingsByGame"))
            for (game, bindings) in games {
                var table = savedGames.nestedContainer(keyedBy: Key.self, forKey: Key(game))
                try Self.encode(bindings, into: &table)
            }
        }
    }

    private static func decodeBindings(_ values: KeyedDecodingContainer<Key>) -> GameControllerBindings {
        var bindings = GameControllerBindings()
        for button in GameControllerPhysicalButton.allCases {
            let key = Key(String(button.rawValue))
            let raw = (try? values.decode(Int.self, forKey: key))
                ?? (try? values.decode(String.self, forKey: key)).flatMap(Int.init)
            if let raw, let action = GameControllerAction(rawValue: raw) { bindings.bind(action, to: button) }
        }
        return bindings
    }

    private static func encode(_ bindings: GameControllerBindings, into values: inout KeyedEncodingContainer<Key>) throws {
        for (button, action) in bindings.overrides {
            try values.encode(action.rawValue, forKey: Key(String(button.rawValue)))
        }
    }

    private struct Key: CodingKey {
        let stringValue: String
        var intValue: Int? { nil }

        init(_ value: String) { stringValue = value }
        init?(stringValue: String) { self.init(stringValue) }
        init?(intValue: Int) { return nil }
    }
}
