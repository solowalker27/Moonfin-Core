import Foundation

struct PlaybackRequest: Identifiable {
    let title: String
    let itemID: String
    let serverURL: URL?
    let userID: String
    let authorization: String
    let accessToken: String
    let usesJellyfinEDL: Bool
    var resumeTicks: Int64 = 0
    var mediaSourceID: String? = nil
    var runtimeTicks: Int64? = nil
    var localURL: URL? = nil
    var isAudio = false
    var isLive = false
    var isEpisode = false
    var deviceID: String? = nil
    var maxStreamingBitrate: Int? = nil
    var supportsMediaSegments = false
    var serverKind: ServerKind? = nil
    var offlineSubtitles: [PlaybackSubtitleTrack] = []
    var offlineChapters: [PlaybackChapter] = []
    var isAudiobook = false
    var accountID: String?
    var audiobookArtworkURL: URL?
    #if os(iOS)
    var iPhoneCastPeople: [MediaItem.Person]?
    var iPhoneEpisodeAllowsHLSAudio = false
    var iPhoneAlbumArtworkURL: URL?
    var iPhoneAlbumTrackArtist: String?
    var downloadedJellyfinSecondarySubtitles: DownloadedJellyfinSecondarySubtitles?
    var jellyfinOfflineMarkers: JellyfinOfflineMarkers?
    #endif
    #if os(iOS) || os(tvOS)
    var catalogFavorite: Bool?
    var isMovie = false
    #endif
    #if os(tvOS)
    var castPeople: [MediaItem.Person]? = nil
    var musicArtist: String?
    var musicAlbum: String?
    #endif
    var jellyfinSeriesPrimarySubtitleStartup: JellyfinSeriesPrimarySubtitleChoices.Startup?
    var jellyfinSeriesAudioStartup: JellyfinSeriesAudioChoices.Startup?

    var unpauseRewind: PlaybackRewindInterval = .disabled
    var cinemaPreroll: CinemaPreroll? = nil
    var trackSelection: PlaybackTrackSelection? = nil
    var episodeContext: PlaybackEpisodeContext? = nil
    var nextUpArtworkURL: URL? = nil
    var plexDirectEpisodeFile: PlexDirectEpisodeFile? = nil
    var requiredPlexNextUpFile: PlexDirectEpisodeFile? = nil
    var plexSplitEpisode: PlexSplitEpisode? = nil
    var requiredPlexCappedSplitEpisode: PlexSplitEpisode? = nil
    var requiredPlexDirectSplitEpisode: PlexSplitEpisode? = nil
    var requiredPlexNextUpAudio: PlaybackEpisodeTrackIdentity? = nil
    var requiredPlexNextUpSubtitleOff = false
    var requiredPlexNextUpSidecar: PlaybackEpisodeTrackIdentity?
    var requiredPlexNextUpEmbedded: PlaybackEpisodeTrackIdentity?
    var pauseDescription: PlaybackPauseDescription?
    var activeRecording: JellyfinActiveRecording?
    var recordingPlaybackReturn: LiveTVRecordingPlaybackReturn? = nil
    #if MOONFIN_AETHER_COMPATIBILITY
    var downloadedMatroskaPlayback: DownloadedMatroskaPlayback? = nil
    #endif

    var id: String { (serverURL?.absoluteString ?? "") + "#" + itemID }

    var savedPlacesKey: ReaderBookmarkKey? {
        guard let accountID, !accountID.isEmpty, !itemID.isEmpty else { return nil }
        return ReaderBookmarkKey(accountID: accountID, itemID: itemID)
    }
}

extension PlaybackRequest {
    var nativeJellyfinEpisodeExternalText: (subtitle: PlaybackSubtitleTrack, audio: JellyfinMovieNativeAudio?)? {
        #if os(iOS)
        guard serverKind == .jellyfin, isEpisode, !isMovie, !isAudio, !isLive, serverURL != nil,
              localURL == nil, activeRecording == nil, cinemaPreroll == nil, jellyfinSeriesAudioStartup == nil,
              episodeContext?.seriesID.isEmpty == false, !itemID.isEmpty, !userID.isEmpty,
              accountID?.isEmpty == false, !accessToken.isEmpty, !authorization.isEmpty, let selection = trackSelection,
              selection.audioIndex == selection.jellyfinEpisodeExternalTextAudio?.index,
              let sourceID = selection.sourceID, sourceID == mediaSourceID,
              sourceID.caseInsensitiveCompare(itemID) == .orderedSame,
              let track = selection.jellyfinEpisodeExternalText, track.jellyfinEpisodeStartupTextFormat != nil,
              selection.subtitles == .track(track.id) else { return nil }
        return (track, selection.jellyfinEpisodeExternalTextAudio)
        #else
        return nil
        #endif
    }

    func matchesServerSession(_ session: ServerSession) -> Bool {
        serverKind == session.kind && serverURL == session.baseURL && accountID == session.accountID
            && userID == session.userID && deviceID == session.deviceID
            && accessToken == session.token && authorization == session.authorization
    }

    var supportsTimedNextUpPreview: Bool {
        #if os(iOS)
        serverURL != nil && localURL == nil && !isAudio && !isLive && cinemaPreroll == nil
            && (serverKind == .jellyfin || serverKind == .emby)
        #else
        serverURL != nil && localURL == nil && !isAudio && !isLive && cinemaPreroll == nil && serverKind == .jellyfin
        #endif
    }

    func replacingLiveChannel(with channel: LiveTVItem, session: ServerSession, allowsCurrentChannel: Bool = false) -> PlaybackRequest? {
        guard isLive, !isAudio, localURL == nil, session.kind != .plex, !session.token.isEmpty,
              accountID == session.accountID, serverURL == session.baseURL, serverKind == session.kind,
              userID == session.userID, deviceID == session.deviceID, accessToken == session.token,
              authorization == session.authorization, !channel.id.isEmpty,
              allowsCurrentChannel || channel.id != itemID else { return nil }
        return PlaybackRequest(title: channel.name, itemID: channel.id, serverURL: session.baseURL,
                               userID: session.userID, authorization: session.authorization, accessToken: session.token,
                               usesJellyfinEDL: false, isLive: true, deviceID: session.deviceID,
                               maxStreamingBitrate: maxStreamingBitrate, serverKind: session.kind, accountID: session.accountID)
    }
}
