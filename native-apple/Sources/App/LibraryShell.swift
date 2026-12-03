import SwiftUI

struct MoonfinLibraryShell: View {
    let accounts: Accounts
    let session: ServerSession?
    let demo: Bool

    @State private var catalog: CatalogModel
    #if os(iOS)
    @Environment(DownloadLibrary.self) private var downloads
    #endif
    @State private var playback: PlaybackRequest?
    @AppStorage("resumePlayback") private var resume = true
    @AppStorage("applyEDL") private var applyEDL = true
    @AppStorage("maximumBitrate") private var maximumBitrate = 0

    init(accounts: Accounts, session: ServerSession?, demo: Bool) {
        self.accounts = accounts
        self.session = session
        self.demo = demo
        _catalog = State(initialValue: session.map(CatalogModel.init(session:)) ?? CatalogModel.demo())
    }

    var body: some View {
        tabs
            .fullScreenCover(item: $playback, onDismiss: {
                Task { await catalog.loadHome(force: true) }
            }) { request in
                NativePlayerView(request: request, onFinish: {
                    if request.localURL == nil && !request.isLive {
                        catalog.updateLocalProgress(itemID: request.itemID, ticks: 0, finished: true)
                    }
                }, onPosition: { ticks in
                    if request.localURL == nil && !request.isLive {
                        catalog.updateLocalProgress(itemID: request.itemID, ticks: ticks, finished: false)
                    }
                    #if os(iOS)
                    if let saved = downloads.items(for: accountID).first(where: {
                        downloads.file(for: $0) == request.localURL
                    }) {
                        downloads.savePosition(ticks, for: saved)
                    }
                    #endif
                })
            }
            #if os(iOS)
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

    private var tabs: some View {
        TabView {
            Tab("Home", systemImage: "house") {
                CatalogNavigation(detail: detail) { open in
                    HomeView(catalog: catalog, open: open)
                }
            }
            Tab("Libraries", systemImage: "rectangle.stack") {
                CatalogNavigation(detail: detail) { _ in
                    LibrariesView(catalog: catalog)
                        .toolbar {
                            if let session {
                                ToolbarItem {
                                    NavigationLink {
                                        LiveTVView(session: session) { id, title, runtime, live in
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
            #if os(iOS)
            Tab("Downloads", systemImage: "arrow.down.circle") {
                NavigationStack {
                    DownloadsView(library: downloads, accountID: accountID, play: playDownload)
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
            MediaDetailView(catalog: catalog, item: item, play: play, open: open, download: download)
            #else
            MediaDetailView(catalog: catalog, item: item, play: play, open: open)
            #endif
        }
    }

    private func play(_ item: MediaItem) {
        play(
            itemID: item.id, title: item.name, resumeTicks: demo ? 0 : item.userData?.positionTicks ?? 0,
            runtimeTicks: demo ? 180_000_000 : item.runtimeTicks, isAudio: ["Audio", "AudioBook", "Audiobook"].contains(item.type) || item.mediaType == "Audio",
            isLive: item.type == "TvChannel", mediaSourceID: item.preferredMediaSourceID
        )
    }

    private func play(
        itemID: String, title: String, resumeTicks: Int64 = 0, runtimeTicks: Int64? = nil,
        localURL: URL? = nil, isAudio: Bool = false, isLive: Bool = false, mediaSourceID: String? = nil
    ) {
        let local = localURL ?? (demo ? Bundle.main.url(forResource: "Demo", withExtension: "mp4") : nil)
        playback = PlaybackRequest(
            title: title, itemID: itemID, serverURL: local == nil ? session?.baseURL : nil,
            userID: session?.userID ?? "", authorization: session?.authorization ?? "",
            accessToken: session?.token ?? "", usesJellyfinEDL: applyEDL && session?.kind == .jellyfin && local == nil,
            resumeTicks: resume ? resumeTicks : 0, mediaSourceID: mediaSourceID, runtimeTicks: runtimeTicks,
            localURL: local, isAudio: isAudio, isLive: isLive, deviceID: session?.deviceID,
            maxStreamingBitrate: maximumBitrate > 0 ? maximumBitrate : nil,
            supportsMediaSegments: local == nil && session?.kind == .jellyfin && !isLive && !isAudio
        )
    }

    #if os(iOS)
    private var accountID: String { session?.accountID ?? "demo" }

    private func download(_ item: MediaItem) {
        do {
            let request: URLRequest
            if demo, let url = Bundle.main.url(forResource: "Demo", withExtension: "mp4") {
                request = URLRequest(url: url)
            } else if let session {
                request = try MediaServer(session: session).downloadRequest(for: item.id)
            } else {
                throw URLError(.fileDoesNotExist)
            }
            downloads.download(
                itemID: item.id, title: item.name, accountID: accountID, request: request,
                runtimeTicks: demo ? 180_000_000 : item.runtimeTicks, mediaType: item.type
            )
        } catch {
            downloads.error = error.localizedDescription
        }
    }

    private func playDownload(_ item: DownloadedMedia) {
        play(
            itemID: item.itemID ?? item.id, title: item.title, resumeTicks: item.resumeTicks,
            runtimeTicks: item.runtimeTicks, localURL: downloads.file(for: item),
            isAudio: ["Audio", "AudioBook", "Audiobook"].contains(item.mediaType ?? "")
        )
    }
    #endif
}

private struct CatalogNavigation<Content: View, Detail: View>: View {
    @State private var path = NavigationPath()
    let detail: (MediaItem, @escaping (MediaItem) -> Void) -> Detail
    let content: (@escaping (MediaItem) -> Void) -> Content

    var body: some View {
        NavigationStack(path: $path) {
            content(open)
                .navigationDestination(for: MediaItem.self) { item in
                    detail(item, open)
                }
        }
    }

    private func open(_ item: MediaItem) {
        path.append(item)
    }
}
