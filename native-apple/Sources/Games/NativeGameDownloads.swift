import CryptoKit
import Foundation

struct NativeGameDownloadKey: Sendable {
    let accountID: String
    let gameID: String
    let title: String
    let system: String?
    let gameIdentifier: String
    let revision: String

    init(accountID: String, source: URL, libraryID: String, game: MoonbaseGame) {
        self.accountID = accountID
        gameID = game.id
        title = game.title
        system = game.system
        gameIdentifier = Self.identifier([source.absoluteString, libraryID, game.id])
        let firmware = game.bios.map { Self.identifier([$0.id, $0.fileName, String($0.sizeBytes)]) }.sorted()
        let core = BundledGameCore.identifier(for: game.core) ?? game.core ?? ""
        revision = Self.identifier([String(NativeGameDownloads.layoutVersion), game.fileName ?? "", String(game.sizeBytes ?? 0), core] + firmware)
    }

    var directoryName: String { "\(gameIdentifier)-\(revision)" }

    static func identifier(_ fields: [String]) -> String {
        let bytes = Data(fields.map { "\($0.utf8.count):\($0)" }.joined().utf8)
        return SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }
}

struct NativeDownloadedGame: Codable, Identifiable, Sendable {
    let id: String
    let gameID: String
    let title: String
    let system: String?
    let bytes: Int64
}

struct NativeGameDownloadLease: Sendable {
    fileprivate let id: UUID
    let content: NativeGameContent
}

enum NativeGameDownloadsError: LocalizedError {
    case invalidLayout, inUse

    var errorDescription: String? {
        switch self {
        case .invalidLayout: "Moonfin couldn’t read the downloaded game files."
        case .inUse: "Close any running games and wait for downloads to finish before removing these files."
        }
    }
}

actor NativeGameDownloads {
    private struct Asset: Codable, Equatable {
        let path: String
        let bytes: Int64
    }

    private struct Manifest: Codable {
        let layoutVersion: Int
        let entry: NativeDownloadedGame
        let romPath: String
        let assets: [Asset]

        func content(in directory: URL) -> NativeGameContent {
            NativeGameContent(rom: directory.appending(path: romPath, directoryHint: .notDirectory),
                systemDirectory: directory.appending(path: "System", directoryHint: .isDirectory))
        }
    }

    static let layoutVersion = 1
    static let shared = NativeGameDownloads(root: (FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
        ?? FileManager.default.temporaryDirectory).appending(path: "Moonbase Game Downloads", directoryHint: .isDirectory))

    private let root: URL
    private let fileManager = FileManager.default
    private var leases: [UUID: URL] = [:]
    private var preparing: [UUID: URL] = [:]
    private var retired: Set<URL> = []

    init(root: URL) { self.root = root }

    func acquire(_ key: NativeGameDownloadKey,
                 prepare: @Sendable (URL) async throws -> NativeGameContent) async throws -> NativeGameDownloadLease {
        try Task.checkCancellation()
        let profile = profileDirectory(for: key.accountID)
        let destination = profile.appending(path: key.directoryName, directoryHint: .isDirectory)
        if let manifest = try? manifest(in: destination) { return checkout(manifest, in: destination) }

        let id = UUID()
        let staging = profile.appending(path: ".preparing-\(id.uuidString)", directoryHint: .isDirectory)
        preparing[id] = profile
        defer {
            preparing.removeValue(forKey: id)
            try? fileManager.removeItem(at: staging)
        }
        try fileManager.createDirectory(at: staging, withIntermediateDirectories: true)
        let prepared = try await prepare(staging)
        try Task.checkCancellation()
        if let manifest = try? manifest(in: destination) { return checkout(manifest, in: destination) }

        let manifest = try makeManifest(for: key, content: prepared, in: staging)
        try JSONEncoder().encode(manifest).write(to: manifestURL(in: staging), options: .atomic)
        try removeDirectory(destination)
        try fileManager.moveItem(at: staging, to: destination)
        retirePreviousRevisions(of: key, profile: profile, keeping: destination)
        return checkout(manifest, in: destination)
    }

    func release(_ lease: NativeGameDownloadLease) {
        guard let folder = leases.removeValue(forKey: lease.id), retired.contains(folder), !leases.values.contains(folder) else { return }
        try? removeDirectory(folder)
    }

    func entries(accountID: String) throws -> [NativeDownloadedGame] {
        try gameDirectories(in: profileDirectory(for: accountID)).compactMap { try? manifest(in: $0).entry }.sorted {
            if $0.bytes != $1.bytes { return $0.bytes > $1.bytes }
            return $0.title.localizedStandardCompare($1.title) == .orderedAscending
        }
    }

    func remove(_ id: String, accountID: String) throws {
        guard Self.isDirectoryName(id) else { throw NativeGameDownloadsError.invalidLayout }
        try removeDirectory(profileDirectory(for: accountID).appending(path: id, directoryHint: .isDirectory))
    }

    func removeAll(accountID: String) throws {
        let profile = profileDirectory(for: accountID)
        guard !preparing.values.contains(profile), !leases.values.contains(where: { $0.deletingLastPathComponent() == profile }) else {
            throw NativeGameDownloadsError.inUse
        }
        if fileManager.fileExists(atPath: profile.path) { try fileManager.removeItem(at: profile) }
        retired = retired.filter { $0.deletingLastPathComponent() != profile }
    }

    private func profileDirectory(for accountID: String) -> URL {
        root.appending(path: NativeGameDownloadKey.identifier([accountID]), directoryHint: .isDirectory)
    }

    private func checkout(_ manifest: Manifest, in folder: URL) -> NativeGameDownloadLease {
        let id = UUID()
        leases[id] = folder
        return NativeGameDownloadLease(id: id, content: manifest.content(in: folder))
    }

    private func removeDirectory(_ folder: URL) throws {
        guard !leases.values.contains(folder) else { throw NativeGameDownloadsError.inUse }
        if fileManager.fileExists(atPath: folder.path) { try fileManager.removeItem(at: folder) }
        retired.remove(folder)
    }

    private func retirePreviousRevisions(of key: NativeGameDownloadKey, profile: URL, keeping destination: URL) {
        guard let previous = try? gameDirectories(in: profile) else { return }
        for folder in previous where folder != destination && folder.lastPathComponent.hasPrefix("\(key.gameIdentifier)-") {
            if leases.values.contains(folder) {
                retired.insert(folder)
            } else {
                try? removeDirectory(folder)
            }
        }
    }

    private func gameDirectories(in profile: URL) throws -> [URL] {
        guard fileManager.fileExists(atPath: profile.path) else { return [] }
        return try fileManager.contentsOfDirectory(at: profile, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
            .filter { Self.isDirectoryName($0.lastPathComponent) }
    }

    private static func isDirectoryName(_ name: String) -> Bool {
        let components = name.split(separator: "-", omittingEmptySubsequences: false)
        return components.count == 2 && components.allSatisfy {
            $0.utf8.count == 64 && $0.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
        }
    }

    private func manifestURL(in directory: URL) -> URL {
        directory.appending(path: ".game.json", directoryHint: .notDirectory)
    }

    private func makeManifest(for key: NativeGameDownloadKey, content: NativeGameContent, in directory: URL) throws -> Manifest {
        let romPath = try relativePath(of: content.rom, in: directory)
        guard try relativePath(of: content.systemDirectory, in: directory) == "System" else {
            throw NativeGameDownloadsError.invalidLayout
        }
        let assets = try assets(in: directory)
        guard assets.contains(where: { $0.path == romPath && $0.bytes > 0 }) else { throw NativeGameDownloadsError.invalidLayout }
        let bytes = assets.reduce(0) { $0 + $1.bytes }
        let entry = NativeDownloadedGame(id: key.directoryName, gameID: key.gameID, title: key.title, system: key.system, bytes: bytes)
        return Manifest(layoutVersion: Self.layoutVersion, entry: entry, romPath: romPath, assets: assets)
    }

    private func manifest(in directory: URL) throws -> Manifest {
        try requireDirectory(directory)
        try requireDirectory(directory.appending(path: "System", directoryHint: .isDirectory))
        let url = manifestURL(in: directory)
        let information = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard information.isSymbolicLink != true, information.isRegularFile == true,
              let size = information.fileSize, (1...8_388_608).contains(size) else { throw NativeGameDownloadsError.invalidLayout }
        let manifest = try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: url))
        guard manifest.layoutVersion == Self.layoutVersion, manifest.entry.id == directory.lastPathComponent,
              manifest.assets.contains(where: { $0.path == manifest.romPath && $0.bytes > 0 }),
              try assets(in: directory) == manifest.assets else { throw NativeGameDownloadsError.invalidLayout }
        return manifest
    }

    private func assets(in directory: URL) throws -> [Asset] {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey, .isRegularFileKey, .fileSizeKey]
        var pending = [directory]
        var output: [Asset] = []
        while let folder = pending.popLast() {
            for child in try fileManager.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles]) {
                let information = try child.resourceValues(forKeys: keys)
                guard information.isSymbolicLink != true else { throw NativeGameDownloadsError.invalidLayout }
                if information.isDirectory == true {
                    pending.append(child)
                } else if information.isRegularFile == true, let size = information.fileSize {
                    output.append(Asset(path: try relativePath(of: child, in: directory), bytes: Int64(size)))
                } else {
                    throw NativeGameDownloadsError.invalidLayout
                }
            }
        }
        return output.sorted { $0.path < $1.path }
    }

    private func requireDirectory(_ directory: URL) throws {
        let information = try directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard information.isDirectory == true, information.isSymbolicLink != true else {
            throw NativeGameDownloadsError.invalidLayout
        }
    }

    private func relativePath(of file: URL, in directory: URL) throws -> String {
        let prefix = directory.standardizedFileURL.path + "/"
        let location = file.standardizedFileURL.path
        guard location.hasPrefix(prefix) else { throw NativeGameDownloadsError.invalidLayout }
        let relative = String(location.dropFirst(prefix.count))
        guard ReaderArchive.normalizedName(relative) == relative else { throw NativeGameDownloadsError.invalidLayout }
        return relative
    }
}
