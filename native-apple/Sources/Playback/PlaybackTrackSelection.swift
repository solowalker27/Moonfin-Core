import Foundation

enum PlaybackSubtitleChoice: Hashable, Sendable {
    case automatic, off, track(Int)

    var serverIndex: Int? {
        switch self {
        case .automatic: nil
        case .off: -1
        case .track(let index): index >= 0 ? index : nil
        }
    }

    var needsEncoding: Bool { (serverIndex ?? -1) >= 0 }
}

struct JellyfinMovieEmbeddedText: Hashable, Sendable {
    let index: Int
    let identity: PlaybackEpisodeTrackIdentity

    init?(_ track: PlaybackInformation.Track) {
        guard track.codec == "MOV_TEXT", let identity = Self.embeddedIdentity(track), !identity.isForced else { return nil }
        index = track.id
        self.identity = identity
    }

    func hasUniqueNativeIdentity(in tracks: [PlaybackInformation.Track]) -> Bool {
        // A unique AVKit language match cannot identify a source track if another embedded track shares that identity.
        let embedded = tracks.filter { $0.kind == .subtitle && $0.isExternal != true }
        let identities = embedded.compactMap { track in Self.embeddedIdentity(track).map { (track.id, $0) } }
        guard identities.count == embedded.count,
              embedded.first(where: { $0.id == index })?.deliveryMethod != "external" else { return false }
        let matching = identities.filter { $0.1.language == identity.language && $0.1.isForced == identity.isForced }
        return matching.map(\.0) == [index]
    }

    private static func embeddedIdentity(_ track: PlaybackInformation.Track) -> PlaybackEpisodeTrackIdentity? {
        // Jellyfin can propose extracting the same embedded stream when the video needs HLS.
        guard track.kind == .subtitle, track.isExternal == false else { return nil }
        let title = track.title ?? track.displayTitle
        let forced = track.isForced || PlaybackEpisodeTrackIdentity.namesForcedSubtitles(title)
        return PlaybackEpisodeTrackIdentity(language: track.language, title: title, isForced: forced)
    }
}

struct JellyfinMovieNativeAudio: Codable, Hashable, Sendable {
    let index: Int
    let identity: PlaybackEpisodeTrackIdentity
    let channels: Int

    init?(_ track: PlaybackInformation.Track) {
        guard track.kind == .audio, track.isExternal == false, track.codec == "AAC", track.profile == "LC",
              let channels = track.channels, (1...2).contains(channels),
              let identity = JellyfinSeriesAudioChoices.identity(of: track) else { return nil }
        index = track.id
        self.identity = identity
        self.channels = channels
    }

    func hasUniqueNativeLanguage(in tracks: [PlaybackInformation.Track]) -> Bool {
        let audio = tracks.filter { $0.kind == .audio }
        let identities = audio.compactMap { track in JellyfinSeriesAudioChoices.identity(of: track).map { (track.id, $0) } }
        guard identities.count == audio.count else { return false }
        return identities.filter { $0.1.language == identity.language }.map(\.0) == [index]
    }
}

struct PlaybackTrackSelection: Hashable, Sendable {
    enum EmbeddedJellyfinPGS: Hashable, Sendable {
        case off
        case track(PlaybackInformation.Track)
        case episode(PlaybackInformation.Track?)
    }

    private(set) var sourceID: String?
    var plexPartID: Int?
    var plexAudioChoice: PlexPreplayAudio.Choice?
    var plexMultipartFiles: [PlexPreplayFile] = []
    var plexEmbeddedSubtitle: PlexPreplayCaptions.Choice?
    var plexSidecarSubtitle: PlexPreplayCaptions.Choice?
    var audioIndex: Int?
    var subtitles = PlaybackSubtitleChoice.automatic
    var prefersNativeJellyfinSeriesSubtitle = false
    var prefersNativeJellyfinExternalPGS = false
    var prefersNativeJellyfinMovieSubtitleOff = false
    var embeddedJellyfinPGS: EmbeddedJellyfinPGS?
    var jellyfinExternalSubRip: PlaybackSubtitleTrack?
    var jellyfinMovieWebVTT: PlaybackSubtitleTrack?
    var jellyfinEpisodeExternalText: PlaybackSubtitleTrack?
    var jellyfinEpisodeExternalTextAudio: JellyfinMovieNativeAudio?
    var jellyfinMovieEmbeddedText: JellyfinMovieEmbeddedText?
    var jellyfinMovieNativeAudio: JellyfinMovieNativeAudio?
    #if os(iOS) || os(tvOS)
    var jellyfinEpisodeStepHLS: JellyfinEpisodeStepHLS?
    #endif
    #if os(iOS) || os(tvOS)
    var jellyfinAlternateMovieTracksParentID: String?
    #endif

    var isExplicit: Bool { (audioIndex ?? -1) >= 0 || subtitles.serverIndex != nil }
    var nativeJellyfinMovieSubRip: PlaybackSubtitleTrack? {
        guard let track = jellyfinExternalSubRip, track.isJellyfinExternalSubRip,
              subtitles == .track(track.id), audioIndex == nil || exactJellyfinMovieAudio != nil else { return nil }
        return track
    }

    var nativeJellyfinMovieWebVTT: PlaybackSubtitleTrack? {
        #if os(iOS)
        guard let track = jellyfinMovieWebVTT, track.isJellyfinExternalWebVTT,
              audioIndex == nil, subtitles == .track(track.id) else { return nil }
        return track
        #else
        return nil
        #endif
    }

    var nativeJellyfinMovieSidecar: PlaybackSubtitleTrack? {
        nativeJellyfinMovieSubRip ?? nativeJellyfinMovieWebVTT
    }

    var nativeJellyfinMovieEmbeddedText: JellyfinMovieEmbeddedText? {
        guard let track = jellyfinMovieEmbeddedText, subtitles == .track(track.index), audioIndex == nil || exactJellyfinMovieAudio != nil else { return nil }
        return track
    }

    var nativeJellyfinMovieAudio: JellyfinMovieNativeAudio? {
        guard subtitles == .automatic || (subtitles == .off && prefersNativeJellyfinMovieSubtitleOff)
                || nativeJellyfinMovieSubRip != nil || nativeJellyfinMovieEmbeddedText != nil else { return nil }
        return exactJellyfinMovieAudio
    }

    #if os(iOS) || os(tvOS)
    var hasNativeJellyfinMovieCaption: Bool {
        (subtitles == .off && prefersNativeJellyfinMovieSubtitleOff)
            || nativeJellyfinMovieSubRip != nil || nativeJellyfinMovieEmbeddedText != nil
    }

    func hasNativeAlternateJellyfinMovieTracks(parentID: String, sourceID: String?) -> Bool {
        guard let sourceID, sourceID == self.sourceID, sourceID.caseInsensitiveCompare(parentID) != .orderedSame,
              jellyfinAlternateMovieTracksParentID == parentID else { return false }
        return (audioIndex == nil && hasNativeJellyfinMovieCaption) || nativeJellyfinMovieAudio != nil
    }
    #endif

    private var exactJellyfinMovieAudio: JellyfinMovieNativeAudio? {
        guard let track = jellyfinMovieNativeAudio, audioIndex == track.index else { return nil }
        return track
    }

    mutating func changeSource(to id: String?) {
        let next = id?.isEmpty == false ? id : nil
        guard sourceID != next else { return }
        sourceID = next
        plexPartID = nil
        plexAudioChoice = nil
        plexMultipartFiles = []
        plexEmbeddedSubtitle = nil
        plexSidecarSubtitle = nil
        audioIndex = nil
        subtitles = .automatic
        prefersNativeJellyfinSeriesSubtitle = false
        prefersNativeJellyfinExternalPGS = false
        prefersNativeJellyfinMovieSubtitleOff = false
        embeddedJellyfinPGS = nil
        jellyfinExternalSubRip = nil
        jellyfinMovieWebVTT = nil
        jellyfinEpisodeExternalText = nil
        jellyfinEpisodeExternalTextAudio = nil
        jellyfinMovieEmbeddedText = nil
        jellyfinMovieNativeAudio = nil
        #if os(iOS) || os(tvOS)
        jellyfinEpisodeStepHLS = nil
        #endif
        #if os(iOS) || os(tvOS)
        jellyfinAlternateMovieTracksParentID = nil
        #endif
    }

    mutating func refreshAudioIndex(for id: String, before: [PlaybackInformation.Track], after: [PlaybackInformation.Track]) {
        guard sourceID == id, let audioIndex else { return }
        guard let previous = before.first(where: { $0.kind == .audio && $0.id == audioIndex }) else {
            self.audioIndex = nil
            return
        }
        func matches(_ track: PlaybackInformation.Track) -> Bool {
            track.kind == .audio && track.codec == previous.codec && track.language == previous.language
                && track.title == previous.title && track.displayTitle == previous.displayTitle
                && track.profile == previous.profile && track.channels == previous.channels
                && track.channelLayout == previous.channelLayout
        }
        // A server can prepend an external subtitle and renumber embedded tracks.
        let refreshed = after.filter(matches)
        self.audioIndex = before.filter(matches).count == 1 && refreshed.count == 1 ? refreshed.first?.id : nil
    }

    func validated(for id: String?, audio: [Int], subtitles subtitleIndices: [Int]) -> Self? {
        guard let id, sourceID == id else { return nil }
        var selection = self
        if let audioIndex, audioIndex < 0 || !audio.contains(audioIndex) {
            selection.audioIndex = nil
            selection.plexAudioChoice = nil
            selection.jellyfinMovieNativeAudio = nil
            selection.jellyfinEpisodeExternalText = nil
            selection.jellyfinEpisodeExternalTextAudio = nil
            #if os(iOS) || os(tvOS)
            selection.jellyfinAlternateMovieTracksParentID = nil
            #endif
        }
        if case .track(let index) = subtitles, index < 0 || !subtitleIndices.contains(index) {
            selection.subtitles = .automatic
            selection.prefersNativeJellyfinSeriesSubtitle = false
            selection.prefersNativeJellyfinExternalPGS = false
            selection.embeddedJellyfinPGS = nil
            selection.jellyfinMovieEmbeddedText = nil
            selection.jellyfinEpisodeExternalText = nil
            selection.jellyfinEpisodeExternalTextAudio = nil
        }
        if selection.plexEmbeddedSubtitle?.id != selection.subtitles.serverIndex { selection.plexEmbeddedSubtitle = nil }
        if selection.plexSidecarSubtitle?.id != selection.subtitles.serverIndex { selection.plexSidecarSubtitle = nil }
        return selection.isExplicit ? selection : nil
    }
}
