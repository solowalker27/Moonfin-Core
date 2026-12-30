import Foundation

enum SavedSubtitleFormat: String, Codable, Hashable, Sendable {
    case text, pgs

    var fileExtension: String { self == .pgs ? "pgssub" : "js" }
    var maximumBytes: Int { self == .pgs ? PGSSubtitleTimeline.maximumBytes : PlaybackSubtitleCues.maximumBytes }
}

enum TextSubtitleFormat: Hashable, Sendable {
    case subrip, webvtt, ass

    init?(codec: String?) {
        switch codec?.lowercased() {
        case "srt", "subrip": self = .subrip
        case "vtt", "webvtt": self = .webvtt
        default: return nil
        }
    }

    init?(sidecarExtension: String) {
        switch sidecarExtension.lowercased() {
        case "ass", "ssa": self = .ass
        default: self.init(codec: sidecarExtension)
        }
    }
}

struct EmbeddedPGSMetadata: Codable, Hashable, Sendable {
    let language: String?
    let isDefault: Bool
    let isForced: Bool
}

struct PlaybackSubtitleTrack: Identifiable, Hashable, Sendable {
    let id: Int
    let title: String
    var localFile: URL? = nil
    var supportsSecondary: Bool = true
    var plexSource: PlexSubtitleSource? = nil
    var serverPath: String? = nil
    var episodeIdentity: PlaybackEpisodeTrackIdentity? = nil
    var sourceLanguage: String? = nil
    var secondaryRestoreMetadata: SecondarySubtitleRestoreMetadata? = nil
    var savedFormat: SavedSubtitleFormat = .text
    var embeddedPGSMetadata: EmbeddedPGSMetadata? = nil

    var isExtractedEmbeddedPGS: Bool { embeddedPGSMetadata != nil }
    var isExternalPGSSidecar: Bool { savedFormat == .pgs && secondaryRestoreMetadata?.isExternal == true }

    var isJellyfinExternalSubRip: Bool {
        savedFormat == .text && plexSource == nil && localFile == nil && serverPath?.isEmpty == false
            && secondaryRestoreMetadata?.isExternal == true && TextSubtitleFormat(codec: secondaryRestoreMetadata?.codec) == .subrip
    }

    var isJellyfinExternalWebVTT: Bool {
        savedFormat == .text && plexSource == nil && localFile == nil && serverPath?.lowercased().hasSuffix(".vtt") == true
            && secondaryRestoreMetadata?.isExternal == true && TextSubtitleFormat(codec: secondaryRestoreMetadata?.codec) == .webvtt
    }

    var jellyfinEpisodeStartupTextFormat: TextSubtitleFormat? {
        if isJellyfinExternalSubRip { return .subrip }
        if isJellyfinExternalWebVTT { return .webvtt }
        return nil
    }

    func matchesSourceMetadata(of other: PlaybackSubtitleTrack) -> Bool {
        if let plexSource, let otherSource = other.plexSource { return plexSource == otherSource }
        if let serverPath, let otherPath = other.serverPath { return serverPath == otherPath }
        return title == other.title
    }

    struct MediaStreams: Decodable, Hashable, Sendable {
        let tracks: [PlaybackSubtitleTrack]
        let extractableEmbeddedText: [PlaybackSubtitleTrack]
        let externalPGS: [PlaybackSubtitleTrack]
        let embeddedPGS: [PlaybackSubtitleTrack]

        init(from decoder: Decoder) throws {
            let entries = (try? decoder.singleValueContainer().decode([Entry].self)) ?? []
            var seen = Set<Int>()
            let external = entries.filter(\.isExternal).compactMap(\.track)
            tracks = external.filter { $0.savedFormat == .text && seen.insert($0.id).inserted }
            let embedded = entries.filter { !$0.isExternal }.compactMap(\.track)
            extractableEmbeddedText = embedded.filter { $0.savedFormat == .text && seen.insert($0.id).inserted }
            externalPGS = external.filter { $0.savedFormat == .pgs && seen.insert($0.id).inserted }
            embeddedPGS = embedded.filter { $0.savedFormat == .pgs && seen.insert($0.id).inserted }
        }
    }

    private struct Entry: Decodable {
        let track: PlaybackSubtitleTrack?
        let isExternal: Bool

        enum CodingKeys: String, CodingKey {
            case type = "Type", index = "Index", codec = "Codec", isExternal = "IsExternal"
            case deliveryMethod = "DeliveryMethod", isText = "IsTextSubtitleStream", supportsExternal = "SupportsExternalStream"
            case title = "Title", displayTitle = "DisplayTitle", language = "Language", path = "Path", isForced = "IsForced"
            case isHearingImpaired = "IsHearingImpaired", isDefault = "IsDefault"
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
                isExternal = false
                return
            }
            let delivery = (try? fields.decode(String.self, forKey: .deliveryMethod))?.lowercased()
            isExternal = (try? fields.decode(Bool.self, forKey: .isExternal)) == true || delivery == "external"
            let codec = (try? fields.decode(String.self, forKey: .codec))?.lowercased()
            let isPGS = ["pgssub", "pgs", "hdmv_pgs_subtitle"].contains(codec ?? "")
            let knownTextCodec = codec.map(Self.textCodecs.contains) == true
            let isText = (try? fields.decode(Bool.self, forKey: .isText)) == true || knownTextCodec
            let canExtractText = knownTextCodec && (try? fields.decode(Bool.self, forKey: .supportsExternal)) == true
            guard isPGS || (isExternal ? isText : canExtractText) else {
                track = nil
                return
            }

            func text(_ key: CodingKeys) -> String? {
                let value = (try? fields.decode(String.self, forKey: key))?.trimmingCharacters(in: .whitespacesAndNewlines)
                return value.flatMap { $0.isEmpty ? nil : $0 }
            }
            let displayTitle = text(.displayTitle)
            let title = text(.title)
            let language = text(.language)
            let languageName = language.map { Locale.current.localizedString(forLanguageCode: $0) ?? $0 }
            let isForced = (try? fields.decode(Bool.self, forKey: .isForced)) == true
                || PlaybackEpisodeTrackIdentity.namesForcedSubtitles(title)
                || PlaybackEpisodeTrackIdentity.namesForcedSubtitles(displayTitle)
            let restoreMetadata = SecondarySubtitleRestoreMetadata(
                language: try? fields.decode(String.self, forKey: .language),
                title: try? fields.decode(String.self, forKey: .title),
                displayTitle: try? fields.decode(String.self, forKey: .displayTitle),
                codec: try? fields.decode(String.self, forKey: .codec),
                isExternal: try? fields.decode(Bool.self, forKey: .isExternal),
                isForced: try? fields.decode(Bool.self, forKey: .isForced),
                isHearingImpaired: try? fields.decode(Bool.self, forKey: .isHearingImpaired)
            )
            let bitmapMetadata = isPGS && !isExternal
                ? EmbeddedPGSMetadata(language: language, isDefault: (try? fields.decode(Bool.self, forKey: .isDefault)) == true,
                                      isForced: isForced)
                : nil
            track = PlaybackSubtitleTrack(id: index, title: displayTitle ?? title ?? languageName ?? "Subtitle \(index)",
                                          supportsSecondary: codec.map(Self.secondaryCodecs.contains) == true,
                                          serverPath: text(.path), episodeIdentity:
                                            PlaybackEpisodeTrackIdentity(language: language, title: title ?? displayTitle, isForced: isForced),
                                          sourceLanguage: language, secondaryRestoreMetadata: restoreMetadata,
                                          savedFormat: isPGS ? .pgs : .text, embeddedPGSMetadata: bitmapMetadata)
        }
    }
}

struct PrimarySubtitleCuePreview {
    static let duration: Double = 10

    struct Bar {
        let left: Double
        let width: Double
        let text: String
        let active: Bool
    }

    let start: Double
    let playhead: Double
    let bars: [Bar]
}

struct PlaybackSubtitleCues: Sendable {
    static let maximumBytes = 4 * 1_048_576

    private let cues: [Cue]
    private let latestEnd: [Double]

    var isEmpty: Bool { cues.isEmpty }

    static func decodeEvents(_ data: Data) throws -> Self {
        let events = try JSONDecoder().decode(Events.self, from: data)
        return Self(cues: events.entries.compactMap(\.cue))
    }

    static func sidecar(_ data: Data, format: TextSubtitleFormat, offset: Double) throws -> Self {
        guard data.count <= maximumBytes else { throw PlaybackFailure("The subtitle text is too large.") }
        guard let raw = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .windowsCP1252) else {
            throw PlaybackFailure("The subtitle uses an unsupported text encoding.")
        }
        let normalized = raw.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .trimmingCharacters(in: CharacterSet(charactersIn: "\u{FEFF}"))
            .replacingOccurrences(of: #"\n[ \t]*\n+"#, with: "\n\n", options: .regularExpression)
        let origin = offset.isFinite ? max(0, offset) : 0
        let cues = format == .ass ? assCues(normalized, offset: origin) : normalized.components(separatedBy: "\n\n").compactMap { block -> Cue? in
            let lines = block.components(separatedBy: "\n")
            guard let first = lines.first?.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
            if format == .webvtt,
               first == "WEBVTT" || first.hasPrefix("WEBVTT ") || first == "NOTE" || first.hasPrefix("NOTE ") ||
               first.hasPrefix("NOTE\t") || first == "STYLE" || first == "REGION" { return nil }
            guard let index = lines.prefix(2).firstIndex(where: { $0.contains("-->") }) else { return nil }
            let timing = lines[index].components(separatedBy: "-->")
            guard timing.count == 2, let start = timestamp(timing[0], format: format),
                  let endValue = timing[1].split(whereSeparator: \.isWhitespace).first,
                  let end = timestamp(String(endValue), format: format), end > start,
                  let cue = sanitized(lines.dropFirst(index + 1).joined(separator: "\n")) else { return nil }
            return Cue(start: start + origin, end: end + origin, text: cue)
        }
        let result = Self(cues: cues)
        guard !result.isEmpty else { throw PlaybackFailure("The selected subtitle has no readable captions.") }
        return result
    }

    private init(cues: [Cue]) {
        self.cues = cues.sorted { $0.start < $1.start }
        var maximum: Double = 0
        latestEnd = self.cues.map { cue in
            maximum = max(maximum, cue.end)
            return maximum
        }
    }

    private static func assCues(_ raw: String, offset: Double) -> [Cue] {
        var inEvents = false
        var fields: [String] = []
        var cues: [Cue] = []
        for source in raw.split(separator: "\n") {
            let line = source.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("[") {
                inEvents = line.caseInsensitiveCompare("[Events]") == .orderedSame
                fields = []
                continue
            }
            guard inEvents, let separator = line.firstIndex(of: ":") else { continue }
            let kind = line[..<separator].lowercased()
            let content = line[line.index(after: separator)...]
            if kind == "format" {
                fields = content.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
                continue
            }
            guard kind == "dialogue", fields.last == "text", let startIndex = fields.firstIndex(of: "start"),
                  let endIndex = fields.firstIndex(of: "end") else { continue }
            let values = content.split(separator: ",", maxSplits: fields.count - 1, omittingEmptySubsequences: false)
            guard values.count == fields.count, let text = values.last,
                  text.range(of: #"\\p[1-9]"#, options: .regularExpression) == nil,
                  let start = timestamp(String(values[startIndex]), format: .ass),
                  let end = timestamp(String(values[endIndex]), format: .ass), end > start,
                  let cleaned = sanitized(String(text)) else { continue }
            cues.append(Cue(start: start + offset, end: end + offset, text: cleaned))
        }
        return cues
    }

    private static func timestamp(_ raw: String, format: TextSubtitleFormat) -> Double? {
        let parts = raw.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 3 || (parts.count == 2 && format == .webvtt),
              let minute = Int(parts[parts.count - 2]), (0..<60).contains(minute),
              let second = Double(parts[parts.count - 1].replacingOccurrences(of: ",", with: ".")),
              second.isFinite, (0..<60).contains(second) else { return nil }
        let hour = parts.count == 3 ? Int(parts[0]) : 0
        guard let hour, hour >= 0 else { return nil }
        return Double(hour) * 3_600 + Double(minute) * 60 + second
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

    func preview(at position: Double, delayMilliseconds: Int) -> PrimarySubtitleCuePreview {
        let duration = PrimarySubtitleCuePreview.duration
        let sourcePosition = position.isFinite ? max(0, position) : 0
        let start = max(0, sourcePosition - duration / 2)
        let end = start + duration
        let delay = Double(delayMilliseconds) / 1_000

        let first = firstCueEnding(after: start - delay)
        var bars: [PrimarySubtitleCuePreview.Bar] = []
        for cue in cues[first...] {
            let from = cue.start + delay
            if from >= end { break }
            let to = cue.end + delay
            guard to > start else { continue }
            let left = (max(start, from) - start) / duration
            let width = (min(end, to) - start) / duration - left
            let active = from <= sourcePosition && sourcePosition < to
            bars.append(.init(left: left, width: max(0.004, width),
                              text: cue.text.replacingOccurrences(of: "\n", with: " "), active: active))
        }
        return PrimarySubtitleCuePreview(start: start, playhead: (sourcePosition - start) / duration, bars: bars)
    }

    private func firstCueEnding(after time: Double) -> Int {
        var lower = 0
        var upper = latestEnd.count
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if latestEnd[middle] <= time { lower = middle + 1 }
            else { upper = middle }
        }
        return lower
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
            cue = PlaybackSubtitleCues.sanitized(text).map {
                Cue(start: Double(start) / 10_000_000, end: Double(end) / 10_000_000, text: $0)
            }
        }
    }

    private static func sanitized(_ text: String) -> String? {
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
        return cleaned.isEmpty ? nil : cleaned
    }

    private struct Cue: Sendable {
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

    func loadExactText(trackID: Int) async throws -> PlaybackSubtitleCues {
        let request = try subtitleRequest(trackID: trackID, tail: ["Stream.js"])
        let (bytes, response) = try await MediaServer.stream(for: request, allowsRedirects: false)
        let failure = PlaybackFailure("The server could not provide the subtitle text.")
        guard response.statusCode == 200 else { throw failure }
        let data = try await MediaServer.readBoundedBody(bytes, expectedLength: response.expectedContentLength,
                                                       limit: PlaybackSubtitleCues.maximumBytes, oversizedError: failure)
        return try PlaybackSubtitleCues.readable(data)
    }

    func loadData(trackID: Int) async throws -> Data {
        let request = try subtitleRequest(trackID: trackID, tail: ["Stream.js"])
        let (data, response) = try await transport(request)
        guard response.statusCode == 200, data.count <= PlaybackSubtitleCues.maximumBytes else {
            throw PlaybackFailure("The server could not provide the subtitle text.")
        }
        return data
    }

    func loadPGS(trackID: Int) async throws -> PGSSubtitleTimeline {
        try PGSSubtitleTimeline(data: await loadPGSData(trackID: trackID))
    }

    func loadPGSData(trackID: Int) async throws -> Data {
        let request = try subtitleRequest(trackID: trackID, tail: ["0", "Stream.pgssub"])
        let (bytes, response) = try await MediaServer.stream(for: request, allowsRedirects: false)
        guard response.statusCode == 200 else { throw MediaServerError.http(response.statusCode) }
        return try await MediaServer.readBoundedBody(bytes, expectedLength: response.expectedContentLength,
                                                     limit: PGSSubtitleTimeline.maximumBytes,
                                                     oversizedError: PlaybackFailure("The selected subtitle is unavailable."))
    }

    private func subtitleRequest(trackID: Int, tail: [String]) throws -> URLRequest {
        let path = ["Videos", itemID, mediaSourceID, "Subtitles", String(trackID)] + tail
        guard trackID >= 0, path.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else {
            throw PlaybackFailure("The subtitle does not have a valid stream address.")
        }
        let url = path.reduce(baseURL) { $0.appending(component: $1) }
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.setValue(authorization, forHTTPHeaderField: "Authorization")
        return request
    }
}
