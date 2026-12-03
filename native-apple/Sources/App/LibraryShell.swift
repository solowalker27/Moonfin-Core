import SwiftUI

struct MoonfinLibraryShell: View {
    let accounts: Accounts
    let session: ServerSession?
    let demo: Bool

    @State private var catalog: CatalogModel
    #if os(iOS)
    @Environment(DownloadLibrary.self) private var downloads
    @Environment(\.scenePhase) private var scenePhase
    #endif
    @State private var playback: PresentedPlayback?
    @AppStorage("autoplayNextEpisode") private var autoplayNextEpisode = true
    @AppStorage("resumePlayback") private var resume = true
    @AppStorage("applyEDL") private var applyEDL = true
    @AppStorage("maximumBitrate") private var maximumBitrate = 0

    private var kidsModePolicy: KidsModePolicy { KidsModePolicy(enabled: accounts.kidsMode.isEnabled) }

    init(accounts: Accounts, session: ServerSession?, demo: Bool) {
        self.accounts = accounts
        self.session = session
        self.demo = demo
        _catalog = State(initialValue: session.map(CatalogModel.init(session:)) ?? CatalogModel.demo())
    }

    var body: some View {
        playbackSurface
            .environment(\.kidsModePolicy, kidsModePolicy)
            .onChange(of: kidsModePolicy.enabled) { _, enabled in
                if enabled { playback = nil }
            }
            #if os(iOS)
            .task(id: scenePhase == .active && kidsModePolicy.allows(.downloads)) {
                guard kidsModePolicy.allows(.downloads), scenePhase == .active, let session else { return }
                var wasConnected = false
                for await connected in OfflineDownloadConnection.changes() {
                    if connected && !wasConnected {
                        await downloads.refreshOfflinePlaybackProgress(session: session, includeSynced: false)
                        await downloads.refreshSmartDownloads(session: session)
                    }
                    wasConnected = connected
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
            #endif
    }

    @ViewBuilder private var playbackSurface: some View {
        #if os(tvOS)
        ZStack {
            tabs
                .id(kidsModePolicy.enabled)
                .disabled(playback != nil)
                .opacity(playback == nil ? 1 : 0)
                .accessibilityHidden(playback != nil)
            if let playback {
                player(for: playback, onClose: dismissTVPlayback)
                    .id(playback.id)
            }
        }
        .onChange(of: playback?.id) { previous, current in
            if previous != nil && current == nil { playbackDismissed() }
        }
        #else
        tabs
            .id(kidsModePolicy.enabled)
            .fullScreenCover(item: $playback, onDismiss: playbackDismissed) { playback in
                player(for: playback)
            }
        #endif
    }

    private func player(for playback: PresentedPlayback, onClose: (() -> Void)? = nil) -> some View {
        QueuePlayerView(
            request: playback.request,
            autoplay: playback.continuousPlayback || autoplayNextEpisode,
            allowRepeats: playback.containerKind == .playlist,
            loadUpcoming: {
                let episodes: [MediaItem] = if let episode = playback.episode {
                    await catalog.episodeQueue(after: episode)
                } else {
                    []
                }
                return kidsModePolicy.visibleItems(episodes.isEmpty ? playback.plannedUpcoming : episodes).map {
                    makeRequest(for: $0, startAtBeginning: true)
                }
            },
            onFinish: playbackFinished, onPosition: playbackPositionChanged, onClose: onClose
        )
    }

    #if os(tvOS)
    private func dismissTVPlayback() { playback = nil }
    #endif

    private var tabs: some View {
        TabView {
            Tab("Home", systemImage: "house") {
                CatalogNavigation(detail: detail) { open in
                    HomeView(catalog: catalog, open: open)
                }
            }
            if kidsModePolicy.allows(.libraries) {
                Tab("Libraries", systemImage: "rectangle.stack") {
                    CatalogNavigation(detail: detail) { _ in
                        LibrariesView(catalog: catalog)
                            .toolbar {
                                if kidsModePolicy.allows(.liveTV), let session, session.kind != .plex {
                                    ToolbarItem {
                                        NavigationLink {
                                            LiveTVView(session: session) { id, title, runtime, live in
                                                guard kidsModePolicy.allows(.liveTV) else { return }
                                                play(itemID: id, title: title, runtimeTicks: runtime, isLive: live)
                                            }
                                        } label: {
                                            Label("Live TV", systemImage: "tv")
                                        }
                                    }
                                }
                            }
                    }
                }
            }
            #if os(iOS)
            if kidsModePolicy.allows(.downloads), session?.kind != .plex {
                Tab("Downloads", systemImage: "arrow.down.circle") {
                    NavigationStack {
                        DownloadsView(library: downloads, accountID: accountID, session: session, play: playDownload)
                    }
                }
            }
            #endif
            Tab("Settings", systemImage: "gearshape") {
                NavigationStack {
                    MoonfinSettingsView(accounts: accounts, demo: demo)
                }
            }
            #if os(iOS)
            Tab(role: .search) {
                CatalogNavigation(detail: detail) { open in
                    SearchView(catalog: catalog, open: open)
                }
            }
            #else
            Tab("Search", systemImage: "magnifyingglass") {
                CatalogNavigation(detail: detail) { open in
                    SearchView(catalog: catalog, open: open)
                }
            }
            #endif
        }
        #if os(iOS)
        .tabViewStyle(.sidebarAdaptable)
        .tabBarMinimizeBehavior(.onScrollDown)
        #endif
    }

    @ViewBuilder
    private func detail(_ item: MediaItem, open: @escaping (MediaItem) -> Void) -> some View {
        if item.type == "CollectionFolder" {
            let favorites = item.id == LibrariesView.favorites.id
            LibraryItemsView(catalog: catalog, library: favorites ? nil : item,
                             initialFilter: favorites ? .favorite : .all, open: open)
        } else {
            #if os(iOS)
            MediaDetailView(catalog: catalog, item: item, play: play, open: open,
                            download: session?.kind == .plex ? nil : download, playContainer: play)
            #else
            MediaDetailView(catalog: catalog, item: item, play: play, open: open, playContainer: play)
            #endif
        }
    }

    private func play(_ item: MediaItem) {
        guard kidsModePolicy.allows(item), kidsModePolicy.allows(.play) else { return }
        presentPlayback(makeRequest(for: item), episode: item.type == "Episode" ? item : nil)
    }

    private func play(_ plan: ContainerPlaybackPlan) {
        guard kidsModePolicy.allows(plan.first), kidsModePolicy.allows(.play) else { return }
        presentPlayback(
            makeRequest(for: plan.first, startAtBeginning: plan.resumeTicks == 0),
            episode: plan.kind == .episodic ? plan.first : nil,
            plannedUpcoming: kidsModePolicy.visibleItems(plan.upcoming), containerKind: plan.kind
        )
    }

    private func makeRequest(for item: MediaItem, startAtBeginning: Bool = false) -> PlaybackRequest {
        makeRequest(
            itemID: item.id, title: item.name,
            resumeTicks: !demo && !startAtBeginning ? item.userData?.positionTicks ?? 0 : 0,
            runtimeTicks: demo ? 180_000_000 : item.runtimeTicks,
            isAudio: ["Audio", "AudioBook", "Audiobook"].contains(item.type) || item.mediaType == "Audio",
            isLive: item.type == "TvChannel", isEpisode: item.type == "Episode", mediaSourceID: item.preferredMediaSourceID
        )
    }

    private func play(
        itemID: String, title: String, resumeTicks: Int64 = 0, runtimeTicks: Int64? = nil,
        localURL: URL? = nil, isAudio: Bool = false, isLive: Bool = false
    ) {
        presentPlayback(makeRequest(itemID: itemID, title: title, resumeTicks: resumeTicks, runtimeTicks: runtimeTicks,
                                    localURL: localURL, isAudio: isAudio, isLive: isLive))
    }

    private func makeRequest(
        itemID: String, title: String, resumeTicks: Int64 = 0, runtimeTicks: Int64? = nil,
        localURL: URL? = nil, isAudio: Bool = false, isLive: Bool = false, isEpisode: Bool = false,
        mediaSourceID: String? = nil
    ) -> PlaybackRequest {
        let local = localURL ?? (demo ? Bundle.main.url(forResource: "Demo", withExtension: "mp4") : nil)
        return PlaybackRequest(
            title: title, itemID: itemID, serverURL: local == nil ? session?.baseURL : nil,
            userID: session?.userID ?? "", authorization: session?.authorization ?? "",
            accessToken: session?.token ?? "", usesJellyfinEDL: applyEDL && session?.kind == .jellyfin && local == nil,
            resumeTicks: resume ? resumeTicks : 0, mediaSourceID: mediaSourceID, runtimeTicks: runtimeTicks,
            localURL: local, isAudio: isAudio, isLive: isLive, isEpisode: isEpisode, deviceID: session?.deviceID,
            maxStreamingBitrate: maximumBitrate > 0 ? maximumBitrate : nil,
            supportsMediaSegments: local == nil && session?.kind == .jellyfin && !isLive && !isAudio,
            serverKind: session?.kind
        )
    }

    private func presentPlayback(
        _ request: PlaybackRequest, episode: MediaItem? = nil,
        plannedUpcoming: [MediaItem] = [], containerKind: ContainerPlaybackPlan.Kind? = nil
    ) {
        guard !request.isLive || kidsModePolicy.allows(.liveTV) else { return }
        #if os(iOS)
        downloads.setSmartDownloadPlayback(itemID: request.itemID, accountID: accountID)
        #endif
        playback = PresentedPlayback(
            request: request, episode: episode, plannedUpcoming: plannedUpcoming, containerKind: containerKind
        )
    }

    private func playbackFinished(_ request: PlaybackRequest) {
        if request.localURL == nil && !request.isLive {
            catalog.updateLocalProgress(itemID: request.itemID, ticks: 0, finished: true)
        }
        #if os(iOS)
        if let saved = downloads.items(for: accountID).first(where: { downloads.file(for: $0) == request.localURL }) {
            downloads.finishOfflinePlayback(for: saved)
        } else if kidsModePolicy.allows(.downloads), let session, !request.isLive {
            Task { await downloads.refreshSmartDownloads(session: session, recentlyFinishedItemID: request.itemID) }
        }
        #endif
    }

    private func playbackPositionChanged(_ request: PlaybackRequest, _ ticks: Int64) {
        if request.localURL == nil && !request.isLive {
            catalog.updateLocalProgress(itemID: request.itemID, ticks: ticks, finished: false)
        }
        #if os(iOS)
        downloads.setSmartDownloadPlayback(itemID: request.itemID, accountID: accountID)
        if let saved = downloads.items(for: accountID).first(where: { downloads.file(for: $0) == request.localURL }) {
            downloads.savePosition(ticks, for: saved)
        }
        #endif
    }

    private func playbackDismissed() {
        #if os(iOS)
        downloads.setSmartDownloadPlayback(itemID: nil, accountID: accountID)
        if kidsModePolicy.allows(.downloads), let session {
            Task {
                await downloads.refreshOfflinePlaybackProgress(session: session, includeSynced: false)
                await downloads.refreshSmartDownloads(session: session)
                await catalog.loadHome(force: true)
            }
            return
        }
        #endif
        Task { await catalog.loadHome(force: true) }
    }

    #if os(iOS)
    private var accountID: String { session?.accountID ?? "demo" }

    private func download(_ item: MediaItem) {
        guard kidsModePolicy.allows(.download), kidsModePolicy.allows(item) else { return }
        do {
            let request: URLRequest
            if demo, let url = Bundle.main.url(forResource: "Demo", withExtension: "mp4") {
                request = URLRequest(url: url)
            } else if let session {
                request = try MediaServer(session: session).downloadRequest(for: item.id, mediaSourceID: item.preferredMediaSourceID)
            } else {
                throw URLError(.fileDoesNotExist)
            }
            downloads.download(
                itemID: item.id, title: item.name, accountID: accountID, request: request,
                runtimeTicks: demo ? 180_000_000 : item.runtimeTicks, mediaType: item.type, seriesID: item.seriesID,
                episodeMetadata: DownloadEpisodeMetadata(item), mediaSourceID: item.preferredMediaSourceID
            )
        } catch {
            downloads.error = error.localizedDescription
        }
    }

    private func playDownload(_ item: DownloadedMedia) {
        guard kidsModePolicy.allows(.downloads) else { return }
        play(
            itemID: item.itemID ?? item.id, title: item.title, resumeTicks: item.resumeTicks,
            runtimeTicks: item.runtimeTicks, localURL: downloads.file(for: item),
            isAudio: ["Audio", "AudioBook", "Audiobook"].contains(item.mediaType ?? "")
        )
    }
    #endif
}

private struct PresentedPlayback: Identifiable {
    let request: PlaybackRequest
    let episode: MediaItem?
    let plannedUpcoming: [MediaItem]
    let containerKind: ContainerPlaybackPlan.Kind?

    var id: String { request.id }
    var continuousPlayback: Bool { containerKind == .album || containerKind == .playlist }
}

private struct CatalogNavigation<Content: View, Detail: View>: View {
    @Environment(\.kidsModePolicy) private var kidsModePolicy
    @State private var path = NavigationPath()
    let detail: (MediaItem, @escaping (MediaItem) -> Void) -> Detail
    let content: (@escaping (MediaItem) -> Void) -> Content

    var body: some View {
        NavigationStack(path: $path) {
            content(open)
                .navigationDestination(for: MediaItem.self) { item in
                    if kidsModePolicy.allows(item) {
                        detail(item, open)
                    } else {
                        ContentUnavailableView("Unavailable in Kids Mode", systemImage: "lock")
                    }
                }
        }
    }

    private func open(_ item: MediaItem) {
        guard kidsModePolicy.allows(item) else { return }
        path.append(item)
    }
}
