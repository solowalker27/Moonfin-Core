import SwiftUI

@MainActor
struct AlbumBrowsingPlaybackActions {
    let scope: AlbumBrowsing
    let authorizes: () -> Bool
    var allowsAlbumTransport: () -> Bool = { false }
    #if os(iOS) || os(tvOS)
    var allowsPrivateMusicPlaylistRepeat: () -> Bool = { false }
    #endif
    #if os(iOS) || os(tvOS)
    var makeAlbumRadioPlayback: ((MediaItem) -> PlaybackRequest?)? = nil
    #endif

    var isMinimized: Bool { scope.isMinimized }

    #if os(tvOS)
    func minimizeAppleTV(player: NativePlayerSession? = nil) -> Bool {
        guard authorizes(), let mounted = scope.player, player == nil || mounted === player,
              mounted.prompt == nil, !mounted.isFinished else { return false }
        scope.isMinimized = true
        return true
    }
    #endif
}

@MainActor @Observable
final class AlbumBrowsing {
    enum Next: Equatable {
        case adjacent(UUID)
        case repeating(UUID, PlaybackQueue.AlbumRepeatMode)
        case finishRepeating(PlaybackQueue.AlbumRepeatMode)
    }

    struct Selection: Equatable {
        let playbackID: UUID
        let next: Next?
    }

    enum Command: Identifiable {
        case next(id: UUID, playbackID: UUID, target: Next)
        case stop(id: UUID, playbackID: UUID)

        var id: UUID {
            switch self {
            case .next(let id, _, _), .stop(let id, _): id
            }
        }

        var playbackID: UUID {
            switch self {
            case .next(_, let playbackID, _), .stop(_, let playbackID): playbackID
            }
        }
    }

    private struct MountedPlayer {
        let playbackID: UUID
        weak var value: NativePlayerSession?
    }

    let presentationID: UUID
    let owner: ServerSession
    let revision: UUID
    private var mounted: MountedPlayer?
    var isMinimized = false
    var selection: Selection?
    var command: Command?
    var stopRejected = false
    #if os(tvOS)
    var lyricsReturnPlaybackID: UUID?
    var playlistReturnPlaybackID: UUID?
    #endif

    init(presentationID: UUID, owner: ServerSession, revision: UUID) {
        self.presentationID = presentationID
        self.owner = owner
        self.revision = revision
    }

    var player: NativePlayerSession? { mounted?.value }
    var playbackID: UUID? { mounted?.playbackID }
    var next: Next? { selection?.playbackID == playbackID ? selection?.next : nil }

    func attach(_ player: NativePlayerSession, playbackID: UUID) {
        guard player.request.matchesServerSession(owner) else { return }
        mounted = MountedPlayer(playbackID: playbackID, value: player)
    }
}

struct QueuePlayerView: View {
    struct DownloadedEpisodeQueue {
        let hasCopy: @MainActor (PlaybackRequest) -> Bool
        let prepare: @MainActor (PlaybackRequest) async -> PlaybackRequest?
    }

    private struct NextUpCompletion {
        enum Action {
            case play
            case autoplay
            case close
        }

        let offer: PlaybackQueue.NextUp
        let action: Action
    }

    private enum NextUpCountdownDecoration {
        case legacy
        case styled(timer: String?, progress: Double?)

        var progress: Double? {
            if case .styled(_, let progress) = self { return progress }
            return nil
        }
    }

    #if os(iOS) || os(tvOS)
    private struct AlbumRadioLookup: Equatable {
        let playbackID: UUID
        let itemID: String
    }
    #endif

    private struct UpcomingEpisodeScope: Equatable {
        let playbackID: UUID
        let profile: ServerSession
        let allowsSonarr: Bool
    }

    #if os(tvOS)
    private struct PlayingAlbumTrackScope: Equatable {
        let playbackID: UUID
        let owner: ServerSession
        let itemID: String
    }

    private struct PlayingAlbumPlaylistSelection: Identifiable {
        let id = UUID()
        let scope: PlayingAlbumTrackScope
        let item: MediaItem
    }
    #endif

    // A Favorite read can finish after playback has closed.
    private final class TitleFavoriteUpdate {
        var isCurrent = true
    }

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.kidsModePolicy) private var kidsModePolicy
    @AppStorage(ScreensaverContext.audioPreferenceKey) private var showsScreensaverDuringAudio = false
    @AppStorage(ReleaseCalendarPreferences.storageKey) private var calendarPreferenceData = Data()
    @State private var queue: PlaybackQueue
    @AppStorage(PlaybackNextUpDisplay.replaceCreditsStorageKey) private var replacesCreditsWithNextUp = false
    @AppStorage(PlaybackMarkerCountdownStyle.storageKey) private var nextUpCountdownStyle = PlaybackMarkerCountdownStyle.defaultValue
    @State private var nextUpDeadline: (countdown: PlaybackNextUpCountdown, instant: ContinuousClock.Instant)?
    #if os(tvOS)
    @FocusState private var nextUpPlayFocused: Bool
    #endif
    @State private var creditsWatchedPlaybackID: UUID?
    @State private var titleFavoriteUpdates: [UUID: TitleFavoriteUpdate] = [:]
    #if os(iOS)
    @State private var resolvedEpisodeFavorite: (playbackID: UUID, isFavorite: Bool)?
    #endif
    #if os(tvOS)
    @State private var resolvedEpisodeCast: (playbackID: UUID, people: [MediaItem.Person])?
    @State private var albumTrackFavorite: (scope: PlayingAlbumTrackScope, isFavorite: Bool)?
    @State private var albumTrackFavoriteFailure: PlayingAlbumTrackScope?
    @State private var albumPlaylistIntent: PlayingAlbumTrackScope?
    @State private var albumPlaylistSelection: PlayingAlbumPlaylistSelection?
    @State private var albumPlaylistReturnScope: PlayingAlbumTrackScope?
    @State private var albumPlaylistError: String?
    @State private var pendingAlbumPlaylistReceipt: (scope: PlayingAlbumTrackScope, addition: LibraryListsClient.PlayingAudioPlaylistAddition)?
    #endif
    #if os(iOS) || os(tvOS)
    @State private var hlsEpisodeStepStartup: (playbackID: UUID, tracks: PlaybackTrackSelection)?
    #endif
    @State private var episodeSeriesStartup: (playbackID: UUID, subtitle: JellyfinSeriesPrimarySubtitleChoices.Startup?,
                                               audio: JellyfinSeriesAudioChoices.Startup?)?
    @State private var stillWatching = StillWatchingState()
    #if os(iOS)
    @State private var stillWatchingSheetAnswer: Bool?
    #endif
    @State private var showsMusicLyrics = false
    @State private var showsQueue = false
    @State private var playlistQueueStop: (playbackID: UUID, perform: NativePlayerView.QueueSelectionStop)?
    @State private var queueSelectionStopRejected = false
    @State private var audiobookFileStopRejectedFor: UUID?
    @State private var showsEpisodes = false
    #if os(tvOS)
    @State private var episodeSheetDismissal: AsyncStream<Void>.Continuation?
    @State private var albumTransportFocus: NativePlayerView.AlbumTransport.FocusRequest?
    @State private var confirmedTVAlbumFinishedEncoder: UUID?
    #endif
    #if os(iOS) || os(tvOS)
    @State private var albumRepeatMode = PlaybackQueue.AlbumRepeatMode.off
    @State private var albumRepeatTransition: Task<Void, Never>?
    #endif
    #if os(iOS) || os(tvOS)
    @State private var albumRadioHasQueueEvent = false
    @State private var albumRadioCompletedSeeds = Set<String>()
    @State private var albumRadioTrackIDs = Set<String>()
    #endif
    #if os(iOS)
    @State private var albumSleepTimer = MusicSleepTimer()
    @State private var pendingAlbumSleepPause = false
    @State private var heldAlbumSleepPlaybackID: UUID?
    #endif
    @State private var episodeBrowser: PlaybackEpisodeBrowser?
    @State private var episodeStop: PlaybackEpisodeStop?
    @State private var pickedEpisodeTracks: (playbackID: UUID, selection: PlaybackEpisodeTrackSelection)?
    @State private var episodeTransition: Task<Void, Never>?
    @State private var playbackStopUnconfirmed = false
    @State private var hasReplacedEpisodeQueue = false
    @State private var secondsRemaining = 0
    @State private var nextUpPreview: (playbackID: UUID, presentation: PlaybackNextUpPreview)?
    @State private var dismissedPreview = false
    @State private var finishedLoadingQueue = false
    @State private var audiobookListingIsComplete = false
    @State private var upcomingEpisode: (scope: UpcomingEpisodeScope, episode: PlaybackUpcomingEpisode)?
    @State private var upcomingSecondsRemaining: Int?
    @State private var dismissingUpcomingEpisode = false
    @State private var isClosing = false
    @State private var selectedPreview: NextUpCompletion?
    @State private var attemptedTimedNextUp: PlaybackQueue.NextUp?
    @State private var finishedStopReport: (playbackID: UUID, report: PlaybackFinishReport)?
    @State private var nextUpTransition: (offer: PlaybackQueue.NextUp, task: Task<Void, Never>)?
    @State private var transportSignal: RemotePlaybackSignal?
    @State private var transportPlayerID: UUID?
    @State private var preparingCinema: Bool
    @State private var lastCinemaSkip: ContinuousClock.Instant?

    let autoplay: Bool
    let automation: PlaybackAutomationOptions
    let authorizesAutomation: () -> Bool
    let allowRepeats: Bool
    let offersNativeQueue: Bool
    let requiresAudiobookStop: Bool
    let loadUpcoming: @MainActor () async -> (requests: [PlaybackRequest], audiobookListingIsComplete: Bool)
    let onFinish: (PlaybackRequest) -> Void
    let onPosition: (PlaybackRequest, Int64) -> Void
    let onActiveRequest: ((PlaybackRequest) -> Void)?
    let onClose: (() -> Void)?
    let remoteSignal: RemotePlaybackSignal?
    let catalog: CatalogModel?
    let liveTVSession: ServerSession?
    let loadCinemaPrerolls: (@MainActor () async -> [PlaybackRequest])?
    let episodeBrowserProfile: ServerSession?
    let episodeBrowserAccess: @MainActor () -> Bool
    let makeEpisodePlayback: ((MediaItem) -> PlaybackRequest)?
    let downloadedEpisodeQueue: DownloadedEpisodeQueue?
    let onOpenGuideRecordings: (() -> Void)?
    let onOpenCastPerson: ((MediaItem.Person) -> Bool)?
    let makeRecordingPlayback: ((LiveTVItem, Int64) -> PlaybackRequest)?
    let syncPlayAlbum: SyncPlayAlbumContext?
    let albumBrowsing: AlbumBrowsingPlaybackActions?

    init(
        request: PlaybackRequest,
        autoplay: Bool,
        automation: PlaybackAutomationOptions,
        authorizesAutomation: @escaping () -> Bool,
        allowRepeats: Bool = false,
        offersNativeQueue: Bool = false,
        requiresAudiobookStop: Bool = false,
        preceding: [PlaybackRequest] = [],
        loadUpcoming: @escaping @MainActor () async -> (requests: [PlaybackRequest], audiobookListingIsComplete: Bool) = { ([], false) },
        onFinish: @escaping (PlaybackRequest) -> Void,
        onPosition: @escaping (PlaybackRequest, Int64) -> Void,
        onActiveRequest: ((PlaybackRequest) -> Void)? = nil,
        onClose: (() -> Void)? = nil,
        remoteSignal: RemotePlaybackSignal? = nil,
        catalog: CatalogModel? = nil,
        liveTVSession: ServerSession? = nil,
        loadCinemaPrerolls: (@MainActor () async -> [PlaybackRequest])? = nil,
        episodeBrowserProfile: ServerSession? = nil,
        episodeBrowserAccess: @escaping @MainActor () -> Bool = { false },
        makeEpisodePlayback: ((MediaItem) -> PlaybackRequest)? = nil,
        downloadedEpisodeQueue: DownloadedEpisodeQueue? = nil,
        onOpenGuideRecordings: (() -> Void)? = nil,
        onOpenCastPerson: ((MediaItem.Person) -> Bool)? = nil,
        makeRecordingPlayback: ((LiveTVItem, Int64) -> PlaybackRequest)? = nil,
        syncPlayAlbum: SyncPlayAlbumContext? = nil,
        albumBrowsing: AlbumBrowsingPlaybackActions? = nil
    ) {
        _queue = State(initialValue: PlaybackQueue(request: request, preceding: preceding))
        _preparingCinema = State(initialValue: loadCinemaPrerolls != nil)
        self.autoplay = autoplay
        self.automation = automation
        self.authorizesAutomation = authorizesAutomation
        self.allowRepeats = allowRepeats
        self.offersNativeQueue = offersNativeQueue
        self.requiresAudiobookStop = requiresAudiobookStop
        self.loadUpcoming = loadUpcoming
        self.onFinish = onFinish
        self.onPosition = onPosition
        self.onActiveRequest = onActiveRequest
        self.onClose = onClose
        self.remoteSignal = remoteSignal
        self.catalog = catalog
        self.liveTVSession = liveTVSession
        self.loadCinemaPrerolls = loadCinemaPrerolls
        self.episodeBrowserProfile = episodeBrowserProfile
        self.episodeBrowserAccess = episodeBrowserAccess
        self.makeEpisodePlayback = makeEpisodePlayback
        self.downloadedEpisodeQueue = downloadedEpisodeQueue
        self.onOpenGuideRecordings = onOpenGuideRecordings
        self.onOpenCastPerson = onOpenCastPerson
        self.makeRecordingPlayback = makeRecordingPlayback
        self.syncPlayAlbum = syncPlayAlbum
        self.albumBrowsing = albumBrowsing
    }

    var body: some View {
        let context: ScreensaverContext = queue.current.isAudio ? .audio : .video
        Group {
            if preparingCinema {
                cinemaPreparation
            } else if let catalog, context.isEligible(allowDuringAudio: showsScreensaverDuringAudio,
                                                         kidsMode: kidsModePolicy.enabled) {
                ScreensaverHost(catalog: catalog, available: true, previewRequest: nil) {
                    playerSurface
                }
            } else {
                playerSurface
            }
        }
        .onChange(of: albumBrowsing.map(albumSelection), initial: true) { _, selection in
            if let albumBrowsing, albumBrowsing.authorizes() { albumBrowsing.scope.selection = selection }
        }
        #if os(iOS)
        .onChange(of: queue.playbackID) { _, playbackID in
            if albumBrowsing?.makeAlbumRadioPlayback != nil { albumRadioHasQueueEvent = true }
            albumSleepTimer.playbackChanged(to: playbackID)
            heldAlbumSleepPlaybackID = nil
        }
        .onChange(of: albumSleepPresentationID) { _, presentation in
            if albumSleepTimer.arm?.presentationID != presentation { albumSleepTimer.cancel() }
            pendingAlbumSleepPause = false
        }
        .onChange(of: albumSleepPausePlaybackID) { _, playbackID in
            if let playbackID { pauseAlbumForSleepIfReady(playbackID) }
        }
        .task(id: albumSleepTimer.arm) {
            if let arm = albumSleepTimer.arm { await expireAlbumSleepTimer(arm) }
        }
        #elseif os(tvOS)
        .onChange(of: queue.playbackID) {
            if albumBrowsing?.makeAlbumRadioPlayback != nil { albumRadioHasQueueEvent = true }
        }
        #endif
        #if os(iOS) || os(tvOS)
        .task(id: albumRadioLookup) {
            if let lookup = albumRadioLookup { await loadAlbumRadio(lookup) }
        }
        #endif
        #if os(tvOS)
        .onChange(of: albumBrowsing?.isMinimized == true) { wasMinimized, isMinimized in
            guard wasMinimized, !isMinimized, authorizesAlbumTransport(),
                  albumBrowsing?.scope.playbackID == queue.playbackID, let player = albumBrowsing?.scope.player,
                  player.offersTVAlbumTransport,
                  player.usesExactTVAlbumEncoder || !player.navigation.chapters.isEmpty else { return }
            let direction = albumTransportFocus?.playbackID == queue.playbackID ? albumTransportFocus?.direction : nil
            albumTransportFocus = .init(playbackID: queue.playbackID, direction: direction ?? .next)
        }
        #endif
        .task(id: albumBrowsing?.scope.command?.id) {
            if let albumBrowsing { await performAlbumCommand(albumBrowsing) }
        }
        .sheet(isPresented: $showsMusicLyrics, onDismiss: restoreMusicLyricsFocus) {
            NavigationStack {
                if let player = musicLyricsPlayer, let client = PlaybackLyricsClient(playback: player.request) {
                    let playbackID = queue.playbackID
                    PlaybackLyricsView(client: client, session: player, insideNavigationStack: true, authorizesPlayback: {
                        queue.playbackID == playbackID && musicLyricsPlayer === player
                    })
                    .id(playbackID)
                } else {
                    ProgressView("Loading Lyrics")
                        .navigationTitle("Lyrics")
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button("Done", systemImage: "xmark") { showsMusicLyrics = false }
                            }
                        }
                }
            }
            #if os(tvOS)
            .onExitCommand { showsMusicLyrics = false }
            #endif
        }
        .onChange(of: albumBrowsing?.authorizes() == true) { _, authorized in
            if !authorized { showsMusicLyrics = false }
        }
        #if os(tvOS)
        .task(id: albumPlaylistIntent) {
            if let scope = albumPlaylistIntent { await openAlbumPlaylist(scope) }
        }
        .sheet(item: $albumPlaylistSelection, onDismiss: restoreAlbumPlaylistFocus, content: albumPlaylistPicker)
        .alert("Add to Playlist", isPresented: Binding(
            get: { albumPlaylistError != nil }, set: { if !$0 { albumPlaylistError = nil } }
        )) {
            Button("OK", role: .cancel) { albumPlaylistError = nil }
        } message: {
            Text(albumPlaylistError ?? "")
        }
        .onChange(of: editableAlbumTrackScope) { _, scope in
            if albumPlaylistSelection?.scope != scope { albumPlaylistSelection = nil }
            if albumPlaylistIntent != scope { albumPlaylistIntent = nil }
            if pendingAlbumPlaylistReceipt?.scope != scope { pendingAlbumPlaylistReceipt = nil }
            albumPlaylistError = nil
        }
        .onChange(of: canKeepTVAlbumLyrics) { _, canKeep in
            if !canKeep { showsMusicLyrics = false }
        }
        #endif
    }

    private func restoreMusicLyricsFocus() {
        #if os(tvOS)
        guard musicLyricsPlayer != nil else { return }
        albumBrowsing?.scope.lyricsReturnPlaybackID = queue.playbackID
        #endif
    }

    #if os(tvOS)
    private var canKeepTVAlbumLyrics: Bool {
        guard let browsing = albumBrowsing, authorizesAlbumTransport(), !browsing.isMinimized else { return false }
        if queue.didFinishCurrent && queue.nextUp == nil && !waitsForAlbumRepeat { return false }
        guard browsing.scope.playbackID == queue.playbackID, let player = browsing.scope.player else { return true }
        return player.installedJellyfinMusicSourceIsDirectPlay != false
    }
    #endif

    private var musicLyricsPlayer: NativePlayerSession? {
        guard !isClosing, authorizesAutomation(), let albumBrowsing,
              albumBrowsing.authorizes(), !albumBrowsing.isMinimized, albumBrowsing.scope.playbackID == queue.playbackID,
              let player = albumBrowsing.scope.player, !player.isLoading, !player.isFinished,
              player.request.id == queue.current.id, player.request.matchesServerSession(albumBrowsing.scope.owner) else { return nil }
        #if os(tvOS)
        guard canKeepTVAlbumLyrics, player.installedJellyfinMusicSourceIsDirectPlay == true else { return nil }
        #endif
        return player
    }

    private func musicLyricsAction(for request: PlaybackRequest, playbackID: UUID) -> (() -> Void)? {
        #if os(tvOS)
        guard musicLyricsPlayer != nil else { return nil }
        #endif
        guard let albumBrowsing, albumBrowsing.authorizes(), request.matchesServerSession(albumBrowsing.scope.owner),
              request.serverKind == .jellyfin, request.isAudio, !request.isAudiobook,
              request.localURL == nil, !request.isLive else { return nil }
        return {
            guard queue.playbackID == playbackID, musicLyricsPlayer != nil else { return }
            showsMusicLyrics = true
        }
    }

    private func albumSelection(_ browsing: AlbumBrowsingPlaybackActions) -> AlbumBrowsing.Selection {
        let next: AlbumBrowsing.Next?
        if queue.didFinishCurrent {
            next = nil
        } else {
            #if os(iOS)
            if albumRepeatMode != .off, authorizesMusicRepeat(),
               browsing.scope.playbackID == queue.playbackID, let player = browsing.scope.player,
               player.offersChapterlessAlbumTransport, !player.player.isExternalPlaybackActive {
                next = repeatingAlbumAccessoryNext(mode: albumRepeatMode)
            } else {
                next = adjacentAlbumAccessoryNext(browsing)
            }
            #else
            next = adjacentAlbumAccessoryNext(browsing)
            #endif
        }
        return .init(playbackID: queue.playbackID, next: next)
    }

    private func adjacentAlbumAccessoryNext(_ browsing: AlbumBrowsingPlaybackActions) -> AlbumBrowsing.Next? {
        guard !queue.didFinishCurrent, let occurrence = queue.adjacentOccurrence(.next) else { return nil }
        let request = occurrence.request
        guard request.matchesServerSession(browsing.scope.owner), request.isAudio, !request.isAudiobook,
              !request.isLive, request.localURL == nil else { return nil }
        return .adjacent(occurrence.id)
    }

    #if os(iOS)
    private func repeatingAlbumAccessoryNext(mode: PlaybackQueue.AlbumRepeatMode) -> AlbumBrowsing.Next? {
        guard mode != .off, !queue.didFinishCurrent else { return nil }
        switch queue.albumManualStep(.next, mode: mode, elapsed: 0) {
        case .occurrence(let id): return .repeating(id, mode)
        case .finish: return .finishRepeating(mode)
        case .restart: return nil
        }
    }
    #endif

    private func performAlbumCommand(_ browsing: AlbumBrowsingPlaybackActions) async {
        let scope = browsing.scope
        guard let command = scope.command, let player = scope.player else { return }
        defer { if scope.command?.id == command.id { scope.command = nil } }

        func isCurrent() -> Bool {
            guard browsing.authorizes(), authorizesAutomation(), !isClosing, scope.isMinimized,
                  queue.playbackID == command.playbackID, scope.playbackID == command.playbackID,
                  scope.player === player, scope.command?.id == command.id,
                  player.request.matchesServerSession(scope.owner) else { return false }
            if case .next(_, _, let target) = command {
                switch target {
                case .adjacent:
                    return adjacentAlbumAccessoryNext(browsing) == target
                case .repeating(_, let mode), .finishRepeating(let mode):
                    #if os(iOS)
                    return authorizesMusicRepeat() && albumRepeatMode == mode && repeatingAlbumAccessoryNext(mode: mode) == target
                    #else
                    return false
                    #endif
                }
            }
            return true
        }

        guard !Task.isCancelled, isCurrent(), !isSteppingAlbum, !waitsForAlbumRepeat else { return }
        if case .next(_, _, let target) = command {
            guard albumSelection(browsing).next == target else { return }
            if case .finishRepeating = target {
                guard let duration = player.navigationDuration else { return }
                await player.seekFromNavigation(to: duration)
                return
            }
        }

        let accepted = await player.confirmJellyfinStopForQueueSelection()
        guard !Task.isCancelled, isCurrent() else { return }
        guard accepted else {
            scope.stopRejected = true
            return
        }
        switch command {
        case .next(_, _, .adjacent(let occurrence)):
            if queue.playAdjacentOccurrence(.next, matching: occurrence) { stillWatching.noteActivity() }
        case .next(_, _, .repeating(let occurrence, _)):
            #if os(iOS)
            if queue.playAlbumOccurrence(occurrence) { stillWatching.noteActivity() }
            #endif
        case .next(_, _, .finishRepeating):
            break
        case .stop:
            close()
        }
    }

    private var cinemaPreparation: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            ProgressView("Preparing \(queue.current.title)…")
        }
        .overlay(alignment: .topTrailing) {
            Button("Close Player", systemImage: "xmark", action: close)
                .labelStyle(.iconOnly)
                .buttonStyle(.glass)
                .accessibilityIdentifier("playback-close")
                .padding()
        }
        .preferredColorScheme(.dark)
        #if os(tvOS)
        .onExitCommand(perform: close)
        #endif
        .task {
            let prerolls = await loadCinemaPrerolls?() ?? []
            guard !Task.isCancelled, authorizesAutomation() else { return }
            queue = PlaybackQueue(request: queue.current, prerolls: prerolls, preceding: queue.preceding)
            preparingCinema = false
        }
    }

    private var currentPlaybackRequest: PlaybackRequest {
        var request = queue.current
        #if os(iOS) || os(tvOS)
        if let hlsEpisodeStepStartup, hlsEpisodeStepStartup.playbackID == queue.playbackID {
            request.mediaSourceID = hlsEpisodeStepStartup.tracks.sourceID
            request.trackSelection = hlsEpisodeStepStartup.tracks
            #if os(iOS)
            request.iPhoneEpisodeAllowsHLSAudio = true
            #endif
            return request
        }
        #endif
        guard let episodeSeriesStartup, episodeSeriesStartup.playbackID == queue.playbackID else { return request }
        if let subtitle = episodeSeriesStartup.subtitle { request.jellyfinSeriesPrimarySubtitleStartup = subtitle }
        if let audio = episodeSeriesStartup.audio { request.jellyfinSeriesAudioStartup = audio }
        return request
    }

    private func titleFavorite(for request: PlaybackRequest, playbackID: UUID) -> PlaybackTitleFavorite? {
        #if os(iOS) || os(tvOS)
        #if os(iOS)
        guard supportsIPhoneTitleFavorite(request) else { return nil }
        let favorite = request.catalogFavorite
            ?? (resolvedEpisodeFavorite?.playbackID == playbackID ? resolvedEpisodeFavorite?.isFavorite : nil)
        #else
        if request.isAudio { return playingAlbumTrackFavorite }
        let favorite = request.catalogFavorite
        #endif
        guard let catalog, let owner = catalog.server?.session, owner.kind == .jellyfin,
              let initial = favorite, request.matchesServerSession(owner) else { return nil }
        func isCurrent() -> Bool { isCurrentTitleFavorite(playbackID) }
        guard isCurrent() else { return nil }
        let state = PlaybackTitleFavorite.State(
            isFavorite: catalog.playbackFavorite(for: request.itemID, initial: initial),
            isUpdating: titleFavoriteUpdates[playbackID] != nil
        )
        return PlaybackTitleFavorite(state: state) { expected in
            guard isCurrent(), titleFavoriteUpdates[playbackID] == nil,
                  catalog.playbackFavorite(for: request.itemID, initial: initial) == expected else { return }
            let update = TitleFavoriteUpdate()
            titleFavoriteUpdates[playbackID] = update
            Task {
                defer { titleFavoriteUpdates[playbackID] = nil }
                try? await catalog.updateJellyfinFavorite(itemID: request.itemID, type: request.isEpisode ? "Episode" : "Movie",
                                                          enabled: !expected) {
                    update.isCurrent && isCurrent()
                }
            }
        }
        #else
        nil
        #endif
    }

    #if os(tvOS)
    private var playingAlbumTrackScope: PlayingAlbumTrackScope? {
        guard !queue.didFinishCurrent, let browsing = albumBrowsing, authorizesAlbumTransport(),
              !browsing.isMinimized, browsing.scope.playbackID == queue.playbackID,
              let player = browsing.scope.player, player.installedJellyfinMusicSourceIsDirectPlay == true,
              player.request.id == queue.current.id, catalog?.server?.session == browsing.scope.owner else { return nil }
        return .init(playbackID: queue.playbackID, owner: browsing.scope.owner, itemID: player.request.itemID)
    }

    private var albumTrackFavoriteScope: PlayingAlbumTrackScope? {
        guard isCurrentTitleFavorite(queue.playbackID) else { return nil }
        return playingAlbumTrackScope
    }

    private var editableAlbumTrackScope: PlayingAlbumTrackScope? {
        guard kidsModePolicy.allows(.editLibrary) else { return nil }
        return playingAlbumTrackScope
    }

    private func openAlbumPlaylist(_ scope: PlayingAlbumTrackScope) async {
        func isCurrent() -> Bool { albumPlaylistIntent == scope && editableAlbumTrackScope == scope }
        guard isCurrent(), let server = catalog?.server, server.session == scope.owner else { return }
        defer { if albumPlaylistIntent == scope { albumPlaylistIntent = nil } }
        do {
            let item = try await LibraryListsClient(server: server).playingPlaylistAudio(queue.current, whileCurrent: isCurrent)
            guard !Task.isCancelled, isCurrent() else { return }
            albumPlaylistReturnScope = scope
            albumPlaylistSelection = PlayingAlbumPlaylistSelection(scope: scope, item: item)
        } catch where !Task.isCancelled && isCurrent() {
            albumPlaylistError = error.localizedDescription
        } catch {}
    }

    private func authorizesAlbumPlaylist(_ selection: PlayingAlbumPlaylistSelection) -> Bool {
        albumPlaylistSelection?.id == selection.id && editableAlbumTrackScope == selection.scope
    }

    @ViewBuilder private func albumPlaylistPicker(_ selection: PlayingAlbumPlaylistSelection) -> some View {
        if let server = catalog?.server, server.session == selection.scope.owner, authorizesAlbumPlaylist(selection) {
            AddToLibraryListView(client: LibraryListsClient(server: server), kind: .playlist, item: selection.item,
                                 privatePlaylistIsCurrent: { authorizesAlbumPlaylist(selection) },
                                 playingAudioReceipt: albumPlaylistReceipt(for: selection))
        }
    }

    private func albumPlaylistReceipt(for selection: PlayingAlbumPlaylistSelection)
        -> Binding<LibraryListsClient.PlayingAudioPlaylistAddition?> {
        Binding {
            guard let pending = pendingAlbumPlaylistReceipt, pending.scope == selection.scope else { return nil }
            return pending.addition
        } set: { receipt in
            guard authorizesAlbumPlaylist(selection) else { return }
            pendingAlbumPlaylistReceipt = receipt.map { (selection.scope, $0) }
        }
    }

    private func restoreAlbumPlaylistFocus() {
        guard let returned = albumPlaylistReturnScope else { return }
        albumPlaylistReturnScope = nil
        guard returned == editableAlbumTrackScope else { return }
        albumBrowsing?.scope.playlistReturnPlaybackID = returned.playbackID
    }

    private var playingAlbumTrackFavorite: PlaybackTitleFavorite? {
        guard let catalog, let scope = albumTrackFavoriteScope,
              let current = albumTrackFavorite, current.scope == scope else { return nil }
        let state = PlaybackTitleFavorite.State(isFavorite: current.isFavorite,
            isUpdating: titleFavoriteUpdates[scope.playbackID] != nil, hasFailed: albumTrackFavoriteFailure == scope)
        return PlaybackTitleFavorite(state: state) { expected in
            guard albumTrackFavoriteScope == scope, let verified = albumTrackFavorite,
                  verified.scope == scope, verified.isFavorite == expected,
                  titleFavoriteUpdates[scope.playbackID] == nil else { return }
            let update = TitleFavoriteUpdate()
            titleFavoriteUpdates[scope.playbackID] = update
            albumTrackFavoriteFailure = nil
            Task {
                defer { titleFavoriteUpdates[scope.playbackID] = nil }
                func isCurrent() -> Bool { update.isCurrent && albumTrackFavoriteScope == scope }
                do {
                    try await catalog.updateJellyfinFavorite(itemID: scope.itemID, type: "Audio", enabled: !expected,
                                                             isCurrent: isCurrent)
                    guard isCurrent() else { return }
                    albumTrackFavorite = (scope, !expected)
                } catch where isCurrent() {
                    albumTrackFavoriteFailure = scope
                } catch {}
            }
        }
    }

    private func loadAlbumTrackFavorite(_ scope: PlayingAlbumTrackScope) async {
        guard albumTrackFavoriteScope == scope, let server = catalog?.server, server.session == scope.owner else { return }
        guard let loaded = try? await server.item(scope.itemID), !Task.isCancelled, albumTrackFavoriteScope == scope,
              loaded.id == scope.itemID, loaded.type == "Audio", let isFavorite = loaded.userData?.isFavorite else { return }
        albumTrackFavorite = (scope, isFavorite)
    }
    #endif

    private var addPlayingAudioToPlaylist: (() -> Void)? {
        #if os(tvOS)
        guard let scope = editableAlbumTrackScope else { return nil }
        return {
            guard editableAlbumTrackScope == scope, albumPlaylistIntent == nil, albumPlaylistSelection == nil,
                  !showsQueue, !showsMusicLyrics else { return }
            albumPlaylistIntent = scope
        }
        #else
        nil
        #endif
    }

    private func isCurrentTitleFavorite(_ playbackID: UUID) -> Bool {
        queue.playbackID == playbackID && !queue.didFinishCurrent && !isClosing
            && authorizesAutomation() && kidsModePolicy.allows(.favorite)
    }

    #if os(iOS)
    private func supportsIPhoneTitleFavorite(_ request: PlaybackRequest) -> Bool {
        UIDevice.current.userInterfaceIdiom == .phone && !request.isAudio && !request.isLive
            && request.localURL == nil && request.cinemaPreroll == nil && request.activeRecording == nil
    }

    private var iPhoneEpisodeFavoriteLookup: UUID? {
        let request = currentPlaybackRequest
        let playbackID = queue.playbackID
        guard request.isEpisode, request.catalogFavorite == nil, resolvedEpisodeFavorite?.playbackID != playbackID,
              !request.itemID.isEmpty, supportsIPhoneTitleFavorite(request), isCurrentTitleFavorite(playbackID),
              let owner = catalog?.server?.session, owner.kind == .jellyfin,
              request.matchesServerSession(owner) else { return nil }
        return playbackID
    }

    private func loadIPhoneEpisodeFavorite() async {
        // Compact queue entries can omit Favorite. Resolve only the adopted occurrence.
        guard let playbackID = iPhoneEpisodeFavoriteLookup, let server = catalog?.server,
              var request = try? server.request(path: ["UserItems", currentPlaybackRequest.itemID, "UserData"]) else { return }
        request.httpShouldHandleCookies = false
        guard let (data, response) = try? await MediaServer.response(for: request),
              response.url == request.url, (200..<300).contains(response.statusCode),
              !Task.isCancelled, iPhoneEpisodeFavoriteLookup == playbackID,
              let isFavorite = try? JSONDecoder().decode(MediaItem.UserData.self, from: data).isFavorite else { return }
        resolvedEpisodeFavorite = (playbackID, isFavorite)
    }
    #endif

    private func playbackCast(for request: PlaybackRequest, playbackID: UUID) -> PlaybackCast? {
        #if os(tvOS)
        guard let catalog, let onOpenCastPerson, isCurrentCast(request, playbackID: playbackID) else { return nil }
        let people: [MediaItem.Person]
        if let resolvedEpisodeCast, resolvedEpisodeCast.playbackID == playbackID {
            people = resolvedEpisodeCast.people
        } else if request.isEpisode {
            people = JellyfinEpisodeCast.merge(episodePeople: request.castPeople ?? [], parentActors: [])
        } else {
            people = request.castPeople ?? []
        }
        guard !people.isEmpty else { return nil }
        return PlaybackCast(people: people, catalog: catalog,
                            isCurrent: { isCurrentCast(request, playbackID: playbackID) },
                            openPerson: onOpenCastPerson)
        #else
        nil
        #endif
    }

    #if os(tvOS)
    private func isCurrentCast(_ request: PlaybackRequest, playbackID: UUID) -> Bool {
        guard request.isMovie || request.isEpisode, !request.isAudio, !request.isLive, request.localURL == nil,
              request.cinemaPreroll == nil, let owner = catalog?.server?.session, owner.kind == .jellyfin,
              request.matchesServerSession(owner), !owner.token.isEmpty else { return false }
        return queue.playbackID == playbackID && !queue.didFinishCurrent && !isClosing && !kidsModePolicy.enabled
            && episodeTransition == nil && nextUpTransition == nil && authorizesAutomation()
    }

    private var episodeCastLookup: UUID? {
        let request = queue.current
        let playbackID = queue.playbackID
        guard request.isEpisode, request.episodeContext != nil, onOpenCastPerson != nil,
              isCurrentCast(request, playbackID: playbackID) else { return nil }
        return playbackID
    }
    #endif

    private func iPhonePlaybackCast(for request: PlaybackRequest, playbackID: UUID) -> IPhonePlaybackCast? {
        #if os(iOS)
        guard UIDevice.current.userInterfaceIdiom == .phone, request.isEpisode || request.iPhoneCastPeople != nil,
              let catalog, let owner = catalog.server?.session, owner.kind == .jellyfin,
              !owner.token.isEmpty, request.matchesServerSession(owner) else { return nil }
        let title: IPhonePlaybackCast.Title
        if request.isEpisode {
            title = .episode(PlaybackEpisodeBrowserRequest(playback: request, session: owner))
        } else {
            title = .movie(MediaItem(id: request.itemID, name: request.title, type: "Movie"))
        }
        return IPhonePlaybackCast(
            title: title, credits: request.iPhoneCastPeople, catalog: catalog, owner: owner,
            isCurrent: {
                queue.playbackID == playbackID && !queue.didFinishCurrent && !isClosing && !kidsModePolicy.enabled
                    && episodeTransition == nil && nextUpTransition == nil && authorizesAutomation()
            }
        )
        #else
        nil
        #endif
    }

    private var awaitsTVAlbumFinishedEncoder: Bool {
        #if os(tvOS)
        return finishedStopReport?.playbackID == queue.playbackID
            && finishedStopReport?.report.finishedExactTVAlbumEncoder == true
            && confirmedTVAlbumFinishedEncoder != queue.playbackID
        #else
        return false
        #endif
    }

    private var allowsFinishedTVEncodedAlbumReplay: Bool {
        #if os(tvOS)
        confirmedTVAlbumFinishedEncoder == queue.playbackID && albumRepeatMode == .off
        #else
        false
        #endif
    }

    private var waitsForAlbumRepeat: Bool {
        #if os(iOS) || os(tvOS)
        return queue.didFinishCurrent && !holdsAlbumAutoplayForSleep && (albumRepeatTransition != nil || authorizesMusicRepeat())
            && (awaitsTVAlbumFinishedEncoder || (albumRepeatMode != .off && finishedStopReport?.playbackID == queue.playbackID
                && finishedStopReport?.report.finishedExactJellyfinMusicDirectPlay == true))
        #else
        return false
        #endif
    }

    private func albumRepeatControl(for playbackID: UUID) -> Binding<PlaybackQueue.AlbumRepeatMode>? {
        #if os(iOS) || os(tvOS)
        guard authorizesMusicRepeat() else { return nil }
        return Binding(get: { albumRepeatMode }, set: { mode in
            guard queue.playbackID == playbackID, !queue.didFinishCurrent, albumRepeatTransition == nil,
                  episodeTransition == nil, albumBrowsing?.isMinimized == false, albumBrowsing?.scope.command == nil,
                  authorizesMusicRepeat() else { return }
            if let browsing = albumBrowsing, browsing.allowsPrivateMusicPlaylistRepeat() {
                guard browsing.scope.playbackID == playbackID,
                      browsing.scope.player?.isExactJellyfinMusicDirectPlay == true else { return }
            }
            albumRepeatMode = mode
            #if os(iOS) || os(tvOS)
            if albumBrowsing?.makeAlbumRadioPlayback != nil { albumRadioHasQueueEvent = true }
            #endif
        })
        #else
        nil
        #endif
    }

    private func albumShuffleControl(for playbackID: UUID) -> Binding<Bool>? {
        #if os(tvOS)
        guard let scope = playingAlbumTrackScope, scope.playbackID == playbackID, queue.canShuffleAlbum else { return nil }
        return Binding(get: { queue.isAlbumShuffled }, set: { enabled in
            guard playingAlbumTrackScope == scope, albumBrowsing?.scope.command == nil,
                  episodeTransition == nil, nextUpTransition == nil, albumRepeatTransition == nil,
                  !playbackStopUnconfirmed, !queueSelectionStopRejected, !showsQueue, !showsEpisodes, !showsMusicLyrics else { return }
            queue.setAlbumShuffle(enabled)
        })
        #else
        nil
        #endif
    }

    private var isSteppingAlbum: Bool {
        #if os(iOS) || os(tvOS)
        episodeTransition != nil && authorizesAlbumTransport()
        #else
        false
        #endif
    }

    private func albumTransport(for playbackID: UUID) -> NativePlayerView.AlbumTransport? {
        #if os(iOS) || os(tvOS)
        guard authorizesAlbumTransport(), !queue.didFinishCurrent else { return nil }
        #if os(tvOS)
        let focus = albumBrowsing?.isMinimized == false && !queueSelectionStopRejected
            && albumTransportFocus?.playbackID == playbackID ? albumTransportFocus : nil
        #else
        let focus: NativePlayerView.AlbumTransport.FocusRequest? = nil
        #endif
        return .init(focus: focus, isPending: isSteppingAlbum) { direction, player in
            stepAlbum(direction, player: player, playbackID: playbackID)
        }
        #else
        nil
        #endif
    }

    #if os(iOS) || os(tvOS)
    private func stepAlbum(_ direction: PlaybackQueue.AdjacentDirection, player: NativePlayerSession, playbackID: UUID) {
        func isCurrent() -> Bool {
            authorizesAlbumTransport() && queue.playbackID == playbackID && !queue.didFinishCurrent
                && albumBrowsing?.scope.player === player && !playbackStopUnconfirmed
        }
        func offersTransport() -> Bool {
            #if os(tvOS)
            player.offersTVAlbumTransport
            #else
            player.offersChapterlessAlbumTransport
            #endif
        }
        guard isCurrent(), albumBrowsing?.isMinimized == false, offersTransport(),
              episodeTransition == nil, nextUpTransition == nil, albumRepeatTransition == nil, albumBrowsing?.scope.command == nil,
              !showsQueue, !showsEpisodes, !queueSelectionStopRejected, let duration = player.navigationDuration else { return }
        #if os(iOS)
        guard !player.player.isExternalPlaybackActive else { return }
        #endif

        func seek(to destination: Double) {
            Task {
                guard isCurrent(), offersTransport() else { return }
                await player.seekFromNavigation(to: destination)
            }
        }

        let position = player.navigationPosition
        #if os(tvOS)
        let chapter = direction == .previous
            ? player.navigation.previousChapter(at: position)
            : player.navigation.nextChapter(after: position)
        if let chapter {
            seek(to: chapter.start)
            return
        }
        #endif

        let mode = albumRepeatMode
        switch queue.albumManualStep(direction, mode: mode, elapsed: position) {
        case .restart, .finish:
            seek(to: direction == .previous ? 0 : duration)
        case .occurrence(let occurrence):
            guard player.canConfirmJellyfinStopForQueueSelection else { return }
            confirmQueueSelection(playbackID: playbackID, retire: {
                #if os(tvOS)
                if player.usesExactTVAlbumEncoder { return await player.retireTVAlbumEncoder() }
                if !albumRadioTrackIDs.isEmpty {
                    return await player.confirmJellyfinStopForAlbumRadioSelection() ? .stopped : .stopRejected
                }
                #endif
                return await player.confirmJellyfinStopForQueueSelection() ? .stopped : .stopRejected
            }, stillEligible: { isCurrent() && albumRepeatMode == mode }, onRejected: {
                #if os(tvOS)
                albumTransportFocus = .init(playbackID: playbackID, direction: direction)
                #endif
            }) {
                guard queue.playAlbumOccurrence(occurrence) else { return false }
                #if os(tvOS)
                albumTransportFocus = .init(playbackID: queue.playbackID, direction: direction)
                #endif
                return true
            }
        }
    }

    private func authorizesAlbumTransport() -> Bool {
        guard let browsing = albumBrowsing, browsing.allowsAlbumTransport() else { return false }
        return authorizesRetainedMusicQueue(browsing)
    }

    private func authorizesMusicRepeat() -> Bool {
        if authorizesAlbumTransport() { return true }
        guard let browsing = albumBrowsing, browsing.allowsPrivateMusicPlaylistRepeat() else { return false }
        return authorizesRetainedMusicQueue(browsing)
    }

    private func authorizesRetainedMusicQueue(_ browsing: AlbumBrowsingPlaybackActions) -> Bool {
        guard browsing.authorizes(), finishedLoadingQueue, !isClosing, authorizesAutomation() else { return false }
        let owner = browsing.scope.owner
        return owner.kind == .jellyfin && (queue.preceding + [queue.current] + queue.upcoming).allSatisfy {
            $0.matchesServerSession(owner) && $0.isAudio && !$0.isAudiobook && !$0.isLive && $0.localURL == nil
        }
    }

    #endif

    #if os(iOS) || os(tvOS)
    #if os(tvOS)
    private var activeTVAlbumEncoder: NativePlayerSession? {
        guard authorizesAlbumTransport(), albumBrowsing?.scope.playbackID == queue.playbackID,
              let player = albumBrowsing?.scope.player, player.ownsTVAlbumEncoderRetirement else { return nil }
        return player
    }
    #endif

    private func completeAlbumRepeat(playbackID: UUID, stopReport: PlaybackFinishReport?) -> Bool {
        let mode = albumRepeatMode
        let target = queue.albumRepeatOccurrence(mode)
        let encoded = awaitsTVAlbumFinishedEncoder
        let ordinaryNext = encoded && mode == .off && autoplay ? queue.nextUp : nil
        guard waitsForAlbumRepeat, let stopReport, encoded || target != nil else { return false }
        albumRepeatTransition = Task {
            defer { albumRepeatTransition = nil }
            let accepted = await stopReport.stop.value
            guard !Task.isCancelled, queue.playbackID == playbackID, queue.didFinishCurrent,
                  albumRepeatMode == mode, authorizesMusicRepeat(), queue.albumRepeatOccurrence(mode) == target else { return }
            guard accepted else {
                playbackStopUnconfirmed = true
                return
            }
            #if os(tvOS)
            if encoded { confirmedTVAlbumFinishedEncoder = playbackID }
            #endif
            if let target {
                showsQueue = false
                queue.playAlbumRepeat(mode, matching: target)
            } else if let ordinaryNext, queue.nextUp == ordinaryNext {
                showsQueue = false
                queue.advance(ordinaryNext)
            }
        }
        return true
    }
    #endif

    #if os(iOS) || os(tvOS)
    private var albumRadioLookup: AlbumRadioLookup? {
        guard albumRadioHasQueueEvent, autoplay, scenePhase == .active, albumRepeatMode == .off,
              authorizesAlbumTransport(), !queue.didFinishCurrent, queue.upcoming.count <= 2,
              episodeTransition == nil, nextUpTransition == nil, let albumBrowsing,
              albumBrowsing.makeAlbumRadioPlayback != nil, !albumBrowsing.isMinimized,
              albumBrowsing.scope.playbackID == queue.playbackID, let player = albumBrowsing.scope.player,
              player.hasInstalledChapterlessJellyfinAlbumStream else { return nil }
        return .init(playbackID: queue.playbackID, itemID: queue.current.itemID)
    }

    private func loadAlbumRadio(_ lookup: AlbumRadioLookup) async {
        guard let browsing = albumBrowsing, let makePlayback = browsing.makeAlbumRadioPlayback,
              let server = catalog?.server, server.session == browsing.scope.owner,
              !albumRadioCompletedSeeds.contains(lookup.itemID.lowercased()) else { return }
        func isCurrent() -> Bool {
            albumRadioLookup == lookup && browsing.authorizes() && catalog?.server?.session == server.session
        }
        do {
            let currentIDs = Set((queue.preceding + [queue.current] + queue.upcoming).map { $0.itemID.lowercased() })
            let tracks = try await server.jellyfinAlbumRadioTracks(seedID: lookup.itemID, excluding: currentIDs,
                                                                 whileCurrent: isCurrent)
            guard !Task.isCancelled, isCurrent() else { return }
            albumRadioCompletedSeeds.insert(lookup.itemID.lowercased())
            var existing = Set((queue.preceding + [queue.current] + queue.upcoming).map { $0.itemID.lowercased() })
            let additions = tracks.compactMap { track -> PlaybackRequest? in
                guard let request = makePlayback(track), request.matchesServerSession(server.session),
                      request.itemID == track.id, request.isAudio, !request.isAudiobook, !request.isLive,
                      request.resumeTicks == 0, request.localURL == nil, request.maxStreamingBitrate == nil,
                      existing.insert(request.itemID.lowercased()).inserted else { return nil }
                return request
            }
            albumRadioTrackIDs.formUnion(additions.map { $0.itemID.lowercased() })
            queue.append(additions)
        } catch {
            return
        }
    }

    private func confirmAlbumRadioSelection(to target: PlaybackRequest, stillSelected: @escaping () -> Bool,
                                            select: @escaping () -> Bool) -> Bool {
        guard albumRadioTrackIDs.contains(queue.current.itemID.lowercased())
                || albumRadioTrackIDs.contains(target.itemID.lowercased()) else { return false }
        let playbackID = queue.playbackID
        guard authorizesAlbumTransport(), !playbackStopUnconfirmed, let browsing = albumBrowsing,
              target.matchesServerSession(browsing.scope.owner) else { return true }
        if let finished = finishedStopReport, finished.playbackID == playbackID, queue.didFinishCurrent,
           finished.report.finishedExactJellyfinMusicDirectPlay {
            confirmQueueSelection(playbackID: playbackID, stop: { await finished.report.stop.value }, stillEligible: {
                authorizesAlbumTransport() && stillSelected()
            }, select: select)
        } else if browsing.scope.playbackID == playbackID, let player = browsing.scope.player,
                  player.isExactJellyfinMusicDirectPlay, player.canConfirmJellyfinStopForQueueSelection {
            #if os(tvOS)
            let stop = player.confirmJellyfinStopForAlbumRadioSelection
            #else
            let stop = player.confirmJellyfinStopForQueueSelection
            #endif
            confirmQueueSelection(playbackID: playbackID, stop: stop, stillEligible: {
                authorizesAlbumTransport() && browsing.scope.player === player && stillSelected()
            }, select: select)
        }
        return true
    }

    private func stepToOrFromAlbumRadio(_ direction: PlaybackQueue.AdjacentDirection) -> Bool {
        guard !queue.didFinishCurrent, let next = queue.adjacentOccurrence(direction) else { return false }
        return confirmAlbumRadioSelection(to: next.request, stillSelected: { queue.adjacentOccurrence(direction)?.id == next.id }) {
            queue.playAdjacentOccurrence(direction, matching: next.id)
        }
    }
    #endif

    private var requiresExactTVAlbumRadioStop: Bool {
        #if os(tvOS)
        !albumRadioTrackIDs.isEmpty && authorizesAlbumTransport()
        #else
        false
        #endif
    }

    private var blocksTVAlbumRadioReplay: Bool {
        #if os(tvOS)
        queue.didFinishCurrent && requiresAlbumRadioCompletionStop
        #else
        false
        #endif
    }

    private var requiresAlbumRadioCompletionStop: Bool {
        #if os(iOS) || os(tvOS)
        guard let target = queue.upcoming.first else { return false }
        return albumRadioTrackIDs.contains(queue.current.itemID.lowercased())
            || albumRadioTrackIDs.contains(target.itemID.lowercased())
        #else
        return false
        #endif
    }

    #if os(iOS)
    private var albumSleepPresentationID: UUID? {
        guard let browsing = albumBrowsing, !browsing.isMinimized, authorizesAlbumTransport() else { return nil }
        return browsing.scope.presentationID
    }

    private var albumSleepPausePlaybackID: UUID? {
        guard pendingAlbumSleepPause, albumSleepPresentationID != nil,
              let browsing = albumBrowsing, browsing.scope.playbackID == queue.playbackID,
              browsing.scope.player?.hasInstalledChapterlessJellyfinAlbumStream == true else { return nil }
        return queue.playbackID
    }

    private func selectAlbumSleepOption(_ option: MusicSleepTimer.Option, playbackID: UUID, presentationID: UUID) {
        guard queue.playbackID == playbackID, albumSleepPresentationID == presentationID,
              albumBrowsing?.scope.playbackID == playbackID,
              albumBrowsing?.scope.player?.hasInstalledChapterlessJellyfinAlbumStream == true else { return }
        pendingAlbumSleepPause = false
        albumSleepTimer.select(option, presentationID: presentationID, playbackID: playbackID, now: .now)
    }

    private func expireAlbumSleepTimer(_ arm: MusicSleepTimer.Arm) async {
        guard let deadline = arm.deadline else { return }
        do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
        guard !Task.isCancelled, let presentationID = albumSleepPresentationID,
              albumSleepTimer.expire(arm, presentationID: presentationID, now: .now) else { return }
        if queue.didFinishCurrent {
            holdAlbumAfterSleep(playbackID: queue.playbackID)
        } else {
            pendingAlbumSleepPause = true
        }
    }

    private func pauseAlbumForSleepIfReady(_ playbackID: UUID) {
        guard albumSleepPausePlaybackID == playbackID, let player = albumBrowsing?.scope.player else { return }
        pendingAlbumSleepPause = false
        player.applyRemotePlayback(.pause)
    }

    private func finishAlbumSleepTimer(playbackID: UUID, report: PlaybackFinishReport?) -> Bool {
        guard let presentationID = albumSleepPresentationID, report?.finishedExactJellyfinMusicDirectPlay == true else { return false }
        guard pendingAlbumSleepPause || albumSleepTimer.didFinish(playbackID, presentationID: presentationID, now: .now) else {
            return false
        }
        holdAlbumAfterSleep(playbackID: playbackID)
        return true
    }

    private func holdAlbumAfterSleep(playbackID: UUID) {
        pendingAlbumSleepPause = false
        heldAlbumSleepPlaybackID = playbackID
        nextUpTransition?.task.cancel()
        albumRepeatTransition?.cancel()
    }
    #endif

    private var holdsAlbumAutoplayForSleep: Bool {
        #if os(iOS)
        return heldAlbumSleepPlaybackID == queue.playbackID
        #else
        return false
        #endif
    }

    private func albumSleepControl(for playbackID: UUID) -> Binding<MusicSleepTimer.Option>? {
        #if os(iOS)
        guard let presentationID = albumSleepPresentationID, !queue.didFinishCurrent else { return nil }
        return Binding(get: { albumSleepTimer.arm?.option ?? .off }, set: { option in
            selectAlbumSleepOption(option, playbackID: playbackID, presentationID: presentationID)
        })
        #else
        return nil
        #endif
    }

    private func albumGroupActions(for playbackID: UUID) -> SyncPlayAlbumActions? {
        #if os(iOS) || os(tvOS)
        guard let syncPlayAlbum, syncPlayAlbum.isCurrent(), !queue.didFinishCurrent else { return nil }
        #if os(iOS)
        guard finishedLoadingQueue, syncPlayAlbum.coordinator.group == nil else { return nil }
        #endif
        return SyncPlayAlbumActions(coordinator: syncPlayAlbum.coordinator, isQueueLoaded: finishedLoadingQueue) { operation, player in
            guard finishedLoadingQueue else { throw CancellationError() }
            let requests = queue.preceding + [queue.current] + queue.upcoming
            let album = SyncPlayCoordinator.AlbumQueue(itemIDs: requests.map(\.itemID), index: queue.preceding.count)
            guard requests.allSatisfy({
                !$0.itemID.isEmpty && $0.isAudio && !$0.isAudiobook && !$0.isLive && $0.localURL == nil
                    && $0.matchesServerSession(syncPlayAlbum.server)
            }), player.request.itemID == queue.current.itemID, player.request.matchesServerSession(syncPlayAlbum.server)
            else { throw CancellationError() }

            let isCurrent = {
                guard queue.playbackID == playbackID, !isClosing, !queue.didFinishCurrent,
                      authorizesAutomation(), syncPlayAlbum.isCurrent()
                else { return false }
                return queue.preceding.count == album.index
                    && (queue.preceding + [queue.current] + queue.upcoming).map(\.itemID) == album.itemIDs
            }
            let retire: @MainActor () async -> Bool = { await player.confirmJellyfinStopForQueueSelection() }
            switch operation {
            case .create(let name):
                try await syncPlayAlbum.coordinator.createFromLocalAlbum(name: name, album: album, isCurrent: isCurrent,
                    position: {
                        guard player.isReadyForSyncPlay, player.prompt == nil, !player.isFinished else { return nil }
                        return SyncPlayTime.ticks(player.navigationPosition)
                    }, retireLocalPlayback: retire)
            case .join(let group):
                guard player.isReadyForSyncPlay, player.prompt == nil, !player.isFinished else { throw CancellationError() }
                try await syncPlayAlbum.coordinator.joinFromLocalAlbum(group, isCurrent: isCurrent,
                                                                       retireLocalPlayback: retire)
            }
        }
        #else
        nil
        #endif
    }

    private var downloadedEpisodeNavigationRequest: PlaybackRequest? {
        guard downloadedEpisodeQueue != nil, !kidsModePolicy.enabled, episodeBrowserAccess(), authorizesAutomation()
        else { return nil }
        return queue.downloadedEpisodeNavigationRequest
    }

    @ViewBuilder private var playerSurface: some View {
        let request = currentPlaybackRequest
        let playbackID = queue.playbackID
        let authorizesLiveChannelSelection = {
            queue.playbackID == playbackID && kidsModePolicy.allows(.liveTV) && authorizesAutomation()
        }
        let countdown = countdownPrompt
        let upcomingLookup = upcomingEpisodeScope
        let upcomingCountdown = upcomingCountdownID
        let episodeRequest = downloadedEpisodeNavigationRequest ?? request
        let browseRequest = episodeBrowserProfile.flatMap { PlaybackEpisodeBrowserRequest(playback: episodeRequest, session: $0) }
        let prepareGuideRecording: ((LiveTVItem, Int64) -> LiveTVGuideRecordingPlayback?)? = makeRecordingPlayback.map { make in
            { item, ticks in
                let isAuthorized = { !isClosing && authorizesLiveChannelSelection() }
                guard isAuthorized() else { return nil }
                return .init(request: make(item, ticks), automation: automation, isAuthorized: isAuthorized,
                             onFinish: onFinish, onPosition: onPosition, catalog: catalog)
            }
        }
        NativePlayerView(request: request, onFinish: { stopReport in
            guard authorizesAutomation() else { return }
            if request.cinemaPreroll != nil {
                queue.advanceCinemaPreroll(playbackID: playbackID)
            } else if queue.finish(playbackID: playbackID) {
                finishedStopReport = stopReport.map { (playbackID, $0) }
                stillWatching.recordCompletion(isEpisode: request.isEpisode)
                onFinish(request)
                #if os(iOS)
                if finishAlbumSleepTimer(playbackID: playbackID, report: stopReport) { return }
                #endif
                #if os(iOS) || os(tvOS)
                if completeAlbumRepeat(playbackID: playbackID, stopReport: stopReport) { return }
                #endif
                if episodeTransition != nil { return }
                if dismissingUpcomingEpisode {
                    close()
                } else if let selected = selectedPreview {
                    selectedPreview = nil
                    completeNextUp(selected)
                } else if bypassesVideoPrompt && (!autoplay || queue.nextUp == nil) {
                    close()
                }
            }
        }, onNextUpPreview: { preview in
            guard queue.playbackID == playbackID, authorizesAutomation() else { return }
            nextUpPreview = preview.window == .outside ? nil : (playbackID, preview)
        }, canCarryJellyfinNextUpTracks: {
            guard queue.playbackID == playbackID, let successor = queue.upcoming.first else { return false }
            return jellyfinNextUpTrackScope(for: successor) != nil
        }, canUseDownloadedJellyfinNextUp: {
            guard queue.playbackID == playbackID, let successor = queue.upcoming.first,
                  managesIPhoneJellyfinEpisodeNextUp, jellyfinNextUpTrackScope(for: successor) != nil,
                  restoredNextUpPrimarySubtitle(carrying: nil) == nil, restoredNextUpAudio() == nil else { return false }
            return successor.resumeTicks == 0 && downloadedEpisodeQueue?.hasCopy(successor) == true
        }, authorizesJellyfinSecondaryChoice: {
            guard queue.playbackID == playbackID, !isClosing, !kidsModePolicy.enabled, authorizesAutomation() else { return false }
            #if os(iOS)
            if request.localURL != nil { return request.downloadedJellyfinSecondarySubtitles != nil }
            #endif
            return episodeBrowserProfile.map(request.matchesServerSession) == true
        }, isPresentingNextUp: displayedNextUp != nil || displayedUpcomingEpisode != nil,
           allowsCreditsNextUp: allowsCreditsNextUp, dismissedNextUpPreview: dismissedPreview, onPosition: { ticks in
            guard request.cinemaPreroll == nil, authorizesAutomation() else { return }
            #if os(tvOS)
            guard !request.isLive || queue.playbackID == playbackID else { return }
            #endif
            onPosition(request, ticks)
        }, onReplay: {
            if queue.playbackID == playbackID, !waitsForAlbumRepeat, !blocksTVAlbumRadioReplay, authorizesAutomation() {
                #if os(iOS)
                if holdsAlbumAutoplayForSleep {
                    if let finished = finishedStopReport, finished.playbackID == playbackID {
                        confirmQueueSelection(playbackID: playbackID, stop: { await finished.report.stop.value },
                                              stillEligible: { holdsAlbumAutoplayForSleep }) {
                            queue.restartCurrent()
                            return true
                        }
                    }
                    return
                }
                #endif
                stillWatching.noteActivity()
                queue.restartCurrent()
            }
        }, onActivity: {
            if queue.playbackID == playbackID { stillWatching.noteActivity() }
        }, onClose: close, onDismissPlaybackPrompt: dismissPlaybackPrompt,
           onCreditsSkipped: { markCreditsWatched(for: request, playbackID: playbackID) },
           remoteSignal: transportPlayerID == playbackID ? transportSignal : nil,
           liveTVSession: request.isLive && authorizesLiveChannelSelection() ? liveTVSession : nil,
           authorizesLiveChannelSelection: authorizesLiveChannelSelection,
           onLiveChannelSelected: { next in
               guard authorizesLiveChannelSelection() else { return }
               queue = PlaybackQueue(request: next)
           }, onOpenGuideRecordings: onOpenGuideRecordings.map { open in
               {
                   guard !isClosing, authorizesLiveChannelSelection() else { return }
                   open()
               }
           }, prepareGuideRecording: prepareGuideRecording,
           allowsKeyboardInput: albumBrowsing?.isMinimized != true && !showsQueue && !showsEpisodes
               && episodeTransition == nil && stillWatching.pending == nil,
           hasNextAudioItem: requiresAudiobookStop ? nextAudiobookFile != nil : !queue.upcoming.isEmpty,
           canAdvanceAudiobookFile: audiobookListingIsComplete && nextAudiobookFile != nil
               && !isClosing && authorizesAutomation(),
           canEndAudiobookFile: canEndAudiobookFile,
           isPlaylistQueue: allowRepeats,
           isCollectionQueue: offersNativeQueue,
           requiresCollectionAudioQueueStop: requiresCollectionAudioQueueStop,
           audiobookFileStopRejected: audiobookFileStopRejectedFor == playbackID,
           onShowQueue: !requiresAudiobookStop && episodeTransition == nil && (queue.previous != nil || !queue.upcoming.isEmpty)
               ? { stop in
                   guard queue.playbackID == playbackID, authorizesAutomation() else { return }
                   playlistQueueStop = stop.map { (playbackID, $0) }
                   showsQueue = true
               } : nil,
           tvPlaylistSteps: tvPlaylistSteps(for: request, playbackID: playbackID),
           episodeVideoSteps: episodeVideoSteps(for: request, playbackID: playbackID),
           titleFavorite: titleFavorite(for: request, playbackID: playbackID),
           iPhonePlaybackCast: iPhonePlaybackCast(for: request, playbackID: playbackID),
           tvPlaybackCast: playbackCast(for: request, playbackID: playbackID),
           onShowEpisodes: browseRequest == nil || episodeTransition != nil || !episodeBrowserAccess() ? nil : { transport in
               if let browseRequest, queue.playbackID == playbackID { openEpisodes(browseRequest, stop: transport) }
           },
           onAdvanceAudiobookFile: requiresAudiobookStop
               ? { stop in advanceAudiobookFile(from: playbackID, confirming: stop) } : nil,
           onQueueStep: { action in
            guard !requiresAudiobookStop, queue.playbackID == playbackID, nextUpTransition == nil, episodeTransition == nil,
                  !playbackStopUnconfirmed, !waitsForAlbumRepeat, authorizesAutomation() else { return false }
            #if os(tvOS)
            if let player = activeTVAlbumEncoder {
                stepAlbum(action == .next ? .next : .previous, player: player, playbackID: playbackID)
                return true
            }
            #endif
            if action == .next, let offer = queue.nextUp {
                stillWatching.noteActivity()
                commitNextUp(offer)
                return true
            }
            #if os(iOS) || os(tvOS)
            if stepToOrFromAlbumRadio(action == .next ? .next : .previous) { return true }
            #endif
            let changed = action == .next ? queue.playUpcoming(at: 0) : queue.playPrevious()
            if changed { stillWatching.noteActivity() }
            return changed
        }, episodeTrackSelection: pickedEpisodeTracks?.playbackID == playbackID
            ? pickedEpisodeTracks?.selection : queue.plexNextUpTracks,
           reserveCinemaSkip: {
            guard queue.playbackID == playbackID, queue.current.cinemaPreroll == .skippable else { return false }
            let now = ContinuousClock.now
            guard CinemaSkipWindow.canSkip(after: lastCinemaSkip, now: now) else { return false }
            lastCinemaSkip = now
            return true
        }, syncPlayAlbumActions: albumGroupActions(for: playbackID), albumBrowsing: albumBrowsing, albumBrowsingPlaybackID: playbackID,
           onOpenMusicLyrics: musicLyricsAction(for: request, playbackID: playbackID),
           onAddPlayingAudioToPlaylist: addPlayingAudioToPlaylist,
           albumShuffle: albumShuffleControl(for: playbackID),
           albumRepeat: albumRepeatControl(for: playbackID), albumSleepTimer: albumSleepControl(for: playbackID),
           holdsTrackAfterSleep: holdsAlbumAutoplayForSleep, allowsFinishedTVEncodedAlbumReplay: allowsFinishedTVEncodedAlbumReplay,
           blocksQueueReplay: blocksTVAlbumRadioReplay, requiresExactTVAlbumRadioStop: {
               queue.playbackID == playbackID && requiresExactTVAlbumRadioStop
           }, albumTransport: albumTransport(for: playbackID))
        .id(playbackID)
        .overlay(alignment: .bottomTrailing) {
            if let nextUp = displayedNextUp, let candidate = queue.upcoming.first {
                nextUpCard(nextUp, candidate: candidate)
                    .padding()
            } else if let episode = displayedUpcomingEpisode, let upcomingLookup {
                PlaybackUpcomingEpisodeCard(episode: episode, compact: automation.display == .minimal,
                                            remaining: upcomingCountdown == nil ? nil : upcomingSecondsRemaining,
                                            reminderAccess: upcomingReminder(for: episode, scope: upcomingLookup),
                                            dismiss: dismissUpcomingEpisode)
                    .id(upcomingLookup.playbackID)
                    .padding()
            }
        }
        #if os(iOS)
        .allowsHitTesting(!showsIPhoneStillWatchingPrompt)
        .accessibilityHidden(showsIPhoneStillWatchingPrompt)
        .overlay {
            if showsIPhoneStillWatchingPrompt {
                Color.black.opacity(0.28)
                    .ignoresSafeArea()
                    .accessibilityHidden(true)
            }
        }
        #endif
        .sheet(isPresented: $showsQueue, onDismiss: { playlistQueueStop = nil }) {
            #if os(tvOS)
            if albumBrowsing != nil {
                queueSheet.onExitCommand { showsQueue = false }
            } else {
                queueSheet
            }
            #else
            queueSheet
            #endif
        }
        .sheet(isPresented: $showsEpisodes, onDismiss: finishDismissingEpisodes) {
            if let episodeBrowser {
                PlaybackEpisodeBrowserView(browser: episodeBrowser, onDismiss: { showsEpisodes = false },
                                           onPick: switchEpisode)
            }
        }
        .alert("Playback Unavailable", isPresented: $playbackStopUnconfirmed) {
            Button("Close Player", role: .cancel, action: close)
        } message: {
            if requiresAudiobookStop {
                Text("Jellyfin couldn’t confirm that the previous audiobook file stopped.")
            } else if awaitsTVAlbumFinishedEncoder {
                Text("Jellyfin couldn’t confirm that the previous track’s encoder closed.")
            } else if requiresCollectionCompletionStop || waitsForAlbumRepeat || requiresAlbumRadioCompletionStop
                        || holdsAlbumAutoplayForSleep {
                Text("Jellyfin couldn’t confirm that the current title stopped.")
            } else if requiresJellyfinEpisodeStop {
                Text("Jellyfin couldn’t confirm that the previous episode stopped.")
            } else {
                Text("Plex couldn’t confirm that the previous episode stopped.")
            }
        }
        .alert("Playback Unavailable", isPresented: $queueSelectionStopRejected) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Jellyfin couldn’t confirm that the current title stopped.")
        }
        .alert("Still Watching?", isPresented: Binding(get: {
            stillWatching.pending != nil && !managesIPhoneJellyfinEpisodeNextUp
        }, set: { _ in })) {
            Button("Continue") { resolveStillWatching(continueWatching: true) }
            Button("Stop", role: .cancel) { resolveStillWatching(continueWatching: false) }
        }
        #if os(iOS)
        .sheet(isPresented: Binding(get: {
            showsIPhoneStillWatchingPrompt && stillWatchingSheetAnswer == nil
        }, set: { presented in
            if !presented, stillWatchingSheetAnswer == nil { stillWatchingSheetAnswer = false }
        }), onDismiss: {
            resolveStillWatching(continueWatching: stillWatchingSheetAnswer == true)
            stillWatchingSheetAnswer = nil
        }) {
            IPhoneStillWatchingSheet { shouldContinue in
                if stillWatchingSheetAnswer == nil { stillWatchingSheetAnswer = shouldContinue }
            }
        }
        #endif
        #if os(tvOS)
        .onExitCommand {
            if albumBrowsing != nil, showsQueue {
                showsQueue = false
                return
            }
            if !dismissPlaybackPrompt(), albumBrowsing?.minimizeAppleTV() != true { close() }
        }
        #endif
        .preferredColorScheme(albumBrowsing == nil ? .dark : nil)
        .task {
            guard !hasReplacedEpisodeQueue, authorizesAutomation() else { return }
            let loaded = await loadUpcoming()
            guard !Task.isCancelled, !hasReplacedEpisodeQueue, authorizesAutomation() else { return }
            queue.append(loaded.requests, allowRepeats: allowRepeats)
            audiobookListingIsComplete = loaded.audiobookListingIsComplete
            finishedLoadingQueue = true
        }
        #if os(iOS)
        .task(id: iPhoneEpisodeFavoriteLookup) { await loadIPhoneEpisodeFavorite() }
        #endif
        #if os(tvOS)
        .task(id: albumTrackFavoriteScope) {
            if let scope = albumTrackFavoriteScope { await loadAlbumTrackFavorite(scope) }
        }
        .task(id: episodeCastLookup) {
            guard let playbackID = episodeCastLookup, resolvedEpisodeCast?.playbackID != playbackID,
                  let server = catalog?.server,
                  let episode = PlaybackEpisodeBrowserRequest(playback: request, session: server.session) else { return }
            let people = await JellyfinEpisodeCast.load(for: episode, episodePeople: request.castPeople, using: server) {
                isCurrentCast(request, playbackID: playbackID)
            }
            guard !Task.isCancelled, isCurrentCast(request, playbackID: playbackID), let people else { return }
            resolvedEpisodeCast = (playbackID, people)
        }
        #endif
        .task(id: upcomingLookup) {
            upcomingEpisode = nil
            guard let upcomingLookup, let browseRequest, let lookup = PlaybackUpcomingEpisodeLookup(episode: browseRequest),
                  let episode = try? await lookup.load(allowsSonarr: upcomingLookup.allowsSonarr,
                                                       isCurrent: { upcomingEpisodeScope == upcomingLookup }),
                  !Task.isCancelled, upcomingEpisodeScope == upcomingLookup else { return }
            upcomingEpisode = (upcomingLookup, episode)
        }
        .task(id: upcomingCountdown) {
            guard let upcomingCountdown else {
                upcomingSecondsRemaining = nil
                return
            }
            do {
                try await automation.timeout.countDown { upcomingSecondsRemaining = $0 }
                guard upcomingCountdownID == upcomingCountdown else { return }
                close()
            } catch {}
        }
        .task(id: countdown) {
            guard let countdown else {
                nextUpDeadline = nil
                secondsRemaining = 0
                return
            }
            if countdown.timeout == .off {
                commitNextUp(countdown.offer)
            } else {
                await runCountdown(countdown)
            }
        }
        .onChange(of: remoteSignal) { _, signal in
            guard let signal, episodeTransition == nil, nextUpTransition == nil,
                  !waitsForAlbumRepeat, authorizesAutomation() else { return }
            stillWatching.noteActivity()
            #if os(tvOS)
            if let player = activeTVAlbumEncoder {
                switch signal.command {
                case .next, .previous:
                    stepAlbum(signal.command == .next ? .next : .previous, player: player, playbackID: queue.playbackID)
                    return
                default: break
                }
            }
            #endif
            switch signal.command {
            case .next:
                if let offer = queue.nextUp { commitNextUp(offer) }
                else if !requiresAudiobookStop {
                    #if os(iOS)
                    if stepToOrFromAlbumRadio(.next) { return }
                    #endif
                    queue.playUpcoming(at: 0)
                }
            case .previous:
                if !requiresAudiobookStop {
                    #if os(iOS)
                    if stepToOrFromAlbumRadio(.previous) { return }
                    #endif
                    queue.playPrevious()
                }
            default:
                transportPlayerID = queue.playbackID
                transportSignal = signal
            }
        }
        .onChange(of: authorizesAutomation()) { _, authorized in
            guard !authorized else { return }
            nextUpTransition?.task.cancel()
            episodeTransition?.cancel()
            selectedPreview = nil
            close()
        }
        .onChange(of: queue.nextUp) { _, current in
            guard let pending = nextUpTransition, pending.offer != current else { return }
            pending.task.cancel()
            nextUpTransition = nil
        }
        .onChange(of: queue.playbackID) { previous, current in
            if authorizesAutomation() { onActiveRequest?(queue.current) }
            titleFavoriteUpdates[previous]?.isCurrent = false
            if episodeSeriesStartup?.playbackID != current { episodeSeriesStartup = nil }
            #if os(iOS) || os(tvOS)
            if hlsEpisodeStepStartup?.playbackID != current { hlsEpisodeStepStartup = nil }
            #endif
            if finishedStopReport?.playbackID != current { finishedStopReport = nil }
            if nextUpPreview?.playbackID != current { nextUpPreview = nil }
            dismissedPreview = false
            dismissingUpcomingEpisode = false
            selectedPreview = nil
            attemptedTimedNextUp = nil
            secondsRemaining = 0
            if showsEpisodes {
                showsEpisodes = false
                finishDismissingEpisodes()
            }
        }
        .onDisappear {
            invalidateTitleFavoriteUpdates()
            episodeTransition?.cancel()
            nextUpTransition?.task.cancel()
            #if os(iOS) || os(tvOS)
            albumRepeatTransition?.cancel()
            #endif
            episodeBrowser?.close()
        }
    }

    private func openEpisodes(_ request: PlaybackEpisodeBrowserRequest, stop: PlaybackEpisodeStop) {
        guard episodeBrowserAccess(), episodeTransition == nil, nextUpTransition == nil,
              !playbackStopUnconfirmed, !isClosing else { return }
        let browser = episodeBrowser.flatMap { $0.isFor(request) ? $0 : nil }
            ?? PlaybackEpisodeBrowser(request: request, policy: kidsModePolicy, isCurrent: episodeBrowserAccess)
        episodeBrowser = browser
        episodeStop = stop
        browser.open(request, policy: kidsModePolicy)
        showsEpisodes = true
    }

    private func finishDismissingEpisodes() {
        #if os(tvOS)
        episodeSheetDismissal?.finish()
        episodeSheetDismissal = nil
        #endif
        episodeBrowser?.close()
        episodeStop = nil
    }

    private var restoresJellyfinPrimarySubtitleForManualEpisodes: Bool {
        #if os(tvOS)
        true
        #elseif os(iOS)
        UIDevice.current.userInterfaceIdiom == .phone
        #else
        false
        #endif
    }

    private func switchEpisode(_ choice: PlaybackEpisodeSelection) {
        guard episodeBrowserAccess(), episodeTransition == nil, nextUpTransition == nil, !isClosing,
              let stop = episodeStop, let browser = episodeBrowser?.request,
              let makeEpisodePlayback, choice.episodes.indices.contains(choice.index) else { return }
        let current = queue.playbackID
        var requests = choice.episodes.map(makeEpisodePlayback)
        requests[choice.index].resumeTicks = max(0, choice.episodes[choice.index].userData?.positionTicks ?? 0)
        let picked = requests[choice.index]
        let localPredecessor = downloadedEpisodeNavigationRequest
        let previous = localPredecessor ?? queue.current
        guard picked.id != previous.id else { return }
        let directHandoff = browser.directPlexEpisodeHandoff(from: previous, to: picked)
        let carriesTracks = browser.permitsTrackCarry(to: picked)
        let sameJellyfinSeries = restoresJellyfinPrimarySubtitleForManualEpisodes && !kidsModePolicy.enabled
            && authorizesAutomation() && carriesTracks
            && JellyfinSeriesPrimarySubtitleChoices.episodeScope(from: previous, to: picked, viewer: browser.profile) != nil
        let confirmsJellyfinStop = sameJellyfinSeries && localPredecessor == nil
        let requirement: PlaybackEpisodeStop.Requirement
        if confirmsJellyfinStop {
            requirement = .confirmedJellyfin
        } else if let directHandoff {
            requirement = .plexOriginal(directHandoff.previous)
        } else {
            requirement = .ordinary
        }
        #if os(tvOS)
        let sheetDismissal: AsyncStream<Void>?
        if confirmsJellyfinStop, showsEpisodes {
            let (stream, continuation) = AsyncStream<Void>.makeStream()
            episodeSheetDismissal = continuation
            sheetDismissal = stream
        } else {
            sheetDismissal = nil
        }
        #endif
        showsEpisodes = false
        episodeBrowser?.close()
        episodeTransition = Task {
            defer { episodeTransition = nil }
            #if os(tvOS)
            // Let SwiftUI finish dismissing Episodes while the current AVKit view still owns playback.
            if let sheetDismissal {
                var dismissal = sheetDismissal.makeAsyncIterator()
                _ = await dismissal.next()
            }
            #endif
            guard !Task.isCancelled, !isClosing, episodeBrowserAccess(), queue.playbackID == current else { return }
            #if os(iOS)
            let allowsDownloadedOriginal = confirmsJellyfinStop && stop.allowsDownloadedOriginal()
            #endif
            let result = await stop.perform(requirement)
            guard !Task.isCancelled, !isClosing, episodeBrowserAccess(), queue.playbackID == current,
                  !confirmsJellyfinStop || authorizesAutomation() else { return }
            switch result {
            case .ordinary(var tracks), .jellyfinHLSAudio(_, _, var tracks), .jellyfinDirectEpisodeText(_, _, var tracks):
                var restoresSeriesTracks = sameJellyfinSeries
                #if os(iOS)
                var directStartup: JellyfinEpisodeStepStartup?
                if confirmsJellyfinStop, case .jellyfinDirectEpisodeText(let selection, let subtitle, _) = result {
                    directStartup = await JellyfinEpisodeStepStartup.approve(
                        selection, from: previous, to: picked, viewer: browser.profile, externalText: subtitle
                    )
                    guard !Task.isCancelled, !isClosing, episodeBrowserAccess(), queue.playbackID == current,
                          authorizesAutomation(), !kidsModePolicy.enabled else { return }
                }
                #endif
                #if os(iOS) || os(tvOS)
                if confirmsJellyfinStop, picked.trackSelection?.isExplicit != true,
                   case .jellyfinHLSAudio(let audio, let sidecar, _) = result,
                   let selection = JellyfinSeriesAudioChoices.hlsEpisodeSelection(
                       audio, episode: choice.episodes[choice.index], sourceID: picked.mediaSourceID, externalSubRip: sidecar
                   ) {
                    requests[choice.index].mediaSourceID = selection.sourceID
                    requests[choice.index].trackSelection = selection
                    restoresSeriesTracks = false
                    tracks = PlaybackEpisodeTrackSelection()
                }
                #endif
                if restoresSeriesTracks, case .jellyfinEmbeddedPGS(let subtitle) = tracks.subtitle {
                    let selection = JellyfinSeriesPrimarySubtitleChoices.embeddedPGSEpisodeSelection(
                        subtitle: subtitle, audio: tracks.audio, episode: choice.episodes[choice.index],
                        sourceID: picked.mediaSourceID
                    )
                    if let selection {
                        requests[choice.index].mediaSourceID = selection.sourceID
                        requests[choice.index].trackSelection = selection
                    }
                    restoresSeriesTracks = false
                    tracks = PlaybackEpisodeTrackSelection()
                }
                #if os(iOS)
                if case .ordinary = result, sameJellyfinSeries, tracks.isEmpty,
                   allowsDownloadedOriginal || localPredecessor != nil, let downloadedEpisodeQueue,
                   restoredEpisodePrimarySubtitle(from: previous, to: picked, viewer: browser.profile, carrying: nil) == nil,
                   restoredEpisodeAudio(from: previous, to: picked, viewer: browser.profile) == nil {
                    let original = await downloadedEpisodeQueue.prepare(picked)
                    guard !Task.isCancelled, !isClosing, episodeBrowserAccess(), queue.playbackID == current,
                          authorizesAutomation(), !kidsModePolicy.enabled else { return }
                    if let original {
                        guard queue.replaceSeason(with: requests, startingAt: choice.index) else { return }
                        queue.useDownloadedEpisode(original)
                        episodeSeriesStartup = nil
                        pickedEpisodeTracks = nil
                        hasReplacedEpisodeQueue = true
                        stillWatching.noteActivity()
                        return
                    }
                }
                #endif
                guard queue.replaceSeason(with: requests, startingAt: choice.index) else { return }
                #if os(iOS)
                if let directStartup {
                    episodeSeriesStartup = (queue.playbackID, directStartup.primarySubtitle, directStartup.audio)
                    pickedEpisodeTracks = nil
                    hasReplacedEpisodeQueue = true
                    stillWatching.noteActivity()
                    return
                }
                #endif
                if restoresSeriesTracks {
                    let subtitle = restoredEpisodePrimarySubtitle(
                        from: previous, to: picked, viewer: browser.profile, carrying: tracks.subtitle
                    )
                    let audio = tracks.audio == nil
                        ? restoredEpisodeAudio(from: previous, to: picked, viewer: browser.profile) : nil
                    episodeSeriesStartup = subtitle == nil && audio == nil ? nil : (queue.playbackID, subtitle, audio)
                    tracks.subtitle = nil
                } else if confirmsJellyfinStop {
                    episodeSeriesStartup = nil
                }
                pickedEpisodeTracks = carriesTracks && !tracks.isEmpty ? (queue.playbackID, tracks) : nil
            case .capped(let bitrate, let tracks):
                let file = browser.cappedPlexFile(for: picked, previousBitrate: bitrate)
                let split = browser.cappedPlexSplitEpisode(for: picked, previousBitrate: bitrate)
                guard queue.replaceSeason(with: requests, startingAt: choice.index, requiringCappedPlexFile: file,
                                          requiringCappedPlexSplit: split, carryingPlexTracks: tracks) else { return }
                pickedEpisodeTracks = nil
            case .cappedSplit(let bitrate):
                let split = browser.cappedPlexSplitEpisode(for: picked, previousBitrate: bitrate)
                let file = browser.cappedPlexFile(for: picked, previousBitrate: bitrate)
                guard queue.replaceSeason(with: requests, startingAt: choice.index, requiringCappedPlexFile: file,
                                          requiringCappedPlexSplit: split) else { return }
                pickedEpisodeTracks = nil
            case .directOriginal(let primarySubtitleOff):
                guard let directHandoff, queue.replaceSeason(with: requests, startingAt: choice.index,
                                                              requiringDirectPlexOriginal: directHandoff.selected) else { return }
                if primarySubtitleOff, case .file = directHandoff.previous, case .split = directHandoff.selected {
                    pickedEpisodeTracks = (queue.playbackID, PlaybackEpisodeTrackSelection(subtitle: .off))
                } else {
                    pickedEpisodeTracks = nil
                }
            case .unconfirmedJellyfinStop:
                queueSelectionStopRejected = true
                return
            case .unconfirmedJellyfinEncoderRelease:
                // The retired player presents its close action with the cleanup error.
                return
            case .unconfirmedPlexStop:
                playbackStopUnconfirmed = true
                return
            }
            hasReplacedEpisodeQueue = true
            stillWatching.noteActivity()
        }
    }

    private var upcomingEpisodeScope: UpcomingEpisodeScope? {
        guard finishedLoadingQueue || hasReplacedEpisodeQueue, !isClosing, !dismissingUpcomingEpisode,
              automation.showsUpcomingEpisode, automation.display != .disabled, !kidsModePolicy.enabled,
              authorizesAutomation(), episodeBrowserAccess(), episodeTransition == nil,
              let profile = episodeBrowserProfile, PlaybackUpcomingEpisodeLookup.supports(profile.kind),
              queue.current.isEpisode, queue.current.episodeContext != nil,
              queue.upcoming.first.map({ $0.id == queue.current.id }) != false else { return nil }
        let allowsSonarr = !SeerrAccountState.shared.blocks(SeerrAccountScope(session: profile, companion: nil))
        return UpcomingEpisodeScope(playbackID: queue.playbackID, profile: profile, allowsSonarr: allowsSonarr)
    }

    private var displayedUpcomingEpisode: PlaybackUpcomingEpisode? {
        guard let upcomingEpisode, upcomingEpisodeScope == upcomingEpisode.scope,
              upcomingEpisode.episode.isUpcoming(), !showsQueue, !showsEpisodes, stillWatching.pending == nil else { return nil }
        if queue.didFinishCurrent { return upcomingEpisode.episode }
        guard let preview = nextUpPreview, preview.playbackID == upcomingEpisode.scope.playbackID,
              automation.display.includes(preview.presentation.window) else { return nil }
        return upcomingEpisode.episode
    }

    private func upcomingReminder(for episode: PlaybackUpcomingEpisode, scope: UpcomingEpisodeScope)
        -> PlaybackUpcomingEpisodeCard.ReminderAccess? {
        #if os(iOS)
        guard let entry = episode.reminder, let key = entry.reminderKey, allowsUpcomingReminder(for: scope) else { return nil }
        let client = ReleaseCalendarClient(server: MediaServer(session: scope.profile))
        return .init(entry: entry, client: client, isCurrent: {
            upcomingEpisodeScope == scope && allowsUpcomingReminder(for: scope)
                && displayedUpcomingEpisode?.reminder?.reminderKey == key
        })
        #else
        return nil
        #endif
    }

    private func allowsUpcomingReminder(for scope: UpcomingEpisodeScope) -> Bool {
        kidsModePolicy.allows(.calendar)
            && ReleaseCalendarPreferences(data: calendarPreferenceData).options(accountID: scope.profile.accountID).offersReminders
    }

    private var upcomingCountdownID: UUID? {
        guard queue.didFinishCurrent, displayAllowsUpcomingCountdown else { return nil }
        return queue.playbackID
    }

    private var displayAllowsUpcomingCountdown: Bool {
        scenePhase == .active && automation.timeout != .off && displayedUpcomingEpisode != nil
    }

    private func dismissUpcomingEpisode() {
        guard displayedUpcomingEpisode != nil else { return }
        dismissingUpcomingEpisode = true
        if queue.didFinishCurrent || nextUpPreview?.presentation.finish(automation.display) != true { close() }
    }

    private var bypassesVideoPrompt: Bool {
        !queue.current.isAudio && (automation.display == .disabled || dismissedPreview)
    }

    private var showsTimedNextUp: Bool {
        !queue.current.isAudio && !bypassesVideoPrompt && automation.timeout != .off
    }

    private func markCreditsWatched(for request: PlaybackRequest, playbackID: UUID) {
        #if os(iOS)
        guard UIDevice.current.userInterfaceIdiom == .phone else { return }
        #endif
        guard queue.playbackID == playbackID, creditsWatchedPlaybackID != playbackID, !isClosing,
              authorizesAutomation(), kidsModePolicy.allows(.markWatched), request.serverKind == .jellyfin,
              request.supportsTimedNextUpPreview, request.activeRecording == nil, !request.itemID.isEmpty,
              let catalog, let server = catalog.server, request.matchesServerSession(server.session) else { return }
        let itemID = request.itemID
        guard let mutation = try? server.request(for: .played(itemID, enabled: true)) else { return }
        creditsWatchedPlaybackID = playbackID
        Task {
            guard queue.playbackID == playbackID, !isClosing, authorizesAutomation() else { return }
            guard (try? await server.send(mutation)) != nil, queue.playbackID == playbackID,
                  !isClosing, authorizesAutomation() else { return }
            catalog.updateLocalProgress(itemID: itemID, ticks: 0, finished: true)
        }
    }

    private var allowsCreditsNextUp: Bool {
        #if os(iOS)
        guard managesIPhoneJellyfinEpisodeNextUp else { return false }
        #endif
        let current = queue.current
        guard replacesCreditsWithNextUp, current.isEpisode, !bypassesVideoPrompt,
              !isClosing, stillWatching.pending == nil, !showsQueue, !showsEpisodes,
              authorizesAutomation(), queue.nextUpPreview != nil, queue.startsNextUpCountdownInPreview(),
              let next = queue.upcoming.first, next.isEpisode, next.itemID != current.itemID else { return false }
        return current.deviceID == next.deviceID && current.accessToken == next.accessToken
            && current.authorization == next.authorization
    }

    private var displayedNextUp: PlaybackQueue.NextUp? {
        guard authorizesAutomation(), stillWatching.pending == nil, !bypassesVideoPrompt,
              !showsQueue, !showsEpisodes else { return nil }
        if queue.current.isAudio { return autoplay ? nil : queue.nextUp }
        guard let offer = queue.nextUpPreview else { return nil }
        if queue.nextUp == offer { return offer }
        guard let preview = nextUpPreview, preview.playbackID == offer.playbackID,
              automation.display.includes(preview.presentation.window),
              hasRequiredPlexNextUpSource else { return nil }
        return offer
    }

    private var activePlexNextUpFile: PlexDirectEpisodeFile? {
        if queue.didFinishCurrent, queue.mixedPlexNextUpTarget != nil {
            guard finishedStopReport?.playbackID == queue.playbackID else { return nil }
            return finishedStopReport?.report.plexFile
        }
        guard let preview = nextUpPreview, preview.playbackID == queue.playbackID else { return nil }
        return preview.presentation.plexDirectFile
    }

    private var activePlexSplitNextUpChild: PlexSplitNextUpChild? {
        if queue.didFinishCurrent {
            guard finishedStopReport?.playbackID == queue.playbackID else { return nil }
            return finishedStopReport?.report.plexSplitChild
        }
        guard nextUpPreview?.playbackID == queue.playbackID else { return nil }
        return nextUpPreview?.presentation.plexSplitChild
    }

    private var hasRequiredPlexNextUpSource: Bool {
        queue.hasRequiredPlexNextUpSource(file: activePlexNextUpFile, child: activePlexSplitNextUpChild)
    }

    private var countdownPrompt: PlaybackNextUpCountdown? {
        guard authorizesAutomation(), !showsQueue, !showsEpisodes, episodeTransition == nil, nextUpTransition == nil,
              !isClosing, !playbackStopUnconfirmed, !waitsForAlbumRepeat, !holdsAlbumAutoplayForSleep,
              stillWatching.pending == nil else { return nil }
        if let attemptedTimedNextUp, queue.nextUp == attemptedTimedNextUp { return nil }
        if let offer = queue.nextUp, autoplay,
           queue.current.isAudio || bypassesVideoPrompt || queue.nextUpPreview == nil {
            guard (!queue.requiresSplitNextUpProof && queue.mixedPlexNextUpTarget == nil)
                    || queue.startsNextUpCountdownInPreview(verifiedPlexFile: activePlexNextUpFile,
                                                            verifiedPlexSplitChild: activePlexSplitNextUpChild) else { return nil }
            return PlaybackNextUpCountdown(offer: offer, timeout: .off, autoplay: true)
        }
        guard showsTimedNextUp, scenePhase == .active else { return nil }
        return queue.timedNextUp(preview: displayedNextUp, timeout: automation.timeout, autoplay: autoplay,
                                 verifiedPlexFile: activePlexNextUpFile, verifiedPlexSplitChild: activePlexSplitNextUpChild)
    }

    private var queueSheet: some View {
        NavigationStack {
            List {
                Section("Now Playing") {
                    Label(queue.current.title, systemImage: "play.fill")
                    if let previous = queue.previous {
                        Button("Previous: \(previous.title)", systemImage: "backward.end") {
                            selectQueueEntry(to: previous, stillSelected: { queue.previous?.id == previous.id }) {
                                queue.playPrevious()
                            }
                        }
                        .disabled(waitsForAlbumRepeat || isSteppingAlbum)
                    }
                }
                Section("Up Next") {
                    if queue.upcoming.isEmpty {
                        Text("No upcoming titles").foregroundStyle(.secondary)
                    }
                    ForEach(Array(queue.upcoming.enumerated()), id: \.offset) { offset, entry in
                        Button(entry.title) {
                            if !waitsForAlbumRepeat, playlistQueueStop == nil, offset == 0, let offer = queue.nextUp {
                                stillWatching.noteActivity()
                                showsQueue = false
                                commitNextUp(offer)
                            } else {
                                selectQueueEntry(to: entry, stillSelected: {
                                    queue.upcoming.indices.contains(offset) && queue.upcoming[offset].id == entry.id
                                }) { queue.playUpcoming(at: offset) }
                            }
                        }
                        .disabled(nextUpTransition != nil || waitsForAlbumRepeat || isSteppingAlbum)
                        .accessibilityIdentifier("playback.queue.item.\(entry.itemID)")
                    }
                    #if os(iOS)
                    .onDelete { queue.removeUpcoming(at: $0) }
                    .onMove { queue.moveUpcoming(from: $0, to: $1) }
                    #endif
                }
            }
            .navigationTitle("Playback Queue")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { showsQueue = false }
                }
                #if os(iOS)
                if !queue.upcoming.isEmpty {
                    ToolbarItem(placement: .primaryAction) { EditButton() }
                }
                #endif
            }
        }
    }

    private var canEndAudiobookFile: Bool {
        requiresAudiobookStop && audiobookListingIsComplete && queue.upcoming.isEmpty
            && !queue.didFinishCurrent && !isClosing && authorizesAutomation()
    }

    private var requiresCollectionAudioQueueStop: Bool {
        guard offersNativeQueue, queue.current.isAudio else { return false }
        return queue.previous?.isAudio == false || queue.upcoming.contains { !$0.isAudio }
    }

    private var requiresCollectionCompletionStop: Bool {
        #if os(tvOS)
        let current = queue.current
        guard offersNativeQueue, current.serverKind == .jellyfin, current.serverURL != nil, current.localURL == nil,
              current.isAudio, !current.isAudiobook, let next = queue.upcoming.first else { return false }
        return !next.isAudio && !next.isLive
        #else
        return false
        #endif
    }

    private var nextAudiobookFile: PlaybackRequest? {
        guard requiresAudiobookStop, !queue.didFinishCurrent, let next = queue.upcoming.first,
              next.isAudiobook, next.serverKind == .jellyfin, next.accountID == queue.current.accountID,
              next.serverURL == queue.current.serverURL else { return nil }
        return next
    }

    private func advanceAudiobookFile(from playbackID: UUID, confirming stop: @escaping NativePlayerView.QueueSelectionStop) {
        guard let next = nextAudiobookFile, episodeTransition == nil, nextUpTransition == nil,
              !playbackStopUnconfirmed else { return }
        let isCurrent = {
            !isClosing && queue.playbackID == playbackID && authorizesAutomation() && nextAudiobookFile?.id == next.id
        }
        guard isCurrent() else { return }
        audiobookFileStopRejectedFor = nil
        episodeTransition = Task {
            defer { episodeTransition = nil }
            guard !Task.isCancelled, isCurrent() else { return }
            let confirmation = Task {
                guard !Task.isCancelled, isCurrent() else { return false }
                return await stop()
            }
            let accepted = await withTaskCancellationHandler {
                await PlaybackAutomationSelection.permitsTransition(
                    after: confirmation, requiresSuccessfulStop: true, ifCurrent: isCurrent
                )
            } onCancel: {
                confirmation.cancel()
            }
            guard !Task.isCancelled, isCurrent() else { return }
            guard accepted else {
                audiobookFileStopRejectedFor = playbackID
                return
            }
            if queue.playUpcoming(at: 0) { stillWatching.noteActivity() }
        }
    }

    private func episodeVideoSteps(for request: PlaybackRequest, playbackID: UUID) -> NativePlayerView.EpisodeVideoSteps? {
        #if os(iOS) || os(tvOS)
        #if os(iOS)
        guard UIDevice.current.userInterfaceIdiom == .phone else { return nil }
        #endif
        let downloadedRequest = downloadedEpisodeNavigationRequest
        let episodeRequest = downloadedRequest ?? request
        guard !allowRepeats, !offersNativeQueue,
              !kidsModePolicy.enabled, episodeRequest.isEpisode, episodeRequest.supportsTimedNextUpPreview,
              episodeRequest.serverKind == .jellyfin, episodeRequest.episodeContext != nil, let viewer = episodeBrowserProfile,
              episodeRequest.matchesServerSession(viewer),
              episodeRequest.mediaSourceID == nil || episodeRequest.mediaSourceID == episodeRequest.itemID
        else { return nil }

        func isCurrent() -> Bool {
            queue.playbackID == playbackID && !queue.didFinishCurrent && !isClosing && !playbackStopUnconfirmed
                && !showsEpisodes && !showsQueue && stillWatching.pending == nil
                && episodeBrowserAccess() && authorizesAutomation()
        }
        guard isCurrent() else { return nil }

        func select(_ direction: PlaybackQueue.AdjacentDirection) -> NativePlayerView.EpisodeStep? {
            guard let target = queue.adjacentOccurrence(direction),
                  target.request.mediaSourceID == nil || target.request.mediaSourceID == target.request.itemID,
                  JellyfinSeriesPrimarySubtitleChoices.episodeScope(from: episodeRequest, to: target.request, viewer: viewer) != nil
            else { return nil }
            return { intent, allowsDownloadedOriginal, retire in
                func stillEligible() -> Bool {
                    isCurrent() && queue.adjacentOccurrence(direction)?.id == target.id
                }
                confirmQueueSelection(playbackID: playbackID, retire: retire, stillEligible: stillEligible) {
                    func advance() -> Bool {
                        !Task.isCancelled && stillEligible() && queue.playAdjacentOccurrence(direction, matching: target.id)
                    }
                    switch intent {
                    case .direct(let selection, let externalText):
                        let startup = await JellyfinEpisodeStepStartup.approve(
                            selection, from: episodeRequest, to: target.request, viewer: viewer, externalText: externalText
                        )
                        #if os(iOS)
                        if allowsDownloadedOriginal || downloadedRequest != nil, let downloadedEpisodeQueue,
                           selection.isEmpty, externalText == nil, !Task.isCancelled, stillEligible() {
                            var next = target.request
                            next.resumeTicks = 0
                            let original = await downloadedEpisodeQueue.prepare(next)
                            guard advance() else { return false }
                            if let original { queue.useDownloadedEpisode(original) }
                            return true
                        }
                        #endif
                        guard advance() else { return false }
                        if let startup { episodeSeriesStartup = (queue.playbackID, startup.primarySubtitle, startup.audio) }
                    case .hls(let audio, let primarySubtitle):
                        let tracks = await JellyfinEpisodeStepStartup.approveHLS(
                            audio, from: request, to: target.request, viewer: viewer, primarySubtitle: primarySubtitle
                        )
                        guard advance() else { return false }
                        if let tracks { hlsEpisodeStepStartup = (queue.playbackID, tracks) }
                    }
                    return true
                }
            }
        }
        return .init(usesDownloadedOriginal: downloadedRequest != nil,
                     next: select(.next), previous: select(.previous), isCurrent: {
            isCurrent() && episodeTransition == nil && nextUpTransition == nil
        }, isAtEnd: {
            isCurrent() && (finishedLoadingQueue || hasReplacedEpisodeQueue) && queue.adjacentOccurrence(.next) == nil
        })
        #else
        nil
        #endif
    }

    private func tvPlaylistSteps(for request: PlaybackRequest, playbackID: UUID) -> NativePlayerView.TVVideoSteps? {
        #if os(tvOS)
        guard allowRepeats, finishedLoadingQueue, stillWatching.pending == nil,
              request.serverKind == .jellyfin, request.serverURL != nil, request.localURL == nil,
              !request.isLive, !request.isAudio, authorizesAutomation() else { return nil }

        func select(_ direction: PlaybackQueue.AdjacentDirection) -> NativePlayerView.PlaylistStep? {
            guard let target = queue.adjacentOccurrence(direction), target.request.serverKind == .jellyfin,
                  target.request.serverURL == request.serverURL, target.request.userID == request.userID,
                  target.request.accountID == request.accountID, !target.request.isLive, target.request.localURL == nil else { return nil }
            return { stop in
                confirmQueueSelection(playbackID: playbackID, stop: stop, stillEligible: {
                    !showsQueue && !showsEpisodes && stillWatching.pending == nil
                        && queue.adjacentOccurrence(direction)?.id == target.id
                }) {
                    queue.playAdjacentOccurrence(direction, matching: target.id)
                }
            }
        }

        return .init(next: select(.next), previous: select(.previous), isAtEnd: {
            queue.playbackID == playbackID && !isClosing && authorizesAutomation() && queue.adjacentOccurrence(.next) == nil
        })
        #else
        nil
        #endif
    }

    private func selectQueueEntry(to target: PlaybackRequest, stillSelected: @escaping () -> Bool,
                                  _ select: @escaping () -> Bool) {
        guard !waitsForAlbumRepeat, !isSteppingAlbum else { return }
        #if os(iOS) || os(tvOS)
        if confirmAlbumRadioSelection(to: target, stillSelected: stillSelected, select: select) { return }
        #endif
        #if os(tvOS)
        if let player = activeTVAlbumEncoder {
            confirmQueueSelection(playbackID: queue.playbackID, retire: { await player.retireTVAlbumEncoder() },
                                  stillEligible: { authorizesAlbumTransport() }, select: { select() })
            return
        }
        #endif
        guard let stop = playlistQueueStop else {
            if select() {
                stillWatching.noteActivity()
                showsQueue = false
            }
            return
        }
        confirmQueueSelection(playbackID: stop.playbackID, stop: stop.perform, select: select)
    }

    private func confirmQueueSelection(playbackID: UUID, stop: @escaping NativePlayerView.QueueSelectionStop,
                                       stillEligible: @escaping () -> Bool = { true }, onRejected: (() -> Void)? = nil,
                                       select: @escaping () -> Bool) {
        confirmQueueSelection(playbackID: playbackID, retire: {
            await stop() ? .stopped : .stopRejected
        }, stillEligible: stillEligible, onRejected: onRejected, select: { select() })
    }

    private func confirmQueueSelection(playbackID: UUID, retire: @escaping NativePlayerView.EpisodeStepRetirement,
                                       stillEligible: @escaping () -> Bool, onRejected: (() -> Void)? = nil,
                                       select: @escaping () async -> Bool) {
        func isCurrent() -> Bool {
            queue.playbackID == playbackID && !isClosing && authorizesAutomation() && stillEligible()
        }
        guard episodeTransition == nil, nextUpTransition == nil, isCurrent() else { return }
        showsQueue = false
        episodeTransition = Task {
            defer { episodeTransition = nil }
            guard !Task.isCancelled, isCurrent() else { return }
            let result = await retire()
            guard !Task.isCancelled, isCurrent() else { return }
            switch result {
            case .stopped:
                if await select() { stillWatching.noteActivity() }
            case .stopRejected:
                queueSelectionStopRejected = true
                onRejected?()
            case .encoderReleaseRejected:
                // The player already presents the exact encoder failure and dismissal.
                return
            }
        }
    }

    @ViewBuilder private func nextUpCard(_ prompt: PlaybackQueue.NextUp, candidate: PlaybackRequest) -> some View {
        if managesAppleTVJellyfinNextUp || usesIPhoneJellyfinNextUpStyle {
            let clock = activeNextUpDeadline(for: prompt)
            TimelineView(.animation(minimumInterval: 0.125, paused: clock == nil || nextUpCountdownStyle == .none)) { _ in
                nextUpCardContent(prompt, candidate: candidate, countdownDecoration: nextUpCountdownDecoration(clock))
            }
        } else {
            nextUpCardContent(prompt, candidate: candidate)
        }
    }

    private func activeNextUpDeadline(for offer: PlaybackQueue.NextUp)
        -> (countdown: PlaybackNextUpCountdown, instant: ContinuousClock.Instant)? {
        guard let nextUpDeadline, nextUpDeadline.countdown.offer == offer,
              nextUpDeadline.countdown == countdownPrompt else { return nil }
        return nextUpDeadline
    }

    private func nextUpCountdownDecoration(_ clock: (countdown: PlaybackNextUpCountdown, instant: ContinuousClock.Instant)?)
        -> NextUpCountdownDecoration {
        guard let clock, nextUpCountdownStyle != .none else { return .styled(timer: nil, progress: nil) }
        let total = Duration.seconds(clock.countdown.timeout.seconds)
        let remaining = min(total, max(.zero, ContinuousClock.now.duration(to: clock.instant)))
        let components = remaining.components
        let seconds = Int(components.seconds) + (components.attoseconds > 0 ? 1 : 0)
        let timer = nextUpCountdownStyle.showsTimer ? PlaybackMarkerCountdownStyle.timerText(seconds: seconds) : nil
        let progress = nextUpCountdownStyle.showsProgress ? remaining / total : nil
        return .styled(timer: timer, progress: progress)
    }

    private func nextUpCardContent(_ prompt: PlaybackQueue.NextUp, candidate: PlaybackRequest,
                                   countdownDecoration: NextUpCountdownDecoration = .legacy) -> some View {
        let compact = automation.display == .minimal && !queue.current.isAudio
        let styled: Bool
        if case .styled = countdownDecoration { styled = true }
        else { styled = false }
        let heading = Text("Next Up").font(.subheadline).foregroundStyle(.secondary)
        let dismissButton = Button("Dismiss Next Up", systemImage: "xmark") { dismissNextUp(prompt) }
            .labelStyle(.iconOnly)
            .accessibilityIdentifier("playback.next-up.dismiss")
        return VStack(alignment: .leading, spacing: compact ? 6 : 12) {
            if styled {
                HStack {
                    heading
                    Spacer(minLength: 4)
                    if usesIPhoneJellyfinNextUpStyle, !typeSize.isAccessibilitySize,
                       case .styled(let timer?, _) = countdownDecoration {
                        nextUpTimer(timer)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                    dismissButton
                }
                if usesIPhoneJellyfinNextUpStyle, typeSize.isAccessibilitySize,
                   case .styled(let timer?, _) = countdownDecoration {
                    nextUpTimer(timer)
                }
            }
            HStack(alignment: .top, spacing: 12) {
                if !compact, !typeSize.isAccessibilitySize, let artwork = candidate.nextUpArtworkURL {
                    AsyncImage(url: artwork) { phase in
                        if let image = phase.image {
                            image.resizable().scaledToFill()
                                .frame(width: 52, height: 76)
                                .clipShape(.rect(cornerRadius: 8))
                        }
                    }
                    .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 4) {
                    if !styled { heading }
                    if !compact, let episode = candidate.episodeContext?.episodeNumber {
                        if let season = candidate.episodeContext?.seasonNumber {
                            Text("S\(season) · E\(episode)")
                                .font(.caption).foregroundStyle(.secondary)
                                .accessibilityLabel(Text("Season \(season), Episode \(episode)"))
                                .accessibilityIdentifier("playback.next-up.episode-number")
                        } else {
                            Text("Episode \(episode)").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Text(candidate.title).font(compact ? .subheadline : .headline)
                        .lineLimit(compact && !typeSize.isAccessibilitySize ? 1 : 3)
                        .accessibilityAddTraits(.isHeader)
                }
                if !styled {
                    Spacer(minLength: 4)
                    dismissButton
                }
            }
            if !usesIPhoneJellyfinNextUpStyle, case .styled(let timer?, _) = countdownDecoration {
                nextUpTimer(timer)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            } else if case .legacy = countdownDecoration,
                      let countdown = countdownPrompt, countdown.offer == prompt, countdown.timeout != .off {
                let total = countdown.timeout.seconds
                let remaining = secondsRemaining > 0 ? min(secondsRemaining, total) : total
                let interval = Duration.seconds(remaining).formatted(.units(allowed: [.seconds], width: .wide))
                let label: LocalizedStringKey = autoplay ? "Playing in \(interval)" : "Closing in \(interval)"
                ProgressView(value: Double(remaining), total: Double(total)) {
                    Text(label).font(.caption).monospacedDigit()
                }
                .accessibilityIdentifier("playback.next-up.countdown")
            }
            Button {
                resolveNextUp(NextUpCompletion(offer: prompt, action: .play))
            } label: {
                if usesIPhoneJellyfinNextUpStyle, let progress = countdownDecoration.progress {
                    Label {
                        Text("Play Next")
                    } icon: {
                        iPhoneNextUpPlayRing(progress)
                    }
                } else {
                    Label("Play Next", systemImage: "play.fill")
                }
            }
                .buttonStyle(.borderedProminent)
                .disabled(nextUpTransition != nil || selectedPreview != nil || attemptedTimedNextUp == prompt
                          || !hasRequiredPlexNextUpSource)
                .accessibilityLabel(Text("Play Next, \(candidate.title)"))
                .accessibilityIdentifier("playback.next-up.play")
                #if os(tvOS)
                .overlay {
                    if let progress = countdownDecoration.progress {
                        Capsule()
                            .inset(by: 3)
                            .trim(from: 0, to: progress)
                            .stroke(nextUpPlayFocused ? Color.black.opacity(0.75) : Color.white.opacity(0.9),
                                    style: StrokeStyle(lineWidth: 3, lineCap: .round))
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
                #endif
                .accessibilityValue(Text(countdownDecoration.progress?.formatted(.percent.precision(.fractionLength(0))) ?? ""),
                                    isEnabled: countdownDecoration.progress != nil)
                #if os(tvOS)
                .focused($nextUpPlayFocused)
                #endif
        }
        #if os(tvOS)
        .onPlayPauseCommand(perform: nextUpPreview?.presentation.togglePlayback)
        .focusSection()
        .defaultFocus($nextUpPlayFocused, true)
        .task(id: prompt) {
            guard managesAppleTVJellyfinNextUp else { return }
            await Task.yield()
            guard !Task.isCancelled, displayedNextUp == prompt else { return }
            nextUpPlayFocused = true
        }
        #endif
        .padding(compact ? 12 : 20)
        .frame(maxWidth: compact ? 240 : 310, alignment: .leading)
        .background(.regularMaterial, in: .rect(cornerRadius: compact ? 18 : 24))
        .accessibilityElement(children: .contain)
    }

    private func nextUpTimer(_ timer: String) -> some View {
        Text(timer)
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
            .accessibilityIdentifier("playback.next-up.countdown")
    }

    private func iPhoneNextUpPlayRing(_ progress: Double) -> some View {
        ZStack {
            Circle().stroke(Color.white.opacity(0.25), lineWidth: 2)
            Circle()
                .trim(from: 0, to: progress)
                .stroke(.white, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Image(systemName: "play.fill")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(.white)
        }
        .frame(width: 20, height: 20)
        .accessibilityHidden(true)
    }

    private var usesIPhoneJellyfinNextUpStyle: Bool {
        #if os(iOS)
        UIDevice.current.userInterfaceIdiom == .phone && queue.current.serverKind == .jellyfin
            && queue.current.supportsTimedNextUpPreview && queue.upcoming.first?.serverKind == .jellyfin
        #else
        false
        #endif
    }

    private var managesAppleTVJellyfinNextUp: Bool {
        #if os(tvOS)
        queue.current.supportsTimedNextUpPreview
        #else
        false
        #endif
    }

    private func dismissPlaybackPrompt() -> Bool {
        #if os(iOS)
        guard !queue.didFinishCurrent, nextUpPreview?.presentation.window == .credits else { return false }
        #else
        guard managesAppleTVJellyfinNextUp else { return false }
        #endif
        guard let prompt = displayedNextUp else { return false }
        dismissNextUp(prompt)
        return true
    }

    private func dismissNextUp(_ prompt: PlaybackQueue.NextUp) {
        if queue.nextUp == prompt { queue.dismissNextUp() }
        else { dismissedPreview = true }
    }

    private func resolveNextUp(_ completion: NextUpCompletion) {
        let offer = completion.offer
        guard displayedNextUp == offer, selectedPreview == nil else { return }
        if queue.nextUp == offer {
            completeNextUp(completion)
        } else if let preview = nextUpPreview, preview.playbackID == offer.playbackID {
            selectedPreview = completion
            if !preview.presentation.finish(automation.display) { selectedPreview = nil }
        }
    }

    private func completeNextUp(_ completion: NextUpCompletion) {
        let offer = completion.offer
        guard authorizesAutomation(), queue.nextUp == offer else { return }
        switch completion.action {
        case .play:
            advanceEpisode(offer)
        case .autoplay:
            if queue.startsNextUpCountdownInPreview(verifiedPlexFile: activePlexNextUpFile,
                                                    verifiedPlexSplitChild: activePlexSplitNextUpChild) {
                commitNextUp(offer, afterPreviewCountdown: true)
            } else {
                advanceEpisode(offer)
            }
        case .close:
            queue.dismissNextUp()
            close()
        }
    }

    private func runCountdown(_ countdown: PlaybackNextUpCountdown) async {
        do {
            try await countdown.timeout.countDown(onStart: { deadline in
                if managesAppleTVJellyfinNextUp || usesIPhoneJellyfinNextUpStyle {
                    nextUpDeadline = (countdown, deadline)
                }
            }) { secondsRemaining = $0 }
            guard countdownPrompt == countdown else { return }
            resolveNextUp(NextUpCompletion(offer: countdown.offer, action: countdown.autoplay ? .autoplay : .close))
        } catch {
            return
        }
    }

    private func advanceEpisode(_ prompt: PlaybackQueue.NextUp) {
        guard authorizesAutomation(), queue.nextUp == prompt, nextUpTransition == nil else { return }
        if !managesIPhoneJellyfinEpisodeNextUp, holdsNextUpForStillWatching(prompt) { return }
        commitNextUp(prompt)
    }

    private func holdsNextUpForStillWatching(_ prompt: PlaybackQueue.NextUp) -> Bool {
        guard let next = queue.upcoming.first else { return false }
        return stillWatching.holdAdvance(prompt, behavior: automation.stillWatching, nextIsEpisode: next.isEpisode)
    }

    private func commitNextUp(_ prompt: PlaybackQueue.NextUp, afterPreviewCountdown: Bool = false) {
        guard authorizesAutomation(), queue.nextUp == prompt, nextUpTransition == nil,
              episodeTransition == nil, !playbackStopUnconfirmed else { return }
        let previousPlexFile = activePlexNextUpFile
        let plexFile = queue.matchingPlexNextUpFile(verifiedPlexFile: previousPlexFile)
        let plexSplit = queue.splitNextUpTarget
        let mixed = queue.mixedPlexNextUpTarget
        guard hasRequiredPlexNextUpSource,
              !queue.requiresSplitNextUpProof || !afterPreviewCountdown || plexSplit != nil || mixed != nil else { return }
        if afterPreviewCountdown || plexFile != nil || queue.requiresSplitNextUpProof || mixed != nil {
            attemptedTimedNextUp = prompt
        }
        let requiresJellyfinStop = requiresJellyfinEpisodeStop || requiresAudiobookStop || requiresCollectionCompletionStop
            || requiresAlbumRadioCompletionStop || holdsAlbumAutoplayForSleep
        let requiresSuccessfulStop = attemptedTimedNextUp == prompt || requiresJellyfinStop
        guard let stopReport = finishedStopReport, stopReport.playbackID == prompt.playbackID else {
            if requiresJellyfinStop { playbackStopUnconfirmed = true }
            else if !requiresSuccessfulStop { queue.advance(prompt) }
            return
        }
        #if os(iOS) || os(tvOS)
        if requiresAlbumRadioCompletionStop || holdsAlbumAutoplayForSleep, !stopReport.report.finishedExactJellyfinMusicDirectPlay {
            playbackStopUnconfirmed = true
            return
        }
        #endif
        nextUpTransition = (prompt, Task {
            defer {
                if nextUpTransition?.offer == prompt { nextUpTransition = nil }
            }
            let confirmed = await PlaybackAutomationSelection.permitsTransition(
                after: stopReport.report.stop, requiresSuccessfulStop: requiresSuccessfulStop, ifCurrent: authorizesAutomation
            )
            guard !Task.isCancelled, authorizesAutomation(), queue.nextUp == prompt else { return }
            #if os(tvOS)
            if requiresAlbumRadioCompletionStop, !authorizesAlbumTransport() { return }
            #endif
            guard confirmed else {
                if requiresJellyfinStop { playbackStopUnconfirmed = true }
                return
            }
            if (afterPreviewCountdown || requiresJellyfinEpisodeStop), holdsNextUpForStillWatching(prompt) { return }
            #if os(iOS)
            if managesIPhoneJellyfinEpisodeNextUp, let directText = stopReport.report.jellyfinDirectEpisodeText,
               let target = queue.adjacentOccurrence(.next), let viewer = episodeBrowserProfile,
               let scope = jellyfinNextUpTrackScope(for: target.request) {
                let startup = await JellyfinEpisodeStepStartup.approve(
                    directText.selection, from: queue.current, to: target.request, viewer: viewer, externalText: directText.subtitle
                )
                guard !Task.isCancelled, !isClosing, queue.nextUp == prompt,
                      queue.adjacentOccurrence(.next)?.id == target.id,
                      jellyfinNextUpTrackScope(for: target.request) == scope else { return }
                if let startup {
                    guard queue.advance(prompt) else { return }
                    episodeSeriesStartup = (queue.playbackID, startup.primarySubtitle, startup.audio)
                    return
                }
            }
            #endif
            if let embedded = stopReport.report.jellyfinEmbeddedTracks {
                let selection = await restoredNextUpEmbeddedPGS(embedded)
                guard !Task.isCancelled, !isClosing, authorizesAutomation(), queue.nextUp == prompt else { return }
                if let selection {
                    guard queue.advance(prompt, applyingJellyfinTracks: selection) else { return }
                    episodeSeriesStartup = nil
                    return
                }
            }
            #if os(iOS) || os(tvOS)
            if let audio = stopReport.report.jellyfinHLSAudio {
                let successor = await verifiedNextUpEpisode()
                guard !Task.isCancelled, !isClosing, authorizesAutomation(), queue.nextUp == prompt else { return }
                if let successor, let selection = JellyfinSeriesAudioChoices.hlsEpisodeSelection(
                    audio, episode: successor.item, sourceID: successor.sourceID,
                    externalSubRip: stopReport.report.jellyfinHLSExternalSubRip
                ) {
                    guard queue.advance(prompt, applyingJellyfinTracks: selection) else { return }
                    episodeSeriesStartup = nil
                    return
                }
            }
            #endif
            if let mixed {
                queue.advance(prompt, requiringMixedPlexTarget: mixed)
            } else {
                let primarySubtitle = restoredNextUpPrimarySubtitle(carrying: stopReport.report.jellyfinPrimarySubtitle)
                let audio = restoredNextUpAudio()
                #if os(iOS)
                if stopReport.report.finishedExactJellyfinEpisodeForOriginal,
                   primarySubtitle == nil, audio == nil, let downloadedEpisodeQueue,
                   let target = queue.adjacentOccurrence(.next), let scope = jellyfinNextUpTrackScope(for: target.request) {
                    let original = await downloadedEpisodeQueue.prepare(target.request)
                    guard !Task.isCancelled, !isClosing, queue.nextUp == prompt,
                          queue.adjacentOccurrence(.next)?.id == target.id,
                          jellyfinNextUpTrackScope(for: target.request) == scope else { return }
                    if let original {
                        guard queue.advance(prompt, usingDownloadedOriginal: original) else { return }
                        episodeSeriesStartup = nil
                        return
                    }
                }
                #endif
                guard queue.advance(prompt, requiring: plexFile, requiringPlexSplit: plexSplit,
                                    carryingPlexTracks: stopReport.report.tracks(matching: previousPlexFile)) else { return }
                episodeSeriesStartup = primarySubtitle == nil && audio == nil ? nil : (queue.playbackID, primarySubtitle, audio)
            }
        })
    }

    private func jellyfinNextUpTrackScope(for successor: PlaybackRequest) -> JellyfinSeriesPrimarySubtitleChoices.Scope? {
        guard requiresJellyfinEpisodeStop, !isClosing, !kidsModePolicy.enabled,
              authorizesAutomation(), episodeBrowserAccess(), let profile = episodeBrowserProfile,
              successor.trackSelection?.isExplicit != true else { return nil }
        return JellyfinSeriesPrimarySubtitleChoices.episodeScope(from: queue.current, to: successor, viewer: profile)
    }

    private func restoredNextUpEmbeddedPGS(_ tracks: PlaybackEpisodeTrackSelection) async -> PlaybackTrackSelection? {
        guard case .jellyfinEmbeddedPGS(let subtitle) = tracks.subtitle,
              let successor = await verifiedNextUpEpisode() else { return nil }
        return JellyfinSeriesPrimarySubtitleChoices.embeddedPGSEpisodeSelection(subtitle: subtitle, audio: tracks.audio,
                                                                                 episode: successor.item, sourceID: successor.sourceID)
    }

    private func verifiedNextUpEpisode() async -> (item: MediaItem, sourceID: String?)? {
        guard let profile = episodeBrowserProfile, let successor = queue.upcoming.first,
              let scope = jellyfinNextUpTrackScope(for: successor),
              let episode = try? await MediaServer(session: profile).item(successor.itemID),
              jellyfinNextUpTrackScope(for: successor) == scope, episode.id == successor.itemID, episode.type == "Episode",
              episode.seriesID == scope.seriesID else { return nil }
        return (episode, successor.mediaSourceID)
    }

    private var requiresJellyfinEpisodeStop: Bool {
        managesAppleTVJellyfinNextUp || managesIPhoneJellyfinEpisodeNextUp
    }

    private var managesIPhoneJellyfinEpisodeNextUp: Bool {
        #if os(iOS)
        guard UIDevice.current.userInterfaceIdiom == .phone, queue.current.supportsTimedNextUpPreview,
              queue.current.serverKind == .jellyfin, episodeBrowserAccess(),
              let viewer = episodeBrowserProfile, let successor = queue.upcoming.first else { return false }
        return JellyfinSeriesPrimarySubtitleChoices.episodeScope(from: queue.current, to: successor, viewer: viewer) != nil
        #else
        false
        #endif
    }

    private func restoredNextUpPrimarySubtitle(carrying subtitle: PlaybackEpisodeTrackSelection.Subtitle?)
        -> JellyfinSeriesPrimarySubtitleChoices.Startup? {
        guard requiresJellyfinEpisodeStop, !kidsModePolicy.enabled, episodeBrowserAccess(),
              let viewer = episodeBrowserProfile, let successor = queue.upcoming.first else { return nil }
        return restoredEpisodePrimarySubtitle(from: queue.current, to: successor, viewer: viewer, carrying: subtitle)
    }

    private func restoredNextUpAudio() -> JellyfinSeriesAudioChoices.Startup? {
        guard requiresJellyfinEpisodeStop, !kidsModePolicy.enabled, episodeBrowserAccess(),
              let viewer = episodeBrowserProfile, let successor = queue.upcoming.first else { return nil }
        return restoredEpisodeAudio(from: queue.current, to: successor, viewer: viewer)
    }

    private func restoredEpisodeAudio(from current: PlaybackRequest, to next: PlaybackRequest, viewer: ServerSession)
        -> JellyfinSeriesAudioChoices.Startup? {
        let data = UserDefaults.standard.data(forKey: JellyfinSeriesAudioChoices.storageKey) ?? Data()
        return JellyfinSeriesAudioChoices(data: data).episodeStartup(from: current, to: next, viewer: viewer)
    }

    private func restoredEpisodePrimarySubtitle(from current: PlaybackRequest, to next: PlaybackRequest, viewer: ServerSession,
                                                carrying subtitle: PlaybackEpisodeTrackSelection.Subtitle?)
        -> JellyfinSeriesPrimarySubtitleChoices.Startup? {
        let data = UserDefaults.standard.data(forKey: JellyfinSeriesPrimarySubtitleChoices.storageKey) ?? Data()
        return JellyfinSeriesPrimarySubtitleChoices(data: data).episodeStartup(
            from: current, to: next, viewer: viewer, carrying: subtitle
        )
    }

    private func resolveStillWatching(continueWatching: Bool) {
        switch stillWatching.resolve(continueWatching: continueWatching, current: queue.nextUp) {
        case .none: break
        case .advance(let prompt): commitNextUp(prompt)
        case .exit: close()
        }
    }

    #if os(iOS)
    private var showsIPhoneStillWatchingPrompt: Bool {
        stillWatching.pending != nil && managesIPhoneJellyfinEpisodeNextUp
    }
    #endif

    private func invalidateTitleFavoriteUpdates() {
        for update in titleFavoriteUpdates.values {
            update.isCurrent = false
        }
    }

    private func close() {
        guard !isClosing else { return }
        isClosing = true
        #if os(iOS) || os(tvOS)
        albumRepeatTransition?.cancel()
        #endif
        invalidateTitleFavoriteUpdates()
        if let onClose { onClose() } else { dismiss() }
    }
}

#if os(iOS)
private struct IPhoneStillWatchingSheet: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let answer: (Bool) -> Void

    var body: some View {
        let actions = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 12)) : AnyLayout(HStackLayout(spacing: 12))
        VStack(spacing: 20) {
            Text("Still Watching?").font(.headline)
            actions {
                Button(role: .cancel) { answer(false) } label: {
                    Text("Stop").frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                Button { answer(true) } label: {
                    Text("Continue").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
            }
            .controlSize(.large)
        }
        .padding(24)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("playback.still-watching")
        .presentationDetents(typeSize.isAccessibilitySize ? [.medium, .large] : [.height(184), .medium])
        // The player absorbs backdrop taps, while the system grabber can dismiss the sheet.
        .presentationBackgroundInteraction(.enabled)
        .presentationDragIndicator(.visible)
    }
}
#endif
