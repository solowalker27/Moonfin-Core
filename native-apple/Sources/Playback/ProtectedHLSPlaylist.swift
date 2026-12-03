import Foundation

enum ProtectedHLSPlaylist {
    static let maximumSize = 1024 * 1024

    private static let timelineTags: Set<String> = [
        "EXTINF", "EXT-X-ALLOW-CACHE", "EXT-X-BITRATE", "EXT-X-BYTERANGE", "EXT-X-DISCONTINUITY",
        "EXT-X-DISCONTINUITY-SEQUENCE", "EXT-X-ENDLIST", "EXT-X-GAP", "EXT-X-I-FRAMES-ONLY",
        "EXT-X-IMAGES-ONLY", "EXT-X-INDEPENDENT-SEGMENTS", "EXT-X-MEDIA-SEQUENCE", "EXT-X-PLAYLIST-TYPE",
        "EXT-X-PROGRAM-DATE-TIME", "EXT-X-START", "EXT-X-STREAM-INF", "EXT-X-TARGETDURATION", "EXT-X-TILES", "EXT-X-VERSION"
    ]
    private static let mediaTags: Set<String> = [
        "EXT-X-I-FRAME-STREAM-INF", "EXT-X-IMAGE-STREAM-INF", "EXT-X-MAP", "EXT-X-MEDIA"
    ]
    private static let credentialNames: Set<String> = [
        "accesstoken", "apikey", "authorization", "token", "xembytoken", "xmediabrowsertoken", "xplextoken"
    ]

    static func rewrite(_ data: Data, relativeTo upstream: URL, map: (URL) throws -> String) throws -> Data {
        guard data.count <= maximumSize, let source = String(data: data, encoding: .utf8),
              let origin = ServerClientCertificateOrigin(upstream), !source.contains("{$") else { throw invalid() }
        var lines = source.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        guard lines.first == "#EXTM3U" else { throw invalid() }
        lines.removeFirst()
        var result = "#EXTM3U\n"
        func local(_ reference: Substring) throws -> String {
            guard !reference.isEmpty, !reference.contains(where: { $0.isWhitespace || $0.isNewline || $0 == "\\" }),
                  let url = URL(string: String(reference), relativeTo: upstream)?.absoluteURL,
                  ServerClientCertificateOrigin(url) == origin else { throw invalid() }
            return try map(strippingCredentials(from: url))
        }

        for line in lines where !line.isEmpty {
            let tag = line.prefix(while: { $0 != ":" }).dropFirst()
            if !line.hasPrefix("#") {
                result += try local(line) + "\n"
            } else if timelineTags.contains(String(tag)) {
                result += line + "\n"
            } else if mediaTags.contains(String(tag)) || tag == "EXT-X-KEY" || tag == "EXT-X-DATERANGE" {
                guard let colon = line.firstIndex(of: ":") else { throw invalid() }
                var attributes = try parseAttributes(line[line.index(after: colon)...])
                let uri = attributes.firstIndex { $0.name == "URI" }
                if tag == "EXT-X-DATERANGE" {
                    guard attributes.allSatisfy({ !$0.name.contains("URI") && !$0.name.hasPrefix("X-ASSET-") }) else { throw invalid() }
                } else if tag == "EXT-X-KEY" {
                    let method = attributes.first(where: { $0.name == "METHOD" })?.value
                    // Jellyfin-generated HLS is unencrypted. Decline private key and DRM schemes.
                    guard method == "NONE", uri == nil else { throw invalid() }
                } else if let uri {
                    let value = attributes[uri].value
                    guard value.first == "\"", value.last == "\"" else { throw invalid() }
                    attributes[uri].value = Substring("\"" + (try local(value.dropFirst().dropLast())) + "\"")
                } else if tag != "EXT-X-MEDIA" {
                    throw invalid()
                }
                result += "#" + tag + ":" + attributes.map { "\($0.name)=\($0.value)" }.joined(separator: ",") + "\n"
            } else if line.hasPrefix("#EXT") {
                // A future extension may point outside the authorized origin. Fail before handing it off.
                throw invalid()
            }
        }
        return Data(result.utf8)
    }

    static func strippingCredentials(from url: URL) throws -> URL {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { throw invalid() }
        let query = (components.queryItems ?? []).filter { item in
            let name = item.name.lowercased().filter { $0 != "_" && $0 != "-" }
            return !credentialNames.contains(name)
        }
        components.queryItems = query.isEmpty ? nil : query
        components.fragment = nil
        guard let sanitized = components.url else { throw invalid() }
        return sanitized
    }

    private struct Attribute {
        let name: Substring
        var value: Substring
    }

    private static func parseAttributes(_ text: Substring) throws -> [Attribute] {
        var fields: [Substring] = []
        var quoted = false
        var start = text.startIndex
        for index in text.indices {
            if text[index] == "\"" { quoted.toggle() }
            if text[index] == ",", !quoted {
                fields.append(text[start..<index])
                start = text.index(after: index)
            }
        }
        guard !quoted else { throw invalid() }
        fields.append(text[start...])
        var names: Set<Substring> = []
        return try fields.map { field in
            guard let equals = field.firstIndex(of: "=") else { throw invalid() }
            let name = field[..<equals]
            let value = field[field.index(after: equals)...]
            guard !name.isEmpty, !value.isEmpty, names.insert(name).inserted,
                  name.utf8.allSatisfy({ (65...90).contains($0) || (48...57).contains($0) || $0 == 45 }) else { throw invalid() }
            return Attribute(name: name, value: value)
        }
    }

    private static func invalid() -> URLError { URLError(.cannotParseResponse) }
}
