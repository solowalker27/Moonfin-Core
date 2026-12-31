import SwiftUI
#if os(iOS)
import AVFoundation
import Network
#endif

private struct NotifiedLibraryItem: Equatable {
    let item: MediaItem
    let session: ServerSession
    let companion: PlexMoonbaseEndpoint?
    var profileRevision: UUID? = nil
    #if os(tvOS)
    var playbackIntent: NativeMediaBarActivation.Intent? = nil
    var fromPlaybackCast = false
    #endif
}

#if os(tvOS)
private struct LinkedJellyfinTVTitle: Hashable {
    let item: MediaItem
    let playbackIntent: NativeMediaBarActivation.Intent?
}
#endif

struct MoonfinLibraryShell: View {
    private struct WatchPartySource: Equatable {
        let session: ServerSession
        let companion: PlexMoonbaseEndpoint?
    }
    fileprivate enum DestinationTab: Hashable {
        case home, libraries, downloads, settings, search
        #if os(tvOS)
        case nowPlaying
        #endif
    }

    #if os(iOS)
    private struct TimedManualRemovalScope: Equatable {
        let viewer: ServerSession
        let revision: UUID
        let rule: ManualDownloadRemovalPreferences.Rule
    }

    private struct WatchedDownloadPrompt {
        let item: DownloadedMedia
        let profileRevision: UUID
    }

    private struct GuideRecordingsHandoff: Identifiable {
        let id = UUID()
        let tab: DestinationTab
        let viewer: ServerSession
        let revision: UUID
        var ready = false
    }
    #endif

    let accounts: Accounts
    let session: ServerSession?
    let demo: Bool

    @State private var catalog: CatalogModel
    @State private var selectedTab: DestinationTab
    #if os(tvOS)
    @State private var showHomeAccounts = false
    #endif
    @State private var initialFederatedItem: MediaItem?
    @State private var initialRestoredJellyfinTitle: MediaItem?
    @State private var initialFederatedGenre: GenreCategory?
    @State private var initialFederatedPlayback: NativeMediaBarActivation.Intent?
    @State private var opensInitialFederatedHomeActivityDetails = false
    @State private var notifiedLibraryItem: NotifiedLibraryItem?
    @State private var notifiedTab = DestinationTab.libraries
    @Environment(\.scenePhase) private var scenePhase
    #if os(iOS) || os(tvOS)
    @Environment(\.jellyfinTitleDelivery) private var jellyfinTitleDelivery
    #endif
    #if os(tvOS)
    @AppStorage(JellyfinTVTopShelfMode.storageKey) private var topShelfMode = JellyfinTVTopShelfMode.latestMedia
    #endif
    #if os(iOS)
    @Environment(DownloadLibrary.self) private var downloads
    @Environment(\.foregroundAchievementMessages) private var foregroundAchievementMessages
    @State private var foregroundMovieID: UUID?
    @State private var plexDownloadsAllowed = false
    @State private var guideRecordingsHandoff: GuideRecordingsHandoff?
    @State private var albumBrowsing: AlbumBrowsing?
    @State private var albumInlineMenuPlaybackID: UUID?
    @State private var detailsOriginalPlayback: Task<Void, Never>?
    @State private var timedManualRemoval: (scope: TimedManualRemovalScope, token: UUID, task: Task<Void, Never>)?
    @State private var repeatsTimedManualRemoval = false
    @State private var playingTimedRemovalItem: String?
    @State private var watchedDownloadCandidates: [WatchedDownloadPrompt] = []
    @State private var watchedDownloadPrompt: WatchedDownloadPrompt?
    @State private var watchedDownloadPromptWork: Task<Void, Never>?
    @AppStorage(ManualDownloadRemovalPreferences.storageKey) private var manualRemovalData = Data()
    @State private var followedEvents = AutoDownloadEventDebouncer()
    @AppStorage(AutoDownloadPreferences.enabledKey) private var followsNewEpisodes = true
    @AppStorage(DownloadNetworkPolicy.wifiOnlyKey) private var wifiOnlyDownloads = false
    @AppStorage(DownloadTransportPreferencesByAccount.storageKey) private var accountDownloadTransportData = Data()
    #endif
    @State private var playback: PresentedPlayback?
    #if os(tvOS)
    @State private var tvGuidePlaybackReturn: LiveTVGuidePlaybackReturn?
    @AppStorage(LiveTVGuideLastTunedChannel.storageKey) private var tvGuideLastTunedData = Data()
    @State private var tvAlbumBrowsing: AlbumBrowsing?
    @State private var tvAlbumReturnTab = DestinationTab.home
    @State private var tvRemoteSearchReturn: TVRemoteSearchReturn?
    @FocusedValue(\.tvAlbumBrowseTab) private var focusedTVAlbumBrowseTab

    private struct TVRemoteSearchReturn {
        let viewer: ServerSession
        let profileRevision: UUID
    }
    #endif
    @State private var quickLook: PresentedQuickLook?
    @State private var quickLookPlacement = NativeQuickLookPlacement.sheet
    @State private var afterQuickLook: (() -> Void)?
    #if os(iOS)
    @State private var retiringTabletQuickLookSheet: UUID?
    #endif
    @State private var screensaverPreviewRequest: UUID?
    @State private var syncPlay: SyncPlayCoordinator?
    @State private var watchParties: MoonbaseWatchPartyCoordinator?
    @State private var remoteSignal: RemotePlaybackSignal?
    @State private var remoteNotice: RemoteNotice?
    @State private var remoteVolume = RemotePlaybackVolumeControl()
    @State private var homeRemote = RemoteCatalogFocus()
    @State private var librariesRemote = RemoteCatalogFocus()
    @State private var searchRemote = RemoteCatalogFocus()
    @State private var remoteSearchInput: RemoteSearchInput?
    @State private var remoteActivity: UUID?
    @State private var screensaverShowing = false
    @AppStorage(RemoteReceiverClient.enabledKey) private var receivesRemoteControl = false
    @AppStorage("resumePlayback") private var resume = true
    @AppStorage(PlaybackRewindPreferences.resumeStorageKey) private var resumeRewindData = Data()
    @AppStorage(PlaybackRewindPreferences.unpauseStorageKey) private var unpauseRewindData = Data()
    @AppStorage(CinemaModePreferences.storageKey) private var cinemaModeData = Data()
    @AppStorage("applyEDL") private var applyEDL = true
    @AppStorage("maximumBitrate") private var maximumBitrate = 0
    @AppStorage(NativeDetailStylePreferences.storageKey) private var detailStyleData = Data()

    private var kidsModePolicy: KidsModePolicy { KidsModePolicy(enabled: accounts.kidsMode.isEnabled) }
    #if os(tvOS)
    private struct TopShelfLoad: Equatable {
        let context: JellyfinTVTopShelfPublisher.Context
        let homeRevision: Int
    }

    private var topShelfLoad: TopShelfLoad {
        let viewer = demo || accounts.active != session ? nil : session
        return .init(context: .init(session: viewer, profileRevision: accounts.activeProfileRevision,
                                    mode: topShelfMode, kidsMode: kidsModePolicy.enabled),
                     homeRevision: catalog.homeRevision)
    }
    #endif
    private var accountID: String { session?.accountID ?? "demo" }
    private var preferredDetailStyle: NativeDetailStyle {
        NativeDetailStylePreferences(data: detailStyleData).style(for: accountID)
    }
    private var resumeRewind: PlaybackRewindInterval {
        PlaybackRewindPreferences(data: resumeRewindData).interval(for: accountID)
    }

    private struct RemoteNotice {
        let title: String
        let body: String
    }

    private var remoteClient: RemoteReceiverClient? {
        guard let session, [.jellyfin, .emby].contains(session.kind), accounts.active == session else { return nil }
        return RemoteReceiverClient(server: MediaServer(session: session))
    }

    private var remoteControlActive: Bool {
        receivesRemoteControl && scenePhase == .active && !kidsModePolicy.enabled && remoteClient != nil
    }

    private struct JellyfinSessionSocket: Equatable {
        var session: ServerSession?
        var remoteControl = false
        var wifiOnly = false
    }

    private var jellyfinSessionSocket: JellyfinSessionSocket {
        guard let session, session.kind == .jellyfin else { return JellyfinSessionSocket() }
        #if os(iOS)
        let following = followedEventSession == session
        let legacy = DownloadTransportPreferences(quality: .original, wifiOnly: wifiOnlyDownloads, storageLimitMB: 0)
        let scopedOwner = DownloadTransportPreferencesByAccount.supports(session.accountID) ? session.accountID : nil
        let downloadWiFiOnly = DownloadTransportPreferencesByAccount(data: accountDownloadTransportData)
            .effective(for: scopedOwner, legacy: legacy).wifiOnly
        let wifiOnly = !remoteControlActive && downloadWiFiOnly
        #else
        let following = false
        let wifiOnly = false
        #endif
        guard remoteControlActive || following else { return JellyfinSessionSocket() }
        return JellyfinSessionSocket(session: session, remoteControl: remoteControlActive, wifiOnly: wifiOnly)
    }

    private var embyFollowEvents: ServerMessagesHost.EmbyFollowEvents {
        #if os(iOS)
        ServerMessagesHost.EmbyFollowEvents(active: followedEventSession?.kind == .emby, wifiOnly: wifiOnlyDownloads,
                                         receive: receiveFollowedFrame)
        #else
        .off
        #endif
    }

    private func listenForJellyfinSessionEvents(_ socket: JellyfinSessionSocket) async {
        guard let session = socket.session else { return }
        let client = RemoteReceiverClient(server: MediaServer(session: session))
        await client.listenSession(registeringRemoteControl: socket.remoteControl, wifiOnly: socket.wifiOnly) { frame in
            guard !Task.isCancelled, accounts.active == session else { return }
            #if os(iOS)
            receiveFollowedFrame(frame, from: session)
            #endif
            if socket.remoteControl, let event = RemoteReceiverEvent.decode(frame) { await handleRemoteControl(event) }
        }
    }

    private var moonbaseEndpoint: PlexMoonbaseEndpoint? {
        session.flatMap { accounts.plexFeatureMoonbaseEndpoint(for: $0) }
    }

    private var shouldDiscoverMoonbase: Bool {
        scenePhase == .active && !kidsModePolicy.enabled && session?.kind == .plex && moonbaseEndpoint == nil
    }

    private var watchPartySource: WatchPartySource? {
        guard let session, !kidsModePolicy.enabled, session.kind != .plex || moonbaseEndpoint != nil else { return nil }
        return WatchPartySource(session: session, companion: moonbaseEndpoint)
    }

    init(accounts: Accounts, session: ServerSession?, demo: Bool, initialRestoredJellyfinTitle: MediaItem? = nil) {
        self.accounts = accounts
        self.session = session
        self.demo = demo
        _catalog = State(initialValue: session.map(CatalogModel.init(session:)) ?? CatalogModel.demo())
        let hit = accounts.federatedSearchDestination
        let item = hit?.session == session ? hit?.item : nil
        _initialFederatedItem = State(initialValue: item)
        _initialRestoredJellyfinTitle = State(initialValue: initialRestoredJellyfinTitle)
        _initialFederatedPlayback = State(initialValue: session.flatMap { accounts.federatedHomePlaybackIntent(for: $0) })
        #if os(tvOS)
        _opensInitialFederatedHomeActivityDetails = State(initialValue: session.map { accounts.opensFederatedHomeActivityDetails(for: $0) } == true)
        #endif
        let foreignGenre = accounts.federatedGenreDestination
        let genre = foreignGenre?.session.accountID == session?.accountID ? foreignGenre?.genre : nil
        _initialFederatedGenre = State(initialValue: genre)
        let foreignTab: DestinationTab = switch accounts.federatedDestinationTab {
        case .home: .home
        case .libraries: .libraries
        default: .search
        }
        _selectedTab = State(initialValue: initialRestoredJellyfinTitle != nil || (item == nil && genre == nil) ? .home : foreignTab)
        _syncPlay = State(initialValue: session.flatMap { $0.kind == .jellyfin ? SyncPlayCoordinator(session: $0) : nil })
    }

    var body: some View {
        #if os(iOS)
        achievementObservedSurface
            .environment(\.authorizesAutoDownload, authorizesAutoDownload)
            .onChange(of: followedEventSession, initial: true) { _, source in
                followedEvents.configure(session: source, canCheck: canCheckDownloadEvents, perform: runFollowedEventCheck)
            }
            .onChange(of: globalSmartActivation) { _, enabledAt in
                guard enabledAt != nil, let session else { return }
                Task { await downloads.refreshGlobalSmartDownloads(session: session) { authorizesAutoDownload(session) } }
            }
            .onChange(of: globalSmartReadyCount) { previous, current in
                guard previous != nil, current != nil, let session else { return }
                followedEvents.readyChanged(for: session)
            }
            .onDisappear {
                followedEvents.stop()
                clearWatchedDownloadPrompts()
                timedManualRemoval?.task.cancel()
                timedManualRemoval = nil
            }
            .onChange(of: accounts.activeProfileRevision) {
                clearWatchedDownloadPrompts()
                discardStaleTabletQuickLook()
                if let albumBrowsing, !authorizesAlbumBrowsing(albumBrowsing) {
                    closeAlbumBrowsing(albumBrowsing)
                }
            }
            .onChange(of: asksToRemoveWatchedDownloads) {
                if !asksToRemoveWatchedDownloads { clearWatchedDownloadPrompts() }
            }
            .onChange(of: scenePhase) {
                if scenePhase == .active { scheduleWatchedDownloadPrompt() }
            }
            .onChange(of: playback?.phonePresentationID) {
                if playback != nil {
                    watchedDownloadPromptWork?.cancel()
                    watchedDownloadPrompt = nil
                }
                if let albumBrowsing, albumBrowsing.presentationID != playback?.phonePresentationID {
                    closeAlbumBrowsing(albumBrowsing)
                    if playback == nil { playbackDismissed() }
                }
            }
            .task(id: timedManualRemovalScope) {
                requestTimedManualRemoval()
                guard timedManualRemovalScope != nil else { return }
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .seconds(3600)) } catch { return }
                    requestTimedManualRemoval()
                }
            }
            .task(id: scenePhase == .active && kidsModePolicy.allows(.downloads)) {
                await refreshDownloadsOnConnection()
            }
            .task(id: scenePhase == .active && downloads.wifiAvailability == .available) {
                await refreshDownloadsOnWiFi()
            }
            .task(id: captionRepairTargets) {
                guard !captionRepairTargets.isEmpty, let session else { return }
                await downloads.restoreOfflineSubtitles(session: session)
            }
            .task(id: offlineMarkerRefresh) {
                guard let scope = offlineMarkerRefresh, let session else { return }
                await downloads.restoreJellyfinOfflineMarkers(session: session) {
                    accounts.active == session && offlineMarkerRefresh == scope
                }
            }
            .alert("Downloads", isPresented: Binding(
                get: { downloads.error != nil },
                set: { if !$0 { downloads.error = nil } }
            )) {
                Button("OK", role: .cancel) { downloads.error = nil }
            } message: {
                Text(downloads.error ?? "")
            }
            .alert("Delete this download?", isPresented: Binding(
                get: { watchedDownloadPrompt != nil },
                set: { if !$0 { watchedDownloadPrompt = nil } }
            ), presenting: watchedDownloadPrompt) { prompt in
                Button("Not Now", role: .cancel) { scheduleWatchedDownloadPrompt() }
                Button("Keep") { resolveWatchedDownload(prompt, keep: true) }
                Button("Delete", role: .destructive) { resolveWatchedDownload(prompt, keep: false) }
            } message: { prompt in
                Text("You finished \(prompt.item.title). Delete its download to free up space, or keep it and stop asking.")
            }
        #else
        sessionSurface
        #endif
    }

    private var sessionSurface: some View {
        ScreensaverHost(catalog: catalog, available: playback == nil && !kidsModePolicy.enabled,
                        previewRequest: screensaverPreviewRequest, remoteActivity: remoteActivity,
                        onVisibilityChanged: { screensaverShowing = $0 }) {
            playbackSurface
        }
            .modifier(ServerMessagesHost(
                session: session, companion: moonbaseEndpoint,
                allowed: !kidsModePolicy.enabled, playerPresented: playbackObscuresBrowsing,
                embyRemoteControl: session?.kind == .emby && remoteControlActive,
                onRemoteControl: handleRemoteControl,
                onOpenLibraryItem: openNotificationLibraryItem, embyFollowEvents: embyFollowEvents
            ))
            .environment(\.kidsModePolicy, kidsModePolicy)
            .environment(\.releaseCalendarPlayback, releaseCalendarPlayback)
            #if os(iOS) || os(tvOS)
            .environment(\.releaseCalendarAgendaAccounts, accounts)
            #endif
            .onChange(of: kidsModePolicy.enabled) { _, enabled in
                initialRestoredJellyfinTitle = nil
                initialFederatedItem = nil
                initialFederatedGenre = nil
                initialFederatedPlayback = nil
                opensInitialFederatedHomeActivityDetails = false
                afterQuickLook = nil
                quickLook = nil
                selectedTab = .home
                if enabled {
                    #if os(tvOS)
                    showHomeAccounts = false
                    #endif
                    playback = nil
                    syncPlay?.closeConnection()
                    watchParties?.disconnect()
                }
            }
            .onChange(of: accounts.active?.accountID) {
                if accounts.active?.accountID != session?.accountID {
                    syncPlay?.closeConnection()
                    watchParties?.disconnect()
                }
            }
            .task {
                if let session { accounts.clearFederatedSearchDestination(for: session.accountID) }
            }
            .task(id: syncPlay?.selection) {
                await presentSyncPlay(syncPlay?.selection)
            }
            .task(id: shouldDiscoverMoonbase) {
                if shouldDiscoverMoonbase, let session { await accounts.discoverPlexMoonbase(for: session) }
            }
            .task(id: watchPartySource) {
                watchParties?.disconnect()
                guard let source = watchPartySource else {
                    watchParties = nil
                    return
                }
                let coordinator = MoonbaseWatchPartyCoordinator(client: MoonbaseWatchPartyClient(
                    server: MediaServer(session: source.session), companion: source.companion
                ))
                watchParties = coordinator
                await coordinator.checkAvailability()
            }
            .task(id: watchParties?.monitorID) {
                await watchParties?.monitor(watchParties?.monitorID)
            }
            .task(id: watchPartyPresentation) {
                await presentWatchParty(watchParties?.playbackSelection)
            }
            .onDisappear { watchParties?.disconnect() }
            .task(id: jellyfinSessionSocket) { await listenForJellyfinSessionEvents(jellyfinSessionSocket) }
            #if os(iOS) || os(tvOS)
            .task(id: jellyfinTitleDelivery.wrappedValue?.id) { await openDeliveredJellyfinTitle() }
            #endif
            #if os(tvOS)
            .task(id: topShelfLoad) {
                let load = topShelfLoad
                let publisher = JellyfinTVTopShelfPublisher.shared
                guard !Task.isCancelled, session == accounts.active else { return }
                publisher.select(load.context)
                guard load.homeRevision > 0, let server = catalog.server else { return }
                await publisher.publish(catalog.shelves, in: load.context, stillCurrent: { load == topShelfLoad }) {
                    await server.jellyfinTVTopShelfArtwork(for: $0)
                }
            }
            #endif
            .onChange(of: selectedTab) { _, tab in
                if tab != .search {
                    remoteSearchInput = nil
                    #if os(tvOS)
                    tvRemoteSearchReturn = nil
                    #endif
                }
                #if os(iOS)
                discardStaleTabletQuickLook()
                #endif
            }
            .onChange(of: remoteControlActive) { _, active in
                if !active {
                    remoteSearchInput = nil
                    #if os(tvOS)
                    tvRemoteSearchReturn = nil
                    #endif
                }
            }
            .onChange(of: receivesRemoteControl) { _, enabled in
                if !enabled, let remoteClient {
                    Task { _ = try? await remoteClient.server.send(remoteClient.capabilityRequest(enabled: false)) }
                }
            }
            .alert(remoteNotice?.title ?? "Remote Message", isPresented: Binding(
                get: { remoteNotice != nil }, set: { if !$0 { remoteNotice = nil } }
            )) {
                Button("OK") { remoteNotice = nil }
            } message: {
                Text(remoteNotice?.body ?? "")
            }
            .alert("SyncPlay", isPresented: Binding(
                get: { playback?.syncPlay == nil && syncPlay?.error != nil },
                set: { if !$0 { syncPlay?.error = nil } }
            )) {
                Button("OK", role: .cancel) { syncPlay?.error = nil }
            } message: {
                Text(syncPlay?.error ?? "")
            }
    }

    #if os(iOS)
    private func authorizesAutoDownload(_ candidate: ServerSession) -> Bool {
        scenePhase == .active && accounts.active == candidate && kidsModePolicy.allows(.downloads)
    }

    private var globalSmartActivation: Date? {
        guard let session, GlobalSmartDownloadClient.supports(session.kind) else { return nil }
        return downloads.globalSmartSettings(for: session.accountID).enabledAt
    }

    private var globalSmartReadyCount: Int? {
        guard let session, globalSmartActivation != nil else { return nil }
        return downloads.globalSmartSettings(for: session.accountID).keepReady
    }

    private var followedEventSession: ServerSession? {
        guard let session, GlobalSmartDownloadClient.supports(session.kind), canCheckDownloadEvents(session) else { return nil }
        return session
    }

    private func canCheckDownloadEvents(_ session: ServerSession) -> Bool {
        authorizesAutoDownload(session) && (!downloads.wifiOnlyEnabled(for: session.accountID) || downloads.wifiAvailability == .available)
            && ((followsNewEpisodes && canCheckFollowedEvents(session))
                || downloads.globalSmartSettings(for: session.accountID).isEnabled)
    }

    private func canCheckFollowedEvents(_ session: ServerSession) -> Bool {
        authorizesAutoDownload(session) && downloads.autoDownloadsEnabled
            && (!downloads.wifiOnlyEnabled(for: session.accountID) || downloads.wifiAvailability == .available)
            && !downloads.autoDownloadSubscriptions(for: session.accountID).isEmpty
    }

    private func receiveFollowedFrame(_ frame: Data, from session: ServerSession) {
        followedEvents.receive(frame, from: session)
    }

    private func runFollowedEventCheck(_ session: ServerSession) async {
        var path = OfflineDownloadConnection.changes(requiredInterface: downloads.wifiOnlyEnabled(for: session.accountID) ? .wifi : nil).makeAsyncIterator()
        guard await path.next() == true, !Task.isCancelled, canCheckDownloadEvents(session) else { return }
        await downloads.refreshFollowedEpisodes(session: session) { canCheckFollowedEvents(session) }
        await downloads.refreshGlobalSmartDownloads(session: session) { canCheckDownloadEvents(session) }
    }

    private func refreshDownloadsOnConnection() async {
        guard kidsModePolicy.allows(.downloads), scenePhase == .active, let session else { return }
        var wasConnected = false
        for await connected in OfflineDownloadConnection.changes() {
            if connected && !wasConnected {
                if session.kind == .plex, let policy = try? await PlexDownloadClient(
                    server: MediaServer(session: session)
                ).isAllowed() {
                    plexDownloadsAllowed = policy
                }
                await downloads.refreshOfflinePlaybackProgress(session: session, includeSynced: false)
                requestTimedManualRemoval()
                await downloads.refreshSmartDownloads(session: session)
                await downloads.refreshFollowedEpisodes(session: session) { authorizesAutoDownload(session) }
                await downloads.refreshGlobalSmartDownloads(session: session) { authorizesAutoDownload(session) }
                await downloads.restoreOfflineSubtitles(session: session)
            }
            wasConnected = connected
        }
    }

    private func refreshDownloadsOnWiFi() async {
        guard scenePhase == .active, downloads.wifiAvailability == .available,
              kidsModePolicy.allows(.downloads), let session, accounts.active?.accountID == session.accountID,
              downloads.wifiOnlyEnabled(for: session.accountID) else { return }
        await downloads.refreshSmartDownloads(session: session)
        await downloads.refreshFollowedEpisodes(session: session) { authorizesAutoDownload(session) }
        await downloads.refreshGlobalSmartDownloads(session: session) { authorizesAutoDownload(session) }
    }
    #endif

    @ViewBuilder private var playbackSurface: some View {
        #if os(tvOS)
        let album = tvAlbumBrowsing.flatMap { authorizesTVAlbumBrowsing($0) ? $0 : nil }
        let blocksBrowsing = playback != nil && album?.isMinimized != true
        ZStack {
            browsingSurface
                .environment(\.tvPlaybackIsPresented, blocksBrowsing)
                .environment(\.tvGuidePlaybackReturn, playback == nil ? tvGuidePlaybackReturn : nil)
                .disabled(blocksBrowsing)
                .opacity(blocksBrowsing ? 0 : 1)
                .accessibilityHidden(blocksBrowsing)
            if let playback, let album {
                queuePlayer(for: playback, onClose: dismissTVPlayback, albumBrowsing: .init(
                    scope: album, authorizes: { authorizesTVAlbumBrowsing(album) }, allowsAlbumTransport: {
                        playback.containerKind == .album && playback.syncPlay == nil && playback.watchParty == nil
                            && syncPlay?.group == nil
                    }, allowsPrivateMusicPlaylistRepeat: {
                        playback.containerKind == .playlist && playback.syncPlay == nil && playback.watchParty == nil
                            && syncPlay?.group == nil
                    }, makeAlbumRadioPlayback: playback.containerKind == .album ? { item in
                        guard authorizesTVAlbumBrowsing(album), kidsModePolicy.allows(item) else { return nil }
                        return makeRequest(for: item, startAtBeginning: true)
                    } : nil
                ))
                .id(album.presentationID)
                .environment(\.colorScheme, .dark)
                .preferredColorScheme(album.isMinimized ? nil : .dark)
                .frame(width: album.isMinimized ? 0 : nil, height: album.isMinimized ? 0 : nil)
                .opacity(album.isMinimized ? 0 : 1)
                .allowsHitTesting(!album.isMinimized)
                .accessibilityHidden(album.isMinimized)
            } else if let playback, tvAlbumBrowsing?.presentationID != playback.tvPresentationID {
                player(for: playback, onClose: dismissTVPlayback)
                    .id(playback.id)
            }
        }
        .onChange(of: playback?.id) { previous, current in
            if previous != nil && current == nil { playbackDismissed() }
        }
        .onChange(of: playback?.tvPresentationID) {
            if let tvAlbumBrowsing, tvAlbumBrowsing.presentationID != playback?.tvPresentationID { clearTVAlbumBrowsing() }
        }
        .onChange(of: accounts.activeProfileRevision) {
            tvRemoteSearchReturn = nil
            if let tvAlbumBrowsing, !authorizesTVAlbumBrowsing(tvAlbumBrowsing) {
                if playback?.tvPresentationID == tvAlbumBrowsing.presentationID { playback = nil }
                clearTVAlbumBrowsing()
            }
        }
        .onChange(of: focusedTVAlbumBrowseTab) { _, destination in
            guard let destination, selectedTab == destination, let album, album.isMinimized else { return }
            tvAlbumReturnTab = destination
        }
        #else
        let album = albumBrowsing.flatMap { authorizesAlbumBrowsing($0) ? $0 : nil }
        let showingAlbum = album?.isMinimized == false
        ZStack {
            browsingSurface
                .disabled(showingAlbum)
                .opacity(showingAlbum ? 0 : 1)
                .accessibilityHidden(showingAlbum)
            if let album, let playback {
                queuePlayer(for: playback, onClose: { closeAlbumBrowsing(album) }, albumBrowsing: .init(
                    scope: album, authorizes: { authorizesAlbumBrowsing(album) }, allowsAlbumTransport: {
                        playback.containerKind == .album && playback.syncPlay == nil && playback.watchParty == nil
                            && syncPlay?.group == nil
                    }, allowsPrivateMusicPlaylistRepeat: {
                        playback.containerKind == .playlist && playback.syncPlay == nil && playback.watchParty == nil
                            && syncPlay?.group == nil
                    }, makeAlbumRadioPlayback: playback.containerKind == .album ? { item in
                        guard authorizesAlbumBrowsing(album), kidsModePolicy.allows(item) else { return nil }
                        return makeRequest(for: item, startAtBeginning: true)
                    } : nil
                ))
                .id(album.presentationID)
                .environment(\.colorScheme, .dark)
                .frame(width: album.isMinimized ? 0 : nil, height: album.isMinimized ? 0 : nil)
                .opacity(album.isMinimized ? 0 : 1)
                .allowsHitTesting(!album.isMinimized)
                .accessibilityHidden(album.isMinimized)
            }
        }
        .preferredColorScheme(showingAlbum ? .dark : nil)
        .overlay(alignment: .top) { AchievementForegroundBannerLayer(surface: .browsing) }
        .fullScreenCover(item: browsingPlayback, onDismiss: playbackDismissed, content: normalPlaybackCover)
        .fullScreenCover(item: presentedGuideRecordings, content: guideRecordingsScreen)
        .confirmationDialog("Playback Controls", isPresented: Binding(
            get: { inlineAlbumMenu != nil },
            set: { if !$0 { albumInlineMenuPlaybackID = nil } }
        ), titleVisibility: .hidden, presenting: inlineAlbumMenu) { menu in
            Button("Next") { advanceAlbumAccessory(menu.album, player: menu.player) }
                .disabled(menu.album.next == nil)
            Button("Stop", role: .destructive) { stopAlbumAccessory(menu.album, player: menu.player) }
            Button("Cancel", role: .cancel) {}
        }
        .alert("Jellyfin couldn’t confirm that the current title stopped.", isPresented: Binding(
            get: { album?.isMinimized == true && album?.stopRejected == true },
            set: { if !$0 { album?.stopRejected = false } }
        )) { Button("OK", role: .cancel) {} }
        #endif
    }

    @ViewBuilder private var browsingSurface: some View {
        #if os(iOS)
        let overlayBlocksBrowsing = quickLook?.placement == .drawer || retiringTabletQuickLookSheet != nil
        #else
        let overlayBlocksBrowsing = quickLook?.placement == .drawer
        #endif
        let surface = tabs
            .id(kidsModePolicy.enabled)
            .environment(\.quickLookRouter, NativeQuickLookRouter(style: preferredDetailStyle, present: presentQuickLook))
            .allowsHitTesting(!overlayBlocksBrowsing)
            .accessibilityHidden(overlayBlocksBrowsing)
            .overlay {
                if let preview = quickLook, preview.placement == .drawer {
                    NativeQuickLookDrawer(close: { performQuickLookAction(preview) }, content: quickLookDetail(preview))
                        .allowsHitTesting(!playbackObscuresBrowsing)
                        .accessibilityHidden(playbackObscuresBrowsing)
                        .transition(.move(edge: .trailing))
                }
            }
            .onGeometryChange(for: NativeQuickLookPlacement.self) { geometry in
                #if os(tvOS)
                .drawer
                #else
                NativeQuickLookPlacement.preferred(for: geometry.size)
                #endif
            } action: {
                quickLookPlacement = $0
                #if os(iOS)
                adaptTabletQuickLook()
                #endif
            }
        #if os(iOS)
        surface
            .onChange(of: playbackObscuresBrowsing) { _, obscured in
                if !obscured { adaptTabletQuickLook() }
            }
            .sheet(item: quickLookSheet, onDismiss: finishQuickLook) { preview in
                quickLookDetail(preview)
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("detail.quickLook.sheet")
                    .allowsHitTesting(!playbackObscuresBrowsing && retiringTabletQuickLookSheet == nil)
                    .accessibilityHidden(playbackObscuresBrowsing || retiringTabletQuickLookSheet != nil)
                    .presentationDetents([.fraction(0.88), .large])
                    .presentationDragIndicator(.visible)
                    .fullScreenCover(item: coverPlayback, onDismiss: playbackDismissed) { playback in
                        player(for: playback).id(playback.id)
                    }
            }
        #else
        surface
        #endif
    }

    private var playbackObscuresBrowsing: Bool {
        #if os(iOS)
        if let albumBrowsing, albumBrowsing.isMinimized, authorizesAlbumBrowsing(albumBrowsing) { return false }
        #elseif os(tvOS)
        if let tvAlbumBrowsing, tvAlbumBrowsing.isMinimized, authorizesTVAlbumBrowsing(tvAlbumBrowsing) { return false }
        #endif
        return playback != nil
    }

    #if os(iOS)
    private var achievementObservedSurface: some View {
        sessionSurface
            .onChange(of: achievementMessageSurface, initial: true) { _, _ in updateAchievementMessageSurface() }
            .onChange(of: foregroundAchievementMessages?.scope) { _, _ in updateAchievementMessageSurface() }
    }

    private func normalPlaybackCover(_ playback: PresentedPlayback) -> some View {
        player(for: playback).id(playback.id)
            .overlay(alignment: .top) {
                if foregroundMovieID == playback.phonePresentationID {
                    AchievementForegroundBannerLayer(surface: .movie(playback.phonePresentationID))
                }
            }
            .onAppear {
                guard let session, playback.request.isMovie, playback.request.matchesServerSession(session),
                      playback.request.localURL == nil, playback.cinemaMode == nil,
                      playback.syncPlay == nil, playback.watchParty == nil else { return }
                foregroundMovieID = playback.phonePresentationID
            }
            .onDisappear {
                if foregroundMovieID == playback.phonePresentationID { foregroundMovieID = nil }
            }
    }

    private var achievementMessageSurface: AchievementForegroundMessages.Surface {
        if let playback {
            return foregroundMovieID == playback.phonePresentationID ? .movie(playback.phonePresentationID) : .covered
        }
        return .browsing
    }

    private func updateAchievementMessageSurface() {
        guard let session, let foregroundAchievementMessages, let scope = foregroundAchievementMessages.scope,
              scope.session == session, scope.allows(in: accounts) else { return }
        foregroundAchievementMessages.setSurface(achievementMessageSurface, scope: scope)
    }

    private func authorizesAlbumBrowsing(_ album: AlbumBrowsing) -> Bool {
        albumBrowsing === album && playback?.phonePresentationID == album.presentationID
            && session == album.owner && accounts.active == album.owner && accounts.activeProfileRevision == album.revision
            && !kidsModePolicy.enabled
    }

    private func closeAlbumBrowsing(_ album: AlbumBrowsing) {
        guard albumBrowsing === album else { return }
        albumBrowsing = nil
        albumInlineMenuPlaybackID = nil
        if playback?.phonePresentationID == album.presentationID {
            playback = nil
            playbackDismissed()
        }
    }

    private var coverPlayback: Binding<PresentedPlayback?> {
        Binding {
            guard let playback, albumBrowsing?.presentationID != playback.phonePresentationID else { return nil }
            return playback
        } set: { updated in
            if let albumBrowsing, playback?.phonePresentationID == albumBrowsing.presentationID { return }
            playback = updated
        }
    }

    private var browsingPlayback: Binding<PresentedPlayback?> {
        Binding {
            quickLook?.placement == .sheet || guideRecordingsHandoff?.ready == true ? nil : coverPlayback.wrappedValue
        } set: { coverPlayback.wrappedValue = $0 }
    }

    private var quickLookSheet: Binding<PresentedQuickLook?> {
        Binding(get: {
            quickLook?.placement == .sheet && retiringTabletQuickLookSheet == nil ? quickLook : nil
        }, set: { presented in
            if quickLook?.placement == .sheet && retiringTabletQuickLookSheet == nil { quickLook = presented }
        })
    }

    private func authorizesTabletQuickLook(_ scope: TabletQuickLookScope, item: MediaItem) -> Bool {
        selectedTab == .search && session == scope.owner && accounts.active == scope.owner
            && accounts.activeProfileRevision == scope.revision && kidsModePolicy.allows(item)
    }

    private func discardStaleTabletQuickLook() {
        guard let preview = quickLook, let scope = preview.tabletScope,
              !authorizesTabletQuickLook(scope, item: preview.request.item) else { return }
        afterQuickLook = nil
        quickLook = nil
    }

    private func adaptTabletQuickLook() {
        guard retiringTabletQuickLookSheet == nil, !playbackObscuresBrowsing,
              var preview = quickLook, let scope = preview.tabletScope, preview.placement != quickLookPlacement,
              authorizesTabletQuickLook(scope, item: preview.request.item) else { return }
        if preview.placement == .sheet {
            // Keep the authorized request while SwiftUI retires its native sheet.
            retiringTabletQuickLookSheet = scope.id
        } else {
            preview.placement = quickLookPlacement
            quickLook = preview
        }
    }
    #endif

    private func presentQuickLook(_ request: NativeQuickLookRequest) {
        guard kidsModePolicy.allows(request.item) else { return }
        #if os(iOS)
        guard retiringTabletQuickLookSheet == nil else { return }
        var preview = PresentedQuickLook(request: request, placement: quickLookPlacement)
        if request.adaptsIPadSearchTitle, UIDevice.current.userInterfaceIdiom == .pad,
           let session, session.kind == .jellyfin {
            let scope = TabletQuickLookScope(owner: session, revision: accounts.activeProfileRevision)
            guard authorizesTabletQuickLook(scope, item: request.item) else { return }
            preview.tabletScope = scope
        }
        #else
        let preview = PresentedQuickLook(request: request, placement: .drawer)
        #endif
        if preview.placement == .drawer { withAnimation(.smooth) { quickLook = preview } }
        else { quickLook = preview }
    }

    private func quickLookDetail(_ preview: PresentedQuickLook) -> some View {
        detail(preview.request.item, open: { item in
            performQuickLookAction(preview) { preview.request.openOther(item) }
        })
        .environment(\.quickLookActions, NativeQuickLookActions(placement: preview.placement,
            openFull: { performQuickLookAction(preview, then: preview.request.openFull) },
            close: { performQuickLookAction(preview) }))
    }

    private func performQuickLookAction(_ preview: PresentedQuickLook, then action: (() -> Void)? = nil) {
        #if os(iOS)
        if let scope = preview.tabletScope {
            guard quickLook?.tabletScope?.id == scope.id, authorizesTabletQuickLook(scope, item: preview.request.item)
            else { return }
            if let action {
                closeQuickLook {
                    if authorizesTabletQuickLook(scope, item: preview.request.item) { action() }
                }
                return
            }
        }
        #endif
        closeQuickLook(then: action)
    }

    private func closeQuickLook(then action: (() -> Void)? = nil) {
        guard let quickLook else { return }
        if quickLook.placement == .sheet {
            afterQuickLook = action
            self.quickLook = nil
        } else {
            withAnimation(.smooth) { self.quickLook = nil }
            action?()
        }
    }

    private func finishQuickLook() {
        #if os(iOS)
        if let retired = retiringTabletQuickLookSheet {
            retiringTabletQuickLookSheet = nil
            if var preview = quickLook, let scope = preview.tabletScope, scope.id == retired {
                if authorizesTabletQuickLook(scope, item: preview.request.item) {
                    if !playbackObscuresBrowsing { preview.placement = quickLookPlacement }
                    quickLook = preview
                } else {
                    quickLook = nil
                }
                return
            }
        }
        #endif
        let action = afterQuickLook
        afterQuickLook = nil
        action?()
    }

    @ViewBuilder
    private func player(for playback: PresentedPlayback, onClose: (() -> Void)? = nil) -> some View {
        if let syncPlay = playback.syncPlay {
            NativePlayerView(request: playback.request, onFinish: { _ in
                playbackFinished(playback.request)
                if !syncPlay.isDetached {
                    Task { await syncPlay.coordinator.finished(syncPlay.selection) }
                }
            }, onPosition: { ticks in
                playbackPositionChanged(playback.request, ticks)
            }, onClose: onClose, syncPlay: syncPlay)
        } else if let watchParty = playback.watchParty {
            NativePlayerView(request: playback.request, onFinish: { _ in
                playbackFinished(playback.request)
            }, onPosition: { ticks in
                playbackPositionChanged(playback.request, ticks)
            }, onClose: onClose, watchParty: watchParty)
        } else {
            queuePlayer(for: playback, onClose: onClose)
        }
    }

    private func queuePlayer(for playback: PresentedPlayback, onClose: (() -> Void)?,
                             albumBrowsing: AlbumBrowsingPlaybackActions? = nil) -> some View {
        let selection = playback.automationSelection
        let automation = accounts.playbackAutomation(for: selection.scope)
        #if os(iOS)
        let downloadedEpisodes = downloadedEpisodeQueue(for: playback)
        #else
        let downloadedEpisodes: QueuePlayerView.DownloadedEpisodeQueue? = nil
        #endif
        return QueuePlayerView(
            request: playback.request,
            autoplay: playback.continuousPlayback || automation.autoplay,
            automation: automation,
            authorizesAutomation: { accounts.isCurrentPlaybackAutomation(selection) && kidsModePolicy.allows(.play) },
            allowRepeats: playback.containerKind == .playlist,
            offersNativeQueue: playback.containerKind == .collection,
            requiresAudiobookStop: playback.jellyfinAudiobookLeaf != nil,
            preceding: playback.savedSeason?.preceding
                ?? kidsModePolicy.visibleItems(playback.plannedPreceding).map { makeRequest(for: $0, startAtBeginning: true) },
            loadUpcoming: {
                if let savedSeason = playback.savedSeason { return (savedSeason.upcoming, false) }
                let upcoming: [MediaItem]
                var audiobookListingIsComplete = false
                if let leaf = playback.jellyfinAudiobookLeaf {
                    guard !Task.isCancelled, let server = catalog.server, accounts.active == server.session,
                          accounts.isCurrentPlaybackAutomation(selection),
                          let continuation = try? await server.audiobookSiblingContinuation(after: leaf),
                          !Task.isCancelled, accounts.active == server.session,
                          accounts.isCurrentPlaybackAutomation(selection) else { return ([], false) }
                    upcoming = continuation.files
                    audiobookListingIsComplete = continuation.listingIsComplete
                } else if let episode = playback.episode {
                    let episodes = await catalog.episodeQueue(after: episode)
                    upcoming = episodes.isEmpty ? playback.plannedUpcoming : episodes
                } else {
                    upcoming = playback.plannedUpcoming
                }
                let requests = kidsModePolicy.visibleItems(upcoming).map {
                    makeRequest(for: $0, startAtBeginning: true)
                }
                return (requests, audiobookListingIsComplete)
            },
            onFinish: { request in
                playbackFinished(request)
                #if os(iOS)
                if let duration = request.runtimeTicks {
                    recordWatchedDownload(request, ticks: duration, in: playback)
                }
                #endif
            }, onPosition: { request, ticks in
                playbackPositionChanged(request, ticks, presentation: playback)
                #if os(iOS)
                recordWatchedDownload(request, ticks: ticks, in: playback)
                #endif
            }, onActiveRequest: timedRemovalPlaybackAction(for: playback), onClose: onClose,
            remoteSignal: remoteSignal, catalog: catalog, liveTVSession: session,
            loadCinemaPrerolls: cinemaPrerollLoader(for: playback),
            episodeBrowserProfile: session,
            episodeBrowserAccess: { accounts.active == session && kidsModePolicy.allows(.play) },
            makeEpisodePlayback: { makeRequest(for: $0, startAtBeginning: true) },
            downloadedEpisodeQueue: downloadedEpisodes,
            onOpenGuideRecordings: guideRecordingsAction(for: playback),
            onOpenCastPerson: castPersonAction(for: playback),
            makeRecordingPlayback: { item, resumeTicks in
                makeRequest(itemID: item.id, title: item.name, resumeTicks: resumeTicks,
                            runtimeTicks: item.runtimeTicks, activeRecording: item.activeRecording)
            },
            syncPlayAlbum: syncPlayAlbumContext(for: playback),
            albumBrowsing: albumBrowsing
        )
        .environment(remoteVolume)
    }

    private func syncPlayAlbumContext(for presented: PresentedPlayback) -> SyncPlayAlbumContext? {
        #if os(iOS) || os(tvOS)
        #if os(iOS)
        guard UIDevice.current.userInterfaceIdiom == .phone else { return nil }
        #endif
        guard presented.containerKind == .album, let session, session.kind == .jellyfin,
              let syncPlay, presented.request.matchesServerSession(session)
        else { return nil }
        #if os(iOS)
        guard syncPlay.group == nil else { return nil }
        #endif
        let revision = accounts.activeProfileRevision
        return SyncPlayAlbumContext(coordinator: syncPlay, server: session, isCurrent: {
            guard accounts.active == session, accounts.activeProfileRevision == revision, !kidsModePolicy.enabled
            else { return false }
            #if os(tvOS)
            return playback?.tvPresentationID == presented.tvPresentationID
            #else
            return playback?.phonePresentationID == presented.phonePresentationID
            #endif
        })
        #else
        return nil
        #endif
    }

    private func cinemaPrerollLoader(for playback: PresentedPlayback) -> (@MainActor () async -> [PlaybackRequest])? {
        guard playback.cinemaMode != nil else { return nil }
        return { await loadCinemaPrerolls(for: playback) }
    }

    private func castPersonAction(for presented: PresentedPlayback) -> ((MediaItem.Person) -> Bool)? {
        #if os(tvOS)
        let originatingTab = selectedTab
        guard [.home, .libraries, .search].contains(originatingTab) else { return nil }
        return { person in
            guard selectedTab == originatingTab, playback?.tvPresentationID == presented.tvPresentationID,
                  accounts.isCurrentPlaybackAutomation(presented.automationSelection),
                  let session, session.kind == .jellyfin, presented.request.matchesServerSession(session) else { return false }
            let destination = NotifiedLibraryItem(item: person.catalogItem, session: session, companion: nil,
                                                   profileRevision: accounts.activeProfileRevision, fromPlaybackCast: true)
            guard canOpenNotificationLibraryItem(destination) else { return false }
            dismissTVPlayback()
            notifiedTab = originatingTab
            notifiedLibraryItem = destination
            return true
        }
        #else
        nil
        #endif
    }

    #if os(tvOS)
    private func dismissTVPlayback() { playback = nil }

    private func authorizesTVAlbumBrowsing(_ album: AlbumBrowsing) -> Bool {
        tvAlbumBrowsing === album && playback?.tvPresentationID == album.presentationID && session == album.owner
            && accounts.active == album.owner && accounts.activeProfileRevision == album.revision && !kidsModePolicy.enabled
    }

    private func clearTVAlbumBrowsing() {
        if selectedTab == .nowPlaying { selectedTab = tvAlbumReturnTab }
        tvAlbumBrowsing = nil
    }

    private func reopenTVAlbum(_ album: AlbumBrowsing, player: NativePlayerSession) {
        guard authorizesTVAlbumBrowsing(album), selectedTab == .nowPlaying, album.isMinimized, album.player === player else { return }
        selectedTab = tvAlbumReturnTab
        album.isMinimized = false
    }

    private func tvNowPlaying(_ album: AlbumBrowsing) -> some View {
        NavigationStack {
            VStack(alignment: .leading) {
                if let player = album.player {
                    Button { reopenTVAlbum(album, player: player) } label: {
                        VStack(alignment: .leading, spacing: 12) {
                            Text(player.request.title).font(.title2.weight(.semibold))
                            Label("Open player", systemImage: "play.rectangle")
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                    }
                    .accessibilityLabel("Open player")
                    .accessibilityValue(player.request.title)
                    .accessibilityIdentifier("playback.tv.album.reopen")
                } else {
                    ProgressView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .focusSection()
            .navigationTitle("Now Playing")
        }
    }
    #endif

    private func guideRecordingsAction(for presented: PresentedPlayback) -> (() -> Void)? {
        #if os(iOS)
        guard UIDevice.current.userInterfaceIdiom == .phone, presented.request.isLive,
              let session, session.kind == .jellyfin, presented.request.matchesServerSession(session),
              selectedTab == .home || selectedTab == .libraries else { return nil }
        let handoff = GuideRecordingsHandoff(tab: selectedTab, viewer: session, revision: accounts.activeProfileRevision)
        guard authorizesGuideRecordings(handoff) else { return nil }
        return {
            guard playback?.phonePresentationID == presented.phonePresentationID else { return }
            if authorizesGuideRecordings(handoff) { guideRecordingsHandoff = handoff }
            playback = nil
        }
        #else
        return nil
        #endif
    }

    #if os(iOS)
    private func authorizesGuideRecordings(_ handoff: GuideRecordingsHandoff) -> Bool {
        selectedTab == handoff.tab && session == handoff.viewer && accounts.active == handoff.viewer
            && accounts.activeProfileRevision == handoff.revision
            && kidsModePolicy.allows(.liveTV) && kidsModePolicy.allows(.play)
    }
    private var presentedGuideRecordings: Binding<GuideRecordingsHandoff?> {
        Binding {
            guard let handoff = guideRecordingsHandoff, handoff.ready,
                  authorizesGuideRecordings(handoff) else { return nil }
            return handoff
        } set: { guideRecordingsHandoff = $0 }
    }

    private func guideRecordingsScreen(_ handoff: GuideRecordingsHandoff) -> some View {
        // A separate stack retains both view-based and value-based links in the originating tab.
        NavigationStack {
            if authorizesGuideRecordings(handoff) {
                LiveTVDestinationView(destination: .recordings, client: LiveTVClient(session: handoff.viewer)) {
                    item, _, ticks in
                    guard authorizesGuideRecordings(handoff), guideRecordingsHandoff?.id == handoff.id,
                          playback == nil else { return }
                    play(itemID: item.id, title: item.name, resumeTicks: ticks, runtimeTicks: item.runtimeTicks,
                         activeRecording: item.activeRecording, recordingPlaybackReturn: item.recordingPlaybackReturn)
                }
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("Back", systemImage: "chevron.backward") { guideRecordingsHandoff = nil }
                            .accessibilityIdentifier("liveGuide.recordings.back")
                    }
                }
            }
        }
        .fullScreenCover(item: coverPlayback, onDismiss: playbackDismissed) { playback in
            player(for: playback).id(playback.id)
        }
    }
    #endif

    @ViewBuilder private var tabs: some View {
        #if os(iOS)
        let album = albumBrowsing.flatMap { $0.isMinimized && authorizesAlbumBrowsing($0) ? $0 : nil }
        if #available(iOS 26.1, *) {
            catalogTabs.tabViewBottomAccessory(isEnabled: album?.player != nil) {
                if let album, let player = album.player { albumAccessory(album, player: player) }
            }
        } else {
            catalogTabs.safeAreaInset(edge: .bottom, spacing: 0) {
                if let album, let player = album.player {
                    albumAccessory(album, player: player).background(.bar)
                }
            }
        }
        #else
        catalogTabs
        #endif
    }

    #if os(iOS)
    private func albumAccessory(_ album: AlbumBrowsing, player: NativePlayerSession) -> some View {
        IPhoneAlbumAccessory(player: player, hasNext: album.next != nil, pending: album.command != nil,
                             canControl: { canControlAlbumAccessory(album, player: player) },
            open: {
                guard authorizesAlbumBrowsing(album), album.player === player, album.isMinimized, album.command == nil else { return }
                album.isMinimized = false
            }, toggle: {
                guard canControlAlbumAccessory(album, player: player) else { return }
                player.togglePlayback()
            }, next: {
                advanceAlbumAccessory(album, player: player)
            }, stop: {
                stopAlbumAccessory(album, player: player)
            }, showActions: {
                guard canControlAlbumAccessory(album, player: player) else { return }
                albumInlineMenuPlaybackID = album.playbackID
            }
        )
    }

    private var inlineAlbumMenu: (album: AlbumBrowsing, player: NativePlayerSession)? {
        guard let album = albumBrowsing, let selected = albumInlineMenuPlaybackID, album.playbackID == selected,
              let player = album.player, canControlAlbumAccessory(album, player: player) else { return nil }
        return (album, player)
    }

    private func advanceAlbumAccessory(_ album: AlbumBrowsing, player: NativePlayerSession) {
        guard canControlAlbumAccessory(album, player: player), let playbackID = album.playbackID,
              let target = album.next else { return }
        album.command = .next(id: UUID(), playbackID: playbackID, target: target)
    }

    private func stopAlbumAccessory(_ album: AlbumBrowsing, player: NativePlayerSession) {
        guard canControlAlbumAccessory(album, player: player), let playbackID = album.playbackID else { return }
        album.command = .stop(id: UUID(), playbackID: playbackID)
    }

    private func canControlAlbumAccessory(_ album: AlbumBrowsing, player: NativePlayerSession) -> Bool {
        authorizesAlbumBrowsing(album) && album.player === player && album.isMinimized && album.command == nil
            && player.canConfirmJellyfinStopForQueueSelection && !player.player.isExternalPlaybackActive
    }
    #endif

    private var catalogTabs: some View {
        TabView(selection: $selectedTab) {
            Tab("Home", systemImage: "house", value: DestinationTab.home) {
                CatalogNavigation(initialItem: initialRestoredJellyfinTitle ?? (selectedTab == .home ? initialFederatedItem : nil),
                                  initialGenre: initialFederatedGenre, initialPlayback: initialFederatedPlayback, genreCatalog: catalog,
                                  opensInitialHomeActivityDetails: initialRestoredJellyfinTitle != nil || opensInitialFederatedHomeActivityDetails,
                                  initialDetailStyle: preferredDetailStyle,
                                  detail: detail, remote: homeRemote, remoteEnabled: remoteControlActive,
                                  notifiedItem: notifiedItem(for: .home), canOpenNotifiedItem: canOpenNotificationLibraryItem) { open in
                    HomeView(catalog: catalog, accounts: accounts,
                             allowsFeaturedRotation: selectedTab == .home && playback == nil && quickLook == nil && !screensaverShowing,
                             open: open, playLiveTV: { item, origin, isLive, resumeTicks in
                                 guard kidsModePolicy.allows(.liveTV), accounts.active == origin, session == origin else { return }
                                 play(itemID: item.id, title: item.name, resumeTicks: resumeTicks,
                                      runtimeTicks: item.runtimeTicks, isLive: isLive, activeRecording: item.activeRecording,
                                      recordingPlaybackReturn: item.recordingPlaybackReturn)
                             })
                        #if os(tvOS)
                        .sheet(isPresented: $showHomeAccounts) {
                            NavigationStack {
                                SignInView(accounts: accounts, cancel: { showHomeAccounts = false })
                            }
                        }
                        #endif
                        .toolbar {
                            #if os(tvOS)
                            if let session, session.kind == .jellyfin, accounts.active == session, !kidsModePolicy.enabled {
                                ToolbarItem {
                                    Button("Switch or Add Account", systemImage: "person.crop.circle") {
                                        showHomeAccounts = true
                                    }
                                    .accessibilityIdentifier("home.account")
                                }
                            }
                            #endif
                            if !kidsModePolicy.enabled {
                                #if os(iOS)
                                ToolbarItem(placement: .topBarLeading) { ServerMessagesHomeButton() }
                                #else
                                ToolbarItem { ServerMessagesHomeButton() }
                                #endif
                            }
                            if let watchParties, watchParties.available, !kidsModePolicy.enabled {
                                ToolbarItem {
                                    NavigationLink {
                                        MoonbaseWatchPartiesView(coordinator: watchParties)
                                    } label: {
                                        Label("Watch Parties", systemImage: "person.2.badge.plus")
                                    }
                                    .accessibilityIdentifier("watchParty.home")
                                }
                            }
                            if let syncPlay, !kidsModePolicy.enabled {
                                ToolbarItem {
                                    NavigationLink {
                                        SyncPlayGroupsView(coordinator: syncPlay)
                                    } label: {
                                        Label("Watch Together", systemImage: "person.2.wave.2")
                                    }
                                    .accessibilityIdentifier("syncPlay.home")
                                }
                            }
                        }
                        .navigationDestination(for: LocalHomeGenreRoute.self) { route in
                            if accounts.active?.accountID == route.accountID,
                               accounts.activeProfileRevision == route.profileRevision,
                               GenreLibraryFilterView.isAvailable(catalog: catalog, accounts: accounts, policy: kidsModePolicy) {
                                GenreLibraryFilterView(catalog: catalog, accounts: accounts, genre: route.genre, open: open)
                                    #if os(tvOS)
                                    .onExitCommand { _ = homeRemote.back() }
                                    #endif
                            }
                        }
                }
                .task {
                    if selectedTab == .home {
                        initialRestoredJellyfinTitle = nil
                        initialFederatedItem = nil
                        initialFederatedGenre = nil
                        initialFederatedPlayback = nil
                        opensInitialFederatedHomeActivityDetails = false
                    }
                }
                #if os(tvOS)
                .focusedValue(\.tvAlbumBrowseTab, DestinationTab.home)
                #endif
            }
            if kidsModePolicy.allows(.libraries) {
                Tab("Libraries", systemImage: "rectangle.stack", value: DestinationTab.libraries) {
                    CatalogNavigation(initialItem: selectedTab == .libraries ? initialFederatedItem : nil,
                                      iPadMovieFolderCatalog: catalog, opensInitialLinkedLibraryDetails: session?.kind == .jellyfin,
                                      initialDetailStyle: preferredDetailStyle,
                                      detail: detail, remote: librariesRemote, remoteEnabled: remoteControlActive,
                                      notifiedItem: notifiedItem(for: .libraries), canOpenNotifiedItem: canOpenNotificationLibraryItem) { open in
                        LibrariesView(catalog: catalog, accounts: accounts, open: open)
                            .toolbar {
                                if kidsModePolicy.allows(.liveTV), let session, session.kind != .plex {
                                    ToolbarItem {
                                        NavigationLink {
                                            let revision = accounts.activeProfileRevision
                                            let authorized = {
                                                accounts.active == session && accounts.activeProfileRevision == revision
                                                    && kidsModePolicy.allows(.liveTV)
                                            }
                                            LiveTVView(session: session, authorizesFilteredChannelWatch: authorized) {
                                                item, isLive, resumeTicks in
                                                guard authorized() else { return }
                                                play(itemID: item.id, title: item.name, resumeTicks: resumeTicks,
                                                     runtimeTicks: isLive ? nil : item.runtimeTicks, isLive: isLive,
                                                     activeRecording: item.activeRecording, recordingPlaybackReturn: item.recordingPlaybackReturn)
                                            }
                                            .id(revision)
                                        } label: {
                                            Label("Live TV", systemImage: "tv")
                                        }
                                    }
                                }
                            }
                    }
                    .task { if selectedTab == .libraries { initialFederatedItem = nil } }
                    #if os(tvOS)
                    .focusedValue(\.tvAlbumBrowseTab, DestinationTab.libraries)
                    #endif
                }
            }
            #if os(iOS)
            if kidsModePolicy.allows(.downloads), showDownloads {
                Tab("Downloads", systemImage: "arrow.down.circle", value: DestinationTab.downloads) {
                    NavigationStack {
                        DownloadsView(library: downloads, accountID: accountID, session: session, play: playDownload,
                                      playSavedShowEpisode: playSavedShowEpisode)
                    }
                }
            }
            #endif
            Tab("Settings", systemImage: "gearshape", value: DestinationTab.settings) {
                NavigationStack {
                    MoonfinSettingsView(accounts: accounts, demo: demo, syncPlay: syncPlay, watchParties: watchParties) {
                        screensaverPreviewRequest = UUID()
                    }
                }
                .environment(\.catalogOpenFullDetails, { item in
                    guard let session, session.kind == .jellyfin else { return }
                    openLibraryItem(.init(item: item, session: session, companion: nil))
                })
                #if os(tvOS)
                .focusedValue(\.tvAlbumBrowseTab, DestinationTab.settings)
                #endif
            }
            #if os(iOS)
            Tab(value: DestinationTab.search, role: .search) {
                CatalogNavigation(initialItem: selectedTab == .search ? initialFederatedItem : nil,
                                  adaptsIPadSearchTitleQuickLook: UIDevice.current.userInterfaceIdiom == .pad && session?.kind == .jellyfin,
                                  initialDetailStyle: preferredDetailStyle,
                                  detail: detail, remote: searchRemote, remoteEnabled: remoteControlActive) { open in
                    makeSearchView(open: open)
                }
                .task { if selectedTab == .search { initialFederatedItem = nil } }
            }
            #else
            Tab("Search", systemImage: "magnifyingglass", value: DestinationTab.search) {
                CatalogNavigation(initialItem: selectedTab == .search ? initialFederatedItem : nil,
                                  initialDetailStyle: preferredDetailStyle,
                                  detail: detail, remote: searchRemote, remoteEnabled: remoteControlActive,
                                  notifiedItem: notifiedItem(for: .search), canOpenNotifiedItem: canOpenNotificationLibraryItem) { open in
                    makeSearchView(open: open)
                }
                .task { if selectedTab == .search { initialFederatedItem = nil } }
                .focusedValue(\.tvAlbumBrowseTab, DestinationTab.search)
            }
            #endif
            #if os(tvOS)
            if let tvAlbumBrowsing, tvAlbumBrowsing.isMinimized, authorizesTVAlbumBrowsing(tvAlbumBrowsing) {
                Tab("Now Playing", systemImage: "music.note", value: DestinationTab.nowPlaying) {
                    tvNowPlaying(tvAlbumBrowsing)
                }
            }
            #endif
        }
        #if os(iOS)
        .tabViewStyle(.sidebarAdaptable)
        .tabBarMinimizeBehavior(.onScrollDown)
        #endif
    }

    private func makeSearchView(open: @escaping (MediaItem) -> Void) -> SearchView {
        var search = SearchView(catalog: catalog, accounts: accounts, open: open, remoteInput: remoteSearchInput)
        #if os(iOS)
        guard UIDevice.current.userInterfaceIdiom == .phone else { return search }
        #endif
        search.playTVTitleFromSearch = { intent in await playAuthorizedSearchTVTitle(intent) }
        search.playMovieFromSearch = { intent in await playAuthorizedCatalogMovie(intent) }
        return search
    }

    private func canOpenNotificationLibraryItem(_ request: NotifiedLibraryItem) -> Bool {
        accounts.active == request.session && session == request.session
            && (request.profileRevision == nil || request.profileRevision == accounts.activeProfileRevision)
            && accounts.plexFeatureMoonbaseEndpoint(for: request.session) == request.companion
            && !kidsModePolicy.enabled && kidsModePolicy.allows(.libraries) && kidsModePolicy.allows(request.item)
    }

    private func notifiedItem(for tab: DestinationTab) -> Binding<NotifiedLibraryItem?> {
        Binding(get: { notifiedTab == tab ? notifiedLibraryItem : nil }, set: { item in
            if notifiedTab == tab { notifiedLibraryItem = item }
        })
    }

    private func openNotificationLibraryItem(_ item: MediaItem, access: SeerrNotificationAccess) {
        openLibraryItem(.init(item: item, session: access.client.server.session, companion: access.client.companion))
    }

    private func openLibraryItem(_ request: NotifiedLibraryItem) {
        guard canOpenNotificationLibraryItem(request) else { return }
        notifiedTab = .libraries
        notifiedLibraryItem = request
        selectedTab = .libraries
    }

    #if os(iOS) || os(tvOS)
    private func openDeliveredJellyfinTitle() async {
        guard let delivery = jellyfinTitleDelivery.wrappedValue else { return }
        defer {
            if jellyfinTitleDelivery.wrappedValue?.id == delivery.id { jellyfinTitleDelivery.wrappedValue = nil }
        }
        let revision = accounts.activeProfileRevision
        guard let session, accounts.active == session, !kidsModePolicy.enabled, playback == nil,
              delivery.profileRevision == nil || delivery.profileRevision == revision,
              let item = try? await delivery.link.resolve(on: session), !Task.isCancelled,
              jellyfinTitleDelivery.wrappedValue?.id == delivery.id, playback == nil else { return }
        #if os(iOS)
        guard JellyfinTitleLink.canDisplayOnIPhone(item) else { return }
        let request = NotifiedLibraryItem(item: item, session: session, companion: nil, profileRevision: revision)
        #else
        var request = NotifiedLibraryItem(item: item, session: session, companion: nil, profileRevision: revision)
        #endif
        guard canOpenNotificationLibraryItem(request) else { return }
        #if os(tvOS)
        if delivery.link.action == .play {
            let intent = NativeMediaBarActivation.Intent(item: item, accountID: session.accountID, source: .topShelf) {
                accounts.active == session && accounts.activeProfileRevision == revision
                    && !kidsModePolicy.enabled && !accounts.kidsMode.isEnabled && playback == nil
                    && syncPlay?.group == nil && watchParties?.playbackSelection == nil
            }
            guard intent.eligible(policy: kidsModePolicy) else { return }
            request.playbackIntent = intent
        }
        #endif
        if quickLook != nil { closeQuickLook() }
        let destination = [.home, .libraries, .search].contains(selectedTab) ? selectedTab : .home
        notifiedTab = destination
        notifiedLibraryItem = request
        selectedTab = destination
    }
    #endif

    @ViewBuilder
    private func detail(_ item: MediaItem, open: @escaping (MediaItem) -> Void) -> some View {
        if item.type == "CollectionFolder" {
            let favorites = item.id == LibrariesView.favorites.id
            LibraryItemsView(catalog: catalog, library: favorites ? nil : item,
                             initialFilter: favorites ? .favorite : .all, open: open)
                .environment(\.catalogPlayLibraryMovie, playAuthorizedCatalogMovie)
                .environment(\.catalogPlayLibrarySeries, playAuthorizedSearchTVTitle)
        } else if item.type == "Studio" {
            if !kidsModePolicy.enabled {
                LibraryItemsView(catalog: catalog, library: nil, open: open, studio: item)
            }
        } else {
            let trailerContext = kidsModePolicy.allows(.externalLinks) && accounts.active == catalog.server?.session
                ? accounts.featureMoonbaseContext(for: catalog.server?.session) : nil
            #if os(iOS)
            let supportsFolderBrowsing = UIDevice.current.userInterfaceIdiom == .phone
            #else
            let supportsFolderBrowsing = true
            #endif
            if supportsFolderBrowsing, item.type == "Folder",
               let owner = catalog.server?.session, owner.kind == .jellyfin, !kidsModePolicy.enabled {
                JellyfinFolderView(catalog: catalog, folder: item,
                                   scope: .init(session: owner, profileRevision: accounts.activeProfileRevision), open: open)
            } else {
                #if os(iOS)
                MediaDetailView(catalog: catalog, item: item, play: play, open: open,
                                download: canStartDownloads ? download : nil, playContainer: play, syncPlay: syncPlay,
                                trailerContext: trailerContext, playFromChapter: playFromChapter,
                                originalResumeTicks: { movie in
                                    matchingDownloadedOriginal(for: movie).map { resume ? $0.resumeTicks : 0 }
                                }, playDownloadedOriginal: playFromDetails, playFromServer: playOriginalFromServer,
                                playEpisodeFromDetailsMenu: playAuthorizedSearchTVTitle)
                #else
                MediaDetailView(catalog: catalog, item: item, play: play, open: open, playContainer: play, syncPlay: syncPlay,
                                trailerContext: trailerContext, playFromChapter: playFromChapter,
                                playEpisodeFromDetailsMenu: playAuthorizedSearchTVTitle,
                                playEpisodeFromCard: playEpisodeFromCard)
                #endif
            }
        }
    }

    private var releaseCalendarPlayback: ReleaseCalendarPlayback? {
        guard let session, kidsModePolicy.allows(.calendar) else { return nil }
        return ReleaseCalendarPlayback(accountID: session.accountID) { item in
            guard accounts.active?.accountID == session.accountID, kidsModePolicy.allows(.calendar) else { return }
            play(item)
        }
    }

    private func play(_ item: MediaItem) {
        play(item, chapterStart: nil)
    }

    #if os(tvOS)
    private func playEpisodeFromCard(_ episode: MediaItem) -> Bool {
        guard let session, session.kind == .jellyfin, accounts.active == session,
              catalog.server?.session == session, playback == nil,
              EpisodeQueuePlanner.isEligible(episode), kidsModePolicy.allows(episode), kidsModePolicy.allows(.play)
        else { return false }
        play(episode, chapterStart: nil, restoresTVSeriesPrimarySubtitle: true)
        return playback != nil || syncPlay?.group != nil
    }
    #endif

    private func playAuthorizedCatalogMovie(_ intent: NativeMediaBarActivation.Intent) async -> Bool {
        guard let session, session.kind == .jellyfin, accounts.active == session,
              catalog.server?.session == session, playback == nil, syncPlay?.group == nil,
              intent.eligible(policy: kidsModePolicy) else { return false }
        guard let movie = try? await catalog.details(for: intent.item), !Task.isCancelled,
              accounts.active == session, catalog.server?.session == session, playback == nil, syncPlay?.group == nil,
              intent.take(authorized: movie, accountID: session.accountID, policy: kidsModePolicy) else { return false }
        play(movie)
        return playback != nil
    }

    private func playAuthorizedSearchTVTitle(_ intent: NativeMediaBarActivation.Intent) async -> Bool {
        guard let session, session.kind == .jellyfin else { return false }
        func authorizes() -> Bool {
            !Task.isCancelled && accounts.active == session && catalog.server?.session == session && playback == nil
                && syncPlay?.group == nil && watchParties?.playbackSelection == nil && intent.eligible(policy: kidsModePolicy)
        }

        guard authorizes(), let item = try? await catalog.details(for: intent.item), authorizes(),
              intent.take(authorized: item, accountID: session.accountID, policy: kidsModePolicy) else { return false }
        if item.type == "Series" {
            guard let plan = try? await catalog.jellyfinSearchSeriesPlayback(for: item, resume: resume, policy: kidsModePolicy,
                                                                            authorizes: authorizes),
                  authorizes() else { return false }
            play(plan)
        } else {
            guard item.type == "Episode" else { return false }
            var episode = item
            if episode.userData?.played == true { episode.userData?.positionTicks = 0 }
            #if os(tvOS)
            return playEpisodeFromCard(episode)
            #else
            play(episode)
            #endif
        }
        return playback != nil
    }

    private func playFromChapter(_ item: MediaItem, startTicks: Int64) {
        guard !kidsModePolicy.enabled, let session, accounts.active == session else { return }
        play(item, chapterStart: startTicks)
    }

    private func play(_ item: MediaItem, chapterStart: Int64?, restoresTVSeriesPrimarySubtitle: Bool = false,
                      streamsEpisodeQueue: Bool = false) {
        guard kidsModePolicy.allows(item), kidsModePolicy.allows(.play) else { return }
        let startsInGroup = syncPlay?.group != nil && item.type != "TvChannel"
        var request = makeRequest(for: item, synchronized: startsInGroup, chapterStart: chapterStart)
        #if os(tvOS)
        let restoresSeriesPrimarySubtitle = restoresTVSeriesPrimarySubtitle
        #else
        let restoresSeriesPrimarySubtitle = request.trackSelection?.prefersNativeJellyfinSeriesSubtitle == true
        #endif
        if restoresSeriesPrimarySubtitle, !startsInGroup, let session, accounts.active == session,
           request.matchesServerSession(session),
           let series = request.episodeContext?.seriesID,
           let scope = JellyfinSeriesPrimarySubtitleChoices.Scope(session: session, seriesID: series),
           let data = UserDefaults.standard.data(forKey: JellyfinSeriesPrimarySubtitleChoices.storageKey) {
            request.jellyfinSeriesPrimarySubtitleStartup = JellyfinSeriesPrimarySubtitleChoices(data: data).startup(for: scope)
        }
        if let syncPlay, startsInGroup {
            Task {
                let upcoming = item.type == "Episode" ? await catalog.episodeQueue(after: item) : []
                guard chapterStart == nil || (accounts.active == session && !kidsModePolicy.enabled) else { return }
                await syncPlay.startQueue([item.id] + upcoming.map(\.id), position: SyncPlayTime.seconds(request.resumeTicks))
            }
        } else {
            let start = resume ? (item.userData?.positionTicks ?? 0) : 0
            let cinema = chapterStart == nil ? cinemaMode(for: item, request: request, openingTicks: start) : nil
            #if os(tvOS)
            let audiobookLeaf = request.serverKind == .jellyfin && request.localURL == nil && request.isAudiobook
                && ["audio", "audiobook"].contains(item.type.lowercased())
                && item.isPlayable && !item.hasChildren && item.parentID?.isEmpty == false ? item : nil
            #else
            let audiobookLeaf: MediaItem? = nil
            #endif
            presentPlayback(request, episode: item.type == "Episode" ? item : nil,
                            jellyfinAudiobookLeaf: audiobookLeaf, cinemaMode: cinema,
                            streamsEpisodeQueue: streamsEpisodeQueue)
        }
    }

    private func play(_ plan: ContainerPlaybackPlan) {
        guard kidsModePolicy.allows(plan.first), kidsModePolicy.allows(.play) else { return }
        if let scope = plan.musicBrowsingScope {
            guard session == scope.owner, accounts.active == scope.owner,
                  accounts.activeProfileRevision == scope.profileRevision, syncPlay?.group == nil else { return }
        }
        let startsInGroup = syncPlay?.group != nil
        let request = makeRequest(for: plan.first, startAtBeginning: plan.resumeTicks == 0, synchronized: startsInGroup)
        if let syncPlay, startsInGroup {
            Task {
                await syncPlay.startQueue([plan.first.id] + plan.upcoming.map(\.id),
                                          position: SyncPlayTime.seconds(request.resumeTicks))
            }
            return
        }
        presentPlayback(
            request,
            episode: plan.kind == .episodic ? plan.first : nil,
            plannedUpcoming: kidsModePolicy.visibleItems(plan.upcoming), plannedPreceding: plan.preceding, containerKind: plan.kind,
            cinemaMode: cinemaMode(for: plan.first, request: request, openingTicks: plan.resumeTicks),
            retainsScopedMusic: plan.musicBrowsingScope != nil
        )
    }

    private func cinemaMode(for item: MediaItem, request: PlaybackRequest, openingTicks: Int64) -> CinemaModeOptions? {
        let options = CinemaModePreferences(data: cinemaModeData).options(for: accountID)
        return CinemaModePlan.applies(to: item, request: request, openingTicks: openingTicks, options: options,
                                     kidsMode: kidsModePolicy) ? options : nil
    }

    private func loadCinemaPrerolls(for playback: PresentedPlayback) async -> [PlaybackRequest] {
        guard let options = playback.cinemaMode, let session, accounts.active?.accountID == session.accountID,
              !kidsModePolicy.enabled,
              let prerolls = try? await MediaServer(session: session).cinemaPrerolls(for: playback.request.itemID),
              !Task.isCancelled, accounts.active?.accountID == session.accountID, !kidsModePolicy.enabled else { return [] }
        return CinemaModePlan.requests(from: prerolls, before: playback.request, skipButton: options.skipButton)
    }

    private func makeRequest(for item: MediaItem, startAtBeginning: Bool = false, synchronized: Bool = false,
                             chapterStart: Int64? = nil) -> PlaybackRequest {
        var request = makeRequest(
            itemID: item.id, title: item.name,
            resumeTicks: !demo && resume && !startAtBeginning ? item.userData?.positionTicks ?? 0 : 0,
            runtimeTicks: demo ? 180_000_000 : item.runtimeTicks,
            isAudio: ["Audio", "AudioBook", "Audiobook"].contains(item.type) || item.mediaType == "Audio",
            isLive: item.type == "TvChannel", isEpisode: item.type == "Episode", mediaSourceID: item.preferredMediaSourceID,
            synchronized: synchronized, isAudiobook: item.isAudiobook,
            audiobookArtworkURL: item.shouldSaveAudiobookChapters
                ? session.flatMap { MediaServer(session: $0).audiobookArtwork(for: item) } : nil,
            chapterStart: chapterStart
        )
        #if os(iOS)
        if UIDevice.current.userInterfaceIdiom == .phone, let session, accounts.active == session,
           session.kind == .jellyfin, request.matchesServerSession(session), !synchronized, item.type == "Audio", !request.isAudiobook {
            request.iPhoneAlbumArtworkURL = MediaServer(session: session).jellyfinAlbumPlaybackArtwork(for: item)
            let artists = item.artists?.filter { !$0.isEmpty }.joined(separator: ", ")
            request.iPhoneAlbumTrackArtist = artists?.isEmpty == false ? artists : nil
        }
        if UIDevice.current.userInterfaceIdiom == .phone, request.serverKind == .jellyfin,
           request.localURL == nil, !synchronized, item.type == "Movie" || request.isEpisode {
            request.isMovie = item.type == "Movie"
            request.iPhoneEpisodeAllowsHLSAudio = request.isEpisode
            let people = item.people?.filter { !$0.id.isEmpty }
            request.iPhoneCastPeople = request.isEpisode ? people : (people ?? [])
            let favorite = catalog.resolved(item).userData?.isFavorite
            request.catalogFavorite = request.isEpisode ? favorite : favorite == true
        }
        #endif
        #if os(tvOS)
        request.isMovie = item.type == "Movie"
        if request.serverKind == .jellyfin, request.localURL == nil, !synchronized, request.isMovie || request.isEpisode {
            request.catalogFavorite = catalog.resolved(item).userData?.isFavorite == true
            request.castPeople = item.people?.filter { !$0.id.isEmpty }
        }
        #endif
        if !synchronized {
            #if os(tvOS)
            if request.serverKind == .jellyfin, item.type == "Audio", !request.isAudiobook {
                let artist = (item.artists ?? [])
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                    .joined(separator: ", ")
                let album = item.album?.trimmingCharacters(in: .whitespacesAndNewlines)
                request.musicArtist = artist.isEmpty ? nil : artist
                request.musicAlbum = album?.isEmpty == false ? album : nil
            }
            #endif
            if request.serverKind == .jellyfin, !request.isAudio, !request.isLive, request.localURL == nil {
                request.pauseDescription = PlaybackPauseDescription(overview: item.overview, tagline: item.taglines?.first)
            }
            request.trackSelection = item.preferredTrackSelection
            request.jellyfinSeriesAudioStartup = item.jellyfinSeriesAudioStartup
            request.episodeContext = PlaybackEpisodeContext(item: item)
            if request.serverKind == .plex, let source = item.mediaSources?.first,
               request.mediaSourceID == nil || request.mediaSourceID == source.id {
                request.plexDirectEpisodeFile = source.plexDirectEpisodeFile
                request.plexSplitEpisode = source.plexSplitEpisode
            }
            if item.imageTags?["Primary"] != nil, let session {
                request.nextUpArtworkURL = MediaServer(session: session).artwork(for: item, wide: false)
            }
        }
        return request
    }

    private func play(
        itemID: String, title: String, resumeTicks: Int64 = 0, runtimeTicks: Int64? = nil,
        localURL: URL? = nil, isAudio: Bool = false, isLive: Bool = false, activeRecording: JellyfinActiveRecording? = nil,
        recordingPlaybackReturn: LiveTVRecordingPlaybackReturn? = nil
    ) {
        var request = makeRequest(itemID: itemID, title: title, resumeTicks: resumeTicks, runtimeTicks: runtimeTicks,
                                  localURL: localURL, isAudio: isAudio, isLive: isLive, activeRecording: activeRecording)
        request.recordingPlaybackReturn = recordingPlaybackReturn
        presentPlayback(request)
    }

    private func makeRequest(
        itemID: String, title: String, resumeTicks: Int64 = 0, runtimeTicks: Int64? = nil,
        localURL: URL? = nil, isAudio: Bool = false, isLive: Bool = false, isEpisode: Bool = false,
        mediaSourceID: String? = nil, synchronized: Bool = false, isAudiobook: Bool = false,
        audiobookArtworkURL: URL? = nil, chapterStart: Int64? = nil, activeRecording: JellyfinActiveRecording? = nil
    ) -> PlaybackRequest {
        let local = localURL ?? (demo ? Bundle.main.url(forResource: "Demo", withExtension: "mp4") : nil)
        let opening: PlaybackOpening = chapterStart.map(PlaybackOpening.chapter) ?? .resume(resumeTicks)
        return PlaybackRequest(
            title: title, itemID: itemID, serverURL: local == nil ? session?.baseURL : nil,
            userID: session?.userID ?? "", authorization: session?.authorization ?? "",
            accessToken: session?.token ?? "",
            usesJellyfinEDL: activeRecording == nil && !synchronized && applyEDL && session?.kind == .jellyfin && local == nil,
            resumeTicks: opening.position(rewind: resumeRewind, resumeEnabled: resume, synchronized: synchronized),
            mediaSourceID: mediaSourceID, runtimeTicks: runtimeTicks,
            localURL: local, isAudio: isAudio, isLive: isLive, isEpisode: isEpisode, deviceID: session?.deviceID,
            maxStreamingBitrate: maximumBitrate > 0 ? maximumBitrate : nil,
            supportsMediaSegments: activeRecording == nil && local == nil && session != nil && !isLive && !isAudio,
            serverKind: session?.kind, isAudiobook: isAudiobook, accountID: accountID, audiobookArtworkURL: audiobookArtworkURL,
            unpauseRewind: PlaybackRewindPreferences(data: unpauseRewindData).interval(for: accountID),
            activeRecording: activeRecording
        )
    }

    private func presentPlayback(
        _ request: PlaybackRequest, episode: MediaItem? = nil, jellyfinAudiobookLeaf: MediaItem? = nil,
        plannedUpcoming: [MediaItem] = [], plannedPreceding: [MediaItem] = [], containerKind: ContainerPlaybackPlan.Kind? = nil,
        cinemaMode: CinemaModeOptions? = nil, syncPlay: SyncPlayPlayback? = nil, watchParty: MoonbaseWatchPartyPlayer? = nil,
        savedSeason: SavedSeasonPlayback? = nil, retainsScopedMusic: Bool = false, streamsEpisodeQueue: Bool = false
    ) {
        guard (!request.isLive || kidsModePolicy.allows(.liveTV)),
              let automationSelection = accounts.playbackAutomationSelection(for: session) else { return }
        #if os(iOS)
        downloads.setSmartDownloadPlayback(itemID: request.itemID, accountID: accountID)
        #elseif os(tvOS)
        tvGuidePlaybackReturn = nil
        #endif
        let presented = PresentedPlayback(
            request: request, episode: episode, jellyfinAudiobookLeaf: jellyfinAudiobookLeaf,
            plannedUpcoming: plannedUpcoming, plannedPreceding: plannedPreceding, containerKind: containerKind,
            cinemaMode: cinemaMode, syncPlay: syncPlay, watchParty: watchParty, automationSelection: automationSelection,
            savedSeason: savedSeason, streamsEpisodeQueue: streamsEpisodeQueue
        )
        #if os(iOS)
        if UIDevice.current.userInterfaceIdiom == .phone, let session, session.kind == .jellyfin,
           accounts.active == session, request.matchesServerSession(session), request.serverURL != nil, request.localURL == nil,
           containerKind == .album || (retainsScopedMusic
               && (containerKind == .playlist || containerKind == .artist || containerKind == .song)),
           request.isAudio, !request.isAudiobook, !request.isLive, !kidsModePolicy.enabled,
           syncPlay == nil, watchParty == nil, self.syncPlay?.group == nil, quickLook == nil, guideRecordingsHandoff == nil {
            albumBrowsing = AlbumBrowsing(presentationID: presented.phonePresentationID, owner: session,
                                          revision: accounts.activeProfileRevision)
        } else {
            albumBrowsing = nil
        }
        #elseif os(tvOS)
        if let session, session.kind == .jellyfin, accounts.active == session, request.matchesServerSession(session),
           request.serverURL != nil, request.localURL == nil,
           containerKind == .album || (retainsScopedMusic
               && (containerKind == .playlist || containerKind == .artist || containerKind == .song)),
           request.isAudio, !request.isAudiobook,
           !request.isLive, !kidsModePolicy.enabled, syncPlay == nil, watchParty == nil, self.syncPlay?.group == nil, quickLook == nil {
            tvAlbumBrowsing = AlbumBrowsing(presentationID: presented.tvPresentationID, owner: session,
                                            revision: accounts.activeProfileRevision)
            if selectedTab != .nowPlaying { tvAlbumReturnTab = selectedTab }
        } else {
            clearTVAlbumBrowsing()
        }
        #endif
        playback = presented
    }

    private var watchPartyPresentation: String? {
        guard let watchParties, let selection = watchParties.playbackSelection else { return nil }
        return selection.id + (watchParties.requestedPlayback?.uuidString ?? "")
    }

    private func presentWatchParty(_ selection: MoonbaseWatchPartySelection?) async {
        guard let watchParties, let session, !kidsModePolicy.enabled else { return }
        guard let selection else {
            if playback?.watchParty != nil { playback = nil }
            return
        }
        guard playback?.watchParty?.selection.id != selection.id, syncPlay?.group == nil else { return }

        do {
            let item = try await MediaServer(session: session).item(selection.contentID)
            guard !Task.isCancelled, watchParties.playbackSelection?.id == selection.id,
                  !kidsModePolicy.enabled, MoonbaseWatchPartyClient.isSharedVideo(item), syncPlay?.group == nil else { return }
            let request = makeRequest(itemID: item.id, title: item.name, resumeTicks: SyncPlayTime.ticks(selection.position),
                                      runtimeTicks: item.runtimeTicks, isEpisode: item.type == "Episode",
                                      mediaSourceID: selection.fileID, synchronized: true)
            presentPlayback(request, watchParty: MoonbaseWatchPartyPlayer(coordinator: watchParties, selection: selection))
        } catch where Task.isCancelled {
        } catch {
            watchParties.notePlaybackFailure(error)
        }
    }

    private func presentSyncPlay(_ selection: SyncPlaySelection?) async {
        guard let syncPlay, let session, !kidsModePolicy.enabled else { return }
        guard let selection else {
            if let current = playback?.syncPlay, !current.isDetached { playback = nil }
            return
        }

        do {
            let item: MediaItem
            if let verified = syncPlay.verifiedItem(for: selection) {
                guard accounts.active == session else { return }
                item = verified
            } else {
                item = try await MediaServer(session: session).item(selection.item.itemID)
            }
            guard !Task.isCancelled, syncPlay.selection?.id == selection.id, !kidsModePolicy.enabled else { return }
            let request = makeRequest(
                itemID: item.id, title: item.name, resumeTicks: SyncPlayTime.ticks(selection.position),
                runtimeTicks: item.runtimeTicks,
                isAudio: ["Audio", "AudioBook", "Audiobook"].contains(item.type) || item.mediaType == "Audio",
                isEpisode: item.type == "Episode", synchronized: true
            )
            presentPlayback(request, syncPlay: SyncPlayPlayback(coordinator: syncPlay, selection: selection,
                                                               isMusic: item.type == "Audio" && !item.isAudiobook))
        } catch is CancellationError {
        } catch {
            syncPlay.error = error.localizedDescription
            await syncPlay.leave()
        }
    }

    private func handleRemoteControl(_ event: RemoteReceiverEvent) async {
        guard remoteControlActive, let remoteClient else { return }
        switch event {
        case .navigation(let command):
            handleRemoteNavigation(command)
        case .volume(let command):
            guard syncPlay?.group == nil, watchParties?.playbackSelection == nil, playback != nil else { return }
            remoteVolume.apply(command)
        case .message(let title, let body):
            remoteNotice = RemoteNotice(title: title, body: body)
        case .transport(let command):
            guard syncPlay?.group == nil, watchParties?.playbackSelection == nil, playback != nil else { return }
            if command == .stop { playback = nil }
            else { remoteSignal = RemotePlaybackSignal(command: command) }
        case .playNow(let start):
            guard syncPlay?.group == nil, watchParties?.playbackSelection == nil else { return }
            let selected = start.items[start.startIndex]
            let server = remoteClient.server
            guard let title = try? await server.item(selected), remotePlayable(title),
                  !Task.isCancelled, remoteControlActive, syncPlay?.group == nil, watchParties?.playbackSelection == nil else { return }
            var request = makeRequest(for: title, startAtBeginning: true)
            let requestedPosition = resumeRewind.startPosition(start.positionTicks ?? 0)
            request.resumeTicks = min(title.runtimeTicks ?? requestedPosition, requestedPosition)
            if let sourceID = start.sourceID { request.mediaSourceID = sourceID }
            var upcoming: [MediaItem] = []
            for id in start.items.dropFirst(start.startIndex + 1) {
                guard !Task.isCancelled, remoteControlActive else { return }
                if let item = try? await server.item(id), remotePlayable(item) { upcoming.append(item) }
            }
            guard !Task.isCancelled, remoteControlActive, syncPlay?.group == nil, watchParties?.playbackSelection == nil else { return }
            remoteSignal = nil
            remoteSearchInput = nil
            presentPlayback(request, episode: upcoming.isEmpty && title.type == "Episode" ? title : nil,
                            plannedUpcoming: upcoming, containerKind: upcoming.isEmpty ? nil : .playlist)
        }
    }

    private var selectedRemoteCatalog: RemoteCatalogFocus? {
        switch selectedTab {
        case .home: homeRemote
        case .libraries: librariesRemote
        case .search: searchRemote
        case .downloads, .settings: nil
        #if os(tvOS)
        case .nowPlaying: nil
        #endif
        }
    }

    private func handleRemoteNavigation(_ command: RemoteReceiverEvent.Navigation) {
        guard syncPlay?.group == nil, watchParties?.playbackSelection == nil else { return }
        switch command {
        case .home:
            #if os(tvOS)
            dismissIdleJellyfinRemoteNavigationOverlays()
            #endif
            remoteActivity = UUID()
            playback = nil
            remoteSearchInput = nil
            #if os(tvOS)
            tvRemoteSearchReturn = nil
            #endif
            homeRemote.reset()
            selectedTab = .home
        case .search(let inputID):
            openRemoteSearch(RemoteSearchInput(inputID: inputID))
        case .text(let edit):
            if selectedTab == .search, searchRemote.isAtRoot, var input = remoteSearchInput {
                guard input.accept(edit) else { return }
                remoteSearchInput = input
                remoteActivity = UUID()
            } else if edit.inputID == nil {
                var input = RemoteSearchInput(inputID: nil)
                guard input.accept(edit) else { return }
                openRemoteSearch(input)
            }
        case .move(let direction):
            remoteActivity = UUID()
            if !screensaverShowing, playback == nil, remoteNotice == nil { selectedRemoteCatalog?.move(direction) }
        case .select:
            remoteActivity = UUID()
            if !screensaverShowing, playback == nil, remoteNotice == nil { selectedRemoteCatalog?.select() }
        case .back:
            remoteActivity = UUID()
            guard !screensaverShowing else { return }
            if remoteNotice != nil { remoteNotice = nil }
            else if playback != nil { playback = nil }
            else if selectedRemoteCatalog?.back() != true {
                #if os(tvOS)
                if returnFromTVRemoteSearch() { return }
                #endif
                selectedTab = .home
            }
        }
    }

    #if os(tvOS)
    private func dismissIdleJellyfinRemoteNavigationOverlays() {
        guard playback == nil, let session, session.kind == .jellyfin, accounts.active == session else { return }
        remoteNotice = nil
        if selectedTab == .home { showHomeAccounts = false }
    }

    private func returnFromTVRemoteSearch() -> Bool {
        guard selectedTab == .search, remoteSearchInput != nil, let origin = tvRemoteSearchReturn else { return false }
        tvRemoteSearchReturn = nil
        guard origin.viewer == session, origin.viewer == accounts.active,
              origin.profileRevision == accounts.activeProfileRevision, kidsModePolicy.allows(.libraries) else { return false }
        remoteSearchInput = nil
        selectedTab = .libraries
        return true
    }
    #endif

    private func openRemoteSearch(_ input: RemoteSearchInput) {
        #if os(tvOS)
        dismissIdleJellyfinRemoteNavigationOverlays()
        if selectedTab != .search {
            tvRemoteSearchReturn = nil
            if selectedTab == .libraries, playback == nil, quickLook == nil,
               let session, session.kind == .jellyfin, session == accounts.active, kidsModePolicy.allows(.libraries) {
                tvRemoteSearchReturn = TVRemoteSearchReturn(viewer: session, profileRevision: accounts.activeProfileRevision)
            }
        }
        #endif
        remoteActivity = UUID()
        playback = nil
        searchRemote.reset()
        remoteSearchInput = input
        selectedTab = .search
    }

    private func remotePlayable(_ item: MediaItem) -> Bool {
        ["Movie", "Episode", "Audio", "AudioBook", "Audiobook", "Video"].contains(item.type)
    }

    private func playbackFinished(_ request: PlaybackRequest) {
        if request.localURL == nil && !request.isLive {
            catalog.updateLocalProgress(itemID: request.itemID, ticks: 0, finished: true)
        }
        #if os(iOS)
        #if MOONFIN_AETHER_COMPATIBILITY
        if let access = request.downloadedMatroskaPlayback, let local = request.localURL,
           !access.permits(request, url: local) { return }
        #endif
        if let saved = downloads.items(for: accountID).first(where: { downloads.file(for: $0) == request.localURL }) {
            downloads.finishOfflinePlayback(for: saved)
        } else if kidsModePolicy.allows(.downloads), let session, !request.isLive {
            Task { await downloads.refreshSmartDownloads(session: session, recentlyFinishedItemID: request.itemID) }
        }
        #endif
    }

    private func playbackPositionChanged(
        _ request: PlaybackRequest, _ ticks: Int64, presentation: PresentedPlayback? = nil
    ) {
        #if os(tvOS)
        // Live startup can report position zero before the first periodic update.
        if request.isLive, request.serverKind == .jellyfin,
           let presentation, presentation.request.isLive, playback?.tvPresentationID == presentation.tvPresentationID,
           let scope = HomeLiveTV.scope(session: session, accounts: accounts),
           request.accountID == scope.session.accountID {
            let returned = LiveTVGuidePlaybackReturn(scope: scope, entryChannelID: presentation.request.itemID,
                                                     channelID: request.itemID)
            if tvGuidePlaybackReturn != returned { tvGuidePlaybackReturn = returned }
            if ticks > 0, request.matchesServerSession(scope.session) {
                var lastTuned = LiveTVGuideLastTunedChannel(data: tvGuideLastTunedData)
                if lastTuned.record(request.itemID, for: scope.session) { tvGuideLastTunedData = lastTuned.data }
            }
        }
        #endif
        if request.localURL == nil && !request.isLive {
            catalog.updateLocalProgress(itemID: request.itemID, ticks: ticks, finished: false)
        }
        #if os(iOS)
        #if MOONFIN_AETHER_COMPATIBILITY
        if let access = request.downloadedMatroskaPlayback, let local = request.localURL,
           !access.permits(request, url: local) { return }
        #endif
        downloads.setSmartDownloadPlayback(itemID: request.itemID, accountID: accountID)
        if let saved = downloads.items(for: accountID).first(where: { downloads.file(for: $0) == request.localURL }) {
            downloads.savePosition(ticks, for: saved)
        }
        #endif
    }

    private func playbackDismissed() {
        #if os(iOS)
        if let handoff = guideRecordingsHandoff, !handoff.ready {
            if playback == nil, authorizesGuideRecordings(handoff) {
                guideRecordingsHandoff?.ready = true
            } else {
                guideRecordingsHandoff = nil
            }
        }
        downloads.setSmartDownloadPlayback(itemID: nil, accountID: accountID)
        playingTimedRemovalItem = nil
        scheduleWatchedDownloadPrompt()
        if kidsModePolicy.allows(.downloads), let session {
            Task {
                await downloads.refreshOfflinePlaybackProgress(session: session, includeSynced: false)
                requestTimedManualRemoval()
                await downloads.refreshSmartDownloads(session: session)
                if downloads.globalSmartSettings(for: session.accountID).isEnabled {
                    followedEvents.playbackStopped(for: session)
                }
                await catalog.loadHome(force: true)
            }
            return
        }
        #endif
        Task { await catalog.loadHome(force: true) }
    }

    private func timedRemovalPlaybackAction(for presented: PresentedPlayback) -> ((PlaybackRequest) -> Void)? {
        #if os(iOS)
        return { request in
            guard playback?.phonePresentationID == presented.phonePresentationID,
                  request.accountID == session?.accountID else { return }
            playingTimedRemovalItem = request.itemID
            requestTimedManualRemoval()
        }
        #else
        return nil
        #endif
    }

    #if os(iOS)

    private var manualRemovalViewer: ServerSession? {
        guard UIDevice.current.userInterfaceIdiom == .phone, let session, session.kind == .jellyfin,
              accounts.active == session, !kidsModePolicy.enabled, kidsModePolicy.allows(.downloads) else { return nil }
        return session
    }

    private var asksToRemoveWatchedDownloads: Bool {
        guard let viewer = manualRemovalViewer else { return false }
        return ManualDownloadRemovalPreferences(data: manualRemovalData).asks(for: viewer.accountID)
    }

    private var timedManualRemovalScope: TimedManualRemovalScope? {
        guard scenePhase == .active, let viewer = manualRemovalViewer else { return nil }
        let rule = ManualDownloadRemovalPreferences(data: manualRemovalData).rule(for: viewer.accountID)
        guard rule.mode.isTimed, rule.enabledAt != nil else { return nil }
        return TimedManualRemovalScope(viewer: viewer, revision: accounts.activeProfileRevision, rule: rule)
    }

    private func requestTimedManualRemoval() {
        guard let scope = timedManualRemovalScope else {
            timedManualRemoval?.task.cancel()
            timedManualRemoval = nil
            repeatsTimedManualRemoval = false
            return
        }
        if timedManualRemoval?.scope == scope {
            repeatsTimedManualRemoval = true
            return
        }

        timedManualRemoval?.task.cancel()
        let token = UUID()
        let work = Task { @MainActor in
            repeat {
                repeatsTimedManualRemoval = false
                await downloads.removeWatchedManualDownloads(session: scope.viewer, rule: scope.rule, isPlaying: { itemID in
                    itemID == playback?.request.itemID || itemID == playingTimedRemovalItem
                }, isCurrent: {
                    timedManualRemovalScope == scope && timedManualRemoval?.token == token
                })
                guard !Task.isCancelled, timedManualRemoval?.token == token else { return }
            } while repeatsTimedManualRemoval
            timedManualRemoval = nil
        }
        timedManualRemoval = (scope, token, work)
    }

    private func recordWatchedDownload(_ request: PlaybackRequest, ticks: Int64, in presentation: PresentedPlayback) {
        guard asksToRemoveWatchedDownloads, playback?.phonePresentationID == presentation.phonePresentationID,
              let session, request.accountID == session.accountID, let file = request.localURL,
              !request.isAudio, !request.isLive else { return }
        let rule = ManualDownloadRemovalPreferences(data: manualRemovalData).rule(for: session.accountID)
        let current = downloads.manualDownloadCompletion(itemID: request.itemID, accountID: session.accountID, file: file, ticks: ticks)
            .flatMap { rule.keptSeries.contains($0.seriesID ?? "") ? nil : $0 }
        if let index = watchedDownloadCandidates.firstIndex(where: {
            $0.item.itemID == request.itemID && downloads.file(for: $0.item) == file
        }) {
            if current == nil { watchedDownloadCandidates.remove(at: index) }
        } else if let current {
            watchedDownloadCandidates.append(WatchedDownloadPrompt(item: current, profileRevision: accounts.activeProfileRevision))
        }
    }

    private func scheduleWatchedDownloadPrompt() {
        guard asksToRemoveWatchedDownloads, playback == nil, scenePhase == .active,
              !watchedDownloadCandidates.isEmpty else { return }
        watchedDownloadPromptWork?.cancel()
        watchedDownloadPromptWork = Task { @MainActor in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled, playback == nil, watchedDownloadPrompt == nil, scenePhase == .active else { return }
            while !watchedDownloadCandidates.isEmpty {
                let next = watchedDownloadCandidates.removeFirst()
                if currentWatchedDownload(next) != nil {
                    watchedDownloadPrompt = next
                    return
                }
            }
        }
    }

    private func currentWatchedDownload(_ prompt: WatchedDownloadPrompt) -> DownloadedMedia? {
        guard asksToRemoveWatchedDownloads, playback == nil, scenePhase == .active,
              let viewer = manualRemovalViewer, accounts.activeProfileRevision == prompt.profileRevision,
              prompt.item.accountID == viewer.accountID else { return nil }
        let rule = ManualDownloadRemovalPreferences(data: manualRemovalData).rule(for: viewer.accountID)
        guard !rule.keptSeries.contains(prompt.item.seriesID ?? "") else { return nil }
        return downloads.currentManualDownload(prompt.item)
    }

    private func resolveWatchedDownload(_ prompt: WatchedDownloadPrompt, keep: Bool) {
        if let exact = currentWatchedDownload(prompt) {
            if keep { downloads.setKept(true, for: exact) } else { downloads.remove(exact) }
        }
        scheduleWatchedDownloadPrompt()
    }

    private func clearWatchedDownloadPrompts() {
        watchedDownloadPromptWork?.cancel()
        watchedDownloadPromptWork = nil
        watchedDownloadCandidates.removeAll()
        watchedDownloadPrompt = nil
    }

    private var canStartDownloads: Bool { session?.kind != .plex || plexDownloadsAllowed }

    private var showDownloads: Bool {
        canStartDownloads || !downloads.items(for: accountID).isEmpty || !downloads.failed(for: accountID).isEmpty
            || !downloads.transferIDs(for: accountID).isEmpty
    }

    private struct OfflineMarkerRefresh: Equatable {
        let revision: UUID
        let files: [String]
    }

    private var offlineMarkerRefresh: OfflineMarkerRefresh? {
        guard UIDevice.current.userInterfaceIdiom == .phone, scenePhase == .active,
              kidsModePolicy.allows(.downloads), let session, session.kind == .jellyfin,
              accounts.active == session else { return nil }
        let files = downloads.items(for: session.accountID).compactMap {
            JellyfinOfflineMarkers.Identity($0, owner: session, folder: downloads.folder)?.fileName
        }
        guard !files.isEmpty else { return nil }
        return .init(revision: accounts.activeProfileRevision, files: files.sorted())
    }

    private var captionRepairTargets: [String] {
        guard scenePhase == .active, kidsModePolicy.allows(.downloads) else { return [] }
        return downloads.items(for: accountID).map(\.fileName)
    }

    private func matchingDownloadedOriginal(for item: MediaItem) -> DownloadedMedia? {
        guard UIDevice.current.userInterfaceIdiom == .phone, let session, session.kind == .jellyfin,
              accounts.active == session, catalog.server?.session == session, syncPlay?.group == nil,
              kidsModePolicy.allows(.play), kidsModePolicy.allows(.downloads), kidsModePolicy.allows(item),
              maximumBitrate <= 0,
              let copy = OfflineDownloadEdition.matchingOriginal(for: item, accountID: session.accountID, in: downloads.folder,
                                                                 among: downloads.items(for: session.accountID)) else { return nil }
        return copy
    }

    private func playFromDetails(_ item: MediaItem, isCurrent: @escaping () -> Bool) {
        guard isCurrent() else { return }
        detailsOriginalPlayback?.cancel()
        detailsOriginalPlayback = nil
        guard let owner = session, let copy = matchingDownloadedOriginal(for: item) else {
            play(item)
            return
        }

        let verifiesEdits = applyEDL
        let revision = accounts.activeProfileRevision
        let playbackID = playback?.phonePresentationID
        let tab = selectedTab
        let preview = quickLook?.id
        detailsOriginalPlayback = Task {
            let canPlayLocal = await permitsDownloadedOriginal(copy, item: item, owner: owner, verifiesEdits: verifiesEdits)
            guard !Task.isCancelled else { return }
            detailsOriginalPlayback = nil
            guard isCurrent(), accounts.active == owner, catalog.server?.session == owner, accounts.activeProfileRevision == revision,
                  playback?.phonePresentationID == playbackID, selectedTab == tab, quickLook?.id == preview else { return }
            if canPlayLocal, !applyEDL || verifiesEdits, let current = matchingDownloadedOriginal(for: item),
               current.id == copy.id, current.fileName == copy.fileName {
                if item.type == "Episode" {
                    presentPlayback(makeDownloadRequest(current, isEpisode: true), episode: item)
                } else {
                    playDownload(current)
                }
            } else {
                play(item)
            }
        }
    }

    private func downloadedEpisodeQueue(for presentation: PresentedPlayback) -> QueuePlayerView.DownloadedEpisodeQueue? {
        guard UIDevice.current.userInterfaceIdiom == .phone, let owner = session, owner.kind == .jellyfin,
              !presentation.streamsEpisodeQueue, presentation.episode != nil,
              presentation.containerKind == nil, presentation.savedSeason == nil,
              presentation.syncPlay == nil, presentation.watchParty == nil else { return nil }

        let revision = accounts.activeProfileRevision
        let presentationID = presentation.phonePresentationID
        func permits(_ next: PlaybackRequest) -> Bool {
            accounts.active == owner && catalog.server?.session == owner && accounts.activeProfileRevision == revision
                && playback?.phonePresentationID == presentationID && syncPlay?.group == nil
                && !kidsModePolicy.enabled && kidsModePolicy.allows(.play) && kidsModePolicy.allows(.downloads)
                && maximumBitrate <= 0 && next.maxStreamingBitrate == nil && next.matchesServerSession(owner)
                && next.isEpisode && !next.isLive && !next.isAudio && next.localURL == nil && next.resumeTicks >= 0
                && next.trackSelection?.isExplicit != true && next.jellyfinSeriesAudioStartup == nil
                && next.jellyfinSeriesPrimarySubtitleStartup == nil
                && JellyfinEdlService.isGUID(next.itemID)
                && (next.mediaSourceID ?? next.itemID).caseInsensitiveCompare(next.itemID) == .orderedSame
        }
        func hasCopy(_ next: PlaybackRequest) -> Bool {
            guard permits(next), let context = next.episodeContext else { return false }
            return downloads.items(for: owner.accountID).contains {
                $0.itemID == next.itemID && $0.mediaType == "Episode" && $0.seriesID == context.seriesID
                    && ($0.quality ?? .original) == .original
                    && $0.mediaSourceID?.caseInsensitiveCompare(next.itemID) == .orderedSame
            }
        }
        return .init(hasCopy: hasCopy, prepare: { next in
            let verifiesEdits = applyEDL
            guard hasCopy(next), let context = next.episodeContext,
                  let episode = try? await exactDownloadedSuccessor(next.itemID, owner: owner),
                  !Task.isCancelled, permits(next), episode.id == next.itemID,
                  episode.type == "Episode", episode.seriesID == context.seriesID,
                  episode.seasonID == context.seasonID, episode.parentIndexNumber == context.seasonNumber,
                  episode.indexNumber == context.episodeNumber,
                  let copy = matchingDownloadedOriginal(for: episode),
                  await permitsDownloadedOriginal(copy, item: episode, owner: owner, verifiesEdits: verifiesEdits, isQueueTransition: true),
                  !Task.isCancelled, permits(next), !applyEDL || verifiesEdits,
                  let current = matchingDownloadedOriginal(for: episode), current.id == copy.id,
                  current.fileName == copy.fileName else { return nil }
            var local = makeDownloadRequest(current, isEpisode: true)
            local.resumeTicks = next.resumeTicks
            return local
        })
    }

    private func exactDownloadedSuccessor(_ itemID: String, owner: ServerSession) async throws -> MediaItem {
        var request = try MediaServer(session: owner).request(for: .detail(itemID))
        request.timeoutInterval = 5
        let (bytes, response) = try await MediaServer.stream(for: request, allowsRedirects: false)
        guard response.url == request.url, response.statusCode == 200 else { throw MediaServerError.invalidResponse }
        let data = try await MediaServer.readBoundedBody(bytes, expectedLength: response.expectedContentLength,
                                                         limit: 1_048_576, oversizedError: MediaServerError.invalidResponse)
        return try JSONDecoder().decode(MediaItem.self, from: data)
    }

    private func permitsDownloadedOriginal(_ copy: DownloadedMedia, item: MediaItem, owner: ServerSession,
                                           verifiesEdits: Bool, isQueueTransition: Bool = false) async -> Bool {
        let asset = AVURLAsset(url: downloads.file(for: copy))
        guard (try? await asset.load(.isPlayable)) == true,
              let video = try? await asset.loadTracks(withMediaType: .video), !video.isEmpty else { return false }
        guard !Task.isCancelled, accounts.active == owner, catalog.server?.session == owner,
              let itemID = copy.itemID, let source = copy.mediaSourceID else { return false }

        let networkRequest = makeRequest(for: item)
        let opening = resume ? copy.resumeTicks : 0
        if !isQueueTransition, let cinema = cinemaMode(for: item, request: networkRequest, openingTicks: opening) {
            guard let prerolls = try? await MediaServer(session: owner).cinemaPrerolls(for: itemID), !Task.isCancelled,
                  CinemaModePlan.requests(from: prerolls, before: networkRequest, skipButton: cinema.skipButton).isEmpty
            else { return false }
        }
        guard verifiesEdits else { return true }

        let service = JellyfinEdlService(serverURL: owner.baseURL, authorization: owner.authorization) { request in
            var bounded = request
            bounded.timeoutInterval = 5
            if isQueueTransition {
                let (bytes, response) = try await MediaServer.stream(for: bounded, allowsRedirects: false)
                guard response.url == request.url else { throw MediaServerError.invalidResponse }
                let data = try await MediaServer.readBoundedBody(bytes, expectedLength: response.expectedContentLength,
                                                                 limit: 1_048_576, oversizedError: MediaServerError.invalidResponse)
                return (data, response)
            }
            let (data, response) = try await PlaybackHTTP.data(for: bounded)
            guard response.url == request.url else { throw MediaServerError.invalidResponse }
            return (data, response)
        }
        do { return try await service.load(itemID: itemID, mediaSourceID: source)?.hasActions != true }
        catch { return false }
    }

    private func playOriginalFromServer(_ item: MediaItem) {
        guard matchingDownloadedOriginal(for: item) != nil else { return }
        detailsOriginalPlayback?.cancel()
        detailsOriginalPlayback = nil
        play(item, chapterStart: nil, streamsEpisodeQueue: item.type == "Episode")
    }

    private func download(_ item: MediaItem, quality: OfflineDownloadQuality) {
        guard kidsModePolicy.allows(.download), kidsModePolicy.allows(item) else { return }
        guard session == nil || downloads.canPrepareRemoteDownload(for: session?.accountID) else { return }
        if let audio = item.jellyfinMobileMovieAudio {
            guard let session, session.kind == .jellyfin, accounts.active == session,
                  quality == .mobile360p, UIDevice.current.userInterfaceIdiom == .phone,
                  item.id == audio.itemID else { return }
            downloadMobileMovie(item, audio: audio, owner: session)
            return
        }
        if let session, session.kind == .plex {
            Task {
                do {
                    let client = PlexDownloadClient(server: MediaServer(session: session))
                    let prepared = try await client.request(itemID: item.id, mediaSourceID: item.preferredMediaSourceID)
                    guard !Task.isCancelled, accounts.active?.accountID == session.accountID,
                          kidsModePolicy.allows(.download), kidsModePolicy.allows(item) else { return }
                    saveDownload(item, request: prepared.request, quality: .original, useBackgroundTransfer: false,
                                 estimatedBytes: prepared.estimatedBytes)
                } catch {
                    downloads.error = error.localizedDescription
                }
            }
            return
        }
        var item = item
        let edition = OfflineDownloadEdition(item: item)
        let downloadFileItemID = quality == .original ? edition.fileItemID : nil
        let mobileBitmapSource = UIDevice.current.userInterfaceIdiom == .phone && session?.kind == .jellyfin && quality == .mobile360p
            ? item.canonicalMobileBitmapSource : nil
        if let mobileBitmapSource { item.preferredMediaSourceID = mobileBitmapSource.id }
        if quality == .original {
            item.preferredMediaSourceID = edition.mediaSourceID
            if UIDevice.current.userInterfaceIdiom == .phone, session?.kind == .jellyfin,
               item.type == "Episode", item.preferredMediaSourceID == nil,
               item.mediaSources?.count == 1, let source = item.mediaSources?.first,
               source.id.caseInsensitiveCompare(item.id) == .orderedSame, source.container?.lowercased() == "mp4" {
                item.preferredMediaSourceID = source.id
            }
        }
        do {
            let request: URLRequest
            if demo, let url = Bundle.main.url(forResource: "Demo", withExtension: "mp4") {
                request = URLRequest(url: url)
            } else if let session {
                if (session.kind == .jellyfin || session.kind == .emby), item.shouldSaveAudiobookChapters {
                    downloadAudiobook(item, quality: quality, session: session, downloadFileItemID: downloadFileItemID)
                    return
                }
                request = try MediaServer(session: session).downloadRequest(for: item.id, mediaSourceID: item.preferredMediaSourceID,
                                                                            quality: quality, downloadFileItemID: downloadFileItemID,
                                                                            jellyfinMobileSubtitlesSeparate: mobileBitmapSource != nil)
            } else {
                throw URLError(.fileDoesNotExist)
            }
            saveDownload(item, request: request, quality: quality, useBackgroundTransfer: true, downloadFileItemID: downloadFileItemID,
                         jellyfinMobileSubtitlesSeparate: mobileBitmapSource != nil)
        } catch {
            downloads.error = error.localizedDescription
        }
    }

    private func downloadMobileMovie(_ item: MediaItem, audio: JellyfinMobileMovieAudio, owner: ServerSession) {
        let revision = accounts.activeProfileRevision
        func isCurrent() -> Bool {
            accounts.active == owner && accounts.activeProfileRevision == revision && catalog.server?.session == owner
                && kidsModePolicy.allows(.download) && kidsModePolicy.allows(item)
        }
        Task {
            let server = MediaServer(session: owner)
            do {
                try await audio.authorize(using: server)
                guard !Task.isCancelled, isCurrent(),
                      downloads.canPrepareRemoteDownload(for: owner.accountID) else { return }
                let request = try server.downloadRequest(for: item.id, mediaSourceID: audio.sourceID, quality: .mobile360p,
                                                         jellyfinMobileMovieAudio: audio)
                var selected = item
                selected.preferredMediaSourceID = audio.sourceID
                saveDownload(selected, request: request, quality: .mobile360p, useBackgroundTransfer: true,
                             jellyfinMobileMovieAudio: audio)
            } catch {
                guard !Task.isCancelled, isCurrent() else { return }
                downloads.error = String(localized: JellyfinMobileMovieAudio.unavailable)
            }
        }
    }

    private func downloadAudiobook(_ item: MediaItem, quality: OfflineDownloadQuality, session: ServerSession,
                                  downloadFileItemID: String?) {
        var item = item
        item.preferredMediaSourceID = item.preferredMediaSourceID ?? item.mediaSources?.first?.id
        do {
            let request = try MediaServer(session: session).downloadRequest(
                for: item.id, mediaSourceID: item.preferredMediaSourceID, quality: quality, downloadFileItemID: downloadFileItemID
            )
            let client = PlaybackNavigationClient(baseURL: session.baseURL, authorization: session.authorization,
                userID: session.userID, itemID: item.id, sourceID: item.preferredMediaSourceID, serverKind: session.kind)
            let runtime = item.runtimeTicks.flatMap { $0 > 0 ? Double($0) / 10_000_000 : nil }
            let coverURL = MediaServer(session: session).audiobookArtwork(for: item)
            Task {
                async let metadata = client.load(runtime: runtime, includePreviews: false)
                async let artwork = AudiobookArtwork.data(at: coverURL)
                let (navigation, cover) = await (metadata, artwork)
                guard !Task.isCancelled, accounts.active?.accountID == session.accountID,
                      kidsModePolicy.allows(.download), kidsModePolicy.allows(item) else { return }
                saveDownload(item, request: request, quality: quality, useBackgroundTransfer: true,
                             chapters: navigation.chapters, coverArtwork: cover, downloadFileItemID: downloadFileItemID)
            }
        } catch {
            downloads.error = error.localizedDescription
        }
    }

    private func saveDownload(_ item: MediaItem, request: URLRequest, quality: OfflineDownloadQuality,
                              useBackgroundTransfer: Bool, chapters: [PlaybackChapter] = [], coverArtwork: Data? = nil,
                              estimatedBytes: Int64? = nil, downloadFileItemID: String? = nil,
                              jellyfinMobileSubtitlesSeparate: Bool = false,
                              jellyfinMobileMovieAudio: JellyfinMobileMovieAudio? = nil) {
        let estimate = estimatedBytes ?? DownloadStoragePolicy.estimate(
            runtimeTicks: item.runtimeTicks, sources: item.mediaSources ?? [], sourceID: item.preferredMediaSourceID,
            quality: quality
        )
        downloads.download(
            itemID: item.id, title: item.name, accountID: accountID, request: request,
            runtimeTicks: demo ? 180_000_000 : item.runtimeTicks,
            mediaType: chapters.isEmpty ? item.type : "AudioBook", seriesID: item.seriesID,
            episodeMetadata: DownloadEpisodeMetadata(item), mediaSourceID: item.preferredMediaSourceID,
            quality: quality, useBackgroundTransfer: useBackgroundTransfer, chapters: chapters, coverArtwork: coverArtwork,
            presentationMetadata: DownloadPresentationMetadata(
                productionYear: item.productionYear, officialRating: item.officialRating,
                overview: session?.kind == .jellyfin && item.type == "Episode" ? item.overview : nil
            ),
            estimatedBytes: estimate, downloadFileItemID: downloadFileItemID,
            jellyfinMobileSubtitlesSeparate: jellyfinMobileSubtitlesSeparate,
            jellyfinMobileMovieAudio: jellyfinMobileMovieAudio
        )
    }

    private func playDownload(_ item: DownloadedMedia) {
        guard kidsModePolicy.allows(.downloads) else { return }
        guard let session, session.kind == .jellyfin, UIDevice.current.userInterfaceIdiom == .phone,
              item.mediaType == "Episode" else {
            presentPlayback(makeDownloadRequest(item))
            return
        }
        playOwnedDownloadedEpisode(item, session: session)
    }

    private func playSavedShowEpisode(_ item: DownloadedMedia) {
        guard UIDevice.current.userInterfaceIdiom == .pad else {
            playDownload(item)
            return
        }
        guard selectedTab == .downloads, playback == nil, kidsModePolicy.allows(.downloads),
              let session, session.kind == .jellyfin, item.mediaType == "Episode" else { return }
        playOwnedDownloadedEpisode(item, session: session)
    }

    private func playOwnedDownloadedEpisode(_ item: DownloadedMedia, session: ServerSession) {
        guard accounts.active == session, item.accountID == session.accountID else { return }
        let available = DownloadedMedia.available(downloads.items(for: session.accountID), in: downloads.folder)
        guard let current = available.first(where: { $0.id == item.id && $0.fileName == item.fileName }) else { return }
        let episodes = DownloadCatalog(items: available).savedPlaybackSeason(containing: current)
        guard episodes.count > 1, let index = episodes.firstIndex(where: { $0.id == current.id }) else {
            presentPlayback(makeDownloadRequest(current))
            return
        }
        let savedSeason = SavedSeasonPlayback(
            preceding: episodes.prefix(index).map { makeDownloadRequest($0, isEpisode: true) },
            upcoming: episodes.dropFirst(index + 1).map { makeDownloadRequest($0, isEpisode: true) }
        )
        presentPlayback(makeDownloadRequest(current, isEpisode: true), savedSeason: savedSeason)
    }

    private func makeDownloadRequest(_ item: DownloadedMedia, isEpisode: Bool = false) -> PlaybackRequest {
        var request = makeRequest(
            itemID: item.itemID ?? item.id, title: item.title, resumeTicks: item.resumeTicks,
            runtimeTicks: item.runtimeTicks, localURL: downloads.file(for: item),
            isAudio: ["Audio", "AudioBook", "Audiobook"].contains(item.mediaType ?? ""),
            isEpisode: isEpisode, mediaSourceID: isEpisode ? item.mediaSourceID : nil,
            isAudiobook: item.mediaType?.lowercased() == "audiobook",
            audiobookArtworkURL: downloads.audiobookArtwork(for: item)
        )
        request.offlineSubtitles = downloads.offlineSubtitles(for: item)
        request.offlineChapters = item.chapters ?? []
        if let owner = session, accounts.active == owner, UIDevice.current.userInterfaceIdiom == .phone,
           !kidsModePolicy.enabled {
            if let markers = item.jellyfinOfflineMarkers,
               markers.identity == JellyfinOfflineMarkers.Identity(item, owner: owner, folder: downloads.folder) {
                request.jellyfinOfflineMarkers = markers
                request.mediaSourceID = markers.identity.sourceID
                request.supportsMediaSegments = true
            }
            let revision = accounts.activeProfileRevision
            let access = DownloadedJellyfinSecondarySubtitles(item, owner: owner, folder: downloads.folder) { [accounts, downloads] in
                guard accounts.active == owner, accounts.activeProfileRevision == revision else { return nil }
                return downloads.items(for: owner.accountID).first { $0.id == item.id && $0.fileName == item.fileName }
            }
            if let access {
                request.mediaSourceID = access.scope.sourceID
                request.downloadedJellyfinSecondarySubtitles = access
            }
        }
        #if MOONFIN_AETHER_COMPATIBILITY
        if let session, session.kind == .jellyfin, accounts.active == session,
           UIDevice.current.userInterfaceIdiom == .phone {
            let revision = accounts.activeProfileRevision
            let access = DownloadedMatroskaPlayback(item, accountID: session.accountID, folder: downloads.folder) { [accounts, downloads] in
                guard accounts.active == session, accounts.activeProfileRevision == revision else { return nil }
                return downloads.items(for: session.accountID).first { $0.id == item.id }
            }
            if let access {
                request.mediaSourceID = item.mediaSourceID
                request.downloadedMatroskaPlayback = access
            }
        }
        #endif
        return request
    }
    #endif
}

#if os(tvOS)
extension FocusedValues {
    @Entry fileprivate var tvAlbumBrowseTab: MoonfinLibraryShell.DestinationTab?
}
#endif

#if os(iOS)
private struct IPhoneAlbumAccessory: View {
    @Environment(\.tabViewBottomAccessoryPlacement) private var placement
    @State private var artwork: (url: URL, image: UIImage)?

    let player: NativePlayerSession
    let hasNext: Bool
    let pending: Bool
    let canControl: () -> Bool
    let open: () -> Void
    let toggle: () -> Void
    let next: () -> Void
    let stop: () -> Void
    let showActions: () -> Void

    var body: some View {
        let isPlaying = player.audiobookPlaybackState.isPlaying
        let ready = canControl()
        let inline = placement == .inline
        HStack(spacing: inline ? 3 : 7) {
            Button(action: open) {
                HStack(spacing: 8) {
                    cover(size: inline ? 27 : 32)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(player.request.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                        if !inline, let artist = player.request.iPhoneAlbumTrackArtist {
                            Text(artist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .accessibilityLabel(player.request.title)
            .accessibilityHint(Text("Open player"))
            .accessibilityIdentifier("playback.album.accessory.open")
            .disabled(pending)
            control(isPlaying ? "Pause" : "Play", icon: isPlaying ? "pause.fill" : "play.fill",
                    id: "toggle", action: toggle)
                .disabled(!ready)
            if inline {
                control("More", icon: "ellipsis", id: "actions", action: showActions)
                    .disabled(!ready)
            } else {
                control("Next", icon: "forward.end.fill", id: "next", action: next).disabled(!ready || !hasNext)
                control("Stop", icon: "stop.fill", id: "stop", action: stop).disabled(!ready)
            }
        }
        .buttonStyle(.plain)
        .padding(.horizontal, inline ? 6 : 12)
        .task(id: player.request.iPhoneAlbumArtworkURL) {
            guard let url = player.request.iPhoneAlbumArtworkURL,
                  let (data, response) = try? await PlaybackHTTP.data(for: URLRequest(url: url)),
                  !Task.isCancelled, response.statusCode == 200, response.url == url, let image = UIImage(data: data) else { return }
            artwork = (url, image)
        }
    }

    private func control(_ title: LocalizedStringKey, icon: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { controlLabel(title, icon: icon) }
            .accessibilityIdentifier("playback.album.accessory.\(id)")
    }

    private func controlLabel(_ title: LocalizedStringKey, icon: String) -> some View {
        Label(title, systemImage: icon)
            .labelStyle(.iconOnly)
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
    }

    private func cover(size: CGFloat) -> some View {
        Group {
            if let artwork, artwork.url == player.request.iPhoneAlbumArtworkURL {
                Image(uiImage: artwork.image).resizable().scaledToFill()
            } else {
                Color.clear.overlay {
                    Image(systemName: "music.note").font(.subheadline.weight(.semibold))
                }
            }
        }
        .frame(width: size, height: size)
        .background(.quaternary, in: .rect(cornerRadius: 7))
        .clipShape(.rect(cornerRadius: 7))
        .accessibilityHidden(true)
    }
}
#endif

private struct SavedSeasonPlayback {
    let preceding: [PlaybackRequest]
    let upcoming: [PlaybackRequest]
}

private struct PresentedPlayback: Identifiable {
    #if os(tvOS)
    let tvPresentationID = UUID()
    #elseif os(iOS)
    let phonePresentationID = UUID()
    #endif
    let request: PlaybackRequest
    let episode: MediaItem?
    let jellyfinAudiobookLeaf: MediaItem?
    let plannedUpcoming: [MediaItem]
    let plannedPreceding: [MediaItem]
    let containerKind: ContainerPlaybackPlan.Kind?
    let cinemaMode: CinemaModeOptions?
    let syncPlay: SyncPlayPlayback?
    let watchParty: MoonbaseWatchPartyPlayer?
    let automationSelection: PlaybackAutomationSelection
    let savedSeason: SavedSeasonPlayback?
    let streamsEpisodeQueue: Bool

    var id: String { watchParty?.selection.id ?? syncPlay?.selection.id ?? request.id }
    var continuousPlayback: Bool {
        containerKind == .album || containerKind == .playlist || containerKind == .collection || jellyfinAudiobookLeaf != nil
    }
}

private struct PresentedQuickLook: Identifiable {
    let request: NativeQuickLookRequest
    var placement: NativeQuickLookPlacement
    #if os(iOS)
    var tabletScope: TabletQuickLookScope?
    #endif

    var id: String { request.item.id }
}

#if os(iOS)
private struct TabletQuickLookScope {
    let owner: ServerSession
    let revision: UUID
    let id = UUID()
}
#endif

private struct CatalogNavigation<Content: View, Detail: View>: View {
    @Environment(Accounts.self) private var accounts: Accounts?
    @Environment(\.kidsModePolicy) private var kidsModePolicy
    @Environment(\.quickLookRouter) private var quickLookRouter
    @State private var path: NavigationPath
    @State private var initialQuickLook: MediaItem?
    #if os(tvOS)
    @State private var folderReturnFocus: TVJellyfinFolderNavigation.ReturnFocus?
    #endif
    @Binding private var notifiedItem: NotifiedLibraryItem?
    let genreCatalog: CatalogModel?
    let iPadMovieFolderCatalog: CatalogModel?
    let detail: (MediaItem, @escaping (MediaItem) -> Void) -> Detail
    let remote: RemoteCatalogFocus?
    let remoteEnabled: Bool
    let canOpenNotifiedItem: (NotifiedLibraryItem) -> Bool
    let adaptsIPadSearchTitleQuickLook: Bool
    let content: (@escaping (MediaItem) -> Void) -> Content

    private struct SeasonOpenedFromSeries: Hashable {
        let item: MediaItem
    }

    init(initialItem: MediaItem? = nil, initialGenre: GenreCategory? = nil,
         initialPlayback: NativeMediaBarActivation.Intent? = nil, genreCatalog: CatalogModel? = nil,
         iPadMovieFolderCatalog: CatalogModel? = nil, opensInitialHomeActivityDetails: Bool = false,
         opensInitialLinkedLibraryDetails: Bool = false,
         adaptsIPadSearchTitleQuickLook: Bool = false,
         initialDetailStyle: NativeDetailStyle,
         detail: @escaping (MediaItem, @escaping (MediaItem) -> Void) -> Detail,
         remote: RemoteCatalogFocus? = nil, remoteEnabled: Bool = false,
         notifiedItem: Binding<NotifiedLibraryItem?> = .constant(nil),
         canOpenNotifiedItem: @escaping (NotifiedLibraryItem) -> Bool = { _ in false },
         content: @escaping (@escaping (MediaItem) -> Void) -> Content) {
        self.genreCatalog = genreCatalog
        self.iPadMovieFolderCatalog = iPadMovieFolderCatalog
        self.detail = detail
        self.remote = remote
        self.remoteEnabled = remoteEnabled
        _notifiedItem = notifiedItem
        self.canOpenNotifiedItem = canOpenNotifiedItem
        self.adaptsIPadSearchTitleQuickLook = adaptsIPadSearchTitleQuickLook
        self.content = content
        var path = NavigationPath()
        let preview = initialPlayback == nil && !opensInitialHomeActivityDetails
            ? initialItem.flatMap { initialDetailStyle.opensQuickLook(for: $0.type) ? $0 : nil } : nil
        if let initialPlayback { path.append(initialPlayback) }
        else if preview == nil, let initialItem {
            #if os(tvOS)
            if opensInitialHomeActivityDetails || opensInitialLinkedLibraryDetails {
                path.append(LinkedJellyfinTVTitle(item: initialItem, playbackIntent: nil))
            } else {
                path.append(initialItem)
            }
            #else
            path.append(initialItem)
            #endif
        }
        if let initialGenre { path.append(initialGenre) }
        _path = State(initialValue: path)
        _initialQuickLook = State(initialValue: preview)
    }

    var body: some View {
        NavigationStack(path: $path) {
            let root = content { item in
                let adaptive = adaptsIPadSearchTitleQuickLook && path.isEmpty
                    && ["Movie", "Series", "Episode"].contains(item.type)
                open(item, adaptsIPadSearchTitle: adaptive) { openPage(item) }
            }
                .environment(\.remoteCatalogFocus, remoteEnabled && path.isEmpty ? remote : nil)
                .environment(\.catalogIsAtRoot, path.isEmpty)
                .navigationDestination(for: MediaItem.self) { destination($0) }
                .navigationDestination(for: SeasonOpenedFromSeries.self) { season in
                    destination(season.item, seasonHasSeriesBack: true)
                }
                #if os(tvOS)
                .navigationDestination(for: TVJellyfinFolderRoute.self, destination: folderDestination)
                .navigationDestination(for: LinkedJellyfinTVTitle.self) { title in
                    destination(title.item)
                        .environment(\.opensJellyfinTVTitleLink, true)
                        .environment(\.homePlaybackIntent, title.playbackIntent)
                        .onExitCommand {
                            if !path.isEmpty { path.removeLast() }
                        }
                }
                #endif
                .navigationDestination(for: NativeMediaBarActivation.Intent.self) { intent in
                    destination(intent.item)
                        .environment(\.homePlaybackIntent, intent)
                }
                .navigationDestination(for: GenreCategory.self) { genre in
                    if let genreCatalog, !kidsModePolicy.enabled {
                        LibraryItemsView(catalog: genreCatalog, library: nil, open: open,
                                         genre: genre, genreScope: .moviesAndShows)
                    }
                }
            #if os(iOS)
            root.navigationDestination(for: IPadMovieFolderRoute.self, destination: iPadMovieFolderDestination)
            #else
            root
            #endif
        }
        .environment(\.catalogDetailDestination, { item in AnyView(destination(item)) })
        #if os(iOS) || os(tvOS)
        .environment(\.catalogScopedDetailDestination, { item, open in AnyView(detail(item, open)) })
        #endif
        .environment(\.catalogOpenFullDetails, openPage)
        .environment(\.catalogPlayFromHome, openAndPlayFromHome)
        .environment(\.quickLookLibraryLink, NativeQuickLookLibraryLink(offersPreview: offersQuickLook, open: open))
        .task {
            if let item = initialQuickLook {
                initialQuickLook = nil
                open(item)
            }
        }
        .onChange(of: notifiedItem, initial: true) { _, request in
            guard let request else { return }
            notifiedItem = nil
            guard canOpenNotifiedItem(request) else { return }
            #if os(tvOS)
            if request.profileRevision != nil && !request.fromPlaybackCast {
                let title = LinkedJellyfinTVTitle(item: request.item, playbackIntent: request.playbackIntent)
                var entry = Transaction()
                entry.disablesAnimations = true
                withTransaction(entry) { path.append(title) }
                return
            }
            #endif
            openPage(request.item)
        }
        .onAppear {
            remote?.install(reset: { path = NavigationPath() }, pop: {
                guard !path.isEmpty else { return false }
                path.removeLast()
                return true
            }, isAtRoot: { path.isEmpty })
        }
        .onDisappear { remote?.uninstall() }
    }

    @ViewBuilder
    private func destination(_ item: MediaItem, seasonHasSeriesBack: Bool = false) -> some View {
        if kidsModePolicy.allows(item) {
            detail(item, { child in openChild(child, from: item) })
                #if os(iOS)
                .environment(\.openIPadMovieFolder, iPadMovieFolderAction(for: item))
                #endif
                .environment(\.permitsEpisodeCardSeriesNavigation,
                             supportsEpisodeCardSeries && item.type == "Season" && !seasonHasSeriesBack)
        } else {
            ContentUnavailableView("Unavailable in Kids Mode", systemImage: "lock")
        }
    }

    #if os(iOS)
    private func iPadMovieFolderAction(for item: MediaItem) -> (@MainActor (IPadMovieFolderRoute) -> Void)? {
        guard UIDevice.current.userInterfaceIdiom == .pad, iPadMovieFolderCatalog != nil, item.type == "CollectionFolder",
              JellyfinFolderBrowse.LibraryKind(collectionType: item.collectionType) == .movies else { return nil }
        return { route in
            guard route.libraryID == item.id else { return }
            openIPadMovieFolder(route)
        }
    }

    private func iPadMovieFolderScope(_ route: IPadMovieFolderRoute) -> JellyfinFolderBrowse.Scope? {
        guard UIDevice.current.userInterfaceIdiom == .pad, !kidsModePolicy.enabled,
              let catalog = iPadMovieFolderCatalog, let session = catalog.server?.session, session.kind == .jellyfin,
              accounts?.active == session, route.accountID == session.accountID,
              route.profileRevision == accounts?.activeProfileRevision,
              route.folder.type == "Folder", !route.folder.id.isEmpty, kidsModePolicy.allows(route.folder),
              catalog.libraries.contains(where: {
                  $0.id == route.libraryID && $0.type == "CollectionFolder" &&
                      JellyfinFolderBrowse.LibraryKind(collectionType: $0.collectionType) == .movies
              }) else { return nil }
        return .init(session: session, profileRevision: route.profileRevision)
    }

    private func openIPadMovieFolder(_ route: IPadMovieFolderRoute) {
        guard iPadMovieFolderScope(route) != nil else { return }
        path.append(route)
    }

    @ViewBuilder private func iPadMovieFolderDestination(_ route: IPadMovieFolderRoute) -> some View {
        if let catalog = iPadMovieFolderCatalog, let scope = iPadMovieFolderScope(route) {
            JellyfinFolderView(catalog: catalog, folder: route.folder, scope: scope) { child in
                guard iPadMovieFolderScope(route) != nil else { return }
                if child.type == "Folder", child.id != route.folder.id {
                    var next = route
                    next.folder = child
                    openIPadMovieFolder(next)
                } else if child.type != "Folder" {
                    openChild(child, from: route.folder)
                }
            }
        } else {
            ContentUnavailableView("Library Unavailable", systemImage: "lock")
        }
    }
    #endif

    #if os(tvOS)
    private func permitsFolderRoute(_ route: TVJellyfinFolderRoute) -> Bool {
        route.permits(active: accounts?.active, revision: accounts?.activeProfileRevision,
                      restricted: kidsModePolicy.enabled)
    }

    @ViewBuilder
    private func folderDestination(_ route: TVJellyfinFolderRoute) -> some View {
        if let item = route.items.last, permitsFolderRoute(route), kidsModePolicy.allows(item) {
            detail(item) { child in
                guard permitsFolderRoute(route), kidsModePolicy.allows(child) else { return }
                if child.type == "Folder" {
                    guard path.count == route.items.count, !route.items.contains(where: { $0.id == child.id }) else { return }
                    folderReturnFocus = nil
                    path.append(TVJellyfinFolderRoute(items: route.items + [child], accountID: route.accountID,
                                                      profileRevision: route.profileRevision))
                } else {
                    openChild(child, from: item)
                }
            }
            .environment(\.tvJellyfinFolderNavigation, TVJellyfinFolderNavigation(
                ancestors: route.items.dropLast(),
                returnFocus: folderReturnFocus.flatMap {
                    $0.destinationID == item.id && $0.profileRevision == route.profileRevision ? $0 : nil
                },
                jump: { ancestorID in jumpToFolderAncestor(ancestorID, from: route) },
                consumeFocus: { requestID in
                    if folderReturnFocus?.id == requestID { folderReturnFocus = nil }
                }
            ))
        } else {
            ContentUnavailableView("Library Unavailable", systemImage: "lock")
        }
    }

    private func jumpToFolderAncestor(_ id: String, from route: TVJellyfinFolderRoute) {
        guard permitsFolderRoute(route), path.count == route.items.count,
              let ancestor = route.items.dropLast().firstIndex(where: { $0.id == id }) else { return }
        let child = route.items[route.items.index(after: ancestor)]
        folderReturnFocus = .init(destinationID: id, childID: child.id, profileRevision: route.profileRevision)
        path.removeLast(route.items.count - ancestor - 1)
    }
    #endif

    private var supportsEpisodeCardSeries: Bool {
        #if os(iOS)
        guard UIDevice.current.userInterfaceIdiom == .phone else { return false }
        #endif
        return accounts?.active?.kind == .jellyfin && !kidsModePolicy.enabled
    }

    private func openChild(_ child: MediaItem, from parent: MediaItem) {
        guard supportsEpisodeCardSeries, parent.type == "Series", child.type == "Season", child.seriesID == parent.id else {
            open(child)
            return
        }
        open(child) {
            guard kidsModePolicy.allows(child) else { return }
            path.append(SeasonOpenedFromSeries(item: child))
        }
    }

    private func open(_ item: MediaItem) {
        open(item) { openPage(item) }
    }

    private func open(_ item: MediaItem, adaptsIPadSearchTitle: Bool = false, fullDetails: @escaping () -> Void) {
        guard kidsModePolicy.allows(item) else { return }
        if let quickLookRouter, offersQuickLook(item) {
            quickLookRouter.present(NativeQuickLookRequest(item: item, openFull: fullDetails, openOther: open,
                                                         adaptsIPadSearchTitle: adaptsIPadSearchTitle))
        } else {
            fullDetails()
        }
    }

    private func offersQuickLook(_ item: MediaItem) -> Bool {
        kidsModePolicy.allows(item) && quickLookRouter?.style.opensQuickLook(for: item.type) == true
    }

    private func openAndPlayFromHome(_ intent: NativeMediaBarActivation.Intent) {
        guard path.isEmpty, intent.eligible(policy: kidsModePolicy) else { return }
        #if os(tvOS)
        // Open the Details route behind playback without a competing navigation focus transition.
        var entry = Transaction()
        entry.disablesAnimations = true
        withTransaction(entry) { path.append(intent) }
        #else
        path.append(intent)
        #endif
    }

    private func openPage(_ item: MediaItem) {
        guard kidsModePolicy.allows(item) else { return }
        path.append(item)
    }
}

extension EnvironmentValues {
    @Entry var catalogDetailDestination: (@MainActor (MediaItem) -> AnyView)? = nil
    #if os(iOS) || os(tvOS)
    @Entry var catalogScopedDetailDestination: (@MainActor (MediaItem, @escaping (MediaItem) -> Void) -> AnyView)? = nil
    #endif
    @Entry var catalogOpenFullDetails: (@MainActor (MediaItem) -> Void)? = nil
    @Entry var permitsEpisodeCardSeriesNavigation = false
    @Entry var catalogIsAtRoot: Bool = true
    #if os(iOS)
    @Entry var openIPadMovieFolder: (@MainActor (IPadMovieFolderRoute) -> Void)? = nil
    #endif
    @Entry var catalogPlayLibraryMovie: (@MainActor (NativeMediaBarActivation.Intent) async -> Bool)? = nil
    @Entry var catalogPlayLibrarySeries: (@MainActor (NativeMediaBarActivation.Intent) async -> Bool)? = nil
    #if os(tvOS)
    @Entry var opensJellyfinTVTitleLink = false
    @Entry var tvPlaybackIsPresented = false
    @Entry var tvGuidePlaybackReturn: LiveTVGuidePlaybackReturn?
    #endif
}
