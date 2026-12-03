import Foundation
import zlib

enum ReaderError: LocalizedError {
    case invalidArchive, archiveTooLarge, unsupportedArchive, invalidPublication, missingResource, unsupportedFormat

    var errorDescription: String? {
        switch self {
        case .invalidArchive: "The book archive is damaged or contains an invalid entry."
        case .archiveTooLarge: "The book archive exceeds Moonfin’s size limits."
        case .unsupportedArchive: "The book uses archive compression, encryption, or links that Moonfin can’t open."
        case .invalidPublication: "Moonfin couldn’t find readable chapters or pages in this book."
        case .missingResource: "The book doesn’t contain this page or resource."
        case .unsupportedFormat: "Choose an EPUB, CBZ, CBT, PDF, image, or plain-text file."
        }
    }
}

struct ReaderArchive: Sendable {
    struct Limits {
        var maximumArchiveBytes = 512 * 1_024 * 1_024
        var maximumEntryBytes = 96 * 1_024 * 1_024
        var maximumExpandedBytes = 1_024 * 1_024 * 1_024
        var maximumEntries = 20_000
    }

    private struct Entry: Sendable {
        let method: UInt16
        let crc: UInt32?
        let expandedSize: Int
        let bytes: Range<Int>
    }

    private let data: Data
    private let entries: [String: Entry]

    var paths: [String] {
        Array(entries.keys)
    }

    init(data original: Data, limits: Limits = .init()) throws {
        guard original.count <= limits.maximumArchiveBytes else { throw ReaderError.archiveTooLarge }
        // Slices of Data can have a nonzero startIndex; ZIP offsets start at zero.
        let data = original.startIndex == 0 ? original : Data(original)
        if Self.hasTarHeader(data) {
            self.entries = try ReaderTarArchive.entries(in: data, limits: limits).mapValues { range in
                Entry(method: 0, crc: nil, expandedSize: range.count, bytes: range)
            }
            self.data = data
            return
        }
        let directoryEnd = try Self.directoryEnd(in: data)
        guard data.u16(directoryEnd + 4) == 0, data.u16(directoryEnd + 6) == 0,
              data.u16(directoryEnd + 8) == data.u16(directoryEnd + 10) else {
            throw ReaderError.unsupportedArchive
        }

        let count = Int(data.u16(directoryEnd + 10))
        let directorySize = Int(data.u32(directoryEnd + 12))
        let directoryStart = Int(data.u32(directoryEnd + 16))
        let directoryLimit = directoryStart + directorySize
        guard count != 0xffff else { throw ReaderError.unsupportedArchive }
        guard count <= limits.maximumEntries else { throw ReaderError.archiveTooLarge }
        guard directoryLimit <= directoryEnd else { throw ReaderError.invalidArchive }

        var entries: [String: Entry] = [:]
        var expandedBytes = 0
        var cursor = directoryStart
        for _ in 0..<count {
            guard cursor + 46 <= directoryLimit, data.u32(cursor) == 0x02014b50 else {
                throw ReaderError.invalidArchive
            }

            let flags = data.u16(cursor + 8)
            let method = data.u16(cursor + 10)
            let crc = data.u32(cursor + 16)
            let compressed = Int(data.u32(cursor + 20))
            let expanded = Int(data.u32(cursor + 24))
            let nameSize = Int(data.u16(cursor + 28))
            let extraSize = Int(data.u16(cursor + 30))
            let commentSize = Int(data.u16(cursor + 32))
            let localOffset = Int(data.u32(cursor + 42))
            let next = cursor + 46 + nameSize + extraSize + commentSize
            let fileMode = (data.u32(cursor + 38) >> 16) & 0xf000
            guard next <= directoryLimit, nameSize > 0 else { throw ReaderError.invalidArchive }
            guard flags & 0x2041 == 0, data.u16(cursor + 34) == 0,
                  method == 0 || method == 8,
                  fileMode == 0 || fileMode == 0x8000 || fileMode == 0x4000 else {
                throw ReaderError.unsupportedArchive
            }

            let nameBytes = data[(cursor + 46)..<(cursor + 46 + nameSize)]
            guard let rawName = String(data: nameBytes, encoding: .utf8) ??
                String(data: nameBytes, encoding: .isoLatin1),
                let path = Self.normalizedName(rawName) else {
                throw ReaderError.invalidArchive
            }
            cursor = next
            if rawName.hasSuffix("/") { continue }
            guard entries[path] == nil else { throw ReaderError.invalidArchive }
            guard expanded <= limits.maximumEntryBytes else { throw ReaderError.archiveTooLarge }
            let (total, overflow) = expandedBytes.addingReportingOverflow(expanded)
            guard !overflow, total <= limits.maximumExpandedBytes else { throw ReaderError.archiveTooLarge }
            expandedBytes = total

            guard localOffset + 30 <= directoryStart, data.u32(localOffset) == 0x04034b50,
                  data.u16(localOffset + 6) == flags, data.u16(localOffset + 8) == method,
                  Int(data.u16(localOffset + 26)) == nameSize else { throw ReaderError.invalidArchive }
            let localNameStart = localOffset + 30
            let dataStart = localNameStart + nameSize + Int(data.u16(localOffset + 28))
            guard dataStart + compressed <= directoryStart,
                  data[localNameStart..<(localNameStart + nameSize)].elementsEqual(nameBytes),
                  method != 0 || compressed == expanded else {
                throw ReaderError.invalidArchive
            }
            entries[path] = Entry(method: method, crc: crc, expandedSize: expanded,
                                  bytes: dataStart..<(dataStart + compressed))
        }
        guard cursor == directoryLimit, !entries.isEmpty else { throw ReaderError.invalidArchive }
        self.data = data
        self.entries = entries
    }

    func contents(at path: String) throws -> Data {
        guard let entry = entries[path] else { throw ReaderError.missingResource }
        let bytes: Data
        if entry.method == 0 {
            bytes = data[entry.bytes]
        } else {
            bytes = try data[entry.bytes].withUnsafeBytes { source in
                // One extra byte lets zlib distinguish a correct stream from one
                // whose output exceeds its advertised uncompressed length.
                var output = Data(count: entry.expandedSize + 1)
                try output.withUnsafeMutableBytes { destination in
                    var stream = z_stream()
                    guard inflateInit2_(&stream, -MAX_WBITS, ZLIB_VERSION,
                                        Int32(MemoryLayout<z_stream>.size)) == Z_OK else {
                        throw ReaderError.invalidArchive
                    }
                    defer { inflateEnd(&stream) }

                    stream.next_in = UnsafeMutablePointer(mutating: source.bindMemory(to: Bytef.self).baseAddress)
                    stream.avail_in = UInt32(source.count)
                    stream.next_out = destination.bindMemory(to: Bytef.self).baseAddress
                    stream.avail_out = UInt32(destination.count)

                    guard inflate(&stream, Z_FINISH) == Z_STREAM_END, stream.avail_in == 0,
                          stream.total_out == entry.expandedSize else {
                        throw ReaderError.invalidArchive
                    }
                }
                output.removeLast()
                return output
            }
        }
        guard let expectedCRC = entry.crc else { return bytes }
        let actualCRC = bytes.withUnsafeBytes {
            crc32(0, $0.bindMemory(to: Bytef.self).baseAddress, UInt32($0.count))
        }
        guard actualCRC == expectedCRC else { throw ReaderError.invalidArchive }
        return bytes
    }

    private static func directoryEnd(in data: Data) throws -> Int {
        guard data.count >= 22 else { throw ReaderError.invalidArchive }
        for cursor in stride(from: data.count - 22, through: max(0, data.count - 65_557), by: -1) {
            if data.u32(cursor) == 0x06054b50, cursor + 22 + Int(data.u16(cursor + 20)) == data.count {
                return cursor
            }
        }
        throw ReaderError.invalidArchive
    }

    static func hasTarHeader(_ prefix: Data) -> Bool { ReaderTarArchive.recognizes(prefix) }

    static func normalizedName(_ raw: String) -> String? {
        guard !raw.hasPrefix("/"), !raw.contains("\\"), !raw.contains(":"),
              !raw.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
            return nil
        }
        let stripped = raw.hasSuffix("/") ? raw.dropLast() : raw[...]
        let components = stripped.split(separator: "/", omittingEmptySubsequences: false)
        guard !components.isEmpty, components.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else {
            return nil
        }
        return String(stripped).precomposedStringWithCanonicalMapping
    }
}

private extension Data {
    func u16(_ offset: Int) -> UInt16 {
        UInt16(self[offset]) | UInt16(self[offset + 1]) << 8
    }

    func u32(_ offset: Int) -> UInt32 {
        UInt32(u16(offset)) | UInt32(u16(offset + 2)) << 16
    }
}
