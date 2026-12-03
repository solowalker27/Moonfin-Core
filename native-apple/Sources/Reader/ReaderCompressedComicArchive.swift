import Darwin
import Foundation
import MoonfinLibArchive

struct ReaderCompressedComicArchive: Sendable {
    private enum Format {
        case rar, sevenZip

        static func identify(_ data: Data) -> Self? {
            if data.starts(with: [0x52, 0x61, 0x72, 0x21, 0x1a, 0x07, 0x00]) ||
                data.starts(with: [0x52, 0x61, 0x72, 0x21, 0x1a, 0x07, 0x01, 0x00]) { return .rar }
            if data.starts(with: [0x37, 0x7a, 0xbc, 0xaf, 0x27, 0x1c]) { return .sevenZip }
            return nil
        }

        func register(on reader: OpaquePointer) -> Bool {
            switch self {
            case .rar: archive_read_support_format_rar(reader) == 0 && archive_read_support_format_rar5(reader) == 0
            case .sevenZip: archive_read_support_format_7zip(reader) == 0
            }
        }
    }

    private final class Pages: Sendable {
        let directory: URL

        init() throws {
            directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
        }

        deinit { try? FileManager.default.removeItem(at: directory) }
    }

    private let pages: Pages
    private let files: [String: URL]

    var paths: [String] { Array(files.keys) }

    static func recognizes(_ prefix: Data) -> Bool { Format.identify(prefix) != nil }

    init(data: Data, limits: ReaderArchive.Limits = .init()) throws {
        guard data.count <= limits.maximumArchiveBytes else { throw ReaderError.archiveTooLarge }
        guard let format = Format.identify(data) else { throw ReaderError.unsupportedArchive }
        let pages = try Pages()
        files = try data.withUnsafeBytes { bytes in
            guard let reader = archive_read_new() else { throw ReaderError.invalidArchive }
            defer { archive_read_free(reader) }
            guard archive_read_support_filter_none(reader) == 0, format.register(on: reader) else {
                throw ReaderError.unsupportedArchive
            }
            guard archive_read_open_memory(reader, bytes.baseAddress, bytes.count) == 0 else { throw Self.readError(reader) }
            return try Self.extract(reader, directory: pages.directory, limits: limits)
        }
        self.pages = pages
    }

    func contents(at path: String) throws -> Data {
        guard let file = files[path] else { throw ReaderError.missingResource }
        return try Data(contentsOf: file, options: .mappedIfSafe)
    }

    private static func extract(_ reader: OpaquePointer, directory: URL, limits: ReaderArchive.Limits) throws -> [String: URL] {
        var files: [String: URL] = [:]
        var seen = Set<String>()
        var entryCount = 0
        var expanded = 0
        var buffer = Data(count: 128 * 1_024)
        while true {
            try Task.checkCancellation()
            var header: OpaquePointer?
            let status = archive_read_next_header(reader, &header)
            if status == 1 { break }
            guard status == 0, let header else { throw readError(reader) }
            entryCount += 1
            guard entryCount <= limits.maximumEntries else { throw ReaderError.archiveTooLarge }
            guard archive_entry_is_encrypted(header) == 0,
                  archive_entry_hardlink(header) == nil, archive_entry_symlink(header) == nil else {
                throw ReaderError.unsupportedArchive
            }
            let fileType = archive_entry_filetype(header)
            let isDirectory = fileType == mode_t(S_IFDIR)
            let path = try safePath(header, isDirectory: isDirectory)
            if isDirectory {
                guard archive_entry_size(header) == 0 else { throw ReaderError.invalidArchive }
                try readEntry(reader, size: 0, to: nil, using: &buffer)
                continue
            }
            guard fileType == mode_t(S_IFREG) else { throw ReaderError.unsupportedArchive }
            guard let path, seen.insert(path).inserted,
                  archive_entry_size_is_set(header) != 0,
                  let size = Int(exactly: archive_entry_size(header)), size >= 0 else { throw ReaderError.invalidArchive }
            let (total, overflow) = expanded.addingReportingOverflow(size)
            guard !overflow, size <= limits.maximumEntryBytes, total <= limits.maximumExpandedBytes else {
                throw ReaderError.archiveTooLarge
            }
            expanded = total

            let destination = isComicResource(path) ? directory.appending(path: String(entryCount), directoryHint: .notDirectory) : nil
            try readEntry(reader, size: size, to: destination, using: &buffer)
            if let destination { files[path] = destination }
        }
        return files
    }

    private static func readEntry(_ reader: OpaquePointer, size: Int, to destination: URL?, using buffer: inout Data) throws {
        let output: FileHandle?
        if let destination {
            // Archive paths are never used to construct a file system path.
            try Data().write(to: destination, options: .withoutOverwriting)
            output = try FileHandle(forWritingTo: destination)
        } else {
            output = nil
        }
        defer { try? output?.close() }
        var written = 0
        while true {
            try Task.checkCancellation()
            let count = buffer.withUnsafeMutableBytes { archive_read_data(reader, $0.baseAddress, $0.count) }
            if count == 0 { break }
            guard count > 0, count <= buffer.count, count <= size - written else { throw readError(reader) }
            if let output { try output.write(contentsOf: buffer.prefix(count)) }
            written += count
        }
        guard written == size else { throw ReaderError.invalidArchive }
    }

    private static func safePath(_ entry: OpaquePointer, isDirectory: Bool) throws -> String? {
        guard let name = archive_entry_pathname_utf8(entry) ?? archive_entry_pathname(entry) else {
            throw ReaderError.invalidArchive
        }
        let count = strnlen(name, 4_097)
        guard count <= 4_096, let raw = String(validatingCString: name) else { throw ReaderError.invalidArchive }
        if isDirectory, raw == "." || raw == "./" { return nil }
        let relative = raw.hasPrefix("./") ? String(raw.dropFirst(2)) : raw
        guard let path = ReaderArchive.normalizedName(relative) else { throw ReaderError.invalidArchive }
        return path
    }

    private static func isComicResource(_ path: String) -> Bool {
        let filename = path as NSString
        return ReaderPublication.bookImages.contains(filename.pathExtension.lowercased()) ||
            filename.lastPathComponent.caseInsensitiveCompare("ComicInfo.xml") == .orderedSame
    }

    private static func readError(_ reader: OpaquePointer) -> ReaderError {
        archive_read_has_encrypted_entries(reader) > 0 ? .unsupportedArchive : .invalidArchive
    }
}
