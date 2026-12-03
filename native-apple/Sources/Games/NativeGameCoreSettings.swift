import Foundation
import libretro_host

struct NativeGameCoreOption: Identifiable, Sendable {
    let id: String
    let label: String
    let current: String
    let choices: [String]
}

enum NativeGameCoreSettingsError: LocalizedError {
    case invalidDocument, invalidOption, unreadable

    var errorDescription: String? {
        switch self {
        case .invalidDocument: "Moonfin couldn’t read these core settings."
        case .invalidOption: "The emulator couldn’t apply this setting."
        case .unreadable: "Moonbase settings couldn’t be read. This change applies to the current game session."
        }
    }
}

enum NativeGameCoreSettingsDocument {
    private static let maximumBytes = 1_048_576

    static func decode(_ data: Data) throws -> [String: String] {
        guard data.count <= maximumBytes, let text = String(data: data, encoding: .utf8) else {
            throw NativeGameCoreSettingsError.invalidDocument
        }
        var options: [String: String] = [:]
        for line in text.split(whereSeparator: \.isNewline) {
            guard let separator = line.firstIndex(of: "=") else { continue }
            let key = String(line[..<separator])
            let value = String(line[line.index(after: separator)...])
            if valid(key: key, value: value) { options[key] = value }
        }
        return options
    }

    static func encode(_ options: [String: String]) throws -> Data {
        guard options.allSatisfy({ valid(key: $0.key, value: $0.value) }) else {
            throw NativeGameCoreSettingsError.invalidDocument
        }
        let lines = options.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }
        let data = Data((lines.isEmpty ? "\n" : lines.joined(separator: "\n")).utf8)
        guard data.count <= maximumBytes else { throw NativeGameCoreSettingsError.invalidDocument }
        return data
    }

    private static func valid(key: String, value: String) -> Bool {
        !key.isEmpty && !key.contains("=") && key.utf8.count < Int(LH_OPTION_ID_MAX)
            && value.utf8.count < Int(LH_OPTION_VALUE_MAX)
            && !key.utf8.contains(0) && !value.utf8.contains(0)
            && !key.contains(where: \.isNewline) && !value.contains(where: \.isNewline)
    }
}

actor NativeGameCoreSettingsStore {
    private let currentKey: MoonbaseGameSaveKey
    private let fallbackKeys: [MoonbaseGameSaveKey]
    private let remote: MoonbaseGameSaveRemote
    private var readable = false

    init(coreID: String, gameID: String, deviceID: String, remote: MoonbaseGameSaveRemote) {
        currentKey = .settings(coreID: coreID, gameID: gameID, deviceID: deviceID)
        let gameKey = MoonbaseGameSaveKey.settings(coreID: coreID, gameID: gameID)
        let coreKey = MoonbaseGameSaveKey.settings(coreID: coreID)
        fallbackKeys = currentKey == gameKey ? [coreKey] : [gameKey, coreKey]
        self.remote = remote
    }

    func load() async throws -> [String: String] {
        readable = false
        for key in [currentKey] + fallbackKeys {
            guard let bytes = try await remote.read(key) else { continue }
            let options = try NativeGameCoreSettingsDocument.decode(bytes)
            if !options.isEmpty {
                readable = true
                return options
            }
        }
        readable = true
        return [:]
    }

    func save(_ options: [String: String]) async throws {
        guard readable else { throw NativeGameCoreSettingsError.unreadable }
        try await remote.write(currentKey, NativeGameCoreSettingsDocument.encode(options))
    }
}
