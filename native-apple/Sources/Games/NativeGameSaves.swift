import CryptoKit
import Foundation

enum MoonbaseGameSaveKind: Hashable, Sendable {
    case state
    case sram
}

struct MoonbaseGameSaveKey: Hashable, Sendable {
    enum Kind: String, Hashable, Sendable { case state, sram, settings }

    let id: String
    let kind: Kind

    static func state(gameID: String, core: String) -> Self {
        Self(id: "lr-\(core)-\(gameID)", kind: .state)
    }

    static func battery(gameID: String) -> Self {
        Self(id: gameID, kind: .sram)
    }

    static func settings(coreID: String, gameID: String? = nil, deviceID: String? = nil) -> Self {
        var parts = ["moonfin-native", coreID]
        if let gameID {
            parts.append(gameID)
            if let deviceID, !deviceID.isEmpty { parts.append(deviceID) }
        }
        return Self(id: parts.joined(separator: "-"), kind: .settings)
    }
}

struct MoonbaseGameSaveRemote: Sendable {
    let read: @Sendable (MoonbaseGameSaveKey) async throws -> Data?
    let write: @Sendable (MoonbaseGameSaveKey, Data) async throws -> Void

    static let maximumBytes = 32 * 1024 * 1024
}

struct NativeGameSaveLocation: Sendable {
    let directory: URL
    let gameIdentifier: String
    let stateKey: MoonbaseGameSaveKey
    let batteryKey: MoonbaseGameSaveKey
    let legacyStateKey: MoonbaseGameSaveKey
    let stateFile: URL
    let checkpointFile: URL
    let batteryFile: URL

    init(applicationSupportFor profileID: String, libraryID: String, gameID: String, core: String) throws {
        let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
            appropriateFor: nil, create: true)
        self.init(root: support.appending(path: "Moonbase Games", directoryHint: .isDirectory), profileID: profileID,
            libraryID: libraryID, gameID: gameID, core: core)
    }

    init(root: URL, profileID: String, libraryID: String, gameID: String, core: String) {
        directory = root.appending(path: Self.fileIdentifier([profileID]), directoryHint: .isDirectory)
        gameIdentifier = Self.fileIdentifier([libraryID, gameID])
        stateKey = .state(gameID: gameID, core: core)
        legacyStateKey = MoonbaseGameSaveKey(id: "lr-\(gameID)", kind: .state)
        batteryKey = .battery(gameID: gameID)
        let saves = directory.appending(path: "saves", directoryHint: .isDirectory)
        stateFile = saves.appending(path: "\(Self.fileIdentifier([libraryID, gameID, core])).state", directoryHint: .notDirectory)
        checkpointFile = stateFile.appendingPathExtension("manual")
        batteryFile = saves.appending(path: "\(gameIdentifier).srm", directoryHint: .notDirectory)
    }

    func file(for kind: MoonbaseGameSaveKind) -> URL { kind == .state ? stateFile : batteryFile }
    func key(for kind: MoonbaseGameSaveKind) -> MoonbaseGameSaveKey { kind == .state ? stateKey : batteryKey }

    private static func fileIdentifier(_ components: [String]) -> String {
        let input = components.map { "\($0.utf8.count):\($0)" }.joined()
        return SHA256.hash(data: Data(input.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

enum NativeGameLaunchMode: String, Identifiable, Sendable {
    case play, resume, fresh

    var id: String { rawValue }

    func initialState(using store: NativeGameSaveStore) async throws -> Data? {
        switch self {
        case .fresh:
            return nil
        case .resume:
            guard let state = try await store.stateForRestoring() else { throw NativeGameError.invalidSave }
            return state
        case .play:
            do {
                return try await store.stateForRestoring()
            } catch {
                try Task.checkCancellation()
                return nil
            }
        }
    }
}

enum NativeGameCloseAction: Equatable, Sendable {
    case close, closeWithoutSaving, saveAndClose

    func persist(using store: NativeGameSaveStore, capture: @Sendable () async throws -> Data) async -> NativeGameCloseResult {
        guard self != .closeWithoutSaving else { return .leave }
        do {
            let state = try await capture()
            try await store.storeAutosave(state)
            return .saved
        } catch {
            return self == .saveAndClose ? .stay : .leave
        }
    }
}

enum NativeGameCloseResult: Equatable {
    case leave, saved, stay
}

enum NativeGameSaveResult: Equatable {
    case empty
    case synchronized
    case deviceOnly
    case conflict
}

actor NativeGameSaveStore {
    private let location: NativeGameSaveLocation
    private let remote: MoonbaseGameSaveRemote
    private var syncing: Set<MoonbaseGameSaveKind> = []

    init(location: NativeGameSaveLocation, remote: MoonbaseGameSaveRemote) {
        self.location = location
        self.remote = remote
    }

    func localState() throws -> Data? { try read(location.stateFile) }
    func manualCheckpoint() throws -> Data? { try read(location.checkpointFile) }

    func hasRestorableState() async throws -> Bool {
        if try localState() != nil { return true }
        for key in [location.stateKey, location.legacyStateKey] {
            if let state = try await remote.read(key), !state.isEmpty {
                try validate(state)
                return true
            }
        }
        return false
    }

    func storeState(_ data: Data) throws {
        try validate(data)
        try write(data, to: location.stateFile)
    }

    func storeManualState(_ data: Data) throws {
        try validate(data)
        try write(data, to: location.checkpointFile)
        try write(data, to: location.stateFile)
    }

    func storeAutosave(_ data: Data) throws {
        try validate(data)
        if try manualCheckpoint() == nil, let previous = try localState(), previous != data {
            try write(previous, to: location.checkpointFile)
        }
        try write(data, to: location.stateFile)
    }

    func stateForRestoring() async throws -> Data? {
        do {
            let result = try await synchronize(.state, preserveRemoteCheckpoint: true)
            if let local = try localState() { return local }
            guard result == .empty,
                  let legacy = try await remote.read(location.legacyStateKey) else { return nil }
            if let local = try localState() { return local }
            try storeState(legacy)
            return legacy
        } catch {
            if let local = try localState() { return local }
            throw error
        }
    }

    func synchronize(_ kind: MoonbaseGameSaveKind, preserveRemoteCheckpoint: Bool = false) async throws -> NativeGameSaveResult {
        guard syncing.insert(kind).inserted else { return .deviceOnly }
        defer { syncing.remove(kind) }

        let key = location.key(for: kind)
        let file = location.file(for: kind)
        let marker = file.appendingPathExtension("moonbase")
        let previous = try read(marker)
        let local = try read(file)
        let remoteBytes = try await remote.read(key)
        try Task.checkCancellation()
        guard try read(file) == local else { return .deviceOnly }
        if let remoteBytes { try validate(remoteBytes) }

        if local == remoteBytes {
            guard let local else { return .empty }
            try write(digest(local), to: marker)
            return .synchronized
        }

        if local == nil || local.map(digest) == previous {
            guard let remoteBytes else { return .deviceOnly }
            try write(remoteBytes, to: file)
            try write(digest(remoteBytes), to: marker)
            return .synchronized
        }

        guard let local else { return .conflict }
        if kind == .state, preserveRemoteCheckpoint, try manualCheckpoint() == nil {
            if let remoteBytes, digest(remoteBytes) != previous {
                try write(remoteBytes, to: location.checkpointFile)
            } else if remoteBytes == nil, previous == nil,
                      let legacy = try await remote.read(location.legacyStateKey) {
                try Task.checkCancellation()
                guard try localState() == local else { return .deviceOnly }
                try validate(legacy)
                if try manualCheckpoint() == nil { try write(legacy, to: location.checkpointFile) }
            }
        }
        guard remoteBytes.map(digest) == previous else { return .conflict }
        try validate(local)
        try await remote.write(key, local)
        try write(digest(local), to: marker)
        return .synchronized
    }

    private func digest(_ bytes: Data) -> Data { Data(SHA256.hash(data: bytes)) }

    private func read(_ path: URL) throws -> Data? {
        guard FileManager.default.fileExists(atPath: path.path) else { return nil }
        let size = try path.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size > 0 else { return nil }
        guard size <= MoonbaseGameSaveRemote.maximumBytes else { throw NativeGameError.invalidSave }
        return try Data(contentsOf: path)
    }

    private func validate(_ data: Data) throws {
        guard (1...MoonbaseGameSaveRemote.maximumBytes).contains(data.count) else { throw NativeGameError.invalidSave }
    }

    private func write(_ data: Data, to path: URL) throws {
        try FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: path, options: .atomic)
    }
}
