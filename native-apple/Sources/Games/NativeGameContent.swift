import Foundation

enum NativeGameContentError: LocalizedError {
    case invalidFirmware
    case invalidDisc
    case unsupportedArchive

    var errorDescription: String? {
        switch self {
        case .invalidFirmware: "Moonbase supplied a firmware file with an unusable name or size."
        case .invalidDisc: "Moonfin couldn’t find a complete disc set. The playlist, cue sheets, and tracks must be packaged together."
        case .unsupportedArchive: "Moonfin couldn’t open this game archive. Use a ZIP archive or an uncompressed game file."
        }
    }
}

struct NativeGameContent: Sendable {
    let rom: URL
    let systemDirectory: URL

    private static let maximumROMBytes = 2_000_000_000
    private static let maximumDescriptorBytes = 64 * 1024
    static let maximumBIOSBytes = 32 * 1024 * 1024

    private static let discImages: Set<String> = ["bin", "chd", "img", "iso", "mdf", "pbp"]
    private static let discDescriptors: Set<String> = ["cue", "m3u"]
    private static let unsupportedDescriptors: Set<String> = ["ccd", "gdi", "toc", "m3u8"]
    private static let cueFile = try? NSRegularExpression(
        pattern: #"^FILE\s+(?:"([^"]+)"|([^\s"]+))\s+([A-Za-z0-9]+)$"#, options: .caseInsensitive)

    static func prepare(client: MoonbaseGamesClient, libraryID: String, game: MoonbaseGame, in directory: URL) async throws -> Self {
        let download = directory.appending(path: "Download", directoryHint: .isDirectory)
        let expanded = directory.appending(path: "Game", directoryHint: .isDirectory)
        let system = directory.appending(path: "System", directoryHint: .isDirectory)
        for folder in [download, expanded, system] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        let firmware = try checkedFirmware(game.bios)
        let name = game.fileName.flatMap(firmwareName) ?? fallbackROMName(game.fileName)
        let downloadedROM = download.appending(path: name, directoryHint: .notDirectory)
        try await client.downloadROM(in: libraryID, gameID: game.id, to: downloadedROM)
        let isPlayStation = BundledGameCore.frameworkName(for: game.core) == "pcsx_rearmed_libretro"
        let playable = try playableROM(at: downloadedROM, fileName: name, isPlayStation: isPlayStation, in: expanded)
        if playable != downloadedROM { try FileManager.default.removeItem(at: downloadedROM) }
        for (bios, name) in firmware {
            try await client.downloadBIOS(in: libraryID, biosID: bios.id, expectedSize: bios.sizeBytes,
                to: system.appending(path: name, directoryHint: .notDirectory))
        }
        return Self(rom: playable, systemDirectory: system)
    }

    static func firmwareName(_ name: String) -> String? {
        guard name.utf8.count <= 255, !name.hasPrefix("."),
              let normalized = ReaderArchive.normalizedName(name), !normalized.contains("/"),
              !normalized.contains("\""), !normalized.contains("|") else { return nil }
        return normalized
    }

    static func playableROM(at archiveURL: URL, fileName: String, isPlayStation: Bool, in destination: URL) throws -> URL {
        let handle = try FileHandle(forReadingFrom: archiveURL)
        defer { try? handle.close() }
        let signature = try handle.read(upToCount: 6) ?? Data()
        if signature.starts(with: [0x37, 0x7a, 0xbc, 0xaf, 0x27, 0x1c]) { throw NativeGameContentError.unsupportedArchive }
        let zipSignature = signature.prefix(4)
        guard zipSignature == Data([0x50, 0x4b, 0x03, 0x04]) || zipSignature == Data([0x50, 0x4b, 0x05, 0x06]) else {
            let suffix = archiveURL.pathExtension.lowercased()
            if discDescriptors.contains(suffix) || unsupportedDescriptors.contains(suffix) { throw NativeGameContentError.invalidDisc }
            return archiveURL
        }
        do {
            return try extractROM(at: archiveURL, fileName: fileName, isPlayStation: isPlayStation, in: destination)
        } catch is ReaderError {
            throw NativeGameContentError.unsupportedArchive
        }
    }

    private static func extractROM(at archiveURL: URL, fileName: String, isPlayStation: Bool, in destination: URL) throws -> URL {
        let length = try archiveURL.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard (1...maximumROMBytes).contains(length) else { throw NativeGameContentError.unsupportedArchive }
        let bytes = try Data(contentsOf: archiveURL, options: .alwaysMapped)
        let limits = ReaderArchive.Limits(maximumArchiveBytes: maximumROMBytes, maximumEntryBytes: maximumROMBytes,
            maximumExpandedBytes: maximumROMBytes, maximumEntries: 4096)
        let archive = try ReaderArchive(data: bytes, limits: limits)
        let paths = archive.paths.sorted().filter { path in
            !path.split(separator: "/").contains { $0.hasPrefix(".") || $0 == "__MACOSX" }
        }
        guard distinct(paths), let selected = select(from: paths, in: archive, fileName: fileName, isPlayStation: isPlayStation) else {
            throw NativeGameContentError.invalidDisc
        }

        var pending = [selected]
        var extracted: Set<String> = []
        var descriptors: [String: Data] = [:]
        let available = Set(paths)
        while let path = pending.popLast() {
            guard extracted.insert(path).inserted, extracted.count <= paths.count else { continue }
            if discDescriptors.contains(suffix(of: path)) {
                guard let count = archive.uncompressedSize(at: path), count <= maximumDescriptorBytes,
                      let text = String(data: try archive.contents(at: path), encoding: .utf8) else {
                    throw NativeGameContentError.invalidDisc
                }
                let entry = try descriptor(in: text, at: path, available: available)
                descriptors[path] = Data(entry.text.utf8)
                pending.append(contentsOf: entry.references)
            }
        }

        for path in extracted.sorted() {
            try Task.checkCancellation()
            let output = destination.appending(path: path, directoryHint: .notDirectory)
            try FileManager.default.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let descriptor = descriptors[path] {
                try descriptor.write(to: output, options: .withoutOverwriting)
            } else {
                try archive.writeContents(at: path, to: output)
            }
        }
        return destination.appending(path: selected, directoryHint: .notDirectory)
    }

    static func references(in text: String, at path: String, available: Set<String>) throws -> [String] {
        try descriptor(in: text, at: path, available: available).references
    }

    private static func checkedFirmware(_ entries: [MoonbaseGameFirmware]) throws -> [(MoonbaseGameFirmware, String)] {
        guard entries.count <= 64 else { throw NativeGameContentError.invalidFirmware }
        let firmware = try entries.map { entry -> (MoonbaseGameFirmware, String) in
            guard !entry.id.isEmpty, let name = firmwareName(entry.fileName),
                  (0...maximumBIOSBytes).contains(entry.sizeBytes) else { throw NativeGameContentError.invalidFirmware }
            return (entry, name)
        }
        guard distinct(firmware.map(\.1)) else { throw NativeGameContentError.invalidFirmware }
        return firmware
    }

    private static func distinct(_ paths: [String]) -> Bool {
        var componentsByFoldedPath: [String: String] = [:]
        let filePaths = Set(paths)
        for path in paths {
            let segments = path.split(separator: "/")
            for count in 1...segments.count {
                let component = segments.prefix(count).joined(separator: "/")
                let folded = component.folding(options: .caseInsensitive, locale: Locale(identifier: "en_US_POSIX"))
                if let previous = componentsByFoldedPath[folded], previous != component { return false }
                if count < segments.count, filePaths.contains(component) { return false }
                componentsByFoldedPath[folded] = component
            }
        }
        return true
    }

    private static func select(from paths: [String], in archive: ReaderArchive, fileName: String, isPlayStation: Bool) -> String? {
        let candidates = paths.filter { path in
            let ext = suffix(of: path)
            if isPlayStation { return discImages.contains(ext) || discDescriptors.contains(ext) }
            return !discDescriptors.contains(ext) && !unsupportedDescriptors.contains(ext) && ext != "txt"
        }
        if let exact = candidates.first(where: { ($0 as NSString).lastPathComponent == fileName }) { return exact }
        if isPlayStation {
            for ext in ["m3u", "cue"] {
                if let descriptor = candidates.first(where: { suffix(of: $0) == ext }) { return descriptor }
            }
        }
        return candidates.max { (archive.uncompressedSize(at: $0) ?? 0) < (archive.uncompressedSize(at: $1) ?? 0) }
    }

    private static func descriptor(in text: String, at path: String, available: Set<String>) throws -> (text: String, references: [String]) {
        let isPlaylist = suffix(of: path) == "m3u"
        var lines: [String] = []
        var references: [String] = []
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
                .trimmingCharacters(in: CharacterSet(charactersIn: "\u{feff}"))
            if line.isEmpty { continue }
            if isPlaylist {
                if line.hasPrefix("#") { continue }
                let (name, resolved) = try contained(line, relativeTo: path, available: available)
                guard discImages.contains(suffix(of: name)) || suffix(of: name) == "cue" else {
                    throw NativeGameContentError.invalidDisc
                }
                lines.append(name)
                references.append(resolved)
                continue
            }

            let words = line.split(whereSeparator: \.isWhitespace)
            guard let directive = words.first?.uppercased() else { continue }
            switch directive {
            case "FILE":
                let (track, format) = try cueTrack(in: line)
                let (name, resolved) = try contained(track, relativeTo: path, available: available)
                guard !discDescriptors.contains(suffix(of: name)), !unsupportedDescriptors.contains(suffix(of: name)) else {
                    throw NativeGameContentError.invalidDisc
                }
                lines.append("FILE \"\(name)\" \(format)")
                references.append(resolved)
            case "TRACK", "INDEX", "PREGAP", "POSTGAP", "FLAGS":
                let arguments = words.dropFirst().joined(separator: " ").uppercased()
                guard !arguments.isEmpty, arguments.utf8.allSatisfy({
                    (48...57).contains($0) || (65...90).contains($0) || [32, 47, 58].contains($0)
                }) else { throw NativeGameContentError.invalidDisc }
                lines.append("\(directive) \(arguments)")
            case "REM", "TITLE", "PERFORMER", "SONGWRITER", "ISRC", "CATALOG", "CDTEXTFILE":
                continue
            default:
                throw NativeGameContentError.invalidDisc
            }
        }
        guard !references.isEmpty else { throw NativeGameContentError.invalidDisc }
        return (lines.joined(separator: "\n") + "\n", references)
    }

    private static func cueTrack(in line: String) throws -> (String, String) {
        guard let match = cueFile?.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
              let name = Range(match.range(at: 1), in: line) ?? Range(match.range(at: 2), in: line),
              let type = Range(match.range(at: 3), in: line) else { throw NativeGameContentError.invalidDisc }
        return (String(line[name]), line[type].uppercased())
    }

    private static func contained(_ name: String, relativeTo path: String, available: Set<String>) throws -> (String, String) {
        var relative = name[...]
        while relative.hasPrefix("./") { relative = relative.dropFirst(2) }
        guard let normalized = ReaderArchive.normalizedName(String(relative)),
              !normalized.contains("\""), !normalized.contains("|") else { throw NativeGameContentError.invalidDisc }
        let parent = (path as NSString).deletingLastPathComponent
        let resolved = parent.isEmpty ? normalized : parent + "/" + normalized
        guard available.contains(resolved) else { throw NativeGameContentError.invalidDisc }
        return (normalized, resolved)
    }

    private static func suffix(of path: String) -> String { (path as NSString).pathExtension.lowercased() }

    private static func fallbackROMName(_ fileName: String?) -> String {
        guard let suffix = NativeGameRunner.romExtension(for: fileName) else { return "Game" }
        return "Game.\(suffix)"
    }
}
