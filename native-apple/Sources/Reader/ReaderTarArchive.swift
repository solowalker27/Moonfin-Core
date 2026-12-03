import Foundation

// CBT uses an uncompressed tar archive. Only the readers' in-memory byte
// ranges are retained; archive permissions, links and special files are never used.
enum ReaderTarArchive {
    private static let blockSize = 512
    private static let maxMetadataBytes = 32 * 1_024
    private static let ustar = Data("ustar\0".utf8)
    private static let gnuTar = Data("ustar ".utf8)

    private struct ExtendedHeader {
        var path: String?
        var size: Int?
    }

    static func recognizes(_ header: Data) -> Bool {
        guard header.count >= blockSize else { return false }
        let start = header.startIndex + 257
        let magic = header[start..<(start + 6)]
        return magic == ustar || magic == gnuTar
    }

    static func entries(in data: Data, limits: ReaderArchive.Limits) throws -> [String: Range<Int>] {
        var entries: [String: Range<Int>] = [:]
        var cursor = 0
        var count = 0
        var expandedBytes = 0
        var pending: ExtendedHeader?

        while cursor + blockSize <= data.count {
            let header = data[cursor..<(cursor + blockSize)]
            if header.allSatisfy({ $0 == 0 }) {
                let end = cursor + blockSize * 2
                guard pending == nil, !entries.isEmpty, end <= data.count,
                      data[(cursor + blockSize)..<end].allSatisfy({ $0 == 0 }) else { throw ReaderError.invalidArchive }
                return entries
            }
            count += 1
            guard count <= limits.maximumEntries else { throw ReaderError.archiveTooLarge }
            guard recognizes(header), checkSum(header), let size = octal(data[(cursor + 124)..<(cursor + 136)]) else {
                throw ReaderError.invalidArchive
            }
            guard size <= limits.maximumEntryBytes else { throw ReaderError.archiveTooLarge }
            let contentStart = cursor + blockSize
            let next = contentStart + (size + blockSize - 1) / blockSize * blockSize
            guard next <= data.count else { throw ReaderError.invalidArchive }
            let range = contentStart..<(contentStart + size)
            let type = data[cursor + 156]

            switch type {
            case 0, 48, 53: // regular file and directory
                guard pending?.size == nil || pending?.size == size else { throw ReaderError.unsupportedArchive }
                let declared = headerName(header)
                let effective = pending?.path ?? declared
                pending = nil
                let isDirectory = type == 53
                if !(isDirectory && (effective == "." || effective == "./")) {
                    guard normalizedPath(declared) != nil, let path = normalizedPath(effective) else {
                        throw ReaderError.invalidArchive
                    }
                    if !isDirectory {
                        guard !effective.hasSuffix("/"), entries[path] == nil else { throw ReaderError.invalidArchive }
                        expandedBytes += size
                        guard expandedBytes <= limits.maximumExpandedBytes else { throw ReaderError.archiveTooLarge }
                        entries[path] = range
                    }
                }
            case 120, 103, 76: // POSIX per-entry/global metadata and GNU long name
                guard size <= maxMetadataBytes else { throw ReaderError.archiveTooLarge }
                if type == 76 {
                    guard pending == nil else { throw ReaderError.invalidArchive }
                    let name = field(data[range])
                    guard normalizedPath(name) != nil else { throw ReaderError.invalidArchive }
                    pending = ExtendedHeader(path: name)
                } else {
                    let metadata = try extendedHeader(data[range])
                    if type == 103 {
                        guard metadata.path == nil, metadata.size == nil else { throw ReaderError.unsupportedArchive }
                    } else {
                        guard pending == nil else { throw ReaderError.invalidArchive }
                        pending = metadata
                    }
                }
            default: // links, sparse files, devices and other special entries
                throw ReaderError.unsupportedArchive
            }
            cursor = next
        }
        throw ReaderError.invalidArchive
    }

    private static func normalizedPath(_ raw: String) -> String? {
        // Tools such as tar commonly prefix ordinary relative paths with ./.
        var path = raw[...]
        while path.hasPrefix("./") { path = path.dropFirst(2) }
        return ReaderArchive.normalizedName(String(path))
    }

    private static func headerName(_ header: Data) -> String {
        let start = header.startIndex
        let name = field(header[start..<(start + 100)])
        guard header[(start + 257)..<(start + 263)] == ustar else { return name }
        let prefix = field(header[(start + 345)..<(start + 500)])
        return prefix.isEmpty ? name : prefix + "/" + name
    }

    private static func field(_ data: Data) -> String {
        let bytes = data.prefix(while: { $0 != 0 })
        return String(data: bytes, encoding: .utf8) ?? String(data: bytes, encoding: .isoLatin1) ?? ""
    }

    private static func octal(_ data: Data) -> Int? {
        guard let ascii = String(data: data, encoding: .ascii) else { return nil }
        let padding = CharacterSet(charactersIn: " \0")
        let digits = ascii.trimmingCharacters(in: padding)
        guard !digits.isEmpty, digits.utf8.allSatisfy({ (48...55).contains($0) }) else { return nil }
        return Int(digits, radix: 8)
    }

    private static func checkSum(_ header: Data) -> Bool {
        let start = header.startIndex + 148
        guard let expected = octal(header[start..<(start + 8)]) else { return false }
        let sum = header.enumerated().reduce(0) { partial, pair in
            partial + ((148..<156).contains(pair.offset) ? 32 : Int(pair.element))
        }
        return sum == expected
    }

    private static func extendedHeader(_ data: Data) throws -> ExtendedHeader {
        var metadata = ExtendedHeader()
        var cursor = data.startIndex
        while cursor < data.endIndex {
            guard let space = data[cursor...].firstIndex(of: 32), space - cursor <= 6,
                  let number = String(data: data[cursor..<space], encoding: .ascii), !number.isEmpty,
                  number.utf8.allSatisfy({ (48...57).contains($0) }), let length = Int(number),
                  length > space - cursor + 2, length <= data.endIndex - cursor else { throw ReaderError.invalidArchive }
            let end = cursor + length
            guard data[end - 1] == 10, let equal = data[(space + 1)..<(end - 1)].firstIndex(of: 61),
                  let key = String(data: data[(space + 1)..<equal], encoding: .ascii), !key.isEmpty else {
                throw ReaderError.invalidArchive
            }
            let value = data[(equal + 1)..<(end - 1)]
            switch key {
            case "path":
                guard metadata.path == nil, let path = String(data: value, encoding: .utf8), normalizedPath(path) != nil else {
                    throw ReaderError.invalidArchive
                }
                metadata.path = path
            case "size":
                guard metadata.size == nil, !value.isEmpty, value.allSatisfy({ (48...57).contains($0) }),
                      let string = String(data: value, encoding: .ascii), let size = Int(string) else {
                    throw ReaderError.invalidArchive
                }
                metadata.size = size
            case "linkpath": throw ReaderError.unsupportedArchive
            default:
                if key.hasPrefix("GNU.sparse") { throw ReaderError.unsupportedArchive }
            }
            cursor = end
        }
        return metadata
    }
}
