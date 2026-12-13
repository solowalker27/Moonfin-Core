import Foundation

struct PlexSubtitleSource: Hashable, Sendable {
    let path: String
    let format: TextSubtitleFormat

    func url(base: URL) throws -> URL {
        guard path.hasPrefix("/library/streams/") else { throw MediaServerError.invalidURL }
        return try PlexCatalog.url(base: base, path: path)
    }
}

struct PlexBurnedSubtitleTrack: Equatable, Identifiable {
    let id: Int
    let title: String
}

struct PlexPreplayCaptions: Hashable, Sendable {
    struct Choice: Identifiable, Hashable, Sendable {
        enum ServerFormat: Hashable, Sendable {
            case subRip
            case pgs
        }

        enum Rendering: Hashable, Sendable {
            case sidecar
            case nativeEmbedded(PlaybackEpisodeTrackIdentity)
            case serverRendered(ServerFormat)
        }

        let id: Int
        let title: String
        var rendering: Rendering = .sidecar

        var isEmbedded: Bool { rendering != .sidecar }
        var requiresTranscoding: Bool {
            if case .serverRendered = rendering { return true }
            return false
        }

        var embeddedIdentity: PlaybackEpisodeTrackIdentity? {
            guard case .nativeEmbedded(let identity) = rendering else { return nil }
            return identity
        }
    }

    let partID: Int
    let choices: [Choice]
    var files: [PlexPreplayFile] = []

    func matchingEmbedded(_ identity: PlaybackEpisodeTrackIdentity) -> Choice? {
        choices.first {
            $0.embeddedIdentity?.language == identity.language && $0.embeddedIdentity?.isForced == identity.isForced
        }
    }

    static func splitVersion(_ parts: [(PlexPreplayFile?, [PlexSubtitleStream])]) -> Self? {
        let resolved = parts.compactMap { (file, streams) -> (PlexPreplayFile, Self)? in
            guard let file, let captions = PlexSubtitleStream.preplayCaptions(partID: file.partID, partKey: file.key,
                                                                             streams: streams) else { return nil }
            return (file, captions)
        }
        guard resolved.count > 1, resolved.count == parts.count,
              Set(resolved.map { $0.0.partID }).count == resolved.count, let first = resolved.first else { return nil }
        let common = first.1.choices.filter { choice in
            guard let identity = choice.embeddedIdentity else { return false }
            return resolved.dropFirst().allSatisfy { $0.1.matchingEmbedded(identity) != nil }
        }
        return common.isEmpty ? nil : Self(partID: first.0.partID, choices: common, files: resolved.map { $0.0 })
    }
}

struct PlexSubtitleStream: Decodable {
    let track: PlaybackSubtitleTrack?
    let serverID: Int?
    var selected: Bool
    let canBurn: Bool
    let burnedTrack: PlexBurnedSubtitleTrack?
    private let embeddedIdentity: PlaybackEpisodeTrackIdentity?
    private let serverRenderedFormat: PlexPreplayCaptions.Choice.ServerFormat?

    private enum CodingKeys: String, CodingKey {
        case streamType, id, index, codec, format, key, selected, embeddedInVideo
        case displayTitle, title, language, languageCode, languageTag, forced
    }

    private static let burnableCodecs: Set<String> = [
        "srt", "subrip", "ass", "ssa", "mov_text", "tx3g", "pgs", "pgssub", "hdmv_pgs_subtitle",
        "vobsub", "dvdsub", "dvd_subtitle", "dvb_subtitle", "dvbsub"
    ]

    init(from decoder: Decoder) throws {
        guard let fields = try? decoder.container(keyedBy: CodingKeys.self),
              Self.integer(.streamType, in: fields) == 3, !fields.contains(.embeddedInVideo) else {
            track = nil
            serverID = nil
            selected = false
            canBurn = false
            burnedTrack = nil
            embeddedIdentity = nil
            serverRenderedFormat = nil
            return
        }
        selected = (try? fields.decode(Bool.self, forKey: .selected)) == true || Self.integer(.selected, in: fields) == 1
        serverID = Self.integer(.id, in: fields).flatMap { $0 > 0 ? $0 : nil }
        let key = try? fields.decode(String.self, forKey: .key)
        let codec = (try? fields.decode(String.self, forKey: .codec))?.lowercased()
        let format = TextSubtitleFormat(codec: codec)
            ?? TextSubtitleFormat(codec: try? fields.decode(String.self, forKey: .format))
        canBurn = key == nil && codec.map(Self.burnableCodecs.contains) == true
        serverRenderedFormat = switch (key, codec) {
        case (nil, "srt"), (nil, "subrip"): .subRip
        case (nil, "pgs"), (nil, "pgssub"), (nil, "hdmv_pgs_subtitle"): .pgs
        default: nil
        }
        let label = [CodingKeys.displayTitle, .title, .language, .languageCode].lazy.compactMap { name -> String? in
            guard let value = try? fields.decode(String.self, forKey: name)
                .trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
            if name == .languageCode { return Locale.current.localizedString(forLanguageCode: value) ?? value }
            return value
        }.first
        if key == nil, let codec, ["mov_text", "tx3g"].contains(codec) {
            let forced = (try? fields.decode(Bool.self, forKey: .forced)) == true || Self.integer(.forced, in: fields) == 1
                || PlaybackEpisodeTrackIdentity.namesForcedSubtitles(label)
            let languageTag = try? fields.decode(String.self, forKey: .languageTag)
            let languageCode = try? fields.decode(String.self, forKey: .languageCode)
            embeddedIdentity = [languageTag, languageCode].lazy.compactMap {
                PlaybackEpisodeTrackIdentity(language: $0, title: label, isForced: forced)
            }.first
        } else {
            embeddedIdentity = nil
        }
        if let key, let format, let id = Self.integer(.index, in: fields) ?? serverID, id >= 0 {
            track = PlaybackSubtitleTrack(id: id, title: label ?? "Subtitle \(id)", plexSource: PlexSubtitleSource(path: key, format: format))
        } else {
            track = nil
        }
        if canBurn, let serverID {
            burnedTrack = PlexBurnedSubtitleTrack(id: serverID, title: label ?? "Subtitle \(serverID)")
        } else {
            burnedTrack = nil
        }
    }

    static func preplayCaptions(partID: Int, partKey: String, streams: [PlexSubtitleStream]) -> PlexPreplayCaptions? {
        let choices = streams.compactMap { stream -> PlexPreplayCaptions.Choice? in
            guard let id = stream.serverID else { return nil }
            if let track = preplayTrack(id: id, streams: streams) { return .init(id: id, title: track.title) }
            return preplayEmbeddedChoice(id: id, partKey: partKey, streams: streams)
        }
        return choices.isEmpty ? nil : PlexPreplayCaptions(partID: partID, choices: choices)
    }

    static func preplayEmbeddedChoice(id: Int, partKey: String, streams: [PlexSubtitleStream]) -> PlexPreplayCaptions.Choice? {
        let matches = streams.filter { $0.serverID == id }
        guard id > 0, matches.count == 1, let stream = matches.first, let title = stream.burnedTrack?.title else { return nil }
        if let format = stream.serverRenderedFormat, PlexCatalog.isMatroskaPart(partKey) {
            return .init(id: id, title: title, rendering: .serverRendered(format))
        }
        guard PlexCatalog.supportsNativeTracks(in: partKey), let identity = stream.embeddedIdentity,
              streams.filter({ $0.embeddedIdentity?.language == identity.language && $0.embeddedIdentity?.isForced == identity.isForced }).count == 1 else {
            return nil
        }
        return .init(id: id, title: title, rendering: .nativeEmbedded(identity))
    }

    static func preplayTrack(id: Int, streams: [PlexSubtitleStream]) -> PlaybackSubtitleTrack? {
        let matches = streams.filter { $0.serverID == id }
        guard id > 0, matches.count == 1, let track = matches.first?.track,
              streams.filter({ $0.track?.id == track.id }).count == 1,
              let path = track.plexSource?.path, let address = URLComponents(string: path),
              address.host == nil, address.scheme == nil, address.query == nil, address.fragment == nil,
              address.path == "/library/streams/\(id)" ||
                   address.path == "/library/streams/\(id).\((address.path as NSString).pathExtension)",
              address.path.range(of: #"^/library/streams/[0-9]+(\.[a-zA-Z0-9]+)?$"#, options: .regularExpression) != nil else { return nil }
        return track
    }

    static func externalTracks(_ streams: [PlexSubtitleStream], baseURL: URL) -> [PlaybackSubtitleTrack] {
        var seen = Set<Int>()
        return streams.compactMap(\.track).filter { track in
            guard let source = track.plexSource, (try? source.url(base: baseURL)) != nil else { return false }
            return seen.insert(track.id).inserted
        }
    }

    private static func integer(_ key: CodingKeys, in fields: KeyedDecodingContainer<CodingKeys>) -> Int? {
        if let number = try? fields.decode(Int.self, forKey: key) { return number }
        return (try? fields.decode(String.self, forKey: key)).flatMap(Int.init)
    }
}

struct PlexSubtitleClient {
    let baseURL: URL
    let deviceID: String
    let token: String
    var transport: PlexStreamClient.Transport = MediaServer.sendRequest

    func load(_ source: PlexSubtitleSource, partOffset: Double) async throws -> PlaybackSubtitleCues {
        let url = try source.url(base: baseURL)
        var request = URLRequest(url: url, timeoutInterval: 20)
        PlexLinkClient.configure(&request, deviceID: deviceID, token: token)
        request.setValue("text/vtt, application/x-subrip, text/plain, */*", forHTTPHeaderField: "Accept")
        return try await PlaybackSubtitleCues.sidecar(transport(request), format: source.format, offset: partOffset)
    }
}
