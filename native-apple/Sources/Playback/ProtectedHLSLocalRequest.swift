import Foundation

struct ProtectedHLSLocalRequest {
    static let maximumSize = 8 * 1024
    static let separator = Data("\r\n\r\n".utf8)

    let path: String
    let range: String?
    let isHead: Bool

    init(_ bytes: Data, localAuthority: String) throws {
        guard bytes.count <= Self.maximumSize, bytes.suffix(Self.separator.count) == Self.separator,
              let text = String(data: bytes.dropLast(Self.separator.count), encoding: .ascii) else { throw Self.invalid() }
        let lines = text.components(separatedBy: "\r\n")
        let parts = lines[0].split(separator: " ", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0] == "GET" || parts[0] == "HEAD", parts[2] == "HTTP/1.1",
              parts[1].hasPrefix("/"), !parts[1].hasPrefix("//"), !parts[1].contains(".."),
              parts[1].utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0)
                                       || [45, 46, 47, 95].contains($0) }) else { throw Self.invalid() }
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":"), colon != line.startIndex else { throw Self.invalid() }
            let key = line[..<colon].lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            guard key.utf8.allSatisfy({ (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }),
                  value.utf8.allSatisfy({ $0 == 9 || (32...126).contains($0) }), headers[key] == nil else { throw Self.invalid() }
            headers[key] = value
        }
        guard headers["host"] == localAuthority, headers["transfer-encoding"] == nil,
              headers["content-length"] == nil || headers["content-length"] == "0" else { throw Self.invalid() }
        if let requested = headers["range"] { _ = try HTTPByteRange(requested) }
        path = String(parts[1])
        isHead = parts[0] == "HEAD"
        range = headers["range"]
    }

    struct HTTPByteRange {
        private let lower: Int64?
        private let upper: Int64?

        init(_ header: String) throws {
            guard header.hasPrefix("bytes=") else { throw ProtectedHLSLocalRequest.invalid() }
            let endpoints = header.dropFirst(6).split(separator: "-", omittingEmptySubsequences: false)
            guard endpoints.count == 2, endpoints.allSatisfy({ $0.utf8.allSatisfy { (48...57).contains($0) } }) else {
                throw ProtectedHLSLocalRequest.invalid()
            }
            let lower = Int64(endpoints[0])
            let upper = Int64(endpoints[1])
            guard (endpoints[0].isEmpty || lower != nil) && (endpoints[1].isEmpty || upper != nil) else {
                throw ProtectedHLSLocalRequest.invalid()
            }
            if let lower, let upper, upper < lower { throw ProtectedHLSLocalRequest.invalid() }
            if lower == nil, (upper ?? 0) <= 0 { throw ProtectedHLSLocalRequest.invalid() }
            self.lower = lower
            self.upper = upper
        }

        func validate(_ response: HTTPURLResponse) throws -> String {
            guard response.statusCode == 206, let header = response.value(forHTTPHeaderField: "Content-Range"),
                  header.hasPrefix("bytes ") else { throw URLError(.badServerResponse) }
            let content = header.dropFirst(6).split(separator: "/", omittingEmptySubsequences: false)
            guard content.count == 2, let total = Int64(content[1]), total > 0 else { throw URLError(.badServerResponse) }
            let offsets = content[0].split(separator: "-", omittingEmptySubsequences: false)
            guard offsets.count == 2, let start = Int64(offsets[0]), let end = Int64(offsets[1]),
                  start >= 0, start <= end, end < total else { throw URLError(.badServerResponse) }
            let expectedStart = lower ?? max(0, total - (upper ?? 0))
            let expectedEnd = lower == nil ? total - 1 : min(upper ?? total - 1, total - 1)
            guard start == expectedStart, end == expectedEnd,
                  response.expectedContentLength == end - start + 1 else { throw URLError(.badServerResponse) }
            return "bytes \(start)-\(end)/\(total)"
        }
    }

    private static func invalid() -> URLError { URLError(.badURL) }
}
