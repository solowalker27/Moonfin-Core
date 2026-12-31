import AVKit
import SwiftUI

struct PlaybackTitleFavorite {
    struct State: Equatable {
        let isFavorite: Bool
        let isUpdating: Bool
        #if os(tvOS)
        var hasFailed = false
        #endif
    }

    let state: State
    let select: (Bool) -> Void
}

struct PlaybackCast {
    let people: [MediaItem.Person]
    let catalog: CatalogModel
    let isCurrent: () -> Bool
    let openPerson: (MediaItem.Person) -> Bool
}

struct IPhonePlaybackCast {
    enum Title {
        case movie(MediaItem)
        case episode(PlaybackEpisodeBrowserRequest?)
    }

    let title: Title
    let credits: [MediaItem.Person]?
    let catalog: CatalogModel
    let owner: ServerSession
    let isCurrent: () -> Bool
}

struct NativePlayerView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.kidsModePolicy) private var kidsModePolicy
    @Environment(Accounts.self) private var accounts: Accounts?
    @AppStorage(JellyfinSeriesPrimarySubtitleChoices.storageKey) private var primarySeriesSubtitleChoices = Data()
    @AppStorage(JellyfinSeriesAudioChoices.storageKey) private var seriesAudioChoices = Data()
    @AppStorage(CaptionAppearance.storageKey) private var captionAppearanceData = Data()
    @AppStorage(SecondarySubtitleAppearance.storageKey) private var legacySecondarySubtitleAppearance = Data()
    @AppStorage(CaptionProfiles.alternateKey) private var hdrCaptionAppearanceData = Data()
    @AppStorage(CaptionProfiles.separateHDRKey) private var separatesHDRCaptionAppearance = false
    #if os(iOS)
    @AppStorage(JellyfinIPhoneCaptionProfiles.storageKey) private var jellyfinIPhoneCaptionProfiles = Data()
    @AppStorage(IPhonePlayerButtonPreferences.storageKey) private var iPhonePlayerButtonsData = Data()
    @AppStorage(JellyfinSecondaryCaptionColors.iPhoneStorageKey) private var jellyfinIPhoneSecondaryCaptionColors = Data()
    @AppStorage(JellyfinSecondaryCaptionSizes.iPhoneStorageKey) private var jellyfinIPhoneSecondaryCaptionSizes = Data()
    @AppStorage(JellyfinSecondaryCaptionSpacing.iPhoneStorageKey) private var jellyfinIPhoneSecondaryCaptionSpacing = Data()
    #endif
    @AppStorage("audiobookDefaultSpeed") private var audiobookDefaultSpeed = 1.0
    @AppStorage(PlaybackMarkerCountdownStyle.storageKey) private var markerCountdownStyle = PlaybackMarkerCountdownStyle.defaultValue
    @AppStorage(PlaybackMarkerAutoHide.storageKey) private var markerAutoHide = PlaybackMarkerAutoHide.defaultValue
    private var playbackSkips = PlaybackSkipPreferences()
    @State private var session: NativePlayerSession
    @State private var showsNavigation = false
    @State private var showsPlaybackInformation = false
    #if os(iOS)
    @State private var phoneCastPresentation: PhoneCastPresentation?
    @State private var presentedPrimaryTextAppearance: IPhonePrimaryTextAppearanceTarget?
    @State private var pausedForPhoneCastPerson = false
    @State private var resolvedPhoneCastCredits: [MediaItem.Person] = []
    #endif
    #if os(tvOS)
    @AppStorage(TVPlayerButtons.hiddenStorageKey) private var hiddenTVPlayerButtons = ""
    @AppStorage(TVClickpadSeekMode.storageKey) private var clickpadSeekMode = TVClickpadSeekMode.always
    @AppStorage(JellyfinTVCaptionPreferences.storageKey) private var jellyfinTVCaptionPreferences = Data()
    @AppStorage(JellyfinSecondaryCaptionColors.tvStorageKey) private var jellyfinTVSecondaryCaptionColors = Data()
    @AppStorage(JellyfinSecondaryCaptionSizes.tvStorageKey) private var jellyfinTVSecondaryCaptionSizes = Data()
    @AppStorage(JellyfinSecondaryCaptionSpacing.tvStorageKey) private var jellyfinTVSecondaryCaptionSpacing = Data()
    @State private var fullTVTimelinePreview: CGImage?
    @State private var tvVideoFitOverride: PlaybackVideoFit?
    @State private var showsTVPrimaryCaptionPositionPreview = false
    @State private var showsTVStreamingQuality = false
    @State private var isTVCastFocused = false
    @State private var isOpeningTVCastPerson = false
    @State private var defersTVCastClose = false
    @State private var tvCastStopRefused = false
    @State private var showsTVLiveTimeShift = false
    @State private var showsAudiobookSleepReplacement = false
    @State private var isApplyingTVStreamingQuality = false
    @State private var tvStreamingQualityError: String?
    #endif
    @State private var approvedSubtitleSearch: ApprovedSubtitleSearch?
    @State private var subtitleDownload: RemoteSubtitleDownloadTarget?
    @State private var activeSubtitleDelayTrack: SubtitleDelayPanel.Track?
    @State private var showsAudiobookControls = false
    #if os(iOS) || os(tvOS)
    private struct AlbumGroupPresentation: Identifiable {
        let id = UUID()
        let actions: SyncPlayAlbumActions
    }

    @State private var albumGroupPresentation: AlbumGroupPresentation?
    #endif
    @State private var showsLiveChannels = false
    @State private var showsLiveGuide = false
    @State private var pendingLiveChannel: LiveTVItem?
    @State private var channelSwitch: Task<Void, Never>?
    @State private var preparesGuideRecording = false
    @State private var defersGuideRecordingTeardown = false
    @State private var guideLiveChannelRetired = false
    @State private var channelError: String?
    @AppStorage(PlaybackVideoFitPreferences.storageKey) private var videoFitData = Data()
    #if os(iOS)
    @AppStorage(PlaybackPauseDescriptionPreferences.storageKey) private var pauseDescriptionData = Data()
    @AppStorage(PlaybackControlsLockPreferences.storageKey) private var controlsLockData = Data()
    @AppStorage(IPhonePlaybackBrightnessPreferences.storageKey) private var brightnessSwipeData = Data()
    @AppStorage(IPhoneBrightnessIndicatorSide.storageKey) private var brightnessIndicatorSide = IPhoneBrightnessIndicatorSide.swipeSide
    @AppStorage(VideoPlaybackTimePreferences.storageKey) private var videoTimelineData = Data()
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
    @FocusState private var playerKeyboardFocused: Bool
    @State private var keyboardFocusRequest = UUID()
    @Environment(\.scenePhase) private var playbackScenePhase
    @State private var liveOnNow: PlaybackInformationView.LiveScope.Snapshot?
    @State private var actionChrome = PlaybackChromeVisibility()
    @State private var controlsLock = PlaybackControlsLock()
    @State private var landscapeLock = PlaybackLandscapeLock()
    @State private var transportStatus = AVPlayer.TimeControlStatus.paused
    @State private var isTransportDragging = false
    @State private var fullStoryboardFrame: VideoTimelineFullStoryboardFrame?
    @State private var compactStoryboardFrame: VideoTimelineCompactStoryboardFrame?
    @State private var hasTappedVideoSurface = false
    @State private var usesPausedDescriptionTransport = false
    @State private var nativeVideoReady = false
    @State private var pictureSkipFeedback: PictureSkipFeedback?
    @State private var pictureSpeedItem: AVPlayerItem?
    @State private var pictureBrightness = IPhonePlaybackBrightness()
    @State private var isSeekingFromPicture = false
    @State private var googleCastSelection: GoogleCastCoordinator.Selection?
    @State private var castingSelection: GoogleCastCoordinator.Selection?
    @State private var opensRecordingsAfterGuide = false
    @State private var dismissedIPhoneMarker: PlaybackServer.Segment?
    @State private var expiredIPhoneMarkerOffer: IPhoneMarkerAutoHideOffer?
    #elseif os(tvOS)
    @State private var isTVExternalSubtitlesFocused = false
    @State private var dismissedTVMarker: PlaybackServer.Segment?
    @State private var handledTVMarkerRemote = false
    @FocusState private var tvMarkerFocused: Bool
    @FocusState private var tvAlbumTransportFocus: PlaybackQueue.AdjacentDirection?
    @FocusState private var tvAlbumLyricsFocused: Bool
    @FocusState private var tvAlbumPlaylistFocused: Bool
    @State private var restoredTVAlbumTransportFocus: UUID?
    @State private var liveChannelFavorite = LiveTVChannelFavoriteCoordinator()
    private var tvSecondarySubtitlePreferences = TVSecondarySubtitlePreferences()
    #endif
    @State private var earlyCreditsPlayerItem: AVPlayerItem?
    @State private var cinemaSkipHidden = false
    @State private var cinemaSkipReveal = UUID()
    @State private var cinemaAdvance: Task<Void, Never>?
    let onFinish: (PlaybackFinishReport?) -> Void
    let onNextUpPreview: ((PlaybackNextUpPreview) -> Void)?
    let isPresentingNextUp: Bool
    private let allowsCreditsNextUp: Bool
    private let dismissedNextUpPreview: Bool
    let onReplay: (() -> Void)?
    let onClose: (() -> Void)?
    let onDismissPlaybackPrompt: (() -> Bool)?
    private let onCreditsSkipped: (() -> Void)?
    let syncPlay: SyncPlayPlayback?
    let watchParty: MoonbaseWatchPartyPlayer?
    private var activeSyncPlay: SyncPlayPlayback? {
        guard let syncPlay, !syncPlay.isDetached else { return nil }
        return syncPlay
    }
    private var synchronized: Bool { activeSyncPlay != nil || watchParty != nil }
    private var canUseAudiobookControls: Bool { !synchronized && session.offersAudiobookControls }
    private var showsAudioNowPlaying: Bool {
        guard !synchronized, !session.request.isLive else { return false }
        #if os(iOS)
        return session.request.isAudio
        #else
        return canUseAudiobookControls
        #endif
    }
    private var offersIPhoneExactMusicControls: Bool {
        #if os(iOS)
        UIDevice.current.userInterfaceIdiom == .phone && !synchronized && session.offersChapterlessAlbumTransport
            && castReceiver == nil && !session.player.isExternalPlaybackActive
        #else
        false
        #endif
    }

    private var iPhoneAlbumTrackControls: AudioNowPlayingView.AlbumTrackControls? {
        guard offersIPhoneExactMusicControls, let albumTransport else { return nil }
        return .init(isPending: albumTransport.isPending) { direction in albumTransport.step(direction, session) }
    }

    private var iPhoneMusicRepeat: Binding<PlaybackQueue.AlbumRepeatMode>? {
        offersIPhoneExactMusicControls ? albumRepeat : nil
    }

    private var allowsReplayAfterCompletion: Bool {
        guard !blocksQueueReplay else { return false }
        return holdsTrackAfterSleep || ((!session.finishedExactTVAlbumEncoder || allowsFinishedTVEncodedAlbumReplay)
            && (!session.finishedExactJellyfinMusicDirectPlay || (albumRepeat?.wrappedValue ?? .off) == .off))
    }

    private var usesNativeAudiobookChapterList: Bool {
        #if os(tvOS)
        let request = session.request
        return canUseAudiobookControls && request.isAudiobook && request.serverKind == .jellyfin
            && request.serverURL != nil && request.localURL == nil && !request.isLive
        #else
        false
        #endif
    }

    private var usesNativeMusicLyrics: Bool {
        #if os(tvOS)
        let request = session.request
        return request.isAudio && !request.isAudiobook && request.serverKind == .jellyfin
            && request.serverURL != nil && request.localURL == nil && !request.isLive && !synchronized
        #else
        false
        #endif
    }

    #if os(tvOS)
    private var usesTVSyncPlayMusicControls: Bool {
        activeSyncPlay?.isMusic == true && session.request.serverKind == .jellyfin
    }

    private var showsJellyfinMusicNowPlaying: Bool {
        let request = session.request
        return request.isAudio && request.serverKind == .jellyfin && request.serverURL != nil && request.localURL == nil
            && !request.isLive && !synchronized && !showsAudioNowPlaying
            && !session.isLoading && !session.isFinished && session.prompt == nil
    }

    private var jellyfinMusicNowPlaying: some View {
        VStack(spacing: 12) {
            AudioPlaybackCover(request: session.request, size: 360, usesBookPlaceholder: false)
            if let artist = session.request.musicArtist {
                Text(verbatim: artist)
                    .font(.headline)
                    .accessibilityIdentifier("playback.music.artist")
            }
            if let album = session.request.musicAlbum {
                Text(verbatim: album)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("playback.music.album")
            }
        }
        .lineLimit(1)
        .frame(maxWidth: 760)
        .padding(.bottom, 90)
        .allowsHitTesting(false)
    }

    private func albumTrackFavoriteButton(_ favorite: PlaybackTitleFavorite) -> some View {
        let isFavorite = favorite.state.isFavorite
        return Button {
            guard !favorite.state.isUpdating else { return }
            favorite.select(isFavorite)
        } label: {
            Label(isFavorite ? "Remove from Favorites" : "Add to Favorites",
                  systemImage: isFavorite ? "heart.fill" : "heart")
                .labelStyle(.iconOnly)
        }
        .buttonStyle(.glass)
        .accessibilityIdentifier("playback.music.favorite")
        .overlay(alignment: .topTrailing) {
            if favorite.state.isUpdating {
                ProgressView()
                    .controlSize(.small)
                    .accessibilityHidden(true)
                    .allowsHitTesting(false)
            }
        }
        .overlay(alignment: .bottomLeading) {
            if favorite.state.hasFailed {
                Text("Could Not Update Favorites")
                    .font(.callout)
                    .fixedSize()
                    .offset(y: 56)
                    .accessibilityIdentifier("playback.music.favorite.error")
                    .allowsHitTesting(false)
            }
        }
    }

    private func albumTrackPlaylistButton(_ action: @escaping () -> Void) -> some View {
        Button("Add to Playlist", systemImage: "music.note.list", action: action)
            .labelStyle(.iconOnly)
            .buttonStyle(.glass)
            .accessibilityIdentifier("playback.music.playlist")
            .focused($tvAlbumPlaylistFocused)
            .task(id: albumBrowsing?.scope.playlistReturnPlaybackID) {
                guard let albumBrowsing, let playbackID = albumBrowsingPlaybackID,
                      albumBrowsing.scope.playlistReturnPlaybackID == playbackID,
                      albumBrowsing.scope.player === session, albumBrowsing.authorizes() else { return }
                await Task.yield()
                guard !Task.isCancelled, albumBrowsing.scope.playlistReturnPlaybackID == playbackID,
                      albumBrowsing.scope.player === session, albumBrowsing.authorizes() else { return }
                tvAlbumPlaylistFocused = true
                albumBrowsing.scope.playlistReturnPlaybackID = nil
            }
    }

    private var canShowTVAlbumTransport: Bool {
        albumTransport != nil && showsJellyfinMusicNowPlaying && session.offersTVAlbumTransport
    }

    private func tvAlbumTransportButton(_ direction: PlaybackQueue.AdjacentDirection, _ transport: AlbumTransport) -> some View {
        let previous = direction == .previous
        let label: LocalizedStringKey = session.navigation.chapters.isEmpty
            ? (previous ? "Previous Track" : "Next Track")
            : (previous ? "Previous" : "Next")
        return Button(label, systemImage: previous ? "backward.end.fill" : "forward.end.fill") {
            transport.step(direction, session)
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.glass)
        .focused($tvAlbumTransportFocus, equals: direction)
        .accessibilityIdentifier(previous ? "playback.music.previous" : "playback.music.next")
    }

    private var canOpenTVAlbumGroup: Bool {
        syncPlayAlbumActions?.isQueueLoaded == true && showsJellyfinMusicNowPlaying && session.isReadyForSyncPlay
    }

    private func openTVAlbumGroup() {
        guard canOpenTVAlbumGroup, let syncPlayAlbumActions, syncPlayAlbumActions.coordinator.group == nil,
              albumGroupPresentation == nil else { return }
        albumGroupPresentation = AlbumGroupPresentation(actions: syncPlayAlbumActions)
    }
    #endif
    private struct ApprovedSubtitleSearch {
        let target: RemoteSubtitleDownloadTarget
        var initialLanguage = "eng"
    }

    private func approveSubtitleSearch(for target: RemoteSubtitleDownloadTarget) async -> ApprovedSubtitleSearch? {
        guard let client = session.remoteSubtitleClient(for: target) else { return nil }
        #if os(tvOS)
        if session.request.serverKind == .jellyfin {
            guard let viewer = try? await client.approveJellyfinSearch(),
                  let language = session.remoteSubtitleSearchLanguage(for: target, preferred: viewer.primarySubtitleLanguage) else {
                return nil
            }
            return .init(target: target, initialLanguage: language)
        }
        #endif
        guard (try? await client.hasPermission()) == true else { return nil }
        return .init(target: target)
    }

    private var subtitleSource: RemoteSubtitleDownloadTarget? {
        guard !synchronized, !kidsModePolicy.enabled else { return nil }
        return session.remoteSubtitleTarget
    }
    private var canDownloadSubtitles: Bool {
        guard let subtitleSource else { return false }
        return approvedSubtitleSearch?.target == subtitleSource
    }
    private var offeredSecondarySubtitles: [PlaybackSubtitleTrack] {
        #if os(tvOS)
        if isStandaloneJellyfinVideo { return tvSecondarySubtitlePreferences.tracks(for: session) }
        #elseif os(iOS)
        if let settings = session.iPhoneSecondarySubtitleSettings {
            return SecondarySubtitleRules.offeredTracks(session.secondarySubtitleTracks, primary: session.selectedExternalSubtitle,
                                                        secondary: session.selectedSecondaryExternalSubtitle,
                                                        enabled: settings.enabled, preferredLanguage: settings.language)
        }
        #endif
        return session.secondarySubtitleTracks
    }
    private var showsLiveTimeShiftButton: Bool {
        #if os(tvOS)
        if usesTVLiveTimelineTransport { return false }
        #endif
        return !synchronized && session.liveTVTimeShift != nil
    }

    private var hasCompatibilityPlayback: Bool {
        #if MOONFIN_AETHER_COMPATIBILITY
        return session.compatibilityPlayback != nil
        #else
        return false
        #endif
    }

    private var usesPictureInPictureSurface: Bool {
        #if os(iOS)
        if hasCompatibilityPlayback { return false }
        return NativePictureInPictureSurface.isEligible(isAudio: session.request.isAudio, synchronized: synchronized)
        #else
        return false
        #endif
    }

    #if os(iOS)
    private var allowsAutomaticPictureInPicture: Bool {
        let request = session.request
        return UIDevice.current.userInterfaceIdiom == .phone && request.serverKind == .jellyfin
            && request.localURL == nil && !request.isLive && request.cinemaPreroll == nil
            && nativeVideoReady && !session.isLoading && !session.isFinished && session.prompt == nil
            && !showsPlaybackInformation && !showsNavigation && !showsSubtitleAdjustmentPanel && !isPresentingNextUp
            && phoneCastPresentation == nil
            && castReceiver == nil && !session.player.isExternalPlaybackActive
    }
    #endif

    private var usesAVKitVideoActions: Bool {
        #if os(iOS)
        // The ready standalone iPhone player can dismiss its enclosing full-screen presentation.
        UIDevice.current.userInterfaceIdiom == .phone && usesPictureInPictureSurface && nativeVideoReady
            && session.player.allowsExternalPlayback && castReceiver == nil
            && !session.request.isLive && session.request.cinemaPreroll == nil && !isPresentingNextUp
            && !session.isLoading && !session.isFinished && session.prompt == nil
            && !(usesPausedDescriptionTransport && showsPlayerActions)
            && !(controlsLock.ownsTransport && showsPlayerActions)
            && session.liveRecoveryAttempt == nil && channelSwitch == nil
            && session.subtitleError == nil && session.audioTrackError == nil
            && session.streamingQualityError == nil && !showsSubtitleAdjustmentPanel
            && !VideoPlaybackTimePreferences(data: videoTimelineData).layout(for: session.request.accountID).isEnabled
        #else
        false
        #endif
    }

    let remoteSignal: RemotePlaybackSignal?
    let liveTVSession: ServerSession?
    let authorizesLiveChannelSelection: () -> Bool
    let onLiveChannelSelected: ((PlaybackRequest) -> Void)?
    private let onOpenGuideRecordings: (() -> Void)?
    private let prepareGuideRecording: ((LiveTVItem, Int64) -> LiveTVGuideRecordingPlayback?)?
    @Environment(RemotePlaybackVolumeControl.self) private var remoteVolume: RemotePlaybackVolumeControl?
    let allowsKeyboardInput: Bool
    let hasNextAudioItem: Bool
    let canAdvanceAudiobookFile: Bool
    let canEndAudiobookFile: Bool
    let isPlaylistQueue: Bool
    let isCollectionQueue: Bool
    let requiresCollectionAudioQueueStop: Bool
    let audiobookFileStopRejected: Bool
    typealias QueueSelectionStop = @MainActor () async -> Bool
    typealias PlaylistStep = (@escaping QueueSelectionStop) -> Void

    struct TVVideoSteps {
        let next: PlaylistStep?
        let previous: PlaylistStep?
        let isAtEnd: () -> Bool
    }

    typealias EpisodeStepRetirement = @MainActor () async -> NativePlayerSession.JellyfinQueueRetirement
    typealias EpisodeStep = (JellyfinEpisodeStepIntent, Bool, @escaping EpisodeStepRetirement) -> Void

    struct EpisodeVideoSteps {
        let usesDownloadedOriginal: Bool
        let next: EpisodeStep?
        let previous: EpisodeStep?
        let isCurrent: () -> Bool
        let isAtEnd: () -> Bool
    }

    let onShowQueue: ((QueueSelectionStop?) -> Void)?
    let episodeVideoSteps: EpisodeVideoSteps?
    let tvPlaylistSteps: TVVideoSteps?
    let titleFavorite: PlaybackTitleFavorite?
    let iPhonePlaybackCast: IPhonePlaybackCast?
    let tvPlaybackCast: PlaybackCast?
    let onShowEpisodes: ((PlaybackEpisodeStop) -> Void)?
    let onAdvanceAudiobookFile: ((@escaping QueueSelectionStop) -> Void)?
    let onQueueStep: ((PlaybackKeyboardAction) -> Bool)?
    let reserveCinemaSkip: (() -> Bool)?
    let syncPlayAlbumActions: SyncPlayAlbumActions?
    let albumBrowsing: AlbumBrowsingPlaybackActions?
    let albumBrowsingPlaybackID: UUID?
    let onOpenMusicLyrics: (() -> Void)?
    let onAddPlayingAudioToPlaylist: (() -> Void)?
    let albumShuffle: Binding<Bool>?
    let albumRepeat: Binding<PlaybackQueue.AlbumRepeatMode>?
    let albumSleepTimer: Binding<MusicSleepTimer.Option>?
    let holdsTrackAfterSleep: Bool
    let allowsFinishedTVEncodedAlbumReplay: Bool
    let blocksQueueReplay: Bool
    let albumTransport: AlbumTransport?

    struct AlbumTransport {
        struct FocusRequest {
            let id = UUID()
            let playbackID: UUID
            let direction: PlaybackQueue.AdjacentDirection
        }

        let focus: FocusRequest?
        let isPending: Bool
        let step: (PlaybackQueue.AdjacentDirection, NativePlayerSession) -> Void
    }

    init(
        request: PlaybackRequest,
        onFinish: @escaping (PlaybackFinishReport?) -> Void = { _ in },
        onNextUpPreview: ((PlaybackNextUpPreview) -> Void)? = nil,
        canCarryJellyfinNextUpTracks: @escaping () -> Bool = { false },
        canUseDownloadedJellyfinNextUp: @escaping () -> Bool = { false },
        authorizesJellyfinSecondaryChoice: @escaping () -> Bool = { false },
        isPresentingNextUp: Bool = false,
        allowsCreditsNextUp: Bool = false,
        dismissedNextUpPreview: Bool = false,
        onPosition: ((Int64) -> Void)? = nil,
        onReplay: (() -> Void)? = nil,
        onActivity: (() -> Void)? = nil,
        onClose: (() -> Void)? = nil,
        onDismissPlaybackPrompt: (() -> Bool)? = nil,
        onCreditsSkipped: (() -> Void)? = nil,
        syncPlay: SyncPlayPlayback? = nil,
        watchParty: MoonbaseWatchPartyPlayer? = nil,
        remoteSignal: RemotePlaybackSignal? = nil,
        liveTVSession: ServerSession? = nil,
        authorizesLiveChannelSelection: @escaping () -> Bool = { false },
        onLiveChannelSelected: ((PlaybackRequest) -> Void)? = nil,
        onOpenGuideRecordings: (() -> Void)? = nil,
        prepareGuideRecording: ((LiveTVItem, Int64) -> LiveTVGuideRecordingPlayback?)? = nil,
        allowsKeyboardInput: Bool = true,
        hasNextAudioItem: Bool = false,
        canAdvanceAudiobookFile: Bool = false,
        canEndAudiobookFile: Bool = false,
        isPlaylistQueue: Bool = false,
        isCollectionQueue: Bool = false,
        requiresCollectionAudioQueueStop: Bool = false,
        audiobookFileStopRejected: Bool = false,
        onShowQueue: ((QueueSelectionStop?) -> Void)? = nil,
        tvPlaylistSteps: TVVideoSteps? = nil,
        episodeVideoSteps: EpisodeVideoSteps? = nil,
        titleFavorite: PlaybackTitleFavorite? = nil,
        iPhonePlaybackCast: IPhonePlaybackCast? = nil,
        tvPlaybackCast: PlaybackCast? = nil,
        onShowEpisodes: ((PlaybackEpisodeStop) -> Void)? = nil,
        onAdvanceAudiobookFile: ((@escaping QueueSelectionStop) -> Void)? = nil,
        onQueueStep: ((PlaybackKeyboardAction) -> Bool)? = nil,
        episodeTrackSelection: PlaybackEpisodeTrackSelection? = nil,
        reserveCinemaSkip: (() -> Bool)? = nil,
        syncPlayAlbumActions: SyncPlayAlbumActions? = nil,
        albumBrowsing: AlbumBrowsingPlaybackActions? = nil,
        albumBrowsingPlaybackID: UUID? = nil,
        onOpenMusicLyrics: (() -> Void)? = nil,
        onAddPlayingAudioToPlaylist: (() -> Void)? = nil,
        albumShuffle: Binding<Bool>? = nil,
        albumRepeat: Binding<PlaybackQueue.AlbumRepeatMode>? = nil,
        albumSleepTimer: Binding<MusicSleepTimer.Option>? = nil,
        holdsTrackAfterSleep: Bool = false,
        allowsFinishedTVEncodedAlbumReplay: Bool = false,
        blocksQueueReplay: Bool = false,
        requiresExactTVAlbumRadioStop: @escaping () -> Bool = { false },
        albumTransport: AlbumTransport? = nil
    ) {
        #if os(tvOS)
        let secondarySubtitleDefaults: UserDefaults? = syncPlay == nil && watchParty == nil ? .standard : nil
        #elseif os(iOS)
        let secondarySubtitleDefaults: UserDefaults? = UIDevice.current.userInterfaceIdiom == .phone
            && request.serverKind == .jellyfin && (request.isEpisode || request.isMovie)
            && syncPlay == nil && watchParty == nil ? .standard : nil
        #else
        let secondarySubtitleDefaults: UserDefaults? = nil
        #endif
        _session = State(initialValue: NativePlayerSession(
            request: request, onPosition: onPosition, onActivity: onActivity, onCreditsSkipped: onCreditsSkipped,
            startsPaused: syncPlay != nil || watchParty != nil,
            observesNextUp: onNextUpPreview != nil && syncPlay == nil && watchParty == nil,
            canCarryJellyfinNextUpTracks: canCarryJellyfinNextUpTracks,
            canUseDownloadedJellyfinNextUp: canUseDownloadedJellyfinNextUp,
            episodeTrackSelection: episodeTrackSelection, secondarySubtitleDefaults: secondarySubtitleDefaults,
            authorizesJellyfinSecondaryChoice: authorizesJellyfinSecondaryChoice,
            authorizesTVAlbumChapterRead: {
                #if os(tvOS)
                guard let albumBrowsing else { return false }
                return request.matchesServerSession(albumBrowsing.scope.owner)
                    && albumBrowsing.authorizes() && albumBrowsing.allowsAlbumTransport()
                #else
                false
                #endif
            }, requiresExactTVAlbumRadioStop: requiresExactTVAlbumRadioStop
        ))
        self.onFinish = onFinish
        self.onNextUpPreview = onNextUpPreview
        self.isPresentingNextUp = isPresentingNextUp
        self.allowsCreditsNextUp = allowsCreditsNextUp
        self.dismissedNextUpPreview = dismissedNextUpPreview
        self.onReplay = onReplay
        self.onClose = onClose
        self.onDismissPlaybackPrompt = onDismissPlaybackPrompt
        self.onCreditsSkipped = onCreditsSkipped
        self.syncPlay = syncPlay
        self.watchParty = watchParty
        self.remoteSignal = remoteSignal
        self.liveTVSession = liveTVSession
        self.authorizesLiveChannelSelection = authorizesLiveChannelSelection
        self.onLiveChannelSelected = onLiveChannelSelected
        self.onOpenGuideRecordings = onOpenGuideRecordings
        self.prepareGuideRecording = prepareGuideRecording
        self.allowsKeyboardInput = allowsKeyboardInput
        self.hasNextAudioItem = hasNextAudioItem
        self.canAdvanceAudiobookFile = canAdvanceAudiobookFile
        self.canEndAudiobookFile = canEndAudiobookFile
        self.isPlaylistQueue = isPlaylistQueue
        self.isCollectionQueue = isCollectionQueue
        self.requiresCollectionAudioQueueStop = requiresCollectionAudioQueueStop
        self.audiobookFileStopRejected = audiobookFileStopRejected
        self.onShowQueue = onShowQueue
        self.tvPlaylistSteps = tvPlaylistSteps
        self.episodeVideoSteps = episodeVideoSteps
        self.titleFavorite = titleFavorite
        self.iPhonePlaybackCast = iPhonePlaybackCast
        self.tvPlaybackCast = tvPlaybackCast
        self.onShowEpisodes = onShowEpisodes
        self.onAdvanceAudiobookFile = onAdvanceAudiobookFile
        self.onQueueStep = onQueueStep
        self.reserveCinemaSkip = reserveCinemaSkip
        self.syncPlayAlbumActions = syncPlayAlbumActions
        self.albumBrowsing = albumBrowsing
        self.albumBrowsingPlaybackID = albumBrowsingPlaybackID
        self.onOpenMusicLyrics = onOpenMusicLyrics
        self.onAddPlayingAudioToPlaylist = onAddPlayingAudioToPlaylist
        self.albumShuffle = albumShuffle
        self.albumRepeat = albumRepeat
        self.albumSleepTimer = albumSleepTimer
        self.holdsTrackAfterSleep = holdsTrackAfterSleep
        self.allowsFinishedTVEncodedAlbumReplay = allowsFinishedTVEncodedAlbumReplay
        self.blocksQueueReplay = blocksQueueReplay
        self.albumTransport = albumTransport
    }

    private var primaryCaptionAppearance: CaptionAppearance {
        let profiles = legacyCaptionProfiles
        let isHDR = session.playbackInformation?.usesHDRCaptionProfile == true
        #if os(tvOS)
        return JellyfinTVCaptionPreferences(data: jellyfinTVCaptionPreferences).appearance(from: profiles, isHDR: isHDR,
                                                                               accountID: jellyfinTVCaptionAccountID)
        #elseif os(iOS)
        if let accountID = jellyfinIPhoneCaptionAccountID {
            return JellyfinIPhoneCaptionProfiles(data: jellyfinIPhoneCaptionProfiles)
                .appearance(for: accountID, isHDR: isHDR, legacy: profiles)
        }
        return profiles.appearance(isHDR: isHDR)
        #endif
    }

    private var legacyCaptionProfiles: CaptionProfiles {
        CaptionProfiles(standard: captionAppearanceData, alternate: hdrCaptionAppearanceData,
                        separateHDR: separatesHDRCaptionAppearance)
    }

    private var iPhoneJellyfinHLSAudio: JellyfinHLSAudioMenu? {
        #if os(iOS)
        guard iPhonePlayerButtonsViewer != nil, usesPictureInPictureSurface, nativeVideoReady,
              !synchronized, !hasCompatibilityPlayback, castReceiver == nil,
              !session.player.isExternalPlaybackActive else { return nil }
        return session.jellyfinHLSAudioMenu
        #else
        return nil
        #endif
    }

    #if os(iOS)
    private var iPhonePlayerButtonsViewer: ServerSession? {
        let request = session.request
        guard UIDevice.current.userInterfaceIdiom == .phone, let viewer = accounts?.active, viewer.kind == .jellyfin,
              !viewer.token.isEmpty, request.matchesServerSession(viewer), request.localURL == nil,
              !request.isLive, !request.isAudio, request.cinemaPreroll == nil, request.activeRecording == nil else { return nil }
        return viewer
    }

    private func showsIPhonePlayerButton(_ button: IPhonePlayerButtonPreferences.Button) -> Bool {
        guard let viewer = iPhonePlayerButtonsViewer else { return true }
        return IPhonePlayerButtonPreferences(data: iPhonePlayerButtonsData).isShown(button, for: viewer.accountID)
    }

    private var canLockPlaybackLandscape: Bool {
        iPhonePlayerButtonsViewer != nil && usesPictureInPictureSurface && !hasCompatibilityPlayback && castReceiver == nil
    }

    private var landscapeLockButton: some View {
        let title = landscapeLock.isLocked ? LocalizedStringKey("Allow Rotation") : LocalizedStringKey("Lock Landscape")
        return Button {
            revealPlayerActions()
            landscapeLock.toggle()
        } label: {
            Label(title, systemImage: landscapeLock.isLocked ? "lock.rotation" : "rotate.right")
                .labelStyle(.iconOnly)
                .frame(width: 44, height: 44)
                .glassEffect(.regular.interactive(), in: .circle)
                .contentShape(.interaction, Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("playback.orientation.lock")
    }

    private var jellyfinIPhoneCaptionAccountID: String? {
        let request = session.request
        guard UIDevice.current.userInterfaceIdiom == .phone, let active = accounts?.active, active.kind == .jellyfin,
              !active.token.isEmpty, request.matchesServerSession(active), request.localURL == nil,
              !request.isLive, !request.isAudio else { return nil }
        return active.accountID
    }

    private var iPhoneCaptionTextEffects: CaptionTextEffects? {
        guard let accountID = jellyfinIPhoneCaptionAccountID, session.request.cinemaPreroll == nil,
              session.request.activeRecording == nil, !synchronized, !hasCompatibilityPlayback,
              castReceiver == nil, !session.player.isExternalPlaybackActive else { return nil }
        let profiles = JellyfinIPhoneCaptionProfiles(data: jellyfinIPhoneCaptionProfiles)
        return profiles.textEffects(for: accountID) ?? (primaryCaptionAppearance.paletteOutline == nil ? nil : CaptionTextEffects())
    }

    private struct IPhonePrimaryTextAppearanceTarget: Equatable {
        let caption: NativePlayerSession.IPhonePrimaryTextCaptionTarget
        let accountID: String
        let revision: UUID
        let isHDR: Bool
        let separatesHDR: Bool
    }

    private var iPhonePrimaryTextAppearanceTarget: IPhonePrimaryTextAppearanceTarget? {
        guard !synchronized, !hasCompatibilityPlayback, castReceiver == nil, !session.player.isExternalPlaybackActive,
              let accounts, let accountID = jellyfinIPhoneCaptionAccountID,
              let caption = session.iPhonePrimaryTextCaptionTarget, let information = session.playbackInformation else { return nil }
        let profiles = JellyfinIPhoneCaptionProfiles(data: jellyfinIPhoneCaptionProfiles)
        return IPhonePrimaryTextAppearanceTarget(caption: caption, accountID: accountID, revision: accounts.activeProfileRevision,
            isHDR: information.usesHDRCaptionProfile, separatesHDR: profiles.separatesHDR(for: accountID, legacy: legacyCaptionProfiles))
    }

    private func editIPhonePrimaryTextAppearance(_ edit: JellyfinIPhoneCaptionProfiles.LiveEdit,
                                                 target: IPhonePrimaryTextAppearanceTarget) {
        guard iPhonePrimaryTextAppearanceTarget == target else { return }
        var profiles = JellyfinIPhoneCaptionProfiles(data: jellyfinIPhoneCaptionProfiles)
        profiles.applyLiveEdit(edit, for: target.accountID, isHDR: target.isHDR, legacy: legacyCaptionProfiles)
        jellyfinIPhoneCaptionProfiles = profiles.data
    }

    private var iPhoneSecondaryCaptionColor: JellyfinSecondaryCaptionColors.Choice? {
        guard let accountID = jellyfinIPhoneCaptionAccountID else { return nil }
        // An unedited viewer keeps the renderer's legacy foreground until choosing a named fill.
        return JellyfinSecondaryCaptionColors(data: jellyfinIPhoneSecondaryCaptionColors).savedChoice(for: accountID)
    }

    private var iPhoneSecondaryCaptionSizeAdjustment: Double? {
        guard let accountID = jellyfinIPhoneCaptionAccountID else { return nil }
        return JellyfinSecondaryCaptionSizes(data: jellyfinIPhoneSecondaryCaptionSizes).adjustment(for: accountID)
    }

    private var iPhoneSecondaryCaptionSpacing: Double? {
        guard let accountID = jellyfinIPhoneCaptionAccountID else { return nil }
        return JellyfinSecondaryCaptionSpacing(data: jellyfinIPhoneSecondaryCaptionSpacing).offset(
            for: accountID, legacy: SecondarySubtitleAppearance(data: legacySecondarySubtitleAppearance).separation
        )
    }
    private func iPhoneSubtitleOverlay(minimumIndependentInset: CGFloat = 0) -> NativeSubtitleOverlay {
        NativeSubtitleOverlay(session: session, primaryAppearance: primaryCaptionAppearance, videoGravity: captionVideoGravity,
                              secondaryColor: iPhoneSecondaryCaptionColor, secondarySizeAdjustment: iPhoneSecondaryCaptionSizeAdjustment,
                              secondarySpacing: iPhoneSecondaryCaptionSpacing,
                              usesJellyfinIPhoneTextLayout: jellyfinIPhoneCaptionAccountID != nil,
                              textEffects: iPhoneCaptionTextEffects, minimumIndependentSubtitleInset: minimumIndependentInset)
    }
    #endif

    private var iPhonePrimaryTextAppearanceAction: (() -> Void)? {
        #if os(iOS)
        guard let target = iPhonePrimaryTextAppearanceTarget else { return nil }
        return {
            guard iPhonePrimaryTextAppearanceTarget == target else { return }
            activeSubtitleDelayTrack = nil
            presentedPrimaryTextAppearance = target
        }
        #else
        nil
        #endif
    }

    private var iPhoneSecondaryCaptionColorBinding: Binding<JellyfinSecondaryCaptionColors.Choice>? {
        #if os(iOS)
        guard let accountID = jellyfinIPhoneCaptionAccountID else { return nil }
        return Binding(get: {
            JellyfinSecondaryCaptionColors(data: jellyfinIPhoneSecondaryCaptionColors).choice(
                for: accountID, legacy: SecondarySubtitleAppearance(data: legacySecondarySubtitleAppearance).foreground
            )
        }, set: { choice in
            guard jellyfinIPhoneCaptionAccountID == accountID else { return }
            var colors = JellyfinSecondaryCaptionColors(data: jellyfinIPhoneSecondaryCaptionColors)
            colors.set(choice, for: accountID)
            jellyfinIPhoneSecondaryCaptionColors = colors.data
        })
        #else
        return nil
        #endif
    }

    private var iPhoneSecondaryCaptionSizeBinding: Binding<Double>? {
        #if os(iOS)
        guard let accountID = jellyfinIPhoneCaptionAccountID else { return nil }
        return Binding(get: {
            iPhoneSecondaryCaptionSizeAdjustment ?? JellyfinSecondaryCaptionSizes.legacyAdjustment(
                absolute: SecondarySubtitleAppearance(data: legacySecondarySubtitleAppearance).textSize,
                primary: primaryCaptionAppearance.renderedTextSize
            )
        }, set: { adjustment in
            guard jellyfinIPhoneCaptionAccountID == accountID else { return }
            var sizes = JellyfinSecondaryCaptionSizes(data: jellyfinIPhoneSecondaryCaptionSizes)
            sizes.setAdjustment(adjustment, for: accountID)
            jellyfinIPhoneSecondaryCaptionSizes = sizes.data
        })
        #else
        return nil
        #endif
    }

    private var iPhoneSecondaryCaptionSpacingBinding: Binding<Double>? {
        #if os(iOS)
        guard let accountID = jellyfinIPhoneCaptionAccountID else { return nil }
        return Binding(get: { iPhoneSecondaryCaptionSpacing ?? 0 }, set: { offset in
            guard jellyfinIPhoneCaptionAccountID == accountID else { return }
            var spacing = JellyfinSecondaryCaptionSpacing(data: jellyfinIPhoneSecondaryCaptionSpacing)
            spacing.setOffset(offset, for: accountID)
            jellyfinIPhoneSecondaryCaptionSpacing = spacing.data
        })
        #else
        return nil
        #endif
    }

    private struct SecondarySubtitleTimingTarget: Equatable {
        let item: ObjectIdentifier
        let track: Int?
    }

    private var secondarySubtitleTimingTarget: SecondarySubtitleTimingTarget? {
        #if os(iOS)
        guard jellyfinIPhoneCaptionAccountID != nil, !offeredSecondarySubtitles.isEmpty,
              !session.offersDownloadedSubtitleOff, !session.isLoading, !session.isFinished, session.prompt == nil,
              let item = session.player.currentItem else { return nil }
        return SecondarySubtitleTimingTarget(item: ObjectIdentifier(item), track: session.selectedSecondaryExternalSubtitle)
        #else
        return nil
        #endif
    }

    private var showsSubtitleAdjustmentPanel: Bool {
        #if os(iOS)
        activeSubtitleDelayTrack != nil || presentedPrimaryTextAppearance != nil
        #else
        activeSubtitleDelayTrack != nil
        #endif
    }

    private func closeSubtitleAdjustmentPanel() {
        activeSubtitleDelayTrack = nil
        #if os(iOS)
        presentedPrimaryTextAppearance = nil
        #endif
    }

    private func subtitleDelayPanel(for track: SubtitleDelayPanel.Track) -> some View {
        let target = secondarySubtitleTimingTarget
        return SubtitleDelayPanel(milliseconds: Binding(
            get: {
                switch track {
                case .primary: session.primarySubtitleDelayMilliseconds
                case .secondary: session.secondarySubtitleDelayMilliseconds
                }
            },
            set: { value in
                switch track {
                case .primary:
                    session.setPrimarySubtitleDelay(value)
                case .secondary:
                    guard let target, secondarySubtitleTimingTarget == target else { return }
                    session.setSecondarySubtitleDelay(Double(value) / 1_000)
                }
            }
        ), track: track, preview: {
            switch track {
            case .primary: session.primarySubtitlePreview
            case .secondary: target == secondarySubtitleTimingTarget ? session.secondarySubtitlePreview : nil
            }
        }) {
            activeSubtitleDelayTrack = nil
            if track == .secondary { revealPlayerActions() }
        }
    }

    private var captionVideoGravity: AVLayerVideoGravity {
        #if os(iOS)
        videoFitMode.gravity
        #else
        tvVideoFit?.gravity ?? .resizeAspect
        #endif
    }

    var body: some View {
        #if os(tvOS)
        if session.request.serverKind == .jellyfin {
            observedPlayer
        } else {
            observedPlayer.simultaneousGesture(TapGesture().onEnded { revealCinemaSkip() },
                                               including: session.request.cinemaPreroll == .skippable ? .all : .none)
        }
        #elseif os(iOS)
        observedPlayer
            .sheet(item: $phoneCastPresentation, onDismiss: phoneCastDismissed) { presentation in
                if let scope = iPhonePlaybackCast {
                    IPhonePlaybackCastSheet(credits: presentation.credits, catalog: scope.catalog,
                                         isCurrent: { isCurrentPhoneCast(presentation, scope: scope) },
                                         pauseForPerson: pauseForPhoneCastPerson)
                }
            }
            .task(id: iPhonePlaybackCast == nil ? nil : session.request.itemID) { await resolvePhoneCastCredits() }
            .onChange(of: accounts?.activeProfileRevision) {
                phoneCastPresentation = nil
                resolvedPhoneCastCredits = []
            }
            .onChange(of: session.player.currentItem.map(ObjectIdentifier.init)) { phoneCastPresentation = nil }
            .onChange(of: iPhonePrimaryTextAppearanceTarget) { _, current in
                if presentedPrimaryTextAppearance != current { presentedPrimaryTextAppearance = nil }
            }
        #else
        observedPlayer
        #endif
    }

    private var observedPlayer: some View {
        playerBody
            #if os(tvOS)
            .modifier(TVPlaybackIdleHandling(player: session.player))
            .onPlayPauseCommand(perform: tvPlaybackTransportCommand)
            #endif
            .task(id: subtitleSource) {
                guard let target = subtitleSource, let approval = await approveSubtitleSearch(for: target),
                      !Task.isCancelled, subtitleSource == target else { return }
                approvedSubtitleSearch = approval
            }
            .onChange(of: subtitleSource) { _, current in
                if subtitleDownload != current { subtitleDownload = nil }
            }
            .sheet(item: $subtitleDownload) { target in
                if let client = session.remoteSubtitleClient(for: target) {
                    RemoteSubtitleDownloadView(client: client, isCurrent: { subtitleSource == target }) { track in
                        session.selectDownloadedSubtitle(track, for: target)
                    }
                }
            }
            #if os(iOS)
            .simultaneousGesture(TapGesture().onEnded { revealCinemaSkip() },
                                 including: session.request.cinemaPreroll == .skippable ? .all : .none)
            #endif
            .task(id: showsCinemaSkip && session.isCinemaPrerollPlaying ? cinemaSkipReveal : nil) {
                guard showsCinemaSkip, session.isCinemaPrerollPlaying else { return }
                do {
                    try await Task.sleep(for: CinemaSkipWindow.duration)
                    cinemaSkipHidden = true
                } catch {}
            }
            .onChange(of: session.offersPrimarySubtitleDelay) { _, available in
                if !available && activeSubtitleDelayTrack == .primary { activeSubtitleDelayTrack = nil }
            }
            .onChange(of: secondarySubtitleTimingTarget) { _, _ in
                if activeSubtitleDelayTrack == .secondary { activeSubtitleDelayTrack = nil }
            }
            #if os(iOS)
            .onChange(of: session.manualMarkerSeekID) { _, seek in
                if seek != nil, session.automaticCreditsLandedItem == nil { earlyCreditsPlayerItem = nil }
            }
            .onChange(of: session.automaticCreditsLandedItem.map(ObjectIdentifier.init)) { _, landing in
                guard canPresentCreditsNextUp, let item = session.creditsNextUpPlayerItem,
                      landing == ObjectIdentifier(item) else { return }
                earlyCreditsPlayerItem = item
            }
            #endif
            .onChange(of: PlaybackNextUpPreview.Position(window: nextUpWindow,
                                                         plexSplitChild: session.verifiedPlexNextUpSplitChild)) { _, position in
                guard !synchronized else { return }
                // Completion takes over the same timed offer without hiding its preview first.
                let plexFile = session.verifiedPlexNextUpFile
                if position.window == .outside, session.isFinished,
                   session.request.supportsTimedNextUpPreview || plexFile != nil || position.plexSplitChild != nil { return }
                if position.window == .credits, let item = creditsNextUpPlayerItem {
                    earlyCreditsPlayerItem = item
                    onNextUpPreview?(PlaybackNextUpPreview(window: .credits, finish: { display in
                        session.finishFromCreditsNextUp(display: display, item: item)
                    }, togglePlayback: {
                        if session.creditsNextUpPlayerItem === item { session.togglePlayback() }
                    }))
                    return
                }
                onNextUpPreview?(PlaybackNextUpPreview(window: position.window, finish: { display in
                    if let child = position.plexSplitChild, child != session.verifiedPlexNextUpSplitChild { return false }
                    return session.finishFromNextUp(display: display)
                }, plexDirectFile: plexFile, plexSplitChild: position.plexSplitChild))
            }
            .onChange(of: session.creditsNextUpPlayerItem.map(ObjectIdentifier.init)) { _, itemID in
                if earlyCreditsPlayerItem.map(ObjectIdentifier.init) != itemID { earlyCreditsPlayerItem = nil }
            }
            .onChange(of: session.isFinished) { _, finished in
                guard finished else { return }
                if session.request.cinemaPreroll != nil { advanceCinemaPreroll() }
                else { onFinish(session.finishedReport) }
            }
            .onChange(of: session.prompt) { _, prompt in
                guard prompt != nil else { return }
                if session.request.cinemaPreroll != nil { advanceCinemaPreroll() }
                onNextUpPreview?(PlaybackNextUpPreview(window: .outside, finish: session.finishFromNextUp))
            }
    }

    private var playerBody: some View {
        let offersNavigation = !synchronized && session.offersNavigation
        #if os(tvOS)
        let showsNavigationButton = offersNavigation && !isStandaloneJellyfinVideo && !usesNativeAudiobookChapterList
        #else
        let showsNavigationButton = offersNavigation
        #endif
        let hasPlaybackInformation = showsPlaybackInformationButton && session.playbackInformation != nil && !usesTVNativePlaybackInformation
        let showsNowPlaying = showsAudioNowPlaying
        let playerActionsTopInset: CGFloat = usesPictureInPictureSurface ? 44 : 0
        let usesAVKitVideoActions = self.usesAVKitVideoActions
        let content = ZStack {
            Color.black.ignoresSafeArea()
            playbackSurface
                .ignoresSafeArea()
                // Keep AVKit mounted while SwiftUI presents the audio controls.
                .opacity(showsNowPlaying ? 0.001 : 1)
                .allowsHitTesting(!showsNowPlaying && !synchronized && !session.isFinished && session.prompt == nil)
                .accessibilityHidden(showsNowPlaying || synchronized)
                .accessibilityIdentifier("playback-screen")
            #if os(tvOS)
            if showsNavigation, !session.isFinished, session.prompt == nil, let preview = fullTVTimelinePreview {
                VideoTimelineFullStoryboardCover(image: preview, onVisible: {})
                    .ignoresSafeArea()
                    .accessibilityHidden(true)
            }
            #endif
            #if os(iOS)
            if let description = pausedDescription {
                PlaybackPauseDescriptionCard(title: session.request.title, description: Text(verbatim: description.text),
                                             titleIdentifier: "playback.pauseDescription.title",
                                             descriptionIdentifier: "playback.pauseDescription.text")
                    .background {
                        LinearGradient(colors: [.black.opacity(0.86), .black.opacity(0.25)],
                                       startPoint: .topLeading, endPoint: .bottomTrailing)
                            .ignoresSafeArea()
                    }
                    .allowsHitTesting(false)
            }
            #endif

            if channelSwitch != nil {
                ProgressView("Switching Channel…")
                    .tint(.white)
                    .foregroundStyle(.white)
            } else if session.liveRecoveryAttempt != nil || session.isReconnectingJellyfinHLS {
                ProgressView("Reconnecting…")
                    .tint(.white)
                    .foregroundStyle(.white)
            } else if session.isLoading {
                ProgressView("Preparing \(session.request.title)…")
                    .tint(.white)
                    .foregroundStyle(.white)
            } else if session.isFinished {
                if synchronized {
                    ProgressView("Waiting for the group…").tint(.white).foregroundStyle(.white)
                } else {
                    VStack(spacing: 16) {
                        Text(session.request.title).font(.headline)
                        if allowsReplayAfterCompletion { replayButton }
                    }
                    .padding()
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 24))
                }
            } else if showsNowPlaying, session.prompt == nil {
                AudioNowPlayingView(session: session, hasNextAudioItem: hasNextAudioItem,
                                    nextAudioItem: advanceAudioItem,
                                    showControls: { showsAudiobookControls = true },
                                    canAdvanceCurrentFile: canAdvanceAudiobookFile && !session.isLoading
                                        && !hasCompatibilityPlayback,
                                    canEndCurrentFile: audiobookEndPosition != nil,
                                    audiobookFileStopRejected: audiobookFileStopRejected,
                                    albumTrackControls: iPhoneAlbumTrackControls,
                                    albumRepeat: iPhoneMusicRepeat)
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("playback-screen")
            }
            #if os(tvOS)
            if showsJellyfinMusicNowPlaying {
                jellyfinMusicNowPlaying
            }
            #endif
        }
        #if os(iOS)
        .overlay { brightnessSwipeIndicator }
        .overlay(alignment: .top) {
            if pictureSpeedItem != nil {
                Label {
                    Text(verbatim: PlaybackVideoSpeed.double.title)
                } icon: {
                    Image(systemName: "forward.fill")
                }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .glassEffect(.regular, in: .capsule)
                .padding(.top, 12)
                .allowsHitTesting(false)
                .accessibilityIdentifier("playback.pictureSpeed")
            }
        }
        #endif
        .overlay(alignment: .top) {
            #if os(iOS)
            let usesLiveActionLayout = UIDevice.current.userInterfaceIdiom == .phone && usesPictureInPictureSurface
                && session.request.isLive && session.request.serverKind == .jellyfin
            let airPlayAction = Group {
                if !usesAVKitVideoActions && !hasCompatibilityPlayback && !session.isLoading && !session.isFinished
                    && session.prompt == nil {
                    AirPlayRoutePicker(prioritizesVideo: !session.request.isAudio)
                        .frame(width: 44, height: 44)
                        .glassEffect(.regular.interactive(), in: .circle)
                        .accessibilityIdentifier("playback.airPlay")
                }
            }
            #endif
            let leadingControls = Group {
                #if os(iOS)
                if canBrowseEpisodes {
                    Button("Episodes", systemImage: "rectangle.stack.badge.play", action: openEpisodeBrowser)
                        .labelStyle(.iconOnly)
                        .buttonStyle(.glass)
                        .accessibilityIdentifier("playback.episodes.open")
                }
                iPhoneEpisodeStepMenu
                #endif
                #if os(tvOS)
                if usesNativeAudiobookChapterList, offersNavigation {
                    NavigationLink {
                        PlaybackNavigationView(session: session, insideNavigationStack: true)
                            .onAppear { session.pauseForNavigation() }
                            .onDisappear(perform: session.resumeAfterNavigation)
                    } label: {
                        Label("Chapters", systemImage: "list.bullet")
                    }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.glass)
                    .accessibilityIdentifier("playback.timeline.open")
                }
                #endif
                if showsNavigationButton {
                    Button(action: openPlaybackNavigation) {
                        if session.request.isAudio {
                            Label("Chapters", systemImage: "list.bullet")
                        } else {
                            Label("Playback Timeline", systemImage: "film.stack")
                        }
                    }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.glass)
                        .accessibilityIdentifier("playback.timeline.open")
                }
                if showsLiveTimeShiftButton {
                    LiveTVTimeShiftButton(session: session, onInteraction: revealPlayerActions)
                }
                if !synchronized, !session.isLoading, !session.isFinished, session.prompt == nil,
                   let liveTVSession, liveTVSession.kind != .plex {
                    #if os(tvOS)
                    if liveTVSession.kind != .jellyfin || hasCompatibilityPlayback || tvLiveChannels == nil {
                        LiveTVPlaybackRecordingButton(client: LiveTVClient(session: liveTVSession), channelID: session.request.itemID)
                    }
                    #else
                    liveRecordingButton(for: liveTVSession)
                    #endif
                    if onLiveChannelSelected != nil {
                        Button("Channels", systemImage: "list.bullet.rectangle") { showsLiveChannels = true }
                            .labelStyle(.iconOnly)
                            .buttonStyle(.glass)
                            .disabled(!session.canSwitchLiveChannel || channelSwitch != nil)
                            .accessibilityIdentifier("playback.liveChannels")
                        #if os(iOS)
                        Button("Program Guide", systemImage: "rectangle.split.3x3") { showsLiveGuide = true }
                            .labelStyle(.iconOnly)
                            .buttonStyle(.glass)
                            .disabled(channelSwitch != nil)
                            .accessibilityIdentifier("playback.liveGuide")
                        #endif
                    }
                }
                let jellyfinHLSAudio = iPhoneJellyfinHLSAudio
                if jellyfinHLSAudio != nil || session.audioTracks.count > 1 || !session.cappedPlexAudioChoices.isEmpty,
                   !session.isFinished, session.prompt == nil {
                    NativeAudioTrackMenu(session: session, onInteraction: revealPlayerActions,
                                         onAudioChoice: standalonePhoneAudioMemory, jellyfinHLSAudio: jellyfinHLSAudio)
                }
                let secondarySubtitles = session.offersDownloadedSubtitleOff ? [] : offeredSecondarySubtitles
                if !session.isFinished, session.prompt == nil,
                   canDownloadSubtitles || session.offersPrimarySubtitleTracks || !secondarySubtitles.isEmpty {
                    NativeSubtitleMenu(
                        session: session, secondaryTracks: secondarySubtitles,
                        download: canDownloadSubtitles ? { subtitleDownload = subtitleSource } : nil,
                        adjustPrimaryDelay: { activeSubtitleDelayTrack = .primary },
                        adjustPrimaryAppearance: iPhonePrimaryTextAppearanceAction,
                        adjustSecondaryDelay: secondarySubtitleTimingTarget != nil ? { activeSubtitleDelayTrack = .secondary } : nil,
                        secondaryColor: iPhoneSecondaryCaptionColorBinding,
                        secondarySize: iPhoneSecondaryCaptionSizeBinding,
                        secondarySpacing: iPhoneSecondaryCaptionSpacingBinding,
                        onInteraction: revealPlayerActions,
                        onPrimarySeriesChoice: standalonePhoneSubtitleMemory
                    )
                }
                if session.offersStreamingQuality && showsStreamingQualityButton && !usesTVNativeStreamingQuality {
                    streamingQualityMenu
                }
                #if os(tvOS)
                if showsJellyfinMusicNowPlaying, let titleFavorite { albumTrackFavoriteButton(titleFavorite) }
                if showsJellyfinMusicNowPlaying, let onAddPlayingAudioToPlaylist {
                    albumTrackPlaylistButton(onAddPlayingAudioToPlaylist)
                }
                #endif
                if hasPlaybackInformation {
                    Button("Playback Info", systemImage: "info.circle") { showsPlaybackInformation = true }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.glass)
                        .accessibilityIdentifier("playback.information.open")
                }
                #if os(iOS)
                if let albumBrowsing, showsAudioNowPlaying, !session.isLoading, !session.isFinished,
                   session.prompt == nil, castReceiver == nil, !session.player.isExternalPlaybackActive {
                    Button("Minimize player", systemImage: "chevron.down") {
                        guard albumBrowsing.authorizes(), albumBrowsing.scope.player === session else { return }
                        albumBrowsing.scope.isMinimized = true
                    }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.glass)
                        .accessibilityIdentifier("playback.album.minimize")
                }
                phoneCastButton
                if !usesLiveActionLayout { airPlayAction }
                if offersGoogleCast {
                    Button("Chromecast", systemImage: "tv", action: chooseGoogleCastReceiver)
                        .labelStyle(.iconOnly)
                        .buttonStyle(.glass)
                        .accessibilityIdentifier("playback.googleCast")
                }
                #endif
                if session.request.isAudio {
                    if let client = PlaybackLyricsClient(playback: session.request) {
                        PlaybackLyricsButton(client: client, session: session,
                                             usesNavigationLink: usesNativeMusicLyrics, open: onOpenMusicLyrics)
                            #if os(tvOS)
                            .focused($tvAlbumLyricsFocused)
                            .task(id: albumBrowsing?.scope.lyricsReturnPlaybackID) {
                                guard let albumBrowsing, let playbackID = albumBrowsingPlaybackID,
                                      albumBrowsing.scope.lyricsReturnPlaybackID == playbackID,
                                      albumBrowsing.scope.player === session, albumBrowsing.authorizes(),
                                      onOpenMusicLyrics != nil else { return }
                                await Task.yield()
                                guard !Task.isCancelled, albumBrowsing.scope.lyricsReturnPlaybackID == playbackID,
                                      albumBrowsing.scope.player === session, albumBrowsing.authorizes() else { return }
                                tvAlbumLyricsFocused = true
                                albumBrowsing.scope.lyricsReturnPlaybackID = nil
                            }
                            #endif
                    }
                    if !showsNowPlaying {
                        Text(session.request.title)
                            .font(.headline)
                            .lineLimit(1)
                    }
                }
            }
            let leadingActions = Group {
                #if os(iOS)
                if usesLiveActionLayout {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 8) { leadingControls }
                            .fixedSize(horizontal: true, vertical: false)
                        // Large glass icon buttons keep their intrinsic width in the grid.
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 64), spacing: 8, alignment: .leading)],
                                  alignment: .leading, spacing: 8) {
                            leadingControls
                        }
                    }
                    .controlSize(.large)
                } else {
                    HStack { leadingControls }
                }
                #else
                HStack { leadingControls }
                #endif
            }
            #if os(iOS)
            .modifier(NativePlayerActionVisibility(visible: showsPlayerActions && !showsSubtitleAdjustmentPanel,
                                                   usesCompatibilityPlayback: hasCompatibilityPlayback))
            .simultaneousGesture(TapGesture().onEnded { actionChrome.reveal() },
                                 including: usesPictureInPictureSurface ? .all : .none)
            #else
            .opacity(showsSubtitleAdjustmentPanel ? 0 : 1)
            .allowsHitTesting(!showsSubtitleAdjustmentPanel)
            .accessibilityHidden(showsSubtitleAdjustmentPanel)
            #endif

            let trailingActions = HStack {
                #if os(tvOS)
                if let albumShuffle, showsJellyfinMusicNowPlaying {
                    let enabled = albumShuffle.wrappedValue
                    let value: LocalizedStringKey = enabled ? "On" : "Off"
                    Button("Shuffle", systemImage: "shuffle") { albumShuffle.wrappedValue.toggle() }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.glass)
                        .tint(enabled ? .accentColor : nil)
                        .accessibilityValue(Text(value))
                        .accessibilityAddTraits(enabled ? .isSelected : [])
                        .accessibilityIdentifier("playback.music.shuffle")
                }
                if let albumTransport, canShowTVAlbumTransport {
                    HStack {
                        tvAlbumTransportButton(.previous, albumTransport)
                        tvAlbumTransportButton(.next, albumTransport)
                    }
                    .task(id: albumTransport.focus?.id) {
                        guard let focus = albumTransport.focus,
                              focus.id != restoredTVAlbumTransportFocus else { return }
                        await Task.yield()
                        guard !Task.isCancelled else { return }
                        tvAlbumTransportFocus = focus.direction
                        restoredTVAlbumTransportFocus = focus.id
                    }
                }
                if let albumRepeat, showsJellyfinMusicNowPlaying, session.offersTVAlbumRepeat {
                    AlbumRepeatButton(mode: albumRepeat)
                }
                #endif
                if onShowQueue != nil, !usesTVPlaylistQueue {
                    Button("Playback Queue", systemImage: "list.bullet.rectangle") {
                        openPlaybackQueue(confirmingJellyfinStop: requiresCollectionAudioQueueStop && usesNativeMusicLyrics)
                    }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.glass)
                        .accessibilityValue(session.request.title)
                        .accessibilityIdentifier("playback.queue")
                }
                #if os(iOS)
                if !synchronized, !showsSubtitleAdjustmentPanel, session.offersVideoPlaybackSpeed, showsIPhonePlayerButton(.speed) {
                    PlaybackVideoSpeedMenu(options: session.videoPlaybackSpeedOptions, speed: session.videoPlaybackSpeed,
                                           onSelect: { speed in
                        revealPlayerActions()
                        session.setVideoPlaybackSpeed(speed)
                    })
                        .accessibilityIdentifier("playback.speed")
                }
                musicPlaybackSpeedMenu
                musicSleepTimerMenu
                if offersVideoFit, !session.isLoading, !session.isFinished, session.prompt == nil {
                    videoFitMenu
                }
                if canLockPlaybackLandscape, landscapeLock.isAvailable, nativeVideoReady,
                   !session.isLoading, !session.isFinished, !showsSubtitleAdjustmentPanel, session.prompt == nil {
                    landscapeLockButton
                }
                phoneTitleFavoriteButton
                if let syncPlayAlbumActions, !synchronized, session.isReadyForSyncPlay, !session.isFinished,
                   session.prompt == nil, castReceiver == nil, !session.player.isExternalPlaybackActive {
                    Button("Watch Together", systemImage: "person.2.wave.2") {
                        revealPlayerActions()
                        albumGroupPresentation = AlbumGroupPresentation(actions: syncPlayAlbumActions)
                    }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.glass)
                    .accessibilityIdentifier("playback.syncPlay.album")
                }
                #endif
                #if os(iOS)
                if offersControlsLock {
                    Button("OSD Lock Button", systemImage: "lock", action: { lockPlaybackControls(revealingHint: true) })
                        .labelStyle(.iconOnly)
                        .buttonStyle(.glass)
                        .accessibilityIdentifier("playback.controlsLock.lock")
                }
                if usesLiveActionLayout { airPlayAction }
                #endif
                if !usesAVKitVideoActions {
                    Button(action: dismissPlaybackPromptOrClose) {
                        Label(dismissesEarlyCreditsPreview ? "Return to Playback" : "Close Player", systemImage: "xmark")
                            .labelStyle(.iconOnly)
                            #if os(iOS)
                            .frame(width: 44, height: 44)
                            .glassEffect(.regular.interactive(), in: .circle)
                            .contentShape(.interaction, Rectangle())
                            #endif
                    }
                    #if os(iOS)
                    .buttonStyle(.plain)
                    .contentShape(.interaction, Rectangle())
                    #else
                    .buttonStyle(.glass)
                    #endif
                    .accessibilityIdentifier("playback-close")
                }
            }
            #if os(iOS)
            .modifier(NativePlayerActionVisibility(visible: showsPlayerActions,
                                                   usesCompatibilityPlayback: hasCompatibilityPlayback))
            .simultaneousGesture(TapGesture().onEnded { actionChrome.reveal() },
                                 including: usesPictureInPictureSurface ? .all : .none)
            #endif

            let separateActions = ZStack(alignment: .top) {
                leadingActions
                    .padding(.trailing, session.request.isAudio ? 56 : 0)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                trailingActions.frame(maxWidth: .infinity, alignment: .topTrailing)
            }

            let playerActions = Group {
                #if os(iOS)
                if controlsLock.isLocked {
                    EmptyView()
                } else if !session.request.isAudio || onOpenMusicLyrics != nil {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 8) {
                            leadingActions.fixedSize()
                            Spacer(minLength: 0)
                            trailingActions.fixedSize()
                        }
                        VStack(spacing: 8) {
                            trailingActions.frame(maxWidth: .infinity, alignment: .trailing)
                            leadingActions.frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                } else {
                    separateActions
                }
                #else
                if usesTVCinemaControls {
                    EmptyView()
                } else if albumBrowsing != nil || (isCollectionQueue && showsJellyfinMusicNowPlaying && onShowQueue != nil) {
                    separateActions.focusSection()
                } else {
                    separateActions
                }
                #endif
            }
            Group {
                #if os(iOS)
                if usesLiveActionLayout, playbackScenePhase == .active, let scope = livePlaybackInformationScope {
                    VStack(alignment: .leading, spacing: 8) {
                        playerActions
                        if showsPlayerActions, !showsSubtitleAdjustmentPanel,
                           let liveOnNow, liveOnNow.scope == scope.identity, scope.authorized() {
                            IPhoneLiveTVOnNowHeader(channel: liveOnNow.channel, programme: liveOnNow.programme)
                        }
                    }
                    .task(id: scope.identity) {
                        guard !Task.isCancelled else { return }
                        liveOnNow = nil
                        await scope.observe { liveOnNow = $0 }
                    }
                } else {
                    playerActions
                }
                #else
                playerActions
                #endif
            }
            .padding()
            .padding(.top, playerActionsTopInset)
            #if os(iOS)
            .anchorPreference(key: NativePlayerActionBounds.self, value: .bounds) { $0 }
            #endif
        }
        #if os(iOS)
        .overlayPreferenceValue(NativePlayerActionBounds.self) { actionBounds in
            let jellyfinStoryboard = iPhoneJellyfinTimelineStoryboard
            let storyboard = jellyfinStoryboard ?? plexTimelineStoryboard
            VideoPlaybackTimelineOverlay(accountID: session.request.accountID, isVisible: showsVideoTimeline,
                                         presentsDefaultTimeline: controlsLock.ownsTransport || showsDownloadedCompatibilityTimeline,
                                         actionBounds: actionBounds, sample: videoTimelineSample,
                                         seek: { await session.seekFromNavigation(to: $0) },
                                         storyboard: storyboard,
                                         scrubActions: usesPictureInPictureSurface && !hasCompatibilityPlayback ? storyboard?.scrubActions : nil,
                                         fullStoryboard: $fullStoryboardFrame,
                                         compactStoryboard: jellyfinStoryboard == nil ? nil : $compactStoryboardFrame,
                                         onInteraction: playerSurfaceInteracted)
        }
        #endif
        .overlay(alignment: .bottomTrailing) {
            #if os(iOS)
            if !controlsLock.isLocked { playbackMarkerOverlay }
            #else
            if usesTVCinemaControls {
                TVCinemaSkipControls(visible: showsCinemaSkip, reveal: revealCinemaSkip, activate: skipTVCinemaPreroll,
                                     togglePlayback: session.togglePlayback, exit: {
                    if showsCinemaSkip { cinemaSkipHidden = true }
                    else { close() }
                })
            } else if tvJellyfinMarker != nil {
                if let marker = visibleTVMarker {
                    let item = session.player.currentItem
                    tvMarkerOffer(marker)
                        .task(id: TVMarkerOfferIdentity(marker: marker, item: item.map(ObjectIdentifier.init))) {
                            await autoHideTVMarker(marker, for: item)
                        }
                }
            } else {
                playbackMarkerOverlay
            }
            #endif
        }
        .overlay(alignment: .bottom) {
            if let activeSyncPlay {
                #if os(tvOS)
                SyncPlayControls(playback: activeSyncPlay, player: session, focusesMusicQueue: usesTVSyncPlayMusicControls)
                #else
                SyncPlayControls(playback: activeSyncPlay, player: session)
                #endif
            } else if let watchParty {
                MoonbaseWatchPartyControls(playback: watchParty)
            }
            #if os(iOS)
            if showsPlayerActions, !session.isLoading, !session.isFinished, session.prompt == nil, !showsSubtitleAdjustmentPanel {
                if controlsLock.ownsTransport {
                    supplementalTransport(isPaused: transportStatus == .paused, actionID: "playback.controlsLock.transport")
                } else if usesPausedDescriptionTransport {
                    supplementalTransport(isPaused: true, actionID: "playback.pauseDescription.play")
                }
            }
            #if MOONFIN_AETHER_COMPATIBILITY
            if hasCompatibilityPlayback, showsPlayerActions,
               !session.isLoading, !session.isFinished, session.prompt == nil {
                supplementalTransport(isPaused: session.compatibilityIsPaused, actionID: "playback.compatibility.toggle")
            }
            #endif
            #endif
        }
        #if os(tvOS)
        .overlay(alignment: .bottom) {
            // AVKit's native content tabs cover the lower part of the video.
            NativeSubtitleOverlay(session: session, primaryAppearance: primaryCaptionAppearance, videoGravity: captionVideoGravity,
                                  previewsTextAboveControls: isTVExternalSubtitlesFocused,
                                  previewsPrimaryPosition: showsTVPrimaryCaptionPositionPreview,
                                  secondaryColor: tvSecondaryCaptionColor, secondarySizeAdjustment: tvSecondaryCaptionSizeAdjustment,
                                  secondarySpacing: tvSecondaryCaptionSpacing)
        }
        #elseif os(iOS)
        .overlayPreferenceValue(NativePlayerActionBounds.self, alignment: .bottom) { actionBounds in
            if showsPlayerActions, !showsSubtitleAdjustmentPanel, session.displaysVerifiedDownloadedSecondarySubtitle,
               let actionBounds {
                GeometryReader { geometry in
                    iPhoneSubtitleOverlay(minimumIndependentInset: geometry[actionBounds].maxY + 8)
                }
                .allowsHitTesting(false)
            } else {
                iPhoneSubtitleOverlay()
            }
        }
        #endif
        .overlay(alignment: .top) {
            if let track = activeSubtitleDelayTrack {
                subtitleDelayPanel(for: track)
                    .padding(.horizontal)
                    .padding(.top, usesPictureInPictureSurface ? 48 : 4)
            }
            #if os(iOS)
            if let target = presentedPrimaryTextAppearance, iPhonePrimaryTextAppearanceTarget == target {
                IPhonePrimarySubtitleAppearancePanel(appearance: primaryCaptionAppearance, edit: {
                    editIPhonePrimaryTextAppearance($0, target: target)
                }, dismiss: {
                    presentedPrimaryTextAppearance = nil
                    revealPlayerActions()
                })
                .padding(.horizontal)
                .padding(.top, usesPictureInPictureSurface ? 48 : 4)
            }
            #endif
        }
        .preferredColorScheme(albumBrowsing == nil ? .dark : nil)
        #if os(iOS)
        let skipAutoHideOffer = currentIPhoneAutoHideOffer
        let localPlayerPresentation = content
            .background {
                if canLockPlaybackLandscape {
                    PlaybackLandscapeWindowAnchor(lock: landscapeLock)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .alert("Landscape Lock Unavailable", isPresented: Binding(
                get: { landscapeLock.error != nil },
                set: { if !$0 { landscapeLock.error = nil } }
            ), presenting: landscapeLock.error) { _ in
                Button("OK", role: .cancel) { landscapeLock.error = nil }
            } message: { error in
                Text(error)
            }
            .task(id: skipAutoHideOffer) { await applyIPhoneMarkerAutoHide(for: skipAutoHideOffer) }
            .allowsHitTesting(!controlsLock.isLocked)
            .accessibilityHidden(controlsLock.isLocked)
            .overlay {
                if controlsLock.isLocked {
                    PlaybackControlsLockOverlay(lock: $controlsLock, unlock: unlockPlaybackControls)
                }
            }
            .focusable(interactions: .edit)
            .focused($playerKeyboardFocused)
            .focusEffectDisabled()
            .playbackChromeAutoHide($actionChrome, while: canHidePlayerActions) {
                if transportStatus == .playing { lockPlaybackControls(revealingHint: false) }
            }
            .onChange(of: offersControlsLock) { _, allowed in
                if !allowed && controlsLock.ownsTransport {
                    controlsLock.reset()
                    actionChrome.reveal()
                }
            }
            .onChange(of: pausedDescription) { _, description in
                // Re-enabling paused AVKit controls does not reveal them on the same touch.
                if description != nil { usesPausedDescriptionTransport = true }
            }
            .onChange(of: keepsPlayerActionsVisible) { _, keepsVisible in
                if keepsVisible { actionChrome.reveal() }
            }
            #if MOONFIN_AETHER_COMPATIBILITY
            .onChange(of: session.compatibilityIsPlaying) { _, playing in
                if hasCompatibilityPlayback && !playing { actionChrome.reveal() }
            }
            #endif
            .task(id: keyboardAvailable ? keyboardFocusRequest : nil) {
                guard keyboardAvailable else {
                    playerKeyboardFocused = false
                    return
                }
                await Task.yield()
                if !Task.isCancelled { playerKeyboardFocused = true }
            }
            .onChange(of: session.isLoading) { _, loading in
                if !loading, keyboardAvailable { restorePlaybackKeyboardFocus() }
            }
            .onKeyPress(phases: [.down, .repeat], action: handleKeyboard)
        let playerPresentation = ZStack {
            if let castReceiver {
                GoogleCastPlaybackCover(receiver: castReceiver, title: session.request.title, showControls: chooseGoogleCastReceiver)
            }
            else { localPlayerPresentation }
        }
            .onReceive(session.player.publisher(for: \.timeControlStatus).removeDuplicates().receive(on: RunLoop.main)) { status in
                guard usesPictureInPictureSurface else { return }
                if castReceiver != nil, status != .paused {
                    session.player.pause()
                    return
                }
                // The seek momentarily pauses AVPlayer behind the visible controls.
                guard !isSeekingFromPicture, status == session.player.timeControlStatus else { return }
                updateNativeTransportStatus(status)
            }
            .onChange(of: pictureSpeedTarget.map(ObjectIdentifier.init)) {
                if pictureSpeedItem !== pictureSpeedTarget { endPictureSpeedHold() }
            }
            .onChange(of: pictureBrightnessScope) { pictureBrightness.restore() }
            .onChange(of: allowsVideoBrightnessSwipe) { _, allowed in
                if !allowed {
                    pictureBrightness.end()
                    pictureBrightness.hideIndicator()
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIScreen.brightnessDidChangeNotification)
                .receive(on: RunLoop.main)) { notification in
                if let screen = notification.object as? UIScreen { pictureBrightness.displayChanged(screen) }
            }
            .onReceive(session.player.publisher(for: \.isExternalPlaybackActive).receive(on: RunLoop.main)) { external in
                if external {
                    endPictureSpeedHold()
                    pictureBrightness.restore()
                }
            }
            .onChange(of: dismissedNextUpPreview) { _, dismissed in
                guard dismissed, earlyCreditsPlayerItem != nil else { return }
                earlyCreditsPlayerItem = nil
                if let marker = session.marker, marker.type.caseInsensitiveCompare("Outro") == .orderedSame {
                    dismissedIPhoneMarker = marker
                }
            }
            .onChange(of: session.marker) { _, marker in
                if marker != dismissedIPhoneMarker { dismissedIPhoneMarker = nil }
            }
            .task(id: castingSelection) {
                guard let owner = castingSelection, let controller = GoogleCastCoordinator.shared else { return }
                await controller.observePlayback(for: owner, isCurrent: { authorizesGoogleCast(owner) })
                if !Task.isCancelled, castingSelection == owner { castingSelection = nil }
            }
        #else
        let playerPresentation = Group {
            if usesNativeAudiobookChapterList || usesNativeMusicLyrics {
                NavigationStack { content }
            } else {
                content
            }
        }.onExitCommand {
            if albumGroupPresentation != nil { return }
            if showsAudiobookSleepReplacement { cancelTVAudiobookSleepReplacement() }
            else if showsTVLiveTimeShift { showsTVLiveTimeShift = false }
            else if showsSubtitleAdjustmentPanel { closeSubtitleAdjustmentPanel() }
            else if usesTVCinemaControls, showsCinemaSkip { cinemaSkipHidden = true }
            else if let marker = visibleTVMarker { dismissTVMarker(marker) }
            else if onDismissPlaybackPrompt?() != true, albumBrowsing?.minimizeAppleTV(player: session) != true { close() }
        }
        .onChange(of: session.marker) { _, marker in
            if marker != dismissedTVMarker { dismissedTVMarker = nil }
        }
        .onChange(of: dismissedNextUpPreview) { _, dismissed in
            guard dismissed, earlyCreditsPlayerItem != nil else { return }
            earlyCreditsPlayerItem = nil
            handledTVMarkerRemote = true
            if tvJellyfinMarker?.type.caseInsensitiveCompare("Outro") == .orderedSame {
                dismissedTVMarker = tvJellyfinMarker
            }
        }
        .sheet(isPresented: $showsTVStreamingQuality, onDismiss: { tvStreamingQualityError = nil }) {
            if isTVJellyfinLiveQuality {
                tvStreamingQualityPicker
                    .frame(idealWidth: 980, idealHeight: 820)
                    .presentationSizing(.fitted)
            } else {
                tvStreamingQualityPicker.presentationSizing(.page)
            }
        }
        .onChange(of: canOpenTVExternalSubtitles) { _, available in
            if !available {
                isTVExternalSubtitlesFocused = false
                showsTVPrimaryCaptionPositionPreview = false
            }
        }
        #endif
        #if os(iOS)
        let castPresentation = playerPresentation.sheet(item: $googleCastSelection) { selection in
            if let controller = GoogleCastCoordinator.shared {
                GoogleCastControls(controller: controller, owner: selection, input: { session.googleCastInput },
                                   isCurrent: { authorizesGoogleCast(selection) }, onCast: {
                    session.player.pause()
                    castingSelection = selection
                })
            }
        }
        let visiblePresentation = Group {
            if let albumBrowsing {
                // The session tasks below belong to this stable container, even when its controls are absent.
                ZStack {
                    if albumBrowsing.isMinimized {
                        Color.clear.allowsHitTesting(false).accessibilityHidden(true)
                    } else {
                        castPresentation
                    }
                }
            } else {
                castPresentation
            }
        }
        #else
        let tvPlayerPresentation = liveTVPresentation(playerPresentation)
        let visiblePresentation = Group {
            if let albumBrowsing {
                ZStack {
                    if albumBrowsing.isMinimized {
                        Color.clear.allowsHitTesting(false).accessibilityHidden(true)
                    } else {
                        tvPlayerPresentation
                    }
                }
            } else {
                tvPlayerPresentation
            }
        }
        #endif
        return visiblePresentation.sheet(isPresented: $showsNavigation, onDismiss: finishPlaybackNavigation) {
            #if os(tvOS)
            PlaybackNavigationView(session: session, seeksBackwardOnSelect: canSeekBackwardFromTVTimeline) { preview in
                if showsNavigation { fullTVTimelinePreview = preview }
            }
            #else
            PlaybackNavigationView(session: session)
            #endif
        }
        .sheet(isPresented: $showsLiveChannels, onDismiss: applyLivePlaybackSelection) {
            if let liveTVSession {
                LiveTVChannelPicker(client: LiveTVClient(session: liveTVSession), currentChannelID: session.request.itemID) { channel in
                    pendingLiveChannel = channel
                    showsLiveChannels = false
                }
                #if os(tvOS)
                .presentationSizing(.page)
                #endif
            }
        }
        .sheet(isPresented: $showsLiveGuide, onDismiss: applyLivePlaybackSelection) {
            if let liveTVSession {
                LiveTVPlayerGuideView(client: LiveTVClient(session: liveTVSession), channelID: session.request.itemID,
                                      previewPlayer: session.player, authorizesChannelWatch: authorizesLiveChannelSelection,
                                      selectChannel: selectLiveGuideChannel, liveChannelRetired: guideLiveChannelRetired,
                                      openRecordings: liveGuideRecordingsAction, prepareRecording: liveGuideRecordingPreparation)
                    #if os(tvOS)
                    .frame(idealWidth: 1120, idealHeight: 820)
                    .presentationSizing(.fitted)
                    #elseif os(iOS)
                    .presentationDetents([.fraction(0.8), .large])
                    #endif
            }
        }
        .alert("Live TV Channel", isPresented: Binding(
            get: { channelError != nil }, set: { if !$0 { channelError = nil } }
        )) {
            Button("OK", role: .cancel) { channelError = nil }
        } message: { Text(channelError ?? "") }
        .sheet(isPresented: $showsPlaybackInformation, onDismiss: playbackInformationDismissed) {
            #if os(tvOS)
            if let liveScope = livePlaybackInformationScope {
                PlaybackInformationView(session: session, liveScope: liveScope)
                    .frame(idealWidth: 980, idealHeight: 780)
                    .presentationSizing(.fitted)
            } else {
                PlaybackInformationView(session: session)
            }
            #else
            PlaybackInformationView(session: session, liveScope: livePlaybackInformationScope)
            #endif
        }
        .sheet(isPresented: $showsAudiobookControls) {
            AudiobookTransportView(session: session, changeSpeed: changeAudiobookSpeed) { showsAudiobookControls = false }
        }
        #if os(iOS)
        .sheet(item: $albumGroupPresentation) { presentation in
            SyncPlayAlbumCreationView(coordinator: presentation.actions.coordinator, create: { name in
                try await presentation.actions.perform(.create(name), session)
            }, join: { group in
                try await presentation.actions.perform(.join(group), session)
            })
        }
        #elseif os(tvOS)
        .sheet(item: $albumGroupPresentation) { presentation in
            TVSyncPlayAlbumActionsView(coordinator: presentation.actions.coordinator, create: { name in
                try await presentation.actions.perform(.create(name), session)
            }, join: { group in
                try await presentation.actions.perform(.join(group), session)
            })
            .presentationSizing(.fitted)
        }
        #endif
        #if os(tvOS)
        .sheet(isPresented: Binding(get: { showsAudiobookSleepReplacement }, set: { shown in
            if !shown { cancelTVAudiobookSleepReplacement() }
        })) {
            AudiobookSleepReplacementView(canSleepAtChapterEnd: session.canSleepAtChapterEnd, choose: { setting in
                guard canChooseTVAudiobookSleepReplacement,
                      session.replaceExpiredAudiobookSleep(with: setting) else { return false }
                showsAudiobookSleepReplacement = false
                return true
            }, cancel: cancelTVAudiobookSleepReplacement)
        }
        #endif
        .onChange(of: canUseAudiobookControls, initial: true) { _, enabled in
            if enabled { session.setAudiobookSpeed(audiobookDefaultSpeed) }
        }
        .onChange(of: session.expiredAudiobookSleep) { _, expired in
            if expired != nil { showsAudiobookControls = false }
        }
        .alert("Sleep Timer Finished", isPresented: Binding(
            get: { showsAudiobookSleepExpiry }, set: { _ in }
        )) {
            Button("Restart Sleep Timer") { session.resolveExpiredAudiobookSleep(resume: true, restart: true) }
            #if os(tvOS)
            if canChooseTVAudiobookSleepReplacement {
                Button("Add Custom Value to Timer") { showsAudiobookSleepReplacement = true }
            }
            #endif
            Button("Resume Playback") { session.resolveExpiredAudiobookSleep(resume: true, restart: false) }
            Button("Done", role: .cancel) { session.resolveExpiredAudiobookSleep(resume: false, restart: false) }
        }
        .interactiveDismissDisabled(synchronized)
        .onAppear {
            if !synchronized { remoteVolume?.attach(session) }
            if let albumBrowsing, let albumBrowsingPlaybackID, albumBrowsing.authorizes() {
                albumBrowsing.scope.attach(session, playbackID: albumBrowsingPlaybackID)
            }
        }
        .onDisappear { remoteVolume?.detach(session) }
        .task {
            if let syncPlay {
                await syncPlay.coordinator.play(session, selection: syncPlay.selection)
            } else if let watchParty {
                await watchParty.follow(session)
            } else if !guideLiveChannelRetired {
                await session.start()
            }
        }
        .task(id: remoteSignal?.id) {
            guard !synchronized, let command = remoteSignal?.command else { return }
            #if os(iOS)
            if castReceiver != nil {
                await applyCastTransport(command)
                return
            }
            #endif
            switch command {
            case .pause, .resume, .toggle: session.applyRemotePlayback(command)
            case .seek(let ticks):
                await session.seekFromNavigation(to: Double(ticks) / 10_000_000)
            case .skip(let direction): await session.seekRelative(by: playbackSkips.offset(for: direction))
            case .previous, .next, .stop: break
            }
        }
        .onDisappear {
            cinemaAdvance?.cancel()
            pendingLiveChannel = nil
            channelSwitch?.cancel()
            stopPlayerSession()
        }
        .alert("SyncPlay", isPresented: Binding(
            get: { syncPlay?.coordinator.error != nil },
            set: { if !$0 { syncPlay?.coordinator.error = nil } }
        )) {
            Button("OK", role: .cancel) { syncPlay?.coordinator.error = nil }
        } message: {
            Text(syncPlay?.coordinator.error ?? "")
        }
        .alert("Streaming Quality Unavailable", isPresented: Binding(
            get: { session.streamingQualityError != nil },
            set: { if !$0 { session.streamingQualityError = nil } }
        ), presenting: session.streamingQualityError) { _ in
            Button("OK") { session.streamingQualityError = nil }
        } message: { error in
            Text(error)
        }
        .alert("Audio Track Unavailable", isPresented: Binding(
            get: { session.audioTrackError != nil },
            set: { if !$0 { session.audioTrackError = nil } }
        ), presenting: session.audioTrackError) { _ in
            Button("OK") { session.audioTrackError = nil }
        } message: { error in
            Text(error)
        }
        .alert("Subtitles Unavailable", isPresented: Binding(
            get: { session.subtitleError != nil },
            set: { if !$0 { session.subtitleError = nil } }
        ), presenting: session.subtitleError) { _ in
            Button("OK") { session.subtitleError = nil }
        } message: { error in
            Text(error)
        }
        .alert(
            session.prompt?.title ?? "",
            isPresented: Binding(get: { session.request.cinemaPreroll == nil && session.prompt != nil }, set: { _ in }),
            presenting: session.prompt
        ) { prompt in
            switch prompt {
            case .edit:
                Button("Play Without Edits") {
                    Task { await session.playWithoutEdits() }
                }
            case .playback(_, let canTranscode):
                #if MOONFIN_AETHER_COMPATIBILITY
                if session.canUseCompatibilityPlayback {
                    Button("Try Compatibility Playback") {
                        Task { try? await session.startCompatibilityPlayback() }
                    }
                }
                #endif
                if session.request.isLive {
                    Button("Retry") { Task { await session.start() } }
                } else if canTranscode {
                    Button {
                        Task { await session.start(transcode: true) }
                    } label: {
                        if session.hasExplicitPlexTracks {
                            Text("Try Plex Transcoding")
                        } else {
                            Text("Try Server Transcoding")
                        }
                    }
                }
            }
            Button("Close Player", role: .cancel) { close() }
        } message: { prompt in
            if case .playback = prompt, let failedLiveChannelName {
                Text("Failed to play \(failedLiveChannelName)")
            } else if session.hasExplicitPlexEmbeddedSubtitle, case .playback(_, true) = prompt {
                Text("\(prompt.message)\n\nPlex saves the selected tracks for this file when transcoding.")
            } else if session.hasExplicitPlexTracks, case .playback(_, true) = prompt {
                Text("\(prompt.message)\n\nPlex saves the selected audio for this file when transcoding.")
            } else {
                Text(prompt.message)
            }
        }
    }

    private var showsAudiobookSleepExpiry: Bool {
        #if os(tvOS)
        if showsAudiobookSleepReplacement { return false }
        #endif
        return session.expiredAudiobookSleep != nil
    }

    #if os(tvOS)
    private var canChooseTVAudiobookSleepReplacement: Bool {
        guard usesNativeAudiobookChapterList, let viewer = accounts?.active, !viewer.token.isEmpty else { return false }
        return session.request.matchesServerSession(viewer) && session.canReplaceExpiredAudiobookSleep
    }

    private func cancelTVAudiobookSleepReplacement() {
        guard showsAudiobookSleepReplacement else { return }
        session.resolveExpiredAudiobookSleep(resume: false, restart: false)
        showsAudiobookSleepReplacement = false
    }
    #endif

    private var failedLiveChannelName: String? {
        #if os(iOS)
        guard UIDevice.current.userInterfaceIdiom == .phone else { return nil }
        #endif
        #if os(iOS) || os(tvOS)
        let request = session.request
        if request.isLive, request.serverKind == .jellyfin, !request.title.isEmpty { return request.title }
        #endif
        return nil
    }

    #if os(iOS)
    private var castReceiver: GoogleCastReceiver? {
        guard let owner = castingSelection, authorizesGoogleCast(owner) else { return nil }
        return GoogleCastCoordinator.shared?.receiver(for: owner)
    }

    private var offersGoogleCast: Bool {
        guard GoogleCastCoordinator.shared != nil, !synchronized, !hasCompatibilityPlayback,
              !kidsModePolicy.enabled, session.offersGoogleCast,
              let account = accounts?.active else { return false }
        return session.request.belongsToGoogleCastProfile(account)
    }

    private func chooseGoogleCastReceiver() {
        if let owner = castingSelection, castReceiver != nil {
            googleCastSelection = owner
            return
        }
        guard offersGoogleCast, let accounts = accounts, let account = accounts.active else { return }
        googleCastSelection = .init(accountID: account.accountID, itemID: session.request.itemID,
                                    revision: accounts.activeProfileRevision)
    }

    private func authorizesGoogleCast(_ selection: GoogleCastCoordinator.Selection) -> Bool {
        guard let accounts = accounts, let account = accounts.active else { return false }
        return !accounts.kidsMode.isEnabled && !synchronized && !hasCompatibilityPlayback
            && accounts.activeProfileRevision == selection.revision && account.accountID == selection.accountID
            && session.request.itemID == selection.itemID && session.request.belongsToGoogleCastProfile(account)
    }

    private func applyCastTransport(_ command: RemoteReceiverEvent.Transport) async {
        guard let owner = castingSelection, let controller = GoogleCastCoordinator.shared else { return }
        let action: GoogleCastCommand
        switch command {
        case .pause: action = .pause
        case .resume: action = .play
        case .toggle: action = controller.progress.playing ? .pause : .play
        case .seek(let ticks): action = .seek(Double(ticks) / 10_000_000)
        case .skip(let direction): action = .seek(controller.progress.position + playbackSkips.offset(for: direction))
        case .previous, .next, .stop: return
        }
        await controller.command(action, owner: owner, isCurrent: { authorizesGoogleCast(owner) })
    }
    #endif

    private func playbackInformationDismissed() {
        restorePlaybackKeyboardFocus()
        #if os(iOS)
        // AVKit hides its moving transport under the sheet. Align the app's actions for the next picture tap.
        if usesAVKitVideoActions, session.player.timeControlStatus != .paused {
            actionChrome.expire(actionChrome.activityID)
        }
        #endif
    }

    private func restorePlaybackKeyboardFocus() {
        #if os(iOS)
        // The sheet can still own keyboard focus after its presentation binding changes.
        playerKeyboardFocused = false
        keyboardFocusRequest = UUID()
        #endif
    }

    private func changeAudiobookSpeed(_ speed: Double) {
        session.setAudiobookSpeed(speed)
        audiobookDefaultSpeed = session.audiobookSpeed
    }

    private func revealPlayerActions() {
        #if os(iOS)
        if usesPictureInPictureSurface || hasCompatibilityPlayback { actionChrome.reveal() }
        #endif
    }

    private var streamingQualityMenu: some View {
        Menu {
            Picker("Bitrate", selection: Binding(
                get: { session.streamingQuality },
                set: selectStreamingQuality
            )) {
                ForEach(StreamingQuality.allCases) { quality in Text(quality.title).tag(quality) }
            }
            .pickerStyle(.inline)
        } label: {
            Label("Bitrate", systemImage: "speedometer")
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.glass)
        .disabled(session.isChangingStreamingQuality)
        .accessibilityValue(Text(session.streamingQuality.title))
        .accessibilityIdentifier("playback.streamingQuality")
    }

    private func selectStreamingQuality(_ choice: StreamingQuality) {
        revealPlayerActions()
        Task {
            if let message = await streamingQualityFailure(for: choice) {
                session.streamingQualityError = message
            }
        }
    }

    private func streamingQualityFailure(for choice: StreamingQuality) async -> String? {
        do {
            try await session.changeStreamingQuality(choice)
            return nil
        } catch is CancellationError {
            return nil
        } catch {
            return (error as? PlaybackFailure)?.message ?? "The selected bitrate could not be loaded."
        }
    }

    #if os(tvOS)
    private var isTVJellyfinLiveQuality: Bool {
        session.request.isLive && session.request.serverKind == .jellyfin
    }

    private var canCloseLiveQualityPlayback: Bool {
        isApplyingTVStreamingQuality && isTVJellyfinLiveQuality
    }

    private var tvStreamingQualityPicker: some View {
        NavigationStack {
            List {
                if !session.request.isLive, let tvStreamingQualityError {
                    Text(tvStreamingQualityError).foregroundStyle(.secondary)
                }
                if isApplyingTVStreamingQuality && !isTVJellyfinLiveQuality {
                    ProgressView("Preparing Playback")
                }
                ForEach(StreamingQuality.allCases) { quality in
                    Button { applyTVStreamingQuality(quality) } label: {
                        HStack {
                            Text(quality.title)
                            Spacer()
                            if quality == session.streamingQuality {
                                Image(systemName: "checkmark").accessibilityHidden(true)
                            }
                        }
                    }
                    .disabled(isApplyingTVStreamingQuality)
                    .accessibilityAddTraits(quality == session.streamingQuality ? .isSelected : [])
                }
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                if canCloseLiveQualityPlayback {
                    ProgressView("Preparing Playback")
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 24)
                        .padding(.vertical, 8)
                        .accessibilityIdentifier("playback.quality.preparing")
                } else if session.request.isLive, let tvStreamingQualityError {
                    Text(tvStreamingQualityError)
                        .font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 24)
                        .padding(.vertical, 8)
                        .accessibilityIdentifier("playback.quality.error")
                }
            }
            .navigationTitle("Quality")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if canCloseLiveQualityPlayback {
                        Button("Close Player", action: close)
                    } else {
                        Button("Cancel") { showsTVStreamingQuality = false }
                            .disabled(isApplyingTVStreamingQuality)
                    }
                }
            }
        }
        .onExitCommand(perform: canCloseLiveQualityPlayback ? close : nil)
        .interactiveDismissDisabled(isApplyingTVStreamingQuality)
    }

    private func applyTVStreamingQuality(_ choice: StreamingQuality) {
        guard !isApplyingTVStreamingQuality, !session.request.isLive || usesTVNativeStreamingQuality else { return }
        tvStreamingQualityError = nil
        isApplyingTVStreamingQuality = true
        Task {
            let error = await streamingQualityFailure(for: choice)
            isApplyingTVStreamingQuality = false
            if let error {
                tvStreamingQualityError = error
            } else {
                showsTVStreamingQuality = false
            }
        }
    }
    #endif

    #if os(iOS)
    private func supplementalTransport(isPaused: Bool, actionID: String) -> some View {
        HStack {
            Button(playbackSkips.backward.title(for: .backward), systemImage: playbackSkips.backward.symbol(for: .backward)) {
                revealPlayerActions()
                Task { await session.seekRelative(by: playbackSkips.offset(for: .backward), fencesMarkerPrompts: true) }
            }
            Button(isPaused ? "Play" : "Pause", systemImage: isPaused ? "play.fill" : "pause.fill") {
                revealPlayerActions()
                session.togglePlayback()
            }
            .accessibilityIdentifier(actionID)
            Button(playbackSkips.forward.title(for: .forward), systemImage: playbackSkips.forward.symbol(for: .forward)) {
                revealPlayerActions()
                Task { await session.seekRelative(by: playbackSkips.offset(for: .forward), fencesMarkerPrompts: true) }
            }
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.glass)
        .padding()
    }
    #endif

    @ViewBuilder private var playbackSurface: some View {
        #if MOONFIN_AETHER_COMPATIBILITY
        if session.compatibilityPlayback != nil {
            AetherCompatibilityVideoSurface(session: session)
                .contentShape(Rectangle())
                .onTapGesture { playerSurfaceInteracted(.videoTap) }
        } else {
            nativePlaybackSurface
        }
        #else
        nativePlaybackSurface
        #endif
    }

    @ViewBuilder private var nativePlaybackSurface: some View {
        #if os(iOS)
        if usesPictureInPictureSurface {
            let fullPreview = fullTimelinePreview
            let compactPreview = compactTimelinePreview
            NativePictureInPictureSurface(player: session.player, videoFit: videoFitMode,
                                          scrubPreview: fullPreview.map { .full($0.image) } ?? compactPreview.map { .compact($0) },
                                          onScrubPreviewVisible: {
                                              fullPreview?.notifyVisible(ifCurrent: fullTimelinePreview)
                                              compactPreview?.notifyVisible(ifCurrent: compactTimelinePreview)
                                          },
                                          hidesPlaybackControls: controlsLock.ownsTransport
                                            || usesPausedDescriptionTransport || pausedDescription != nil,
                                          allowsAutomaticPictureInPicture: allowsAutomaticPictureInPicture,
                                          allowsVideoDoubleTap: allowsVideoDoubleTap,
                                          allowsVideoSpeedHold: pictureSpeedTarget != nil,
                                          allowsVideoBrightnessSwipe: allowsVideoBrightnessSwipe,
                                          onInteraction: playerSurfaceInteracted, onDisplayReadiness: { nativeVideoReady = $0 })
                .overlay { videoDoubleTapFeedback }
        } else {
            VideoPlayer(player: session.player)
        }
        #else
        let liveChannels = tvLiveChannels
        if !synchronized, session.request.isAudio, syncPlayAlbumActions != nil {
            TVVideoPlaybackSurface(player: session.player, speeds: [], selectedSpeed: session.videoPlaybackSpeed,
                                   onSelectSpeed: session.setVideoPlaybackSpeed,
                                   onOpenWatchTogether: canOpenTVAlbumGroup ? openTVAlbumGroup : nil)
        } else if !synchronized, !session.request.isAudio, !session.request.isLive || liveChannels != nil {
            if let liveChannels, liveChannels.session.kind == .jellyfin {
                let scope = LiveTVGuideProgramWatch(channelID: liveChannels.channelID, authorized: {
                    tvLiveChannels == liveChannels && channelSwitch == nil && authorizesLiveChannelSelection()
                }, tune: selectLiveGuideChannel)
                LiveTVPlaybackRecordingHost(client: LiveTVClient(session: liveChannels.session),
                                            channelID: liveChannels.channelID, guideScope: scope) {
                    airing, _, isOpening, open in
                    tvVideoPlaybackSurface(liveChannels: liveChannels,
                                           liveRecording: airing.map { .init(hasTimer: $0.timerID != nil, isOpening: isOpening) },
                                           onOpenRecording: open)
                }
            } else {
                tvVideoPlaybackSurface(liveChannels: liveChannels)
            }
        } else {
            VideoPlayer(player: session.player)
        }
        #endif
    }

    #if os(iOS)
    private func liveRecordingButton(for viewer: ServerSession) -> LiveTVPlaybackRecordingButton {
        let tunedChannel = session.request.itemID
        let client = LiveTVClient(session: viewer)
        guard UIDevice.current.userInterfaceIdiom == .phone, viewer.kind == .jellyfin else {
            return LiveTVPlaybackRecordingButton(client: client, channelID: tunedChannel)
        }
        return LiveTVPlaybackRecordingButton(client: client, channelID: tunedChannel, authorizesSeriesEdit: {
            authorizesLiveChannelSelection() && session.request.matchesServerSession(viewer)
                && session.request.itemID == tunedChannel && channelSwitch == nil && !session.isFinished
        })
    }
    #endif

    #if os(tvOS)
    private func tvVideoPlaybackSurface(liveChannels: TVVideoPlaybackSurface.LiveChannels?,
                                        liveRecording: TVVideoPlaybackSurface.LiveRecording? = nil,
                                        onOpenRecording: (() -> Void)? = nil) -> TVVideoPlaybackSurface {
        let canOpenGuide = liveChannels != nil && !session.isLoading && !session.isFinished
            && session.prompt == nil && channelSwitch == nil
        let liveFavorite = tvFavoriteChannel.map { _ in
            TVVideoPlaybackSurface.LiveFavorite(state: liveChannelFavorite.favorite,
                                                updating: liveChannelFavorite.operation != nil)
        }
        let hidesSpeed = usesTVJellyfinVideoPreferences && !TVPlayerButtons.speed.isShown(in: hiddenTVPlayerButtons)
        let speeds = session.request.isLive || hidesSpeed ? [] : session.videoPlaybackSpeedOptions
        return TVVideoPlaybackSurface(player: session.player, speeds: speeds,
                                      selectedSpeed: session.videoPlaybackSpeed, onSelectSpeed: session.setVideoPlaybackSpeed,
                                      onOpenEpisodes: canBrowseEpisodes ? openEpisodeBrowser : nil,
                                      onOpenTimeline: offersTVJellyfinTimeline ? openPlaybackNavigation : nil,
                                      chapters: isStandaloneJellyfinVideo && !hasCompatibilityPlayback
                                          && session.request.cinemaPreroll == nil && session.request.activeRecording == nil
                                          ? session.tvPlaybackChapters : [],
                                      onSelectChapter: session.selectTVChapter,
                                      chapterPreviews: usesTVJellyfinVideoPreferences ? session.tvChapterPreviews : [],
                                      loadChapterPreview: { preview, item in
                                          guard let viewer = accounts?.active, session.request.matchesServerSession(viewer) else { return nil }
                                          let image = await session.loadTVChapterPreview(preview, on: item)
                                          return accounts?.active == viewer ? image : nil
                                      },
                                      jellyfinHLSAudio: usesTVJellyfinVideoPreferences
                                        && TVPlayerButtons.audio.isShown(in: hiddenTVPlayerButtons)
                                        ? session.jellyfinHLSAudioMenu : nil,
                                      onSelectJellyfinHLSAudio: { id, item in
                                          guard usesTVJellyfinVideoPreferences else { return }
                                          await session.selectJellyfinHLSAudio(id, on: item)
                                      },
                                      videoFit: tvVideoFit,
                                      onCycleVideoFit: canCycleTVVideoFit ? cycleTVVideoFit : nil,
                                      externalSubtitleTab: canOpenTVExternalSubtitles ? TVExternalSubtitleControls(
                                          session: session, downloadTarget: canDownloadSubtitles ? subtitleSource : nil,
                                          initialDownloadLanguage: approvedSubtitleSearch?.initialLanguage ?? "eng",
                                          primarySize: tvJellyfinPrimaryCaptionSize,
                                          primaryOffset: tvJellyfinPrimaryCaptionOffset,
                                          secondaryColor: tvSecondaryCaptionColorBinding,
                                          secondarySize: tvSecondaryCaptionSizeBinding,
                                          secondarySpacing: tvSecondaryCaptionSpacingBinding,
                                          onPositionPreview: { showsTVPrimaryCaptionPositionPreview = $0 && canOpenTVExternalSubtitles },
                                          isDownloadCurrent: { canDownloadSubtitles && subtitleSource == $0 },
                                          onPrimarySeriesChoice: rememberTVPrimarySeriesSubtitle,
                                          onContentFocus: {
                                              isTVExternalSubtitlesFocused = $0 && canOpenTVExternalSubtitles
                                          }) : nil,
                                      castTab: playbackCastTab,
                                      onOpenQueue: tvPlaylistQueueAction,
                                      onVideoNext: tvVideoNextAction,
                                      onVideoPrevious: tvVideoPreviousAction,
                                      titleFavorite: offersTVJellyfinPlaybackActions && usesTVJellyfinVideoPreferences
                                        && TVPlayerButtons.favorite.isShown(in: hiddenTVPlayerButtons) ? titleFavorite : nil,
                                      playbackInformationTab: usesTVPlaybackInformationTab
                                        ? PlaybackInformationView(session: session, isTVContentTab: true) : nil,
                                      onOpenPlaybackInformation: usesTVNativePlaybackInformation && showsPlaybackInformationButton
                                        && !usesTVPlaybackInformationTab ? openTVNativePlaybackInformation : nil,
                                      onOpenStreamingQuality: canOpenTVNativeStreamingQuality ? openTVNativeStreamingQuality : nil,
                                      liveChannels: liveChannels,
                                      onOpenLiveChannels: liveChannels != nil && session.canSwitchLiveChannel && channelSwitch == nil
                                        ? { showsLiveChannels = true } : nil,
                                      onOpenLiveGuide: canOpenGuide ? { showsLiveGuide = true } : nil,
                                      onOpenLiveTimeline: canOpenGuide && usesTVLiveTimelineTransport && session.liveTVTimeShift != nil
                                        ? { showsTVLiveTimeShift = true } : nil,
                                      liveRecording: canOpenGuide ? liveRecording : nil, onOpenLiveRecording: onOpenRecording,
                                      liveFavorite: liveFavorite,
                                      onSelectLiveFavorite: { if tvFavoriteChannel != nil { liveChannelFavorite.select() } },
                                      onSelectLiveChannel: liveChannels != nil ? switchToLiveChannel : nil,
                                      onSelectMediaOption: isStandaloneJellyfinVideo && session.request.isEpisode
                                        ? rememberTVNativeSeriesTrack : nil,
                                      showsPlaybackControls: !usesTVCinemaControls,
                                      clickpadSeekMode: tvClickpadSeekMode)
    }

    private var tvClickpadSeekMode: TVClickpadSeekMode {
        usesTVJellyfinVideoPreferences ? clickpadSeekMode : .always
    }

    private var usesTVJellyfinVideoPreferences: Bool {
        guard isStandaloneJellyfinVideo, !hasCompatibilityPlayback,
              session.request.cinemaPreroll == nil, session.request.activeRecording == nil,
              let active = accounts?.active else { return false }
        return session.request.matchesServerSession(active)
    }
    #endif

    private var showsPlaybackInformationButton: Bool {
        #if os(tvOS)
        !usesTVJellyfinVideoPreferences || TVPlayerButtons.info.isShown(in: hiddenTVPlayerButtons)
        #elseif os(iOS)
        showsIPhonePlayerButton(.info)
        #else
        true
        #endif
    }

    private var usesTVNativePlaybackInformation: Bool {
        #if os(tvOS)
        session.playbackInformation != nil && (offersTVJellyfinPlaybackActions || offersTVJellyfinLivePlaybackActions)
        #else
        false
        #endif
    }

    private var showsStreamingQualityButton: Bool {
        #if os(tvOS)
        guard usesTVJellyfinVideoPreferences, session.request.isMovie || session.request.isEpisode else { return true }
        return TVPlayerButtons.quality.isShown(in: hiddenTVPlayerButtons)
        #elseif os(iOS)
        return showsIPhonePlayerButton(.quality)
        #else
        return true
        #endif
    }

    private var usesTVNativeStreamingQuality: Bool {
        #if os(tvOS)
        session.offersStreamingQuality && (offersTVJellyfinPlaybackActions || offersTVJellyfinLivePlaybackActions)
        #else
        false
        #endif
    }

    private var authorizesLivePlaybackInformationScope: Bool {
        #if os(tvOS)
        return offersTVJellyfinLivePlaybackActions
        #elseif os(iOS)
        guard UIDevice.current.userInterfaceIdiom == .phone, let liveTVSession, liveTVSession.kind == .jellyfin,
              session.request.isLive, session.request.matchesServerSession(liveTVSession),
              !synchronized, !hasCompatibilityPlayback, !session.isLoading, !session.isFinished,
              session.prompt == nil, channelSwitch == nil else { return false }
        return authorizesLiveChannelSelection()
        #endif
    }

    private var livePlaybackInformationScope: PlaybackInformationView.LiveScope? {
        guard authorizesLivePlaybackInformationScope, let viewer = liveTVSession,
              let item = session.player.currentItem else { return nil }
        let channelID = session.request.itemID
        return .init(identity: .init(viewer: viewer, channelID: channelID, itemID: ObjectIdentifier(item))) {
            authorizesLivePlaybackInformationScope && liveTVSession == viewer && session.request.itemID == channelID
                && session.player.currentItem === item
        }
    }

    #if os(tvOS)
    private var usesTVPlaybackInformationTab: Bool {
        usesTVJellyfinVideoPreferences && offersTVJellyfinPlaybackActions
            && showsPlaybackInformationButton && session.playbackInformation != nil && session.player.currentItem != nil
    }

    private func openTVNativePlaybackInformation() {
        guard usesTVNativePlaybackInformation, showsPlaybackInformationButton,
              !usesTVPlaybackInformationTab else { return }
        showsPlaybackInformation = true
    }

    private var canOpenTVNativeStreamingQuality: Bool {
        usesTVNativeStreamingQuality && showsStreamingQualityButton && !session.isChangingStreamingQuality
    }

    private func openTVNativeStreamingQuality() {
        guard canOpenTVNativeStreamingQuality else { return }
        showsTVStreamingQuality = true
    }

    private var playbackCastTab: TVPlaybackCastCredits? {
        guard offersTVJellyfinPlaybackActions, let tvPlaybackCast, tvPlaybackCast.isCurrent() else { return nil }
        return TVPlaybackCastCredits(people: tvPlaybackCast.people, catalog: tvPlaybackCast.catalog,
                                  isPreparing: isOpeningTVCastPerson, stopRefused: tvCastStopRefused,
                                  onFocusChanged: { isTVCastFocused = $0 }, onSelect: openTVCastPerson, onClose: close)
    }

    private func openTVCastPerson(_ person: MediaItem.Person) {
        guard let tvPlaybackCast, tvPlaybackCast.isCurrent(), tvPlaybackCast.people.contains(person),
              offersTVJellyfinPlaybackActions, !isOpeningTVCastPerson, !session.isChangingStreamingQuality else { return }
        tvCastStopRefused = false
        isOpeningTVCastPerson = true
        Task {
            let accepted = tvPlaybackCast.isCurrent() ? await session.confirmJellyfinStopForQueueSelection() : false
            isOpeningTVCastPerson = false
            if defersTVCastClose {
                defersTVCastClose = false
                if !accepted { session.stop() }
                return
            }
            guard tvPlaybackCast.isCurrent() else { return }
            guard accepted else {
                tvCastStopRefused = true
                return
            }
            if !tvPlaybackCast.openPerson(person) { close() }
        }
    }

    private var usesTVCinemaControls: Bool {
        guard session.request.serverKind == .jellyfin, !synchronized, !session.isFinished, session.prompt == nil else { return false }
        let duration = session.navigationDuration ?? session.request.runtimeTicks.map { Double($0) / 10_000_000 }
        return CinemaSkipWindow.offersButton(preroll: session.request.cinemaPreroll, duration: duration)
    }

    private var tvVideoFit: PlaybackVideoFit? {
        guard isStandaloneJellyfinVideo, !hasCompatibilityPlayback, session.request.cinemaPreroll == nil,
              !session.request.accessToken.isEmpty, let accountID = session.request.accountID else { return nil }
        return tvVideoFitOverride ?? PlaybackVideoFitPreferences(data: videoFitData).mode(for: accountID)
    }

    private var canCycleTVVideoFit: Bool {
        offersTVJellyfinPlaybackActions && tvVideoFit != nil
            && (!usesTVJellyfinVideoPreferences || TVPlayerButtons.zoom.isShown(in: hiddenTVPlayerButtons))
    }

    private func cycleTVVideoFit() {
        guard canCycleTVVideoFit, let mode = tvVideoFit else { return }
        tvVideoFitOverride = mode.next
    }

    private var offersTVJellyfinPlaybackActions: Bool {
        isStandaloneJellyfinVideo && !hasCompatibilityPlayback && !session.isLoading && !session.isFinished
            && !isPresentingNextUp && session.prompt == nil && session.request.cinemaPreroll == nil
    }

    private var offersTVJellyfinLivePlaybackActions: Bool {
        guard let liveChannels = tvLiveChannels, liveChannels.session.kind == .jellyfin,
              session.request.matchesServerSession(liveChannels.session), !hasCompatibilityPlayback,
              !session.isLoading, !session.isFinished, session.prompt == nil, channelSwitch == nil else { return false }
        return authorizesLiveChannelSelection()
    }
    #endif

    private var usesTVPlaylistQueue: Bool {
        #if os(tvOS)
        (isPlaylistQueue || isCollectionQueue) && isStandaloneJellyfinVideo
        #else
        false
        #endif
    }

    private var replayButton: some View {
        Button("Play Again", systemImage: "arrow.counterclockwise") {
            guard allowsReplayAfterCompletion else { return }
            if let onReplay {
                onReplay()
            } else {
                Task { await session.replay() }
            }
        }
        .buttonStyle(.borderedProminent)
    }

    private func openPlaybackQueue(confirmingJellyfinStop: Bool) {
        guard let onShowQueue else { return }
        if confirmingJellyfinStop {
            let session = session
            onShowQueue { await session.confirmJellyfinStopForQueueSelection() }
        } else {
            onShowQueue(nil)
        }
    }

    #if os(iOS) || os(tvOS)
    private var activeEpisodeVideoSteps: EpisodeVideoSteps? {
        #if os(iOS)
        guard UIDevice.current.userInterfaceIdiom == .phone, castReceiver == nil,
              !session.player.isExternalPlaybackActive else { return nil }
        #endif
        guard !synchronized, !hasCompatibilityPlayback, !isPresentingNextUp,
              session.offersVideoSteps, let steps = episodeVideoSteps, steps.isCurrent(),
              session.hasExactJellyfinEpisodeChapters || steps.usesDownloadedOriginal else { return nil }
        return steps
    }

    #if os(iOS)
    @ViewBuilder private var iPhoneEpisodeStepMenu: some View {
        if let steps = activeEpisodeVideoSteps {
            Menu {
                Button("Previous", systemImage: "backward.end", action: stepToPreviousChapterOrEpisode)
                    .accessibilityHint(Text("Go to the previous chapter or episode"))
                Button("Next", systemImage: "forward.end", action: stepToNextChapterOrEpisode)
                    .accessibilityHint(Text("Go to the next chapter or episode"))
                    .disabled(nextEpisodeVideoStep(using: steps) == nil)
            } label: {
                Label("Chapter and Episode Navigation", systemImage: "forward.end")
                    .labelStyle(.iconOnly)
                    .frame(width: 44, height: 44)
            }
            .buttonStyle(.glass)
            .accessibilityIdentifier("playback.episodeSteps")
        }
    }

    #endif

    private func nextEpisodeVideoStep(using steps: EpisodeVideoSteps) -> PlaybackNavigationMetadata.VideoNextStep? {
        session.navigation.videoNextStep(at: session.navigationPosition, hasNext: steps.next != nil,
                                          terminalDuration: steps.isAtEnd() ? session.navigationDuration : nil)
    }

    private func stepToPreviousChapterOrEpisode() {
        guard session.canStepVideo, let steps = activeEpisodeVideoSteps else { return }
        revealPlayerActions()
        switch session.navigation.videoPreviousStep(at: session.navigationPosition, hasPrevious: steps.previous != nil) {
        case .seek(let position):
            Task { await session.seekFromNavigation(to: position, fencesMarkerPrompts: true) }
        case .previousOccurrence:
            steps.previous?(session.jellyfinEpisodeStepIntent(), session.permitsDownloadedOriginalAtEpisodeSwitch) {
                await session.retireJellyfinPlaybackForEpisodeStep(usesDownloadedOriginal: steps.usesDownloadedOriginal)
            }
        }
    }

    private func stepToNextChapterOrEpisode() {
        guard session.canStepVideo, let steps = activeEpisodeVideoSteps, let target = nextEpisodeVideoStep(using: steps) else { return }
        revealPlayerActions()
        switch target {
        case .seek(let position):
            Task { await session.seekFromNavigation(to: position, fencesMarkerPrompts: true) }
        case .nextOccurrence:
            steps.next?(session.jellyfinEpisodeStepIntent(), session.permitsDownloadedOriginalAtEpisodeSwitch) {
                await session.retireJellyfinPlaybackForEpisodeStep(usesDownloadedOriginal: steps.usesDownloadedOriginal)
            }
        }
    }

    #endif

    #if os(iOS)
    private func standalonePhoneSeriesTrackMemory<Choice>(
        _ remember: @escaping (Choice, ServerSession) -> Void
    ) -> ((Choice) -> Void)? {
        guard UIDevice.current.userInterfaceIdiom == .phone, session.request.serverKind == .jellyfin,
              !synchronized, !isPresentingNextUp, !kidsModePolicy.enabled,
              let accounts, let viewer = accounts.active, session.request.matchesServerSession(viewer) else { return nil }
        let revision = accounts.activeProfileRevision
        return { choice in
            guard accounts.active == viewer, accounts.activeProfileRevision == revision,
                  !accounts.kidsMode.isEnabled else { return }
            remember(choice, viewer)
        }
    }
    #endif

    private var standalonePhoneSubtitleMemory: ((PrimarySeriesSubtitleAction) -> Void)? {
        #if os(iOS)
        standalonePhoneSeriesTrackMemory(rememberPrimarySeriesSubtitle)
        #else
        nil
        #endif
    }

    private var standalonePhoneAudioMemory: ((NativeMediaTrack.ID) -> Void)? {
        #if os(iOS)
        standalonePhoneSeriesTrackMemory { id, viewer in
            if let choices = session.updatedSeriesAudio(for: id, viewer: viewer, data: seriesAudioChoices) {
                seriesAudioChoices = choices
            }
        }
        #else
        nil
        #endif
    }

    private func rememberPrimarySeriesSubtitle(_ action: PrimarySeriesSubtitleAction, for viewer: ServerSession) {
        guard let choices = session.updatedPrimarySeriesSubtitles(for: action, viewer: viewer,
                                                                  data: primarySeriesSubtitleChoices) else { return }
        primarySeriesSubtitleChoices = choices
    }

    #if os(tvOS)
    private var authorizesTVStandaloneMovieSteps: Bool {
        guard !isCollectionQueue, session.request.isMovie, !hasCompatibilityPlayback,
              kidsModePolicy.allows(.play), let viewer = accounts?.active else { return false }
        return session.request.matchesServerSession(viewer)
    }

    private var activeTVVideoSteps: TVVideoSteps? {
        guard isStandaloneJellyfinVideo, session.request.cinemaPreroll == nil,
              !isPresentingNextUp, session.offersVideoSteps else { return nil }
        if isPlaylistQueue { return tvPlaylistSteps }
        guard authorizesTVStandaloneMovieSteps else { return nil }
        return TVVideoSteps(next: nil, previous: nil, isAtEnd: { authorizesTVStandaloneMovieSteps })
    }

    private var tvVideoNextAction: (() -> Void)? {
        if let steps = activeEpisodeVideoSteps {
            return nextEpisodeVideoStep(using: steps) == nil ? nil : stepToNextChapterOrEpisode
        }
        func target(for steps: TVVideoSteps) -> PlaybackNavigationMetadata.VideoNextStep? {
            session.navigation.videoNextStep(at: session.navigationPosition, hasNext: steps.next != nil,
                                              terminalDuration: steps.isAtEnd() ? session.navigationDuration : nil)
        }
        guard let steps = activeTVVideoSteps, target(for: steps) != nil else { return nil }
        return {
            guard session.canStepVideo, let steps = activeTVVideoSteps, let step = target(for: steps) else { return }
            switch step {
            case .seek(let position):
                Task { await session.seekFromNavigation(to: position) }
            case .nextOccurrence:
                steps.next? { await session.confirmJellyfinStopForQueueSelection() }
            }
        }
    }

    private var tvVideoPreviousAction: (() -> Void)? {
        if activeEpisodeVideoSteps != nil { return stepToPreviousChapterOrEpisode }
        guard activeTVVideoSteps != nil else { return nil }
        return {
            guard session.canStepVideo, let steps = activeTVVideoSteps else { return }
            switch session.navigation.videoPreviousStep(at: session.navigationPosition, hasPrevious: steps.previous != nil) {
            case .seek(let position):
                Task { await session.seekFromNavigation(to: position) }
            case .previousOccurrence:
                steps.previous? { await session.confirmJellyfinStopForQueueSelection() }
            }
        }
    }

    private var tvPlaylistQueueAction: (() -> Void)? {
        guard usesTVPlaylistQueue, !session.isLoading, !session.isFinished,
              !isPresentingNextUp, session.prompt == nil, onShowQueue != nil else { return nil }
        return { openPlaybackQueue(confirmingJellyfinStop: true) }
    }

    private var isStandaloneJellyfinVideo: Bool {
        session.request.serverKind == .jellyfin && session.request.serverURL != nil && session.request.localURL == nil
            && !synchronized && !session.request.isAudio && !session.request.isLive
    }

    private var offersTVJellyfinTimeline: Bool {
        isStandaloneJellyfinVideo && (session.offersNavigation || canSeekBackwardFromTVTimeline)
    }

    private var canSeekBackwardFromTVTimeline: Bool {
        guard isStandaloneJellyfinVideo, !hasCompatibilityPlayback, !isPresentingNextUp,
              !session.isLoading, !session.isFinished, session.prompt == nil,
              session.player.currentItem?.status == .readyToPlay, let duration = session.navigationDuration else { return false }
        return duration.isFinite && duration > 0
    }

    private var jellyfinTVCaptionAccountID: String? {
        guard isStandaloneJellyfinVideo, !session.request.accessToken.isEmpty, !session.request.userID.isEmpty,
              let accountID = session.request.accountID, !accountID.isEmpty else { return nil }
        return accountID
    }

    private var tvJellyfinPrimaryCaptionSize: Binding<Double>? {
        guard let accountID = jellyfinTVCaptionAccountID else { return nil }
        return Binding(get: { primaryCaptionAppearance.renderedTextSize }, set: { updated in
            guard jellyfinTVCaptionAccountID == accountID, canOpenTVExternalSubtitles else { return }
            var sizes = JellyfinTVCaptionPreferences(data: jellyfinTVCaptionPreferences)
            sizes.setSize(updated, for: accountID, isHDR: session.playbackInformation?.usesHDRCaptionProfile == true,
                          separatesHDR: separatesHDRCaptionAppearance)
            jellyfinTVCaptionPreferences = sizes.data
        })
    }

    private var tvJellyfinPrimaryCaptionOffset: Binding<Double>? {
        guard let accountID = jellyfinTVCaptionAccountID else { return nil }
        return Binding(get: { primaryCaptionAppearance.verticalOffset }, set: { updated in
            guard jellyfinTVCaptionAccountID == accountID, canOpenTVExternalSubtitles else { return }
            var preferences = JellyfinTVCaptionPreferences(data: jellyfinTVCaptionPreferences)
            preferences.setOffset(updated, for: accountID, isHDR: session.playbackInformation?.usesHDRCaptionProfile == true,
                                  separatesHDR: separatesHDRCaptionAppearance)
            jellyfinTVCaptionPreferences = preferences.data
        })
    }

    private var tvSecondaryCaptionColor: JellyfinSecondaryCaptionColors.Choice? {
        guard let accountID = jellyfinTVCaptionAccountID else { return nil }
        return JellyfinSecondaryCaptionColors(data: jellyfinTVSecondaryCaptionColors).choice(
            for: accountID, legacy: SecondarySubtitleAppearance(data: legacySecondarySubtitleAppearance).foreground
        )
    }

    private var tvSecondaryCaptionColorBinding: Binding<JellyfinSecondaryCaptionColors.Choice>? {
        tvSecondaryCaptionBinding(read: { tvSecondaryCaptionColor ?? .matchPrimary }) { accountID, choice in
            var preferences = JellyfinSecondaryCaptionColors(data: jellyfinTVSecondaryCaptionColors)
            preferences.set(choice, for: accountID)
            jellyfinTVSecondaryCaptionColors = preferences.data
        }
    }

    private var tvSecondaryCaptionSizeAdjustment: Double? {
        guard let accountID = jellyfinTVCaptionAccountID else { return nil }
        return JellyfinSecondaryCaptionSizes(data: jellyfinTVSecondaryCaptionSizes).adjustment(for: accountID)
    }

    private var tvSecondaryCaptionSizeBinding: Binding<Double>? {
        tvSecondaryCaptionBinding(read: {
            tvSecondaryCaptionSizeAdjustment ?? JellyfinSecondaryCaptionSizes.legacyAdjustment(
                absolute: SecondarySubtitleAppearance(data: legacySecondarySubtitleAppearance).textSize,
                primary: primaryCaptionAppearance.renderedTextSize
            )
        }) { accountID, adjustment in
            var preferences = JellyfinSecondaryCaptionSizes(data: jellyfinTVSecondaryCaptionSizes)
            preferences.setAdjustment(adjustment, for: accountID)
            jellyfinTVSecondaryCaptionSizes = preferences.data
        }
    }

    private var tvSecondaryCaptionSpacing: Double? {
        guard let accountID = jellyfinTVCaptionAccountID else { return nil }
        return JellyfinSecondaryCaptionSpacing(data: jellyfinTVSecondaryCaptionSpacing).offset(
            for: accountID, legacy: SecondarySubtitleAppearance(data: legacySecondarySubtitleAppearance).separation
        )
    }

    private var tvSecondaryCaptionSpacingBinding: Binding<Double>? {
        tvSecondaryCaptionBinding(read: { tvSecondaryCaptionSpacing ?? 0 }) { accountID, offset in
            var preferences = JellyfinSecondaryCaptionSpacing(data: jellyfinTVSecondaryCaptionSpacing)
            preferences.setOffset(offset, for: accountID)
            jellyfinTVSecondaryCaptionSpacing = preferences.data
        }
    }

    private func tvSecondaryCaptionBinding<Value>(read: @escaping () -> Value,
                                                  write: @escaping (String, Value) -> Void) -> Binding<Value>? {
        guard let accountID = jellyfinTVCaptionAccountID, let accounts, let viewer = accounts.active,
              session.request.matchesServerSession(viewer) else { return nil }
        let revision = accounts.activeProfileRevision
        return Binding(get: read, set: { value in
            guard accounts.active == viewer, accounts.activeProfileRevision == revision, canOpenTVExternalSubtitles else { return }
            write(accountID, value)
        })
    }

    private var canOpenTVExternalSubtitles: Bool {
        isStandaloneJellyfinVideo && !session.request.accessToken.isEmpty && !session.isLoading && !session.isFinished
            && !isPresentingNextUp && session.prompt == nil && !session.isSwitchingBurnedSubtitle
            && (!session.externalSubtitleTracks.isEmpty || !session.streamedJellyfinEmbeddedPGSTracks.isEmpty
                || !offeredSecondarySubtitles.isEmpty || canDownloadSubtitles)
    }

    private func rememberTVPrimarySeriesSubtitle(_ action: PrimarySeriesSubtitleAction) {
        guard isStandaloneJellyfinVideo, !kidsModePolicy.enabled, let viewer = accounts?.active else { return }
        rememberPrimarySeriesSubtitle(action, for: viewer)
    }

    private func rememberTVNativeSeriesTrack(_ option: AVMediaSelectionOption?, in group: AVMediaSelectionGroup) {
        if let action = session.primarySeriesSubtitleAction(option, in: group) {
            rememberTVPrimarySeriesSubtitle(action)
        } else if isStandaloneJellyfinVideo, !isPresentingNextUp, !kidsModePolicy.enabled, let viewer = accounts?.active,
                  let choices = session.updatedSeriesAudio(for: option, in: group, viewer: viewer, data: seriesAudioChoices) {
            seriesAudioChoices = choices
        }
    }

    private var tvLiveChannels: TVVideoPlaybackSurface.LiveChannels? {
        guard session.request.isLive, !synchronized, let liveTVSession, liveTVSession.kind != .plex,
              onLiveChannelSelected != nil else { return nil }
        return .init(session: liveTVSession, channelID: session.request.itemID)
    }

    private var usesTVLiveTimelineTransport: Bool {
        tvLiveChannels?.session.kind == .jellyfin && !hasCompatibilityPlayback
    }

    private var tvFavoriteChannel: TVVideoPlaybackSurface.LiveChannels? {
        guard let channel = tvLiveChannels, channel.session.kind == .jellyfin, session.canSwitchLiveChannel,
              channelSwitch == nil, authorizesLiveChannelSelection() else { return nil }
        return channel
    }

    private func liveTVPresentation(_ content: some View) -> some View {
        content.sheet(isPresented: $showsTVLiveTimeShift) {
            NavigationStack {
                LiveTVTimeShiftPanel(session: session, onInteraction: revealPlayerActions)
            }
        }
        .task(id: tvFavoriteChannel == nil ? nil : liveChannelFavorite.operation) {
            guard let channel = tvFavoriteChannel, let operation = liveChannelFavorite.operation else { return }
            let scope = LiveTVGuideProgramWatch(channelID: channel.channelID,
                                                authorized: { tvFavoriteChannel == channel }, tune: selectLiveGuideChannel)
            _ = await liveChannelFavorite.perform(operation, client: LiveTVClient(session: channel.session), scope: scope)
        }
        .onChange(of: showsLiveGuide || showsLiveChannels) { wasBrowsing, isBrowsing in
            if wasBrowsing, !isBrowsing, tvFavoriteChannel != nil { liveChannelFavorite.refresh() }
        }
        .alert("Favorite Channel", isPresented: Binding(
            get: { liveChannelFavorite.error != nil }, set: { if !$0 { liveChannelFavorite.error = nil } }
        )) {
            Button("OK", role: .cancel) { liveChannelFavorite.error = nil }
        } message: { Text(liveChannelFavorite.error ?? "") }
    }
    #endif

    private var audiobookEndPosition: Double? {
        guard canEndAudiobookFile, session.request.isAudiobook, !session.request.isLive,
              !hasCompatibilityPlayback, !session.isLoading, !session.isFinished, session.prompt == nil,
              !session.hasNextAudioChapter else { return nil }
        return session.navigationDuration
    }

    private func advanceAudioItem() {
        if let end = audiobookEndPosition {
            let session = session
            Task { await session.seekFromNavigation(to: end) }
        } else if let onAdvanceAudiobookFile {
            let session = session
            guard session.request.isAudiobook, !session.hasNextAudioChapter else { return }
            onAdvanceAudiobookFile { await session.confirmJellyfinStopForQueueSelection() }
        } else {
            _ = onQueueStep?(.next)
        }
    }

    private func openPlaybackNavigation() {
        #if os(tvOS)
        let stagesJellyfinTimeline = canSeekBackwardFromTVTimeline
        #else
        let stagesJellyfinTimeline = false
        #endif
        let offersTimeline = session.offersNavigation || stagesJellyfinTimeline
        guard !synchronized, offersTimeline, !showsNavigation else { return }
        session.pauseForNavigation(when: !stagesJellyfinTimeline)
        showsNavigation = true
    }

    private func finishPlaybackNavigation() {
        #if os(tvOS)
        fullTVTimelinePreview = nil
        #endif
        session.resumeAfterNavigation()
    }

    private var canBrowseEpisodes: Bool {
        let changesCappedPlexStream = session.request.serverKind == .plex && session.request.maxStreamingBitrate != nil
            && (session.isSwitchingCappedPlexAudio || session.isSwitchingBurnedSubtitle || session.isChangingStreamingQuality)
        return !synchronized && onShowEpisodes != nil && !session.isLoading && session.prompt == nil && !changesCappedPlexStream
    }

    private func openEpisodeBrowser() {
        guard canBrowseEpisodes else { return }
        let session = session
        onShowEpisodes?(PlaybackEpisodeStop(allowsDownloadedOriginal: { session.permitsDownloadedOriginalAtEpisodeSwitch }) { requirement in
            await session.stopForEpisodeSwitch(requiring: requirement)
        })
    }

    #if os(iOS)
    private struct PhoneCastPresentation: Identifiable {
        let id = UUID()
        let item: AVPlayerItem
        let profileRevision: UUID
        let credits: [MediaItem.Person]
    }

    private var currentPhoneCastCredits: [MediaItem.Person] {
        guard let scope = iPhonePlaybackCast else { return [] }
        if case .movie = scope.title, let credits = scope.credits, !credits.isEmpty { return credits }
        return resolvedPhoneCastCredits
    }

    private func resolvePhoneCastCredits() async {
        resolvedPhoneCastCredits = []
        guard let scope = iPhonePlaybackCast, !synchronized, let revision = accounts?.activeProfileRevision else { return }

        func isCurrent() -> Bool {
            !Task.isCancelled && scope.isCurrent() && accounts?.activeProfileRevision == revision
                && iPhonePlayerButtonsViewer == scope.owner
        }

        guard isCurrent() else { return }
        let credits: [MediaItem.Person]?
        switch scope.title {
        case .movie(let movie):
            guard scope.credits?.isEmpty != false, let loaded = try? await scope.catalog.details(for: movie),
                  loaded.type == "Movie" else { return }
            credits = (loaded.people ?? []).filter { !$0.id.isEmpty }
        case .episode(let episode):
            if let episode, let server = scope.catalog.server {
                credits = await JellyfinEpisodeCast.load(for: episode, episodePeople: scope.credits,
                                                         using: server, isCurrent: isCurrent)
            } else {
                credits = JellyfinEpisodeCast.merge(episodePeople: scope.credits ?? [], parentActors: [])
            }
        }
        if isCurrent(), let credits { resolvedPhoneCastCredits = credits }
    }

    private var canOpenPhoneCast: Bool {
        guard let scope = iPhonePlaybackCast, iPhonePlayerButtonsViewer == scope.owner,
              !currentPhoneCastCredits.isEmpty else { return false }
        return scope.isCurrent() && !synchronized && !kidsModePolicy.enabled && !hasCompatibilityPlayback
            && usesPictureInPictureSurface && nativeVideoReady && !session.isLoading && !session.isFinished
            && !isPresentingNextUp && session.prompt == nil && !showsSubtitleAdjustmentPanel && castReceiver == nil
            && !session.player.isExternalPlaybackActive
    }

    private func isCurrentPhoneCast(_ presentation: PhoneCastPresentation, scope: IPhonePlaybackCast) -> Bool {
        phoneCastPresentation?.id == presentation.id && accounts?.active == scope.owner
            && accounts?.activeProfileRevision == presentation.profileRevision
            && session.player.currentItem === presentation.item && !session.isFinished && scope.isCurrent()
    }

    @ViewBuilder private var phoneTitleFavoriteButton: some View {
        if let titleFavorite, iPhonePlayerButtonsViewer != nil, !synchronized, !hasCompatibilityPlayback,
           usesPictureInPictureSurface, nativeVideoReady, !session.isLoading, !session.isFinished,
           !isPresentingNextUp, session.prompt == nil, !showsSubtitleAdjustmentPanel, castReceiver == nil,
           !session.player.isExternalPlaybackActive {
            let isFavorite = titleFavorite.state.isFavorite
            let label = isFavorite ? LocalizedStringKey("Remove from Favorites") : LocalizedStringKey("Add to Favorites")
            Button {
                revealPlayerActions()
                titleFavorite.select(isFavorite)
            } label: {
                Label(label, systemImage: isFavorite ? "heart.fill" : "heart")
                    .labelStyle(.iconOnly)
                    .frame(width: 44, height: 44)
                    .glassEffect(.regular.interactive(), in: .circle)
                    .contentShape(.interaction, Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(titleFavorite.state.isUpdating)
            .accessibilityIdentifier("playback.favorite.toggle")
        }
    }

    @ViewBuilder private var phoneCastButton: some View {
        if canOpenPhoneCast {
            Button(action: openPhoneCast) {
                Label("Cast & Crew", systemImage: "person.2")
                    .labelStyle(.iconOnly)
                    .frame(width: 44, height: 44)
                    .glassEffect(.regular.interactive(), in: .circle)
                    .contentShape(.interaction, Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("playback.castAndCrew.open")
        }
    }

    private func openPhoneCast() {
        guard canOpenPhoneCast, let item = session.player.currentItem, let revision = accounts?.activeProfileRevision else { return }
        revealPlayerActions()
        phoneCastPresentation = PhoneCastPresentation(item: item, profileRevision: revision, credits: currentPhoneCastCredits)
    }

    private func pauseForPhoneCastPerson() {
        pausedForPhoneCastPerson = session.player.timeControlStatus != .paused
        session.applyRemotePlayback(.pause)
    }

    private func phoneCastDismissed() {
        // AVKit hides its transport when Cast pauses the moving picture under the sheet.
        if pausedForPhoneCastPerson, usesAVKitVideoActions { actionChrome.expire(actionChrome.activityID) }
        pausedForPhoneCastPerson = false
        playbackInformationDismissed()
    }

    private var keepsPlayerActionsVisible: Bool {
        (!usesPictureInPictureSurface && !hasCompatibilityPlayback) || voiceOverEnabled || session.isLoading || session.isFinished
            || session.prompt != nil || session.subtitleError != nil || session.audioTrackError != nil
            || session.liveRecoveryAttempt != nil
            || showsNavigation || showsPlaybackInformation || showsSubtitleAdjustmentPanel || showsLiveChannels
            || phoneCastPresentation != nil
            || showsLiveGuide || subtitleDownload != nil || channelSwitch != nil || channelError != nil
            || isPresentingNextUp || session.request.cinemaPreroll != nil
    }

    private var showsPlayerActions: Bool {
        !controlsLock.isLocked && (keepsPlayerActionsVisible || actionChrome.isVisible)
    }

    private var offersControlsLock: Bool {
        UIDevice.current.userInterfaceIdiom == .phone && usesPictureInPictureSurface && nativeVideoReady
            && session.request.serverKind == .jellyfin && session.request.localURL == nil && !session.request.isLive
            && !kidsModePolicy.enabled && !session.isLoading && !session.isFinished && session.prompt == nil
            && session.request.cinemaPreroll == nil && !isPresentingNextUp && castReceiver == nil
            && !session.player.isExternalPlaybackActive
            && PlaybackControlsLockPreferences(data: controlsLockData).isEnabled(for: session.request.accountID)
    }

    private func lockPlaybackControls(revealingHint: Bool) {
        guard offersControlsLock, !controlsLock.isLocked else { return }
        controlsLock.lock(revealingHint: revealingHint)
    }

    private func unlockPlaybackControls() {
        controlsLock.unlock()
        actionChrome.reveal()
    }

    private var eligiblePauseDescription: PlaybackPauseDescription? {
        guard usesPictureInPictureSurface, nativeVideoReady, !kidsModePolicy.enabled, !voiceOverEnabled,
              session.request.serverKind == .jellyfin, !session.request.isAudio, !session.request.isLive,
              session.request.cinemaPreroll == nil, !session.player.isExternalPlaybackActive,
              PlaybackPauseDescriptionPreferences(data: pauseDescriptionData).showsDescription(for: session.request.accountID)
        else { return nil }
        return session.request.pauseDescription
    }

    private var pausedDescription: PlaybackPauseDescription? {
        guard transportStatus == .paused, !showsPlayerActions, !isTransportDragging else { return nil }
        return eligiblePauseDescription
    }

    private var showsDownloadedCompatibilityTimeline: Bool {
        #if MOONFIN_AETHER_COMPATIBILITY
        hasCompatibilityPlayback && session.request.downloadedMatroskaPlayback != nil
        #else
        false
        #endif
    }

    private var showsVideoTimeline: Bool {
        (usesPictureInPictureSurface || hasCompatibilityPlayback) && !session.request.isLive && !session.isLoading && !session.isFinished
            && session.prompt == nil && session.request.cinemaPreroll == nil
            && showsPlayerActions && !showsSubtitleAdjustmentPanel
    }

    private func videoTimelineSample() -> VideoPlaybackTimelineSample? {
        #if MOONFIN_AETHER_COMPATIBILITY
        if let playback = session.compatibilityPlayback {
            return playback.timelineSample(rate: Double(session.videoPlaybackSpeed.rawValue))
        }
        #endif
        guard let duration = session.navigationDuration else { return nil }
        return VideoPlaybackTimelineSample(position: session.navigationPosition, duration: duration,
                                           seekRange: 0...duration, rate: Double(session.videoPlaybackSpeed.rawValue))
    }

    private var iPhoneJellyfinTimelineStoryboard: VideoTimelineStoryboardSource? {
        guard UIDevice.current.userInterfaceIdiom == .phone, usesPictureInPictureSurface,
              let accounts, let active = accounts.active, active.kind == .jellyfin,
              session.request.matchesServerSession(active) else { return nil }
        let revision = accounts.activeProfileRevision
        return session.jellyfinTimelineStoryboard {
            accounts.activeProfileRevision == revision && accounts.active.map(session.request.matchesServerSession) == true
        }
    }

    private var plexTimelineStoryboard: VideoTimelineStoryboardSource? {
        guard let accounts, let active = accounts.active, active.kind == .plex,
              session.request.matchesServerSession(active) else { return nil }
        let layout = VideoPlaybackTimePreferences(data: videoTimelineData).layout(for: active.accountID)
        guard layout.plexSeekPreview, layout.storyboard.mode.showsPreview,
              layout.storyboard.mode != .full || (usesPictureInPictureSurface && !hasCompatibilityPlayback) else { return nil }
        let revision = accounts.activeProfileRevision
        return session.plexTimelineStoryboard {
            accounts.activeProfileRevision == revision && accounts.active.map(session.request.matchesServerSession) == true
        }
    }

    private var videoTimelineStoryboard: VideoTimelineStoryboardSource? {
        iPhoneJellyfinTimelineStoryboard ?? plexTimelineStoryboard
    }

    private var fullTimelinePreview: VideoTimelineFullStoryboardFrame? {
        guard usesPictureInPictureSurface, let frame = fullStoryboardFrame, showsVideoTimeline,
              VideoPlaybackTimePreferences(data: videoTimelineData).layout(for: session.request.accountID).storyboard.mode == .full,
              frame.canPresent(on: videoTimelineStoryboard?.scope, whileDragging: isTransportDragging) else { return nil }
        return frame
    }

    private var compactTimelinePreview: VideoTimelineCompactStoryboardFrame? {
        guard let frame = compactStoryboardFrame, showsVideoTimeline,
              VideoPlaybackTimePreferences(data: videoTimelineData)
                .layout(for: session.request.accountID).storyboard.mode.showsCompactOptions,
              frame.canPresent(on: iPhoneJellyfinTimelineStoryboard?.scope, whileDragging: isTransportDragging) else { return nil }
        return frame
    }

    private var canHidePlayerActions: Bool {
        guard !keepsPlayerActionsVisible, !isTransportDragging, !controlsLock.isLocked else { return false }
        #if MOONFIN_AETHER_COMPATIBILITY
        if hasCompatibilityPlayback { return session.compatibilityIsPlaying }
        #endif
        return transportStatus == .playing || (transportStatus == .paused && eligiblePauseDescription != nil)
    }

    private func updateNativeTransportStatus(_ status: AVPlayer.TimeControlStatus) {
        guard transportStatus != status else { return }
        if transportStatus == .paused || status == .paused { actionChrome.reveal() }
        transportStatus = status
        if status == .playing { usesPausedDescriptionTransport = false }
    }

    private var allowsVideoDoubleTap: Bool {
        UIDevice.current.userInterfaceIdiom == .phone && usesPictureInPictureSurface && nativeVideoReady
            && session.request.serverKind == .jellyfin && session.request.serverURL != nil && session.request.localURL == nil
            && !session.request.isLive && session.request.activeRecording == nil && !session.request.isAudio
            && castReceiver == nil && !session.player.isExternalPlaybackActive
            && !controlsLock.isLocked && !isTransportDragging && !usesPausedDescriptionTransport
            && pausedDescription == nil && !keepsPlayerActionsVisible
    }

    private var pictureSpeedTarget: AVPlayerItem? {
        guard allowsVideoDoubleTap, !showsPlayerActions, !isSeekingFromPicture,
              playbackScenePhase == .active, transportStatus == .playing, !hasCompatibilityPlayback,
              session.request.isMovie || session.request.isEpisode,
              session.videoPlaybackSpeedOptions.contains(.double)
        else { return nil }
        return session.player.currentItem
    }

    private struct PictureBrightnessScope: Equatable {
        let item: ObjectIdentifier
        let viewerRevision: UUID
    }

    private var pictureBrightnessScope: PictureBrightnessScope? {
        guard UIDevice.current.userInterfaceIdiom == .phone, playbackScenePhase == .active,
              usesPictureInPictureSurface, !hasCompatibilityPlayback, nativeVideoReady,
              session.request.serverKind == .jellyfin, session.request.serverURL != nil, session.request.localURL == nil,
              session.request.isMovie || session.request.isEpisode, !session.request.isLive,
              session.request.cinemaPreroll == nil, session.request.activeRecording == nil,
              castReceiver == nil, !session.player.isExternalPlaybackActive, !kidsModePolicy.enabled,
              let accounts, let viewer = accounts.active, viewer.kind == .jellyfin,
              viewer.accountID == session.request.accountID,
              IPhonePlaybackBrightnessPreferences(data: brightnessSwipeData).isEnabled(for: viewer.accountID),
              let item = session.player.currentItem else { return nil }
        return PictureBrightnessScope(item: ObjectIdentifier(item), viewerRevision: accounts.activeProfileRevision)
    }

    private var allowsVideoBrightnessSwipe: Bool {
        pictureBrightnessScope != nil && allowsVideoDoubleTap && pictureSpeedItem == nil && !isSeekingFromPicture
    }

    private var brightnessSwipeIndicator: some View {
        HStack {
            if let readback = pictureBrightness.readback {
                if brightnessIndicatorSide == .oppositeSide { Spacer(minLength: 0) }
                let percent = FloatingPointFormatStyle<Double>.Percent().precision(.fractionLength(0)).format(Double(readback))
                Label {
                    Text(verbatim: percent)
                } icon: {
                    Image(systemName: "sun.max.fill")
                }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .glassEffect(.regular, in: .capsule)
                .padding(.horizontal, 24)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Brightness")
                .accessibilityValue(Text(verbatim: percent))
                .accessibilityIdentifier("playback.brightnessIndicator")
                if brightnessIndicatorSide == .swipeSide { Spacer(minLength: 0) }
            }
        }
        .frame(maxHeight: .infinity)
        .environment(\.layoutDirection, .leftToRight)
        .allowsHitTesting(false)
        .task(id: pictureBrightness.dismissIndicatorID) {
            guard pictureBrightness.dismissIndicatorID != nil else { return }
            do { try await Task.sleep(for: .milliseconds(800)) } catch { return }
            pictureBrightness.hideIndicator()
        }
    }

    private func endPictureSpeedHold() {
        guard let item = pictureSpeedItem else { return }
        pictureSpeedItem = nil
        let player = session.player
        if player.currentItem === item, player.timeControlStatus != .paused { player.play() }
    }

    private struct PictureSkipFeedback: Identifiable {
        let id = UUID()
        let direction: PlaybackSkipDirection
        let interval: PlaybackSkipInterval
    }

    private var videoDoubleTapFeedback: some View {
        HStack {
            if pictureSkipFeedback?.direction == .forward { Spacer() }
            if let feedback = pictureSkipFeedback, allowsVideoDoubleTap {
                Label(feedback.interval.title, systemImage: feedback.interval.symbol(for: feedback.direction))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.vertical, 8)
                    .padding(.horizontal, 12)
                    .background(.black.opacity(0.65), in: .capsule)
            }
            if pictureSkipFeedback?.direction == .backward { Spacer() }
        }
        .environment(\.layoutDirection, .leftToRight)
        .padding(.horizontal, 28)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task(id: pictureSkipFeedback?.id) {
            guard pictureSkipFeedback != nil else { return }
            do { try await Task.sleep(for: .milliseconds(600)) }
            catch { return }
            pictureSkipFeedback = nil
        }
    }

    private func playerSurfaceInteracted(_ interaction: PlaybackSurfaceInteraction) {
        switch interaction {
        case .videoTap:
            if keepsPlayerActionsVisible || !hasTappedVideoSurface { actionChrome.reveal() }
            else { actionChrome.toggle() }
            hasTappedVideoSurface = true
        case .videoDoubleTap(let direction):
            guard allowsVideoDoubleTap, !isSeekingFromPicture,
                  let item = session.player.currentItem else { return }
            let interval = direction == .backward ? playbackSkips.backward : playbackSkips.forward
            let offset = playbackSkips.offset(for: direction)
            pictureSkipFeedback = PictureSkipFeedback(direction: direction, interval: interval)
            isSeekingFromPicture = true
            Task {
                if session.player.currentItem === item {
                    await session.seekRelative(by: offset, reportsActivity: false, fencesMarkerPrompts: true)
                }
                isSeekingFromPicture = false
                updateNativeTransportStatus(session.player.timeControlStatus)
            }
        case .videoSpeedHold(let active):
            if active {
                guard pictureSpeedItem == nil, let item = pictureSpeedTarget,
                      session.player.timeControlStatus == .playing else { return }
                pictureSpeedItem = item
                // A rate override leaves AVPlayer's default rate and the speed preference intact.
                session.player.rate = PlaybackVideoSpeed.double.rawValue
            } else {
                endPictureSpeedHold()
            }
        case .brightnessSwipeBegan(let screen):
            guard allowsVideoBrightnessSwipe else { return }
            pictureBrightness.begin(on: screen)
        case .brightnessSwipeMoved(let heightFraction):
            guard allowsVideoBrightnessSwipe else { return }
            pictureBrightness.move(heightFraction: heightFraction)
        case .brightnessSwipeEnded:
            pictureBrightness.end()
        case .leavingPicture:
            endPictureSpeedHold()
            pictureBrightness.restore()
        case .controls:
            actionChrome.reveal()
        case .drag(let active):
            isTransportDragging = active
            actionChrome.reveal()
        }
    }

    private var offersVideoFit: Bool {
        usesPictureInPictureSurface && PlaybackVideoFit.isAvailable(
            isAudio: session.request.isAudio, isLive: session.request.isLive, synchronized: synchronized
        )
    }

    @ViewBuilder private var musicSleepTimerMenu: some View {
        if offersIPhoneExactMusicControls, let albumSleepTimer, !session.isFinished {
            Menu {
                Picker("Sleep timer", selection: albumSleepTimer) {
                    ForEach(MusicSleepTimer.Option.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.inline)
            } label: {
                Label("Sleep timer", systemImage: albumSleepTimer.wrappedValue == .off ? "moon" : "moon.fill")
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.glass)
            .accessibilityIdentifier("playback.music.sleepTimer")
            .accessibilityValue(Text(albumSleepTimer.wrappedValue.title))
        }
    }

    @ViewBuilder private var musicPlaybackSpeedMenu: some View {
        let options = session.musicPlaybackSpeedOptions
        if showsAudioNowPlaying, !session.isLoading, !session.isFinished, session.prompt == nil, options.count > 1 {
            let speed = PlaybackVideoSpeed(rawValue: Float(session.audiobookPlaybackState.rate)) ?? .normal
            PlaybackVideoSpeedMenu(options: options, speed: speed, onSelect: session.setMusicPlaybackSpeed)
                .accessibilityIdentifier("playback.music.speed")
        }
    }

    private var videoFitAccountID: String { session.request.accountID ?? "demo" }

    private var videoFitMode: PlaybackVideoFit {
        guard offersVideoFit else { return .fit }
        return PlaybackVideoFitPreferences(data: videoFitData).mode(for: videoFitAccountID)
    }

    private var videoFitMenu: some View {
        Menu {
            ForEach(PlaybackVideoFit.allCases) { mode in
                Button {
                    revealPlayerActions()
                    var preferences = PlaybackVideoFitPreferences(data: videoFitData)
                    preferences.set(mode, for: videoFitAccountID)
                    videoFitData = preferences.data
                } label: {
                    if mode == videoFitMode { Label(mode.title, systemImage: "checkmark") }
                    else { Text(mode.title) }
                }
                .accessibilityAddTraits(mode == videoFitMode ? .isSelected : [])
            }
        } label: {
            Label("Video Fit", systemImage: "aspectratio")
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.glass)
        .accessibilityValue(Text(videoFitMode.title))
        .accessibilityIdentifier("playback.videoFit")
    }

    private var keyboardAvailable: Bool {
        castReceiver == nil && allowsKeyboardInput && !voiceOverEnabled && !controlsLock.isLocked
            && !showsNavigation && !showsPlaybackInformation && !showsAudiobookControls
            && !showsLiveChannels && !showsLiveGuide && channelSwitch == nil && channelError == nil
            && session.prompt == nil && session.subtitleError == nil && session.audioTrackError == nil
            && syncPlay?.coordinator.error == nil
    }

    private func handleKeyboard(_ key: KeyPress) -> KeyPress.Result {
        guard keyboardAvailable, let action = PlaybackKeyboardAction.action(for: key.key, modifiers: key.modifiers),
              !synchronized || action.allowedInGroup else { return .ignored }
        if key.phase == .repeat, !action.acceptsRepeat { return .handled }
        if usesPictureInPictureSurface { actionChrome.reveal() }

        switch action {
        case .close:
            if showsSubtitleAdjustmentPanel { closeSubtitleAdjustmentPanel() }
            else { dismissPlaybackPromptOrClose() }
        case .information:
            guard session.playbackInformation != nil else { return .ignored }
            showsPlaybackInformation = true
        case .next, .previous:
            guard onQueueStep?(action) == true else { return .ignored }
        default:
            guard !session.isLoading, !session.isFinished else { return .ignored }
            return handlePlaybackKeyboardAction(action)
        }
        return .handled
    }

    private func handlePlaybackKeyboardAction(_ action: PlaybackKeyboardAction) -> KeyPress.Result {
        switch action {
        case .togglePlayback: session.togglePlayback()
        case .skipSegment:
            guard let marker = session.marker, !isPresentingNextUp, !suppressesIPhoneMarker(marker) else { return .ignored }
            Task { await session.skipMarker(marker) }
        case .seekBack, .seekForward:
            guard !session.request.isLive || session.liveTVTimeShift != nil else { return .ignored }
            let direction: PlaybackSkipDirection = action == .seekBack ? .backward : .forward
            Task { await session.seekRelative(by: playbackSkips.offset(for: direction), fencesMarkerPrompts: true) }
        case .volumeUp, .volumeDown:
            session.changePlaybackVolume(by: action == .volumeUp ? 0.05 : -0.05)
        case .mute: session.togglePlaybackMute()
        case .subtitles:
            guard !session.externalSubtitleTracks.isEmpty else { return .ignored }
            session.toggleExternalSubtitles()
        case .slower, .faster:
            guard !session.request.isLive else { return .ignored }
            let step = action == .slower ? -1 : 1
            if canUseAudiobookControls {
                changeAudiobookSpeed(AudiobookPlaybackSpeed.step(from: session.audiobookSpeed, by: step))
            } else {
                guard session.stepPlaybackSpeed(by: step) else { return .ignored }
            }
        default: return .ignored
        }
        return .handled
    }
    #endif

    private var liveGuideRecordingsAction: (() async throws -> Void)? {
        #if os(iOS)
        guard UIDevice.current.userInterfaceIdiom == .phone, liveTVSession?.kind == .jellyfin,
              onOpenGuideRecordings != nil else { return nil }
        return leaveLiveGuideForRecordings
        #else
        return nil
        #endif
    }

    #if os(iOS)
    private func leaveLiveGuideForRecordings() async throws {
        try Task.checkCancellation()
        guard showsLiveGuide, authorizesLiveChannelSelection(), channelSwitch == nil, !preparesGuideRecording,
              !guideLiveChannelRetired, session.canSwitchLiveChannel else {
            throw PlaybackFailure("Jellyfin couldn’t confirm that the live channel stopped.")
        }
        preparesGuideRecording = true
        defer { finishLiveGuideStop() }
        guard await session.confirmJellyfinStopForQueueSelection() else {
            try Task.checkCancellation()
            throw PlaybackFailure("Jellyfin couldn’t confirm that the live channel stopped.")
        }
        guideLiveChannelRetired = true
        // A dismissed Guide must never open Recordings later when the server replies.
        if !showsLiveGuide, !defersGuideRecordingTeardown { close() }
        try Task.checkCancellation()
        guard showsLiveGuide, !defersGuideRecordingTeardown, authorizesLiveChannelSelection() else {
            throw CancellationError()
        }
        opensRecordingsAfterGuide = true
        showsLiveGuide = false
    }
    #endif

    private var liveGuideRecordingPreparation: ((LiveTVItem, Int64) async throws -> LiveTVGuideRecordingPlayback)? {
        #if os(tvOS)
        guard liveTVSession?.kind == .jellyfin, prepareGuideRecording != nil else { return nil }
        return watchLiveGuideRecording
        #else
        nil
        #endif
    }

    private func watchLiveGuideRecording(_ item: LiveTVItem, resumeTicks: Int64) async throws -> LiveTVGuideRecordingPlayback {
        try Task.checkCancellation()
        guard showsLiveGuide, authorizesLiveChannelSelection(), channelSwitch == nil, !preparesGuideRecording,
              let liveTVSession, liveTVSession.kind == .jellyfin, !item.id.isEmpty, item.id != session.request.itemID,
              let recording = prepareGuideRecording?(item, resumeTicks), recording.request.itemID == item.id,
              !recording.request.isLive, recording.request.matchesServerSession(liveTVSession) else {
            throw PlaybackFailure("This recording is no longer available from the guide.")
        }
        preparesGuideRecording = true
        defer { finishLiveGuideStop() }
        if !guideLiveChannelRetired {
            guard session.canSwitchLiveChannel, await session.confirmJellyfinStopForQueueSelection() else {
                throw PlaybackFailure("Jellyfin couldn’t confirm that the live channel stopped.")
            }
            guideLiveChannelRetired = true
        }
        if !showsLiveGuide, !defersGuideRecordingTeardown { close() }
        try Task.checkCancellation()
        guard showsLiveGuide, !defersGuideRecordingTeardown, recording.isAuthorized() else { throw CancellationError() }
        return recording
    }

    private func finishLiveGuideStop() {
        preparesGuideRecording = false
        if defersGuideRecordingTeardown {
            defersGuideRecordingTeardown = false
            if !guideLiveChannelRetired { session.stop() }
        }
    }

    private func selectLiveGuideChannel(_ channel: LiveTVItem) {
        guard authorizesLiveChannelSelection(), !preparesGuideRecording else { return }
        if guideLiveChannelRetired || channel.id != session.request.itemID { pendingLiveChannel = channel }
        showsLiveGuide = false
    }

    private func applyLivePlaybackSelection() {
        let channel = pendingLiveChannel
        pendingLiveChannel = nil
        #if os(iOS)
        if opensRecordingsAfterGuide {
            opensRecordingsAfterGuide = false
            if let onOpenGuideRecordings, authorizesLiveChannelSelection() {
                onOpenGuideRecordings()
            } else {
                close()
            }
            return
        }
        #endif
        if let channel { switchToLiveChannel(channel) }
        else if guideLiveChannelRetired { close() }
    }

    private func switchToLiveChannel(_ channel: LiveTVItem) {
        guard authorizesLiveChannelSelection(), let liveTVSession, channelSwitch == nil, !preparesGuideRecording,
              let onLiveChannelSelected, let request = session.request.replacingLiveChannel(
                with: channel, session: liveTVSession, allowsCurrentChannel: guideLiveChannelRetired
              ) else { return }
        if guideLiveChannelRetired {
            onLiveChannelSelected(request)
            return
        }
        channelSwitch = Task {
            defer { channelSwitch = nil }
            do {
                try await session.finishForLiveChannelChange()
                if !Task.isCancelled { onLiveChannelSelected(request) }
            } catch where Task.isCancelled {
                return
            } catch {
                channelError = (error as? PlaybackFailure)?.message ?? error.localizedDescription
            }
        }
    }


    private var nextUpWindow: PlaybackNextUpWindow {
        if creditsNextUpPlayerItem != nil { return .credits }
        return session.nextUpWindow
    }

    private var canPresentCreditsNextUp: Bool {
        guard allowsCreditsNextUp, !dismissedNextUpPreview, !synchronized else { return false }
        #if os(iOS)
        return !controlsLock.isLocked && !showsSubtitleAdjustmentPanel && !showsNavigation
            && !showsPlaybackInformation && castReceiver == nil
        #else
        return true
        #endif
    }

    private var creditsNextUpPlayerItem: AVPlayerItem? {
        guard canPresentCreditsNextUp, let item = session.creditsNextUpPlayerItem else { return nil }
        #if os(iOS)
        if session.isMarkerSeekFenced, session.automaticCreditsLandedItem == nil { return nil }
        let marker = session.marker
        #else
        let marker = tvJellyfinMarker
        guard marker != dismissedTVMarker || earlyCreditsPlayerItem === item else { return nil }
        #endif
        if earlyCreditsPlayerItem === item { return item }
        guard let marker, marker.type.caseInsensitiveCompare("Outro") == .orderedSame,
              marker.range.contains(session.navigationPosition) else { return nil }
        return item
    }

    #if os(tvOS)
    private var tvJellyfinMarker: PlaybackServer.Segment? {
        guard isStandaloneJellyfinVideo, let marker = session.marker,
              ["intro", "outro"].contains(marker.type.lowercased()) else { return nil }
        return marker
    }

    private var visibleTVMarker: PlaybackServer.Segment? {
        guard ordinaryTVMarkerTransportAvailable, creditsNextUpPlayerItem == nil,
              let marker = tvJellyfinMarker, marker != dismissedTVMarker else { return nil }
        return marker
    }

    private var ordinaryTVMarkerTransportAvailable: Bool {
        isStandaloneJellyfinVideo && !session.isLoading && !session.isFinished && session.prompt == nil && !isPresentingNextUp
            && !showsNavigation && !showsPlaybackInformation && !isTVExternalSubtitlesFocused && !isTVCastFocused
            && !showsTVStreamingQuality && !showsSubtitleAdjustmentPanel
    }

    private var tvPlaybackTransportCommand: (() -> Void)? {
        // The remote command still needs a responder after the group controls or skip button lose focus.
        guard handledTVMarkerRemote || syncPlay?.isDetached == true,
              ordinaryTVMarkerTransportAvailable, visibleTVMarker == nil else { return nil }
        return session.togglePlayback
    }

    private func dismissTVMarker(_ marker: PlaybackServer.Segment) {
        dismissedTVMarker = marker
        handledTVMarkerRemote = true
    }

    private struct TVMarkerOfferIdentity: Hashable {
        let marker: PlaybackServer.Segment
        let item: ObjectIdentifier?
    }

    private func autoHideTVMarker(_ marker: PlaybackServer.Segment, for item: AVPlayerItem?) async {
        guard let item, let duration = markerAutoHide.duration else { return }
        do {
            try await Task.sleep(for: duration, clock: .continuous)
        } catch {
            return
        }
        guard !Task.isCancelled, session.player.currentItem === item, visibleTVMarker == marker else { return }
        dismissTVMarker(marker)
    }

    @ViewBuilder private func tvMarkerOffer(_ marker: PlaybackServer.Segment) -> some View {
        if markerCountdownStyle == .none {
            tvMarkerButton(marker, countdown: nil)
        } else {
            TimelineView(.periodic(from: .now, by: 0.2)) { _ in
                tvMarkerButton(marker, countdown: PlaybackMarkerCountdown(style: markerCountdownStyle,
                                                                          range: marker.range,
                                                                          position: session.navigationPosition))
            }
        }
    }

    private func tvMarkerButton(_ marker: PlaybackServer.Segment, countdown: PlaybackMarkerCountdown?) -> some View {
        let kind: PlaybackMarkerKind = marker.type.caseInsensitiveCompare("Intro") == .orderedSame ? .intro : .credits
        return Button {
            guard visibleTVMarker == marker else { return }
            dismissTVMarker(marker)
            Task {
                guard tvJellyfinMarker == marker else { return }
                if kind == .credits, marker.range.contains(session.navigationPosition) {
                    onCreditsSkipped?()
                }
                await session.skipMarker()
            }
        } label: {
            HStack(spacing: 16) {
                Label(kind.skipTitle, systemImage: "forward.end")
                if let countdown {
                    if countdown.showsInlineTimer {
                        Text(countdown.timerText)
                            .font(.callout.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    if countdown.showsProgress { markerCountdownRing(countdown, size: 46) }
                }
            }
            .fixedSize(horizontal: true, vertical: false)
        }
        .buttonStyle(.glass)
        .accessibilityLabel(Text(kind.skipTitle))
        .accessibilityValue(Text(countdown?.accessibilityValue ?? ""))
        .accessibilityIdentifier("playback.marker.\(kind.preferenceKey)")
        .focused($tvMarkerFocused)
        .padding(.horizontal)
        .padding(.bottom, 64)
        .onPlayPauseCommand(perform: session.togglePlayback)
        .onExitCommand {
            if visibleTVMarker == marker { dismissTVMarker(marker) }
        }
        .task(id: marker) {
            tvMarkerFocused = true
        }
    }

    #endif

    private func markerCountdownRing(_ countdown: PlaybackMarkerCountdown, size: CGFloat) -> some View {
        ZStack {
            Circle().stroke(Color.primary.opacity(0.18), lineWidth: 3)
            Circle()
                .trim(from: 0, to: countdown.remainingFraction)
                .stroke(.tint, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                .rotationEffect(.degrees(-90))
            if countdown.showsRingNumber {
                Text(countdown.remainingSeconds, format: .number)
                    .font(.caption.weight(.semibold).monospacedDigit())
            } else {
                Image(systemName: "forward.end.fill")
                    .font(.caption2.weight(.semibold))
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    @ViewBuilder private var playbackMarkerOverlay: some View {
        if showsCinemaSkip {
            Button("Skip", systemImage: "forward.end") {
                if reserveCinemaSkip?() == true { advanceCinemaPreroll() }
            }
            .buttonStyle(.glass)
            .accessibilityIdentifier("playback.cinema.skip")
            .padding(.horizontal)
            .padding(.bottom, 64)
        } else if let marker = session.marker, !synchronized, !isPresentingNextUp,
                  !suppressesIPhoneMarker(marker) {
            Group {
                #if os(iOS)
                if usesIPhoneJellyfinMarkerOffer {
                    if showsIPhoneMarkerOffer, let kind = marker.kind { iPhoneMarkerOffer(marker, kind: kind) }
                } else {
                    basicMarkerButton(marker)
                }
                #else
                basicMarkerButton(marker)
                #endif
            }
            .padding(.horizontal)
            .padding(.bottom, 64)
        }
    }

    private func basicMarkerButton(_ marker: PlaybackServer.Segment) -> some View {
        Button(marker.title, systemImage: "forward.end") {
            Task { await session.skipMarker(marker) }
        }
        .buttonStyle(.glass)
    }

    #if os(iOS)
    private struct IPhoneMarkerAutoHideOffer: Hashable {
        let marker: PlaybackServer.Segment
        let session: ObjectIdentifier
        let item: ObjectIdentifier?
        let setting: PlaybackMarkerAutoHide
    }

    private var usesIPhoneJellyfinMarkerOffer: Bool {
        UIDevice.current.userInterfaceIdiom == .phone && session.request.serverKind == .jellyfin
            && (session.request.jellyfinOfflineMarkers != nil
                || (session.request.serverURL != nil && session.request.localURL == nil))
            && !session.request.isAudio && !session.request.isLive
    }

    private var currentIPhoneAutoHideOffer: IPhoneMarkerAutoHideOffer? {
        guard usesIPhoneJellyfinMarkerOffer, markerAutoHide != .off, !showsCinemaSkip,
              let marker = session.marker, !synchronized, !isPresentingNextUp, !suppressesIPhoneMarker(marker) else { return nil }
        return IPhoneMarkerAutoHideOffer(marker: marker, session: ObjectIdentifier(session),
                                         item: session.player.currentItem.map(ObjectIdentifier.init),
                                         setting: markerAutoHide)
    }

    private var showsIPhoneMarkerOffer: Bool {
        guard let expiredIPhoneMarkerOffer, expiredIPhoneMarkerOffer == currentIPhoneAutoHideOffer else { return true }
        return showsPlayerActions
    }

    private func applyIPhoneMarkerAutoHide(for offer: IPhoneMarkerAutoHideOffer?) async {
        guard !Task.isCancelled else { return }
        expiredIPhoneMarkerOffer = nil
        guard let offer, let duration = offer.setting.duration else { return }
        do {
            try await Task.sleep(for: duration, clock: .continuous)
        } catch {
            return
        }
        guard !Task.isCancelled, currentIPhoneAutoHideOffer == offer else { return }
        // Once the cooldown expires, the current marker follows the native controls.
        expiredIPhoneMarkerOffer = offer
    }

    private func iPhoneMarkerOffer(_ marker: PlaybackServer.Segment, kind: PlaybackMarkerKind) -> some View {
        VStack(spacing: 8) {
            Button("Dismiss", systemImage: "xmark") {
                guard session.marker == marker else { return }
                dismissedIPhoneMarker = marker
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
            .accessibilityIdentifier("playback.marker.dismiss")
            if markerCountdownStyle == .none {
                iPhoneMarkerButton(marker, kind: kind, countdown: nil)
            } else {
                TimelineView(.periodic(from: .now, by: 0.2)) { _ in
                    iPhoneMarkerButton(marker, kind: kind, countdown: PlaybackMarkerCountdown(style: markerCountdownStyle,
                                                                                              range: marker.range,
                                                                                              position: session.navigationPosition))
                }
            }
        }
    }

    private func iPhoneMarkerButton(_ marker: PlaybackServer.Segment, kind: PlaybackMarkerKind,
                                    countdown: PlaybackMarkerCountdown?) -> some View {
        Button {
            Task { await session.skipMarker(marker) }
        } label: {
            HStack(spacing: 8) {
                Label(kind.skipTitle, systemImage: "forward.end")
                if let countdown {
                    if countdown.showsInlineTimer {
                        Text(countdown.timerText)
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    if countdown.showsProgress { markerCountdownRing(countdown, size: 30) }
                }
            }
        }
        .buttonStyle(.glass)
        .accessibilityLabel(Text(kind.skipTitle))
        .accessibilityValue(Text(countdown?.accessibilityValue ?? ""))
        .accessibilityIdentifier("playback.marker.\(kind.preferenceKey)")
    }
    #endif

    private var showsCinemaSkip: Bool {
        !cinemaSkipHidden && cinemaAdvance == nil && !session.isLoading && !session.isFinished && session.prompt == nil
            && CinemaSkipWindow.offersButton(preroll: session.request.cinemaPreroll, duration: session.navigationDuration)
    }

    private func revealCinemaSkip() {
        cinemaSkipHidden = false
        cinemaSkipReveal = UUID()
    }

    #if os(tvOS)
    private func skipTVCinemaPreroll() {
        guard showsCinemaSkip, reserveCinemaSkip?() == true else { return }
        advanceCinemaPreroll(requiresAcceptedStop: true)
    }
    #endif

    private func advanceCinemaPreroll(requiresAcceptedStop: Bool = false) {
        guard cinemaAdvance == nil else { return }
        cinemaAdvance = Task {
            if requiresAcceptedStop {
                guard await session.confirmJellyfinStopForQueueSelection() else {
                    guard !Task.isCancelled else { return }
                    cinemaAdvance = nil
                    revealCinemaSkip()
                    return
                }
            } else {
                await session.stopAndWaitForReporting()
            }
            guard !Task.isCancelled else { return }
            onFinish(nil)
        }
    }

    private func suppressesIPhoneMarker(_ marker: PlaybackServer.Segment) -> Bool {
        #if os(iOS)
        if marker == dismissedIPhoneMarker { return true }
        guard marker.type.caseInsensitiveCompare("Outro") == .orderedSame else { return false }
        return creditsNextUpPlayerItem != nil || (dismissedNextUpPreview && earlyCreditsPlayerItem != nil)
        #else
        false
        #endif
    }

    private var dismissesEarlyCreditsPreview: Bool {
        #if os(iOS)
        earlyCreditsPlayerItem != nil && isPresentingNextUp
        #else
        false
        #endif
    }

    private func dismissPlaybackPromptOrClose() {
        if dismissesEarlyCreditsPreview, onDismissPlaybackPrompt?() == true { return }
        close()
    }

    private func close() {
        if let activeSyncPlay {
            activeSyncPlay.stop()
            return
        }
        pendingLiveChannel = nil
        channelSwitch?.cancel()
        stopPlayerSession()
        if let onClose { onClose() } else { dismiss() }
    }

    private func stopPlayerSession() {
        #if os(iOS)
        endPictureSpeedHold()
        pictureBrightness.restore()
        #endif
        #if os(tvOS)
        // The cast handoff owns the exact source's in-flight Stop and release.
        if isOpeningTVCastPerson {
            defersTVCastClose = true
            return
        }
        #endif
        // The confirmed Stop request owns the tuner release while leaving the live Guide.
        if preparesGuideRecording {
            defersGuideRecordingTeardown = true
        } else if let recordingReturn = session.request.recordingPlaybackReturn {
            let request = session.request
            recordingReturn.finish(after: session.stopWithReport(), for: request)
        } else {
            session.stop()
        }
    }
}

#if os(tvOS)
struct TVPlaybackCastCredits: View {
    private enum FocusTarget: Hashable {
        case credit(Int), close
    }

    let people: [MediaItem.Person]
    let catalog: CatalogModel
    let isPreparing: Bool
    let stopRefused: Bool
    let onFocusChanged: (Bool) -> Void
    let onSelect: (MediaItem.Person) -> Void
    let onClose: () -> Void
    @FocusState private var focus: FocusTarget?
    @State private var selectedCredit: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if stopRefused {
                Text("Jellyfin did not confirm the previous playback session ended.")
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("playback.cast.stopRefused")
            }
            if isPreparing {
                HStack(spacing: 20) {
                    ProgressView().accessibilityLabel("Loading")
                    Button("Close Player", role: .cancel, action: onClose)
                        .buttonStyle(.bordered)
                        .focused($focus, equals: .close)
                        .accessibilityIdentifier("playback.cast.closePlayer")
                        .onAppear { focus = .close }
                }
            }
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 28) {
                    ForEach(Array(people.enumerated()), id: \.offset) { index, person in
                        let role = person.role ?? person.type ?? ""
                        Button {
                            selectedCredit = index
                            onSelect(person)
                        } label: {
                            VStack(alignment: .leading, spacing: 8) {
                                MediaArtwork(catalog: catalog, item: person.catalogItem)
                                    .frame(width: 224, height: 184)
                                    .clipShape(.rect(cornerRadius: 12))
                                    .frame(maxWidth: .infinity)
                                Text(person.name).font(.headline).lineLimit(2)
                                if !role.isEmpty { Text(role).foregroundStyle(.secondary).lineLimit(2) }
                            }
                            .padding(12)
                            .frame(width: 336, alignment: .leading)
                        }
                        .buttonStyle(.card)
                        .focused($focus, equals: .credit(index))
                        .accessibilityLabel(role.isEmpty ? person.name : "\(person.name), \(role)")
                        .accessibilityIdentifier("playback.cast.person.\(person.id)")
                        .disabled(isPreparing)
                    }
                }
                .padding(.horizontal, 28)
                .padding(.vertical, 18)
            }
        }
        .padding(.horizontal, 28)
        .onChange(of: focus) { _, next in onFocusChanged(next != nil) }
        .onChange(of: isPreparing) { _, preparing in
            if !preparing, let selectedCredit { focus = .credit(selectedCredit) }
        }
        .onDisappear { onFocusChanged(false) }
    }
}

private struct TVCinemaSkipControls: View {
    private enum FocusTarget { case remote, skip }

    let visible: Bool
    let reveal: () -> Void
    let activate: () -> Void
    let togglePlayback: () -> Void
    let exit: () -> Void
    @FocusState private var focus: FocusTarget?

    var body: some View {
        Group {
            if visible {
                Button("Skip", systemImage: "forward.end", action: activate)
                    .buttonStyle(.glass)
                    .accessibilityIdentifier("playback.cinema.skip")
                    .focused($focus, equals: .skip)
            } else {
                // Keep one focus target so Right and Play/Pause still reach the preroll after Skip is hidden.
                Color.clear
                    .frame(width: 44, height: 44)
                    .focusable()
                    .focusEffectDisabled()
                    .focused($focus, equals: .remote)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal)
        .padding(.bottom, 64)
        .onMoveCommand { direction in
            if direction == .right { reveal() }
        }
        .onPlayPauseCommand(perform: togglePlayback)
        .onExitCommand(perform: exit)
        .task(id: visible) {
            focus = visible ? .skip : .remote
        }
    }
}
#endif

#if os(iOS)
private struct NativePlayerActionBounds: PreferenceKey {
    static let defaultValue: Anchor<CGRect>? = nil

    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = nextValue() ?? value
    }
}

private struct NativePlayerActionVisibility: ViewModifier {
    let visible: Bool
    let usesCompatibilityPlayback: Bool

    func body(content: Content) -> some View {
        #if MOONFIN_AETHER_COMPATIBILITY
        if usesCompatibilityPlayback {
            if visible { content }
        } else {
            content.playbackChromeVisibility(visible)
        }
        #else
        content.playbackChromeVisibility(visible)
        #endif
    }
}
#endif

#if os(iOS)
private struct IPhonePlaybackCastSheet: View {
    @Environment(\.dismiss) private var dismiss
    let credits: [MediaItem.Person]
    let catalog: CatalogModel
    let isCurrent: () -> Bool
    let pauseForPerson: () -> Void

    @State private var selected: MediaItem.Person?
    @State private var person: MediaItem?
    @State private var appearances: [MediaItem] = []
    @State private var personUnavailable = false

    var body: some View {
        NavigationStack {
            Group {
                if let selected {
                    personDetails(credit: selected)
                } else {
                    List(credits) { credit in
                        Button {
                            guard isCurrent() else { return }
                            pauseForPerson()
                            selected = credit
                        } label: {
                            HStack(spacing: 12) {
                                MediaArtwork(catalog: catalog, item: credit.catalogItem)
                                    .frame(width: 36, height: 44)
                                    .clipShape(.rect(cornerRadius: 6))
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(credit.name)
                                    if let role = credit.role ?? credit.type {
                                        Text(role).font(.subheadline).foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                        .accessibilityIdentifier("playback.castAndCrew.person.\(credit.id)")
                    }
                }
            }
            .navigationTitle(selected == nil ? LocalizedStringKey("Cast & Crew") : LocalizedStringKey("Details"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if selected == nil {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { dismiss() }
                            .accessibilityIdentifier("playback.castAndCrew.done")
                    }
                } else {
                    ToolbarItem(placement: .navigation) {
                        Button("Back", systemImage: "chevron.backward") { dismiss() }
                            .accessibilityIdentifier("playback.castAndCrew.back")
                    }
                }
            }
        }
        .task(id: selected?.id) {
            if let selected { await loadPerson(selected) }
        }
    }

    @ViewBuilder private func personDetails(credit: MediaItem.Person) -> some View {
        if let person {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HStack(alignment: .center, spacing: 16) {
                        MediaArtwork(catalog: catalog, item: person)
                            .frame(width: 76, height: 104)
                            .clipShape(.rect(cornerRadius: 12))
                        VStack(alignment: .leading, spacing: 4) {
                            Text(person.name)
                                .font(.title.bold())
                                .accessibilityAddTraits(.isHeader)
                                .accessibilityIdentifier("playback.castAndCrew.personName")
                            if let role = credit.role ?? credit.type {
                                Text(role).foregroundStyle(.secondary)
                            }
                        }
                    }
                    if let overview = person.overview, !overview.isEmpty {
                        Text(overview).textSelection(.enabled)
                    }
                    if !appearances.isEmpty {
                        Text("Appearances")
                            .font(.headline)
                            .accessibilityAddTraits(.isHeader)
                            .accessibilityIdentifier("playback.castAndCrew.appearances")
                        ForEach(appearances) { appearance in
                            Text(appearance.name).foregroundStyle(.secondary)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
            }
        } else if personUnavailable {
            ContentUnavailableView {
                Text("Person Details Unavailable")
                    .accessibilityIdentifier("playback.castAndCrew.unavailable")
            }
        } else {
            ProgressView()
        }
    }

    private func loadPerson(_ credit: MediaItem.Person) async {
        guard isCurrent() else { return }
        let detail = try? await catalog.details(for: credit.catalogItem)
        guard !Task.isCancelled, isCurrent(), selected == credit else { return }
        guard let detail, detail.type == "Person" else {
            personUnavailable = true
            return
        }
        person = detail
        let entries = try? await catalog.children(of: detail)
        guard !Task.isCancelled, isCurrent(), selected == credit else { return }
        appearances = entries ?? []
    }
}
#endif
