import Foundation

struct PlaybackSubtitleTrack: Identifiable, Hashable, Sendable {
    let id: Int
    let title: String
    var localFile: URL? = nil
    var supportsSecondary: Bool = true

    struct MediaStreams: Decodable, Hashable, Sendable {
        let tracks: [PlaybackSubtitleTrack]

        init(from decoder: Decoder) throws {
            let entries = (try? decoder.singleValueContainer().decode([Entry].self)) ?? []
            var seen = Set<Int>()
            tracks = entries.compactMap(\.track).filter { seen.insert($0.id).inserted }
        }
    }

    private struct Entry: Decodable {
        let track: PlaybackSubtitleTrack?

        enum CodingKeys: String, CodingKey {
            case type = "Type", index = "Index", codec = "Codec", isExternal = "IsExternal"
            case deliveryMethod = "DeliveryMethod", isText = "IsTextSubtitleStream"
            case title = "Title", displayTitle = "DisplayTitle", language = "Language"
        }

        private static let secondaryCodecs: Set<String> = ["subrip", "srt", "vtt", "webvtt"]
        private static let textCodecs: Set<String> = [
            "subrip", "srt", "vtt", "webvtt", "mov_text", "tx3g", "ass", "ssa", "ttml"
        ]

        init(from decoder: Decoder) throws {
            guard let fields = try? decoder.container(keyedBy: CodingKeys.self),
                  let type = try? fields.decode(String.self, forKey: .type), type.lowercased() == "subtitle",
                  let index = try? fields.decode(Int.self, forKey: .index), index >= 0 else {
                track = nil
                return
            }
            let delivery = (try? fields.decode(String.self, forKey: .deliveryMethod))?.lowercased()
            let isExternal = (try? fields.decode(Bool.self, forKey: .isExternal)) == true || delivery == "external"
            let codec = (try? fields.decode(String.self, forKey: .codec))?.lowercased()
            let isText = (try? fields.decode(Bool.self, forKey: .isText)) == true
                || codec.map(Self.textCodecs.contains) == true
            guard isExternal, isText else {
                track = nil
                return
            }

            let name = [CodingKeys.displayTitle, .title, .language].lazy.compactMap { key -> String? in
                guard let label = try? fields.decode(String.self, forKey: key)
                    .trimmingCharacters(in: .whitespacesAndNewlines), !label.isEmpty else { return nil }
                if key == .language { return Locale.current.localizedString(forLanguageCode: label) ?? label }
                return label
            }.first
            track = PlaybackSubtitleTrack(id: index, title: name ?? "Subtitle \(index)",
                                          supportsSecondary: codec.map(Self.secondaryCodecs.contains) == true)
        }
    }
}

struct PlaybackSubtitleCues {
    static let maximumBytes = 4 * 1_048_576

    private let cues: [Cue]
    private let latestEnd: [Double]

    var isEmpty: Bool { cues.isEmpty }

    static func decodeEvents(_ data: Data) throws -> Self {
        let events = try JSONDecoder().decode(Events.self, from: data)
        let cues = events.entries.compactMap(\.cue).sorted { $0.start < $1.start }
        var maximum: Double = 0
        let latestEnd = cues.map { cue in
            maximum = max(maximum, cue.end)
            return maximum
        }
        return Self(cues: cues, latestEnd: latestEnd)
    }

    static func readable(_ data: Data) throws -> Self {
        guard data.count <= maximumBytes else { throw PlaybackFailure("The subtitle text is too large.") }
        let cues = try decodeEvents(data)
        guard !cues.isEmpty else { throw PlaybackFailure("The selected subtitle has no readable captions.") }
        return cues
    }

    func text(at seconds: Double) -> String? {
        guard seconds.isFinite, seconds >= 0 else { return nil }
        var lower = 0
        var upper = cues.count
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if cues[middle].start <= seconds {
                lower = middle + 1
            } else {
                upper = middle
            }
        }

        var active: [String] = []
        for index in (0..<lower).reversed() {
            if latestEnd[index] <= seconds { break }
            if seconds < cues[index].end { active.append(cues[index].text) }
        }
        return active.isEmpty ? nil : active.reversed().joined(separator: "\n")
    }

    private struct Events: Decodable {
        let entries: [Entry]

        enum CodingKeys: String, CodingKey { case entries = "TrackEvents" }
    }

    private struct Entry: Decodable {
        let cue: Cue?

        enum CodingKeys: String, CodingKey {
            case start = "StartPositionTicks", end = "EndPositionTicks", text = "Text"
        }

        init(from decoder: Decoder) throws {
            guard let fields = try? decoder.container(keyedBy: CodingKeys.self),
                  let start = try? fields.decode(Int64.self, forKey: .start), start >= 0,
                  let end = try? fields.decode(Int64.self, forKey: .end), end > start,
                  let text = try? fields.decode(String.self, forKey: .text) else {
                cue = nil
                return
            }
            let cleaned = text
                .replacingOccurrences(of: #"<br\s*/?>"#, with: "\n", options: [.regularExpression, .caseInsensitive])
                .replacingOccurrences(of: #"<[^>]+>|\{\\[^}]*\}"#, with: "", options: .regularExpression)
                .replacingOccurrences(of: #"\\[Nn]"#, with: "\n", options: .regularExpression)
                .replacingOccurrences(of: "&lt;", with: "<")
                .replacingOccurrences(of: "&gt;", with: ">")
                .replacingOccurrences(of: "&nbsp;", with: " ")
                .replacingOccurrences(of: "&quot;", with: "\"")
                .replacingOccurrences(of: "&apos;", with: "'")
                .replacingOccurrences(of: "&amp;", with: "&")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            cue = cleaned.isEmpty ? nil : Cue(start: Double(start) / 10_000_000, end: Double(end) / 10_000_000, text: cleaned)
        }
    }

    private struct Cue {
        let start: Double
        let end: Double
        let text: String
    }
}

struct PlaybackSubtitleClient {
    let baseURL: URL
    let authorization: String
    let itemID: String
    let mediaSourceID: String
    var transport: JellyfinEdlService.Transport = PlaybackHTTP.data(for:)

    func load(trackID: Int) async throws -> PlaybackSubtitleCues {
        try PlaybackSubtitleCues.readable(await loadData(trackID: trackID))
    }

    func loadData(trackID: Int) async throws -> Data {
        let path = ["Videos", itemID, mediaSourceID, "Subtitles", String(trackID), "Stream.js"]
        guard trackID >= 0, path.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else {
            throw PlaybackFailure("The subtitle does not have a valid stream address.")
        }
        let url = path.reduce(baseURL) { $0.appending(component: $1) }
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.setValue(authorization, forHTTPHeaderField: "Authorization")
        let (data, response) = try await transport(request)
        guard response.statusCode == 200, data.count <= PlaybackSubtitleCues.maximumBytes else {
            throw PlaybackFailure("The server could not provide the subtitle text.")
        }
        return data
    }
}
