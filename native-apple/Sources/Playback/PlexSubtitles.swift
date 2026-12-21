import Foundation

struct PlexSubtitleSource: Hashable, Sendable {
    let path: String
    let format: TextSubtitleFormat

    func url(base: URL) throws -> URL {
        guard path.hasPrefix("/library/streams/") else { throw MediaServerError.invalidURL }
        return try PlexCatalog.url(base: base, path: path)
    }
}

struct ServerRenderedSubtitleTrack: Equatable, Identifiable, Sendable {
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
            case cappedSidecar
            case nativeEmbedded(PlaybackEpisodeTrackIdentity)
            case serverRendered(ServerFormat)
        }

        let id: Int
        let title: String
        var rendering: Rendering = .sidecar
        var verifiedSplitIdentity: PlaybackEpisodeTrackIdentity? = nil

        var isEmbedded: Bool {
            switch rendering {
            case .sidecar, .cappedSidecar: false
            case .nativeEmbedded, .serverRendered: true
            }
        }

        var requiresTranscoding: Bool {
            switch rendering {
            case .sidecar, .nativeEmbedded: false
            case .cappedSidecar, .serverRendered: true
            }
        }

        var embeddedIdentity: PlaybackEpisodeTrackIdentity? {
            guard case .nativeEmbedded(let identity) = rendering else { return nil }
            return identity
        }

        enum SplitEncoding: Equatable {
            case nativeEmbedded
            case subRipSidecar
            case cappedSubRipSidecar
            case serverRendered(ServerFormat)
        }

        var splitEncoding: SplitEncoding {
            switch rendering {
            case .nativeEmbedded: .nativeEmbedded
            case .sidecar: .subRipSidecar
            case .cappedSidecar: .cappedSubRipSidecar
            case .serverRendered(let format): .serverRendered(format)
            }
        }

        var splitIdentity: PlaybackEpisodeTrackIdentity? {
            switch rendering {
            case .nativeEmbedded(let identity): identity
            case .sidecar, .cappedSidecar, .serverRendered: verifiedSplitIdentity
            }
        }
    }

    let partID: Int
    let choices: [Choice]
    var files: [PlexPreplayFile] = []

    var offersOff: Bool { files.isEmpty || choices.contains { !$0.requiresTranscoding } }

    func offersOff(withStreamingBitrate bitrate: Int) -> Bool { offersOff || (!files.isEmpty && bitrate > 0) }

    func matchingSplitTrack(_ requested: Choice) -> Choice? {
        guard let identity = requested.splitIdentity else { return nil }
        let matches = choices.filter {
            $0.splitEncoding == requested.splitEncoding && $0.splitIdentity?.language == identity.language
                && $0.splitIdentity?.isForced == identity.isForced
        }
        return matches.count == 1 ? matches.first : nil
    }

    static func splitVersion(_ parts: [(PlexPreplayFile?, [PlexSubtitleStream])]) -> Self? {
        let resolved = parts.compactMap { (file, streams) -> (PlexPreplayFile, Self)? in
            guard let file, let captions = PlexSubtitleStream.preplayCaptions(partID: file.partID, partKey: file.key,
                                                                             streams: streams, forSplit: true) else { return nil }
            return (file, captions)
        }
        guard resolved.count > 1, resolved.count == parts.count,
              Set(resolved.map { $0.0.partID }).count == resolved.count, let first = resolved.first else { return nil }
        let common = first.1.choices.filter { choice in
            choice.splitIdentity != nil && resolved.allSatisfy { $0.1.matchingSplitTrack(choice) != nil }
        }
        return common.isEmpty ? nil : Self(partID: first.0.partID, choices: common, files: resolved.map { $0.0 })
    }
}

struct PlexSubtitleStream: Decodable {
    let track: PlaybackSubtitleTrack?
    let serverID: Int?
    var selected: Bool
    let canBurn: Bool
    let burnedTrack: ServerRenderedSubtitleTrack?
    private let trackIdentity: PlaybackEpisodeTrackIdentity?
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
            trackIdentity = nil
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
        let hasMatchableIdentity = key == nil
            ? ["mov_text", "tx3g"].contains(codec ?? "") || serverRenderedFormat != nil
            : format == .subrip
        if hasMatchableIdentity {
            let forced = (try? fields.decode(Bool.self, forKey: .forced)) == true || Self.integer(.forced, in: fields) == 1
                || PlaybackEpisodeTrackIdentity.namesForcedSubtitles(label)
            let languageTag = try? fields.decode(String.self, forKey: .languageTag)
            let languageCode = try? fields.decode(String.self, forKey: .languageCode)
            trackIdentity = [languageTag, languageCode].lazy.compactMap {
                PlaybackEpisodeTrackIdentity(language: $0, title: label, isForced: forced)
            }.first
        } else {
            trackIdentity = nil
        }
        if let key, let format, let id = Self.integer(.index, in: fields) ?? serverID, id >= 0 {
            track = PlaybackSubtitleTrack(id: id, title: label ?? "Subtitle \(id)",
                                          plexSource: PlexSubtitleSource(path: key, format: format), episodeIdentity: trackIdentity)
        } else {
            track = nil
        }
        if canBurn, let serverID {
            burnedTrack = ServerRenderedSubtitleTrack(id: serverID, title: label ?? "Subtitle \(serverID)")
        } else {
            burnedTrack = nil
        }
    }

    static func preplayCaptions(partID: Int, partKey: String, streams: [PlexSubtitleStream],
                                forSplit: Bool = false) -> PlexPreplayCaptions? {
        let choices = streams.compactMap { stream -> PlexPreplayCaptions.Choice? in
            guard let id = stream.serverID else { return nil }
            if let track = preplayTrack(id: id, streams: streams) {
                let splitSRT = forSplit && track.plexSource?.format == .subrip
                let requiresCap = splitSRT && PlexCatalog.isMatroskaPart(partKey)
                let matchesSplitSidecar = splitSRT && (requiresCap || PlexCatalog.supportsNativeTracks(in: partKey))
                return .init(id: id, title: track.title, rendering: requiresCap ? .cappedSidecar : .sidecar,
                             verifiedSplitIdentity: matchesSplitSidecar ? stream.trackIdentity : nil)
            }
            return preplayEmbeddedChoice(id: id, partKey: partKey, streams: streams, forSplit: forSplit)
        }
        return choices.isEmpty ? nil : PlexPreplayCaptions(partID: partID, choices: choices)
    }

    static func preplayEmbeddedChoice(id: Int, partKey: String, streams: [PlexSubtitleStream],
                                       forSplit: Bool = false) -> PlexPreplayCaptions.Choice? {
        let matches = streams.filter { $0.serverID == id }
        guard id > 0, matches.count == 1, let stream = matches.first, let title = stream.burnedTrack?.title else { return nil }
        if let format = stream.serverRenderedFormat {
            guard PlexCatalog.isMatroskaPart(partKey) else { return nil }
            return .init(id: id, title: title, rendering: .serverRendered(format),
                         verifiedSplitIdentity: forSplit ? stream.trackIdentity : nil)
        }
        guard PlexCatalog.supportsNativeTracks(in: partKey), let identity = stream.trackIdentity,
              streams.filter({ $0.canBurn && $0.serverRenderedFormat == nil && $0.trackIdentity?.language == identity.language
                  && $0.trackIdentity?.isForced == identity.isForced }).count == 1 else {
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

    static func matchingEpisodeEmbedded(_ identity: PlaybackEpisodeTrackIdentity, in part: PlexCatalog.Playable.Part)
        -> PlaybackEpisodeTrackIdentity? {
        matchingEpisodeEmbeddedStream(identity, in: part)?.trackIdentity
    }

    static func fullEmbeddedChoice(id: Int, in part: PlexCatalog.Playable.Part) -> PlexPreplayCaptions.Choice? {
        guard let choice = preplayEmbeddedChoice(id: id, partKey: part.key, streams: part.subtitles),
              choice.embeddedIdentity?.isForced == false else { return nil }
        return choice
    }

    static func matchingFullEmbeddedChoice(_ identity: PlaybackEpisodeTrackIdentity, in part: PlexCatalog.Playable.Part)
        -> PlexPreplayCaptions.Choice? {
        guard !identity.isForced, let id = matchingEpisodeEmbeddedStream(identity, in: part)?.serverID else { return nil }
        return fullEmbeddedChoice(id: id, in: part)
    }

    private static func matchingEpisodeEmbeddedStream(_ identity: PlaybackEpisodeTrackIdentity, in part: PlexCatalog.Playable.Part)
        -> PlexSubtitleStream? {
        guard PlexCatalog.supportsNativeTracks(in: part.key) else { return nil }
        let streams = part.subtitles
        let candidates = streams.compactMap { stream -> (id: Int, track: PlaybackEpisodeTrackIdentity)? in
            // A known embedded identity without a burn-only format represents local MOV_TEXT or TX3G.
            guard stream.canBurn, stream.serverRenderedFormat == nil, let id = stream.serverID,
                  let identity = stream.trackIdentity else { return nil }
            return (id, identity)
        }
        guard let id = identity.match(in: candidates), streams.filter({ $0.serverID == id }).count == 1 else { return nil }
        return streams.first { $0.serverID == id }
    }

    static func verifiedEpisodeSRT(id: Int, in streams: [PlexSubtitleStream]) -> PlaybackSubtitleTrack? {
        guard let track = preplayTrack(id: id, streams: streams), track.plexSource?.format == .subrip,
              track.episodeIdentity != nil else { return nil }
        return track
    }

    static func matchingEpisodeSRT(_ identity: PlaybackEpisodeTrackIdentity, in streams: [PlexSubtitleStream]) -> PlaybackSubtitleTrack? {
        let candidates = streams.indices.compactMap { index -> (id: Int, track: PlaybackEpisodeTrackIdentity)? in
            guard let track = streams[index].track, track.plexSource?.format == .subrip,
                  let identity = track.episodeIdentity else { return nil }
            return (index, identity)
        }
        guard let index = identity.match(in: candidates), let id = streams[index].serverID else { return nil }
        return verifiedEpisodeSRT(id: id, in: streams)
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

    static func loadVerifiedSidecarBytes(_ request: URLRequest) async throws -> Data {
        let (bytes, response) = try await MediaServer.stream(for: request, allowsRedirects: false)
        guard (200..<300).contains(response.statusCode) else { throw MediaServerError.http(response.statusCode) }
        return try await MediaServer.readBoundedBody(bytes, expectedLength: response.expectedContentLength,
                                                     limit: PlaybackSubtitleCues.maximumBytes,
                                                     oversizedError: PlaybackFailure(String(localized: "The subtitle text is too large.")))
    }
}
