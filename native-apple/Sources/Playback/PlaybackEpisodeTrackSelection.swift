import Foundation

struct PlaybackEpisodeTrackSelection: Equatable {
    enum Subtitle: Equatable {
        case off
        case track(PlaybackEpisodeTrackIdentity)
        case plexEmbedded(PlaybackEpisodeTrackIdentity)
        case jellyfinExternalPGS(PlaybackEpisodeTrackIdentity)
        case jellyfinEmbeddedPGS(PlaybackEpisodeTrackIdentity?)
    }

    var audio: PlaybackEpisodeTrackIdentity?
    var subtitle: Subtitle?

    var isEmpty: Bool { audio == nil && subtitle == nil }

    static func matchesCanonicalJellyfinDirectOffer(_ stream: PlaybackServer.Stream, itemID: String) -> Bool {
        // Jellyfin can negotiate the catalog's MP4 original as MOV for the native profile.
        stream.method == "DirectPlay" && !stream.usesServerEncoder
            && stream.sourceID?.caseInsensitiveCompare(itemID) == .orderedSame
            && ["MP4", "MOV"].contains(stream.information?.container ?? "")
    }
}

struct PlaybackEpisodeTrackIdentity: Codable, Hashable, Sendable {
    let language: String
    let title: String?
    let isForced: Bool

    init?(language: String?, title: String?, isForced: Bool = false) {
        guard let language = language?.trimmingCharacters(in: .whitespacesAndNewlines), !language.isEmpty else { return nil }
        let canonical = Locale.canonicalLanguageIdentifier(from: language)
        guard let code = Locale.Language(identifier: canonical).languageCode?.identifier.lowercased(),
              !["und", "mul", "mis", "zxx"].contains(code) else { return nil }
        self.language = code
        self.title = Self.normalizedTitle(title)
        self.isForced = isForced
    }

    static func normalizedTitle(_ title: String?) -> String? {
        title?.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
    }

    static func namesForcedSubtitles(_ title: String?) -> Bool {
        title?.range(of: #"(?<!non[\s-])\bforced\b"#, options: [.caseInsensitive, .regularExpression]) != nil
    }

    func match<ID>(in candidates: [(id: ID, track: Self)]) -> ID? {
        let sameKind = candidates.filter { $0.track.language == language && $0.track.isForced == isForced }
        if let title, !title.isEmpty {
            let sameTitle = sameKind.filter { $0.track.title == title }
            if !sameTitle.isEmpty { return sameTitle.count == 1 ? sameTitle.first?.id : nil }
        }
        return sameKind.count == 1 ? sameKind.first?.id : nil
    }
}

enum PrimarySeriesSubtitleAction {
    case off
    case external(Int)
    case embedded(NativeMediaTrack.ID)
}

struct JellyfinSeriesPrimarySubtitleChoices {
    static let storageKey = "tvJellyfinPrimarySubtitleChoiceBySeries"

    struct Scope: Codable, Hashable, Sendable {
        let serverURL: URL
        let viewerID: String
        let seriesID: String

        init?(session: ServerSession, seriesID: String) {
            guard session.kind == .jellyfin, !session.userID.isEmpty, !session.token.isEmpty, !seriesID.isEmpty else { return nil }
            serverURL = session.baseURL
            viewerID = session.userID
            self.seriesID = seriesID
        }
    }

    fileprivate enum TrackIdentity: Codable, Equatable {
        case tagged(PlaybackEpisodeTrackIdentity)
        case untagged(title: String, isForced: Bool)

        init?(_ track: PlaybackInformation.Track) {
            let title = track.title ?? track.displayTitle
            let isForced = track.isForced || PlaybackEpisodeTrackIdentity.namesForcedSubtitles(title)
            if let identity = PlaybackEpisodeTrackIdentity(language: track.language, title: title, isForced: isForced) {
                self = .tagged(identity)
            } else if let title = PlaybackEpisodeTrackIdentity.normalizedTitle(title), !title.isEmpty {
                self = .untagged(title: title, isForced: isForced)
            } else {
                return nil
            }
        }

        func match(in candidates: [(id: Int, identity: Self)]) -> Int? {
            switch self {
            case .tagged(let identity):
                return identity.match(in: candidates.compactMap { candidate in
                    guard case .tagged(let tagged) = candidate.identity else { return nil }
                    return (candidate.id, tagged)
                })
            case .untagged:
                let matching = candidates.filter { $0.identity == self }
                return matching.count == 1 ? matching.first?.id : nil
            }
        }
    }

    fileprivate enum Choice: Codable, Equatable {
        case off
        case track(TrackIdentity)
    }

    struct Startup {
        enum Selection: Equatable {
            case off
            case external(Int)
            case embedded(PlaybackEpisodeTrackIdentity)
        }

        struct Resolution {
            let selection: Selection
            let carriesChoice: Bool
            var directEpisodeText: PlaybackSubtitleTrack?
        }

        fileprivate enum VerifiedEpisodeStepExternalText {
            case off
            case track(PlaybackSubtitleTrack)
        }

        fileprivate let scope: Scope
        fileprivate let saved: Choice?
        fileprivate let carried: Choice?
        fileprivate var carriedExternalPGS: PlaybackEpisodeTrackIdentity? = nil
        fileprivate var verifiedEpisodeStepItemID: String?
        fileprivate var verifiedEpisodeStepEmbeddedText: JellyfinMovieEmbeddedText?
        fileprivate var verifiedEpisodeStepExternalText: VerifiedEpisodeStepExternalText?
        #if os(tvOS)
        fileprivate var verifiedEpisodeStepAmbiguousText: [JellyfinMovieEmbeddedText] = []
        #endif

        var isVerifiedEpisodeStep: Bool { verifiedEpisodeStepItemID != nil }
        var verifiesEpisodeStepEmbeddedText: Bool { verifiedEpisodeStepEmbeddedText != nil }

        func resolve(for request: PlaybackRequest, in stream: PlaybackServer.Stream) -> Resolution? {
            guard request.serverKind == .jellyfin, request.isEpisode, request.localURL == nil,
                  request.serverURL == scope.serverURL, request.userID == scope.viewerID,
                  request.episodeContext?.seriesID == scope.seriesID, !request.accessToken.isEmpty,
                  stream.method == "DirectPlay",
                  let sourceID = stream.sourceID, !sourceID.isEmpty,
                  request.mediaSourceID == nil || request.mediaSourceID?.caseInsensitiveCompare(sourceID) == .orderedSame
            else { return nil }

            if let item = verifiedEpisodeStepItemID {
                guard request.itemID == item,
                      PlaybackEpisodeTrackSelection.matchesCanonicalJellyfinDirectOffer(stream, itemID: item)
                else { return nil }
                if let externalText = verifiedEpisodeStepExternalText {
                    guard request.trackSelection?.subtitles.serverIndex == nil,
                          let origin = request.serverURL, PlaybackHTTP.sameOrigin(origin, stream.url) else { return nil }
                    if case .track(let track) = externalText, let choice = JellyfinDirectEpisodeText(track),
                       JellyfinEpisodeStepStartup.exactDirectText(
                        choice, in: stream.externalSubtitles, provider: stream.information?.subtitles ?? []
                       ) == track {
                        return Resolution(selection: .off, carriesChoice: false, directEpisodeText: track)
                    }
                    return Resolution(selection: .off, carriesChoice: false)
                }
                if let caption = verifiedEpisodeStepEmbeddedText {
                    guard request.trackSelection?.subtitles.serverIndex == nil,
                          JellyfinSeriesPrimarySubtitleChoices.exactEpisodeStepEmbeddedText(
                            caption.identity, in: stream.information?.subtitles ?? []
                          ) == caption else { return nil }
                    return Resolution(selection: .embedded(caption.identity), carriesChoice: true)
                }
                #if os(tvOS)
                if let ambiguous = verifiedEpisodeStepAmbiguousText.first {
                    guard request.trackSelection?.subtitles.serverIndex == nil,
                          JellyfinSeriesPrimarySubtitleChoices.ambiguousEpisodeStepEmbeddedText(
                            ambiguous.identity, in: stream.information?.subtitles ?? []
                          ) == verifiedEpisodeStepAmbiguousText else { return nil }
                    // Native Automatic can reuse the previously selected language and render an arbitrary duplicate.
                    return Resolution(selection: .off, carriesChoice: false)
                }
                #endif
            }
            if let requested = request.trackSelection?.subtitles.serverIndex {
                guard request.trackSelection?.prefersNativeJellyfinSeriesSubtitle == true,
                      carried == nil, let saved,
                      case .embedded(let identity) = selection(for: saved, in: stream),
                      JellyfinSeriesPrimarySubtitleChoices.matchingEmbeddedTrack(identity, in: stream.information?.subtitles ?? []) == requested
                else { return nil }
                return Resolution(selection: .embedded(identity), carriesChoice: false)
            }
            if let carriedExternalPGS {
                let sidecars = Set(stream.externalSubtitles.filter(\.isExternalPGSSidecar).map(\.id))
                let candidates = JellyfinSeriesPrimarySubtitleChoices.candidates(in: stream.information?.subtitles ?? [])
                    .compactMap { candidate -> (id: Int, track: PlaybackEpisodeTrackIdentity)? in
                        guard sidecars.contains(candidate.id), case .tagged(let identity) = candidate.identity else { return nil }
                        return (candidate.id, identity)
                    }
                return carriedExternalPGS.match(in: candidates).map {
                    Resolution(selection: .external($0), carriesChoice: true)
                }
            }
            if let carried, let selection = selection(for: carried, in: stream) {
                return Resolution(selection: selection, carriesChoice: true)
            }
            guard let saved, let selection = selection(for: saved, in: stream) else { return nil }
            return Resolution(selection: selection, carriesChoice: false)
        }

        private func selection(for choice: Choice, in stream: PlaybackServer.Stream) -> Selection? {
            switch choice {
            case .off:
                return .off
            case .track(let identity):
                let tracks = stream.information?.subtitles ?? []
                guard let id = identity.match(in: JellyfinSeriesPrimarySubtitleChoices.candidates(in: tracks)),
                      let track = tracks.first(where: { $0.id == id }) else { return nil }
                if track.isExternal == true || track.deliveryMethod == "external" {
                    guard stream.externalSubtitles.contains(where: { $0.id == id }) else { return nil }
                    return .external(id)
                }
                let title = track.title ?? track.displayTitle
                let forced = track.isForced || PlaybackEpisodeTrackIdentity.namesForcedSubtitles(title)
                return PlaybackEpisodeTrackIdentity(language: track.language, title: title, isForced: forced)
                    .map(Selection.embedded)
            }
        }
    }

    func startup(for scope: Scope) -> Startup? {
        saved[scope].map { Startup(scope: scope, saved: $0, carried: nil) }
    }

    static func episodeScope(from current: PlaybackRequest, to next: PlaybackRequest, viewer: ServerSession) -> Scope? {
        guard current.isEpisode, next.isEpisode, current.localURL == nil, next.localURL == nil,
              !current.isLive, !current.isAudio, !next.isLive, !next.isAudio,
              current.matchesServerSession(viewer), next.matchesServerSession(viewer), current.itemID != next.itemID,
              let seriesID = current.episodeContext?.seriesID, seriesID == next.episodeContext?.seriesID else { return nil }
        return Scope(session: viewer, seriesID: seriesID)
    }

    func episodeStartup(from current: PlaybackRequest, to next: PlaybackRequest, viewer: ServerSession,
                       carrying subtitle: PlaybackEpisodeTrackSelection.Subtitle?) -> Startup? {
        guard let scope = Self.episodeScope(from: current, to: next, viewer: viewer) else { return nil }
        if case .jellyfinExternalPGS(let identity) = subtitle {
            return Startup(scope: scope, saved: nil, carried: nil, carriedExternalPGS: identity)
        }
        let carried: Choice?
        switch subtitle {
        case .off: carried = .off
        case .track(let identity): carried = .track(.tagged(identity))
        default: carried = nil
        }
        let saved = saved[scope]
        guard carried != nil || saved != nil else { return nil }
        return Startup(scope: scope, saved: saved, carried: carried)
    }

    private var saved: [Scope: Choice]

    init(data: Data) {
        saved = (try? JSONDecoder().decode([Scope: Choice].self, from: data)) ?? [:]
    }

    var data: Data { (try? JSONEncoder().encode(saved)) ?? Data() }

    mutating func remember(_ selection: PlaybackSubtitleChoice, for scope: Scope, in tracks: [PlaybackInformation.Track]) -> Bool {
        let choice: Choice
        switch selection {
        case .automatic:
            return false
        case .off:
            choice = .off
        case .track(let id):
            let candidates = Self.candidates(in: tracks)
            guard let candidate = candidates.first(where: { $0.id == id }),
                  candidate.identity.match(in: candidates) == id else { return false }
            choice = .track(candidate.identity)
        }
        guard saved[scope] != choice else { return false }
        saved[scope] = choice
        return true
    }

    func restored(for scope: Scope, in tracks: [PlaybackInformation.Track]) -> PlaybackSubtitleChoice? {
        switch saved[scope] {
        case .off: return .off
        case .track(let identity): return identity.match(in: Self.candidates(in: tracks)).map(PlaybackSubtitleChoice.track)
        case nil: return nil
        }
    }

    static func exactEpisodeStepEmbeddedText(_ identity: PlaybackEpisodeTrackIdentity, in tracks: [PlaybackInformation.Track])
        -> JellyfinMovieEmbeddedText? {
        guard let id = matchingEmbeddedTrack(identity, in: tracks) else { return nil }
        let matching = tracks.filter { $0.id == id }
        guard matching.count == 1, let track = matching.first, let caption = JellyfinMovieEmbeddedText(track),
              caption.hasUniqueNativeIdentity(in: tracks) else { return nil }
        return caption
    }

    #if os(tvOS)
    fileprivate static func ambiguousEpisodeStepEmbeddedText(_ identity: PlaybackEpisodeTrackIdentity,
                                                              in tracks: [PlaybackInformation.Track]) -> [JellyfinMovieEmbeddedText] {
        let matches = tracks.compactMap { track -> JellyfinMovieEmbeddedText? in
            guard track.deliveryMethod != "external", let caption = JellyfinMovieEmbeddedText(track),
                  caption.identity.language == identity.language, caption.identity.isForced == identity.isForced
            else { return nil }
            return caption
        }
        guard matches.count > 1, Set(matches.map(\.index)).count == matches.count else { return [] }
        return matches.sorted { $0.index < $1.index }
    }
    #endif

    static func matchingEmbeddedTrack(_ identity: PlaybackEpisodeTrackIdentity, in tracks: [PlaybackInformation.Track]) -> Int? {
        let embedded = tracks.filter { $0.isExternal != true && $0.deliveryMethod != "external" }
        return identity.match(in: candidates(in: embedded).compactMap { candidate in
            guard case .tagged(let tagged) = candidate.identity else { return nil }
            return (candidate.id, tagged)
        })
    }

    static func embeddedPGSEpisodeSelection(subtitle: PlaybackEpisodeTrackIdentity?, audio: PlaybackEpisodeTrackIdentity?,
                                            episode: MediaItem, sourceID: String?) -> PlaybackTrackSelection? {
        let sources = episode.mediaSources ?? []
        let expectedSource = sourceID ?? episode.id
        let matches = sources.filter { $0.id.caseInsensitiveCompare(expectedSource) == .orderedSame }
        let source = matches.count == 1 ? matches.first : (sourceID == nil && sources.count == 1 ? sources.first : nil)
        guard let source, !source.id.isEmpty, source.container?.caseInsensitiveCompare("mkv") == .orderedSame,
              let information = source.mediaInformation else { return nil }

        let bitmaps = information.tracks.filter { $0.kind == .subtitle && $0.isExternal == false && $0.codec == "PGS" }
        let bitmapIDs = Set(bitmaps.map(\.id))
        let eligible = candidates(in: information.tracks).compactMap { entry -> (id: Int, track: PlaybackEpisodeTrackIdentity)? in
            guard bitmapIDs.contains(entry.id), case .tagged(let identity) = entry.identity else { return nil }
            return (entry.id, identity)
        }
        let bitmap = subtitle?.match(in: eligible).flatMap { id in bitmaps.first { $0.id == id } }
        var selection = PlaybackTrackSelection()
        selection.changeSource(to: source.id)
        selection.subtitles = .off
        selection.audioIndex = audio.flatMap { JellyfinSeriesAudioChoices.match($0, in: information.tracks)?.id }
        if !bitmaps.isEmpty { selection.embeddedJellyfinPGS = .episode(bitmap) }
        return selection
    }

    private static func candidates(in tracks: [PlaybackInformation.Track]) -> [(id: Int, identity: TrackIdentity)] {
        let byID = Dictionary(grouping: tracks.filter { $0.kind == .subtitle }, by: \.id)
        return tracks.compactMap { track in
            guard track.kind == .subtitle, byID[track.id]?.count == 1, let identity = TrackIdentity(track) else { return nil }
            return (track.id, identity)
        }
    }
}

struct JellyfinSeriesAudioChoices {
    static let storageKey = "tvJellyfinAudioChoiceBySeries"
    typealias Scope = JellyfinSeriesPrimarySubtitleChoices.Scope

    struct Startup: Hashable, Sendable {
        let scope: Scope
        let itemID: String
        let sourceID: String?
        fileprivate let identity: PlaybackEpisodeTrackIdentity
        fileprivate var verifiedEpisodeStepAudio: JellyfinMovieNativeAudio?

        var isVerifiedEpisodeStep: Bool { verifiedEpisodeStepAudio != nil }

        func resolve(for request: PlaybackRequest, in stream: PlaybackServer.Stream) -> PlaybackEpisodeTrackIdentity? {
            guard request.serverKind == .jellyfin, request.isEpisode, !request.isAudio, !request.isLive, request.localURL == nil,
                  request.serverURL == scope.serverURL, request.userID == scope.viewerID, !request.accessToken.isEmpty,
                  request.episodeContext?.seriesID == scope.seriesID, request.itemID == itemID,
                  request.trackSelection?.audioIndex == nil, stream.method == "DirectPlay",
                  let negotiatedSource = stream.sourceID, !negotiatedSource.isEmpty,
                  request.mediaSourceID?.lowercased() == sourceID?.lowercased(),
                  sourceID == nil || sourceID?.caseInsensitiveCompare(negotiatedSource) == .orderedSame,
                  let matched = JellyfinSeriesAudioChoices.match(identity, in: stream.information?.audio ?? [])
            else { return nil }
            if let verified = verifiedEpisodeStepAudio {
                guard PlaybackEpisodeTrackSelection.matchesCanonicalJellyfinDirectOffer(stream, itemID: itemID),
                      JellyfinMovieNativeAudio(matched) == verified,
                      verified.hasUniqueNativeLanguage(in: stream.information?.audio ?? []) else { return nil }
            }
            return JellyfinSeriesAudioChoices.identity(of: matched)
        }
    }

    private var saved: [Scope: PlaybackEpisodeTrackIdentity]

    init(data: Data) {
        saved = (try? JSONDecoder().decode([Scope: PlaybackEpisodeTrackIdentity].self, from: data)) ?? [:]
    }

    var data: Data { (try? JSONEncoder().encode(saved)) ?? Data() }

    mutating func remember(_ native: PlaybackEpisodeTrackIdentity, for scope: Scope, in tracks: [PlaybackInformation.Track]) -> Bool {
        guard let match = Self.match(native, in: tracks), let identity = Self.identity(of: match),
              saved[scope] != identity else { return false }
        saved[scope] = identity
        return true
    }

    func restored(for scope: Scope, in tracks: [PlaybackInformation.Track]) -> Int? {
        saved[scope].flatMap { Self.match($0, in: tracks)?.id }
    }

    func startup(for scope: Scope, itemID: String, sourceID: String) -> Startup? {
        guard !itemID.isEmpty, !sourceID.isEmpty, let identity = saved[scope] else { return nil }
        return Startup(scope: scope, itemID: itemID, sourceID: sourceID, identity: identity)
    }

    func episodeStartup(from current: PlaybackRequest, to next: PlaybackRequest, viewer: ServerSession) -> Startup? {
        guard let scope = JellyfinSeriesPrimarySubtitleChoices.episodeScope(from: current, to: next, viewer: viewer),
              !next.itemID.isEmpty, next.mediaSourceID?.isEmpty != true, let identity = saved[scope] else { return nil }
        return Startup(scope: scope, itemID: next.itemID, sourceID: next.mediaSourceID, identity: identity)
    }

    static func match(_ identity: PlaybackEpisodeTrackIdentity, in tracks: [PlaybackInformation.Track]) -> PlaybackInformation.Track? {
        let audio = tracks.filter { $0.kind == .audio }
        let candidates = audio.compactMap { track in Self.identity(of: track).map { (track.id, $0) } }
        guard let id = identity.match(in: candidates) else { return nil }
        let matched = audio.filter { $0.id == id }
        return matched.count == 1 ? matched.first : nil
    }

    #if os(iOS) || os(tvOS)
    static func hlsEpisodeSelection(_ identity: PlaybackEpisodeTrackIdentity, episode: MediaItem, sourceID: String?,
                                    externalSubRip: PlaybackEpisodeTrackIdentity? = nil) -> PlaybackTrackSelection? {
        let sources = episode.mediaSources ?? []
        let expectedID = sourceID ?? episode.id
        let matchingSources = sources.filter { $0.id.caseInsensitiveCompare(expectedID) == .orderedSame }
        let source = matchingSources.count == 1 ? matchingSources.first
            : (sourceID == nil && sources.count == 1 ? sources.first : nil)
        guard let source, !source.id.isEmpty, source.container?.caseInsensitiveCompare("mkv") == .orderedSame,
              let information = source.mediaInformation else { return nil }
        var selection = PlaybackTrackSelection()
        selection.changeSource(to: source.id)
        selection.audioIndex = match(identity, in: information.tracks)?.id
        selection.subtitles = .off
        if let externalSubRip {
            let candidates = source.subtitleStreams?.tracks.filter {
                $0.isJellyfinExternalSubRip && $0.episodeIdentity == externalSubRip
            } ?? []
            if candidates.count == 1, var sidecar = candidates.first,
               information.tracks.filter({ $0.kind == .subtitle && $0.id == sidecar.id }).count == 1 {
                sidecar.supportsSecondary = false
                selection.jellyfinExternalSubRip = sidecar
            }
        }
        return selection
    }
    #endif

    static func identity(of track: PlaybackInformation.Track) -> PlaybackEpisodeTrackIdentity? {
        PlaybackEpisodeTrackIdentity(language: track.language, title: track.title ?? track.displayTitle)
    }
}

#if os(iOS) || os(tvOS)
struct JellyfinEpisodeStepHLS: Hashable, Sendable {
    let audio: JellyfinMovieNativeAudio?
    var primaryEmbeddedPGS: PlaybackInformation.Track?
}

struct JellyfinDirectEpisodeText {
    let identity: PlaybackEpisodeTrackIdentity
    let format: TextSubtitleFormat

    init?(_ track: PlaybackSubtitleTrack) {
        guard let identity = track.episodeIdentity, !identity.isForced,
              let format = track.jellyfinEpisodeStartupTextFormat else { return nil }
        self.identity = identity
        self.format = format
    }
}

enum JellyfinEpisodeStepIntent {
    enum HLSPrimarySubtitle {
        case externalSubRip(PlaybackEpisodeTrackIdentity)
        case embeddedPGS(PlaybackEpisodeTrackIdentity)
    }

    case direct(PlaybackEpisodeTrackSelection, externalText: JellyfinDirectEpisodeText? = nil)
    case hls(audio: PlaybackEpisodeTrackIdentity?, primarySubtitle: HLSPrimarySubtitle? = nil)
}

struct JellyfinEpisodeStepStartup {
    let primarySubtitle: JellyfinSeriesPrimarySubtitleChoices.Startup?
    let audio: JellyfinSeriesAudioChoices.Startup?

    static func approve(_ selection: PlaybackEpisodeTrackSelection, from current: PlaybackRequest,
                        to next: PlaybackRequest, viewer: ServerSession,
                        externalText: JellyfinDirectEpisodeText? = nil) async -> Self? {
        guard !selection.isEmpty || externalText != nil, next.trackSelection?.isExplicit != true,
              let (scope, source) = await exactSuccessor(from: current, to: next, viewer: viewer),
              source.container?.caseInsensitiveCompare("mp4") == .orderedSame else { return nil }

        let primarySubtitle: JellyfinSeriesPrimarySubtitleChoices.Startup?
        switch selection.subtitle {
        case nil where externalText != nil:
            let track = externalText.flatMap {
                exactDirectText($0, in: source.subtitleStreams?.tracks ?? [],
                                  provider: source.mediaInformation?.tracks ?? [])
            }
            primarySubtitle = .init(scope: scope, saved: nil, carried: nil, verifiedEpisodeStepItemID: next.itemID,
                                    verifiedEpisodeStepExternalText: track.map { .track($0) } ?? .off)
        case .off:
            primarySubtitle = .init(scope: scope, saved: nil, carried: .off, verifiedEpisodeStepItemID: next.itemID)
        case .track(let identity):
            let tracks = source.mediaInformation?.tracks.filter { $0.kind == .subtitle } ?? []
            if let caption = JellyfinSeriesPrimarySubtitleChoices.exactEpisodeStepEmbeddedText(identity, in: tracks) {
                primarySubtitle = .init(scope: scope, saved: nil, carried: nil, verifiedEpisodeStepItemID: next.itemID,
                                        verifiedEpisodeStepEmbeddedText: caption)
            } else {
                #if os(tvOS)
                let ambiguous = JellyfinSeriesPrimarySubtitleChoices.ambiguousEpisodeStepEmbeddedText(identity, in: tracks)
                primarySubtitle = ambiguous.isEmpty ? nil
                    : .init(scope: scope, saved: nil, carried: nil, verifiedEpisodeStepItemID: next.itemID,
                            verifiedEpisodeStepAmbiguousText: ambiguous)
                #else
                primarySubtitle = nil
                #endif
            }
        default:
            primarySubtitle = nil
        }
        let audio: JellyfinSeriesAudioChoices.Startup?
        if let descriptor = exactAudio(selection.audio, in: source) {
            audio = .init(scope: scope, itemID: next.itemID, sourceID: next.mediaSourceID,
                          identity: descriptor.identity, verifiedEpisodeStepAudio: descriptor)
        } else {
            audio = nil
        }
        return primarySubtitle == nil && audio == nil ? nil : Self(primarySubtitle: primarySubtitle, audio: audio)
    }

    static func approveHLS(_ audio: PlaybackEpisodeTrackIdentity?, from current: PlaybackRequest,
                           to next: PlaybackRequest, viewer: ServerSession,
                           primarySubtitle: JellyfinEpisodeStepIntent.HLSPrimarySubtitle? = nil) async -> PlaybackTrackSelection? {
        guard current.maxStreamingBitrate == nil, next.maxStreamingBitrate == nil,
              next.trackSelection?.audioIndex == nil, next.trackSelection?.subtitles.needsEncoding != true,
              let (_, source) = await exactSuccessor(from: current, to: next, viewer: viewer),
              source.container?.caseInsensitiveCompare("mkv") == .orderedSame,
              source.mediaInformation?.tracks.filter({ $0.kind == .video }).map(\.codec) == ["MPEG4"] else { return nil }
        let descriptor = exactAudio(audio, in: source)
        var selection = PlaybackTrackSelection()
        selection.changeSource(to: source.id)
        selection.audioIndex = descriptor?.index
        selection.subtitles = .off
        selection.jellyfinEpisodeStepHLS = JellyfinEpisodeStepHLS(audio: descriptor)
        let tracks = source.mediaInformation?.tracks ?? []
        switch primarySubtitle {
        case .externalSubRip(let identity):
            if let streams = source.subtitleStreams {
                selection.jellyfinExternalSubRip = exactHLSPrimarySubRip(identity, in: streams.tracks, provider: tracks)
            }
        case .embeddedPGS(let identity):
            selection.jellyfinEpisodeStepHLS?.primaryEmbeddedPGS = exactHLSPrimaryPGS(identity, in: tracks)
        case nil:
            break
        }
        return selection
    }

    static func embeddedPGSIdentity(_ track: PlaybackInformation.Track) -> PlaybackEpisodeTrackIdentity? {
        guard track.kind == .subtitle, track.codec == "PGS", track.isExternal == false else { return nil }
        let title = track.title ?? track.displayTitle
        return PlaybackEpisodeTrackIdentity(language: track.language, title: title,
                                            isForced: track.isForced || PlaybackEpisodeTrackIdentity.namesForcedSubtitles(title))
    }

    static func exactHLSPrimaryPGS(_ identity: PlaybackEpisodeTrackIdentity, in tracks: [PlaybackInformation.Track])
        -> PlaybackInformation.Track? {
        guard !identity.isForced else { return nil }
        let matches = tracks.filter {
            guard let candidate = embeddedPGSIdentity($0) else { return false }
            return candidate.language == identity.language && candidate.isForced == identity.isForced
        }
        guard matches.count == 1, let match = matches.first, embeddedPGSIdentity(match) == identity,
              tracks.filter({ $0.kind == .subtitle && $0.id == match.id }).count == 1 else { return nil }
        return match
    }

    static func exactDirectText(_ choice: JellyfinDirectEpisodeText, in tracks: [PlaybackSubtitleTrack],
                                provider: [PlaybackInformation.Track]) -> PlaybackSubtitleTrack? {
        let matches = tracks.filter {
            $0.jellyfinEpisodeStartupTextFormat == choice.format && $0.episodeIdentity?.language == choice.identity.language
                && $0.episodeIdentity?.isForced == choice.identity.isForced
        }
        guard matches.count == 1, let track = matches.first, track.episodeIdentity == choice.identity else { return nil }
        let rows = provider.filter { $0.id == track.id }
        guard rows.count == 1, let row = rows.first, row.kind == .subtitle, row.isExternal == true,
              TextSubtitleFormat(codec: row.codec) == choice.format else { return nil }
        return track
    }

    static func exactHLSPrimarySubRip(_ identity: PlaybackEpisodeTrackIdentity, in tracks: [PlaybackSubtitleTrack],
                                      provider: [PlaybackInformation.Track]) -> PlaybackSubtitleTrack? {
        guard !identity.isForced else { return nil }
        let matches = tracks.filter {
            $0.isJellyfinExternalSubRip && $0.episodeIdentity?.language == identity.language
                && $0.episodeIdentity?.isForced == identity.isForced
        }
        guard matches.count == 1, var caption = matches.first, caption.episodeIdentity == identity else { return nil }
        let source = provider.filter { $0.kind == .subtitle && $0.id == caption.id }
        guard source.count == 1, source.first?.isExternal == true else { return nil }
        caption.supportsSecondary = false
        return caption
    }

    private static func exactAudio(_ identity: PlaybackEpisodeTrackIdentity?, in source: MediaItem.Source)
        -> JellyfinMovieNativeAudio? {
        guard let identity, let tracks = source.mediaInformation?.tracks,
              let track = JellyfinSeriesAudioChoices.match(identity, in: tracks),
              let descriptor = JellyfinMovieNativeAudio(track), descriptor.hasUniqueNativeLanguage(in: tracks) else { return nil }
        return descriptor
    }

    private static func exactSuccessor(from current: PlaybackRequest, to next: PlaybackRequest, viewer: ServerSession) async
        -> (JellyfinSeriesPrimarySubtitleChoices.Scope, MediaItem.Source)? {
        guard let scope = JellyfinSeriesPrimarySubtitleChoices.episodeScope(from: current, to: next, viewer: viewer),
              next.mediaSourceID == nil || next.mediaSourceID?.caseInsensitiveCompare(next.itemID) == .orderedSame,
              let request = try? MediaServer(session: viewer).request(
                path: ["Users", viewer.userID, "Items", next.itemID],
                query: [URLQueryItem(name: "Fields", value: "MediaSources")]
              ),
              let (bytes, response) = try? await MediaServer.stream(for: request, allowsRedirects: false),
              response.statusCode == 200, response.url == request.url, !Task.isCancelled,
              let data = try? await MediaServer.readBoundedBody(bytes, expectedLength: response.expectedContentLength,
                                                               limit: 2 * 1_048_576, oversizedError: MediaServerError.invalidResponse),
              let episode = try? JSONDecoder().decode(MediaItem.self, from: data), !Task.isCancelled,
              episode.id == next.itemID, episode.type == "Episode", episode.seriesID == scope.seriesID,
              let sources = episode.mediaSources, sources.count == 1, let source = sources.first,
              source.id.caseInsensitiveCompare(next.itemID) == .orderedSame else { return nil }
        return (scope, source)
    }
}
#endif
