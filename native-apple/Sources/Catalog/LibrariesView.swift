import SwiftUI

struct LibrariesView: View {
    let catalog: CatalogModel
    @Environment(\.kidsModePolicy) private var kidsModePolicy
    @AppStorage(HomeLayout.storageKey) private var layoutData = Data()
    @State private var seerr: SeerrAccountStatus?

    private var accountID: String { catalog.server?.session.accountID ?? "demo" }

    static let favorites = MediaItem(id: "moonfin-favorites", name: "Favorites", type: "CollectionFolder")

    var body: some View {
        Group {
            if !kidsModePolicy.allows(.libraries) {
                ContentUnavailableView("Open Libraries from My Media", systemImage: "rectangle.stack")
            } else if catalog.loadingLibraries && catalog.libraries.isEmpty {
                ProgressView("Loading Libraries")
            } else if let error = catalog.libraryError, catalog.libraries.isEmpty {
                ContentUnavailableView {
                    Label("Libraries Unavailable", systemImage: "wifi.exclamationmark")
                } description: {
                    Text(error)
                } actions: {
                    Button("Try Again") { Task { await catalog.loadLibraries(force: true) } }
                }
            } else {
                List {
                    if !catalog.libraries.isEmpty {
                        Section("Media Libraries") {
                            ForEach(catalog.libraries) { library in
                                NavigationLink(value: library) {
                                    Label(library.name, systemImage: library.artworkSymbol)
                                }
                                .accessibilityIdentifier("catalog.library.\(library.id)")
                                .contextMenu {
                                    let layout = HomeLayout(data: layoutData)
                                    let isPinned = layout.isPinned(libraryID: library.id, accountID: accountID)
                                    Button(isPinned ? "Unpin from Home" : "Pin to Home", systemImage: isPinned ? "pin.slash" : "pin") {
                                        var updated = HomeLayout(data: layoutData)
                                        updated.setPinned(!isPinned, libraryID: library.id, accountID: accountID)
                                        layoutData = updated.data
                                    }
                                }
                            }
                        }
                    }
                    Section("Saved Titles") {
                        NavigationLink(value: Self.favorites) {
                            Label("Favorites", systemImage: "heart")
                        }
                        if let server = catalog.server {
                            ForEach(LibraryListKind.allCases) { kind in
                                NavigationLink {
                                    LibraryListsView(client: LibraryListsClient(server: server), kind: kind)
                                } label: {
                                    Label(kind.title, systemImage: kind.icon)
                                }
                            }
                        }
                    }
                    if kidsModePolicy.allows(.requests), let server = catalog.server, let seerr, seerr.enabled == true {
                        Section {
                            NavigationLink {
                                SeerrView(client: SeerrClient(server: server), status: seerr)
                            } label: {
                                Label("Discover and Request", systemImage: "sparkle.magnifyingglass")
                            }
                            .accessibilityIdentifier("catalog.seerr")
                            if kidsModePolicy.allows(.calendar) {
                                NavigationLink {
                                    ReleaseCalendarView(client: ReleaseCalendarClient(server: server), libraries: catalog.libraries)
                                } label: {
                                    Label("Release Calendar", systemImage: "calendar")
                                }
                            }
                        }
                    }
                }
                #if os(iOS)
                .refreshable { await catalog.loadLibraries(force: true) }
                #endif
            }
        }
        .task { await catalog.loadLibraries() }
        .task(id: catalog.server?.session) {
            await loadSeerrStatus()
        }
        .navigationTitle("Libraries")
    }

    private func loadSeerrStatus() async {
        guard kidsModePolicy.allows(.requests), let server = catalog.server, server.session.kind != .plex else { return }
        let status = try? await SeerrClient(server: server).send(.status, as: SeerrAccountStatus.self)
        if !Task.isCancelled { seerr = status }
    }
}

struct LibraryItemsView: View {
    let catalog: CatalogModel
    let library: MediaItem?
    var initialFilter: LibraryFilter = .all
    let open: (MediaItem) -> Void
    var genre: GenreCategory? = nil
    var genreScope: GenreScope? = nil
    @Environment(\.kidsModePolicy) private var kidsModePolicy

    @State private var items: [MediaItem] = []
    @State private var sort: LibrarySort = .title
    @State private var filter: LibraryFilter?
    @State private var loading = false
    @State private var nextOffset = 0
    @State private var canLoadMore = false
    @State private var error: String?
    @State private var queryTask: Task<Void, Never>?
    @State private var loadedQuery: Query?

    private struct Query: Equatable {
        let sort: LibrarySort
        let filter: LibraryFilter
    }

    private var title: String { genre?.name ?? library?.name ?? "Favorites" }
    private var query: Query { Query(sort: sort, filter: filter ?? initialFilter) }

    var body: some View {
        let visibleItems = kidsModePolicy.visibleItems(items)
        ScrollView {
            if let error, items.isEmpty {
                ContentUnavailableView {
                    Label("Library Unavailable", systemImage: "wifi.exclamationmark")
                } description: {
                    Text(error)
                } actions: {
                    Button("Try Again") { loadFirstPage() }
                }
            } else if visibleItems.isEmpty {
                if loading {
                    ProgressView("Loading \(title)").padding(.top, 60)
                } else {
                    ContentUnavailableView("No Titles", systemImage: "rectangle.stack", description: Text("Try another filter or add media to this library."))
                }
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: CatalogLayout.gridMinimum), spacing: CatalogLayout.spacing, alignment: .top)], spacing: 22) {
                    ForEach(visibleItems) { item in
                        MediaTile(catalog: catalog, item: item, open: open)
                    }
                }
                if let error { Text(error).font(.footnote).foregroundStyle(.secondary) }
            }
            if canLoadMore {
                Button("Load More") { loadMore() }
                    .buttonStyle(.bordered)
                    .disabled(loading)
                    .padding(.top)
            }
        }
        .contentMargins(.horizontal, CatalogLayout.inset, for: .scrollContent)
        .contentMargins(.bottom, CatalogLayout.inset, for: .scrollContent)
        .navigationTitle(title)
        .toolbar {
            if let library, library.collectionType == "photos", items.contains(where: { $0.type == "Photo" }) {
                PhotoGalleryButton(catalog: catalog, album: library)
            }
            if genre == nil, let library, let scope = GenreScope.library(library.collectionType) {
                NavigationLink {
                    LibraryGenresView(catalog: catalog, library: library, initialScope: scope, open: open)
                } label: {
                    Label("Genres", systemImage: "square.grid.2x2")
                }
                .accessibilityIdentifier("catalog.genres")
            }
            Menu {
                Picker("Sort By", selection: $sort) {
                    ForEach(LibrarySort.allCases) { Text($0.title).tag($0) }
                }
                if library != nil {
                    Picker("Filter", selection: Binding(get: { query.filter }, set: { filter = $0 })) {
                        ForEach(LibraryFilter.allCases) { Text($0.title).tag($0) }
                    }
                }
            } label: {
                Label("Sort and Filter", systemImage: "line.3.horizontal.decrease")
            }
        }
        .task(id: query) {
            guard loadedQuery != query else { return }
            queryTask?.cancel()
            items = []
            nextOffset = 0
            canLoadMore = false
            await loadPage(offset: 0, query: query)
        }
        #if os(iOS)
        .refreshable {
            queryTask?.cancel()
            await loadPage(offset: 0, query: query)
        }
        #endif
        .onDisappear {
            queryTask?.cancel()
            loading = false
        }
    }

    private func loadFirstPage() {
        queryTask?.cancel()
        queryTask = Task { await loadPage(offset: 0, query: query) }
    }

    private func loadMore() {
        queryTask = Task { await loadPage(offset: nextOffset, query: query) }
    }

    private func loadPage(offset: Int, query: Query) async {
        guard library.map(kidsModePolicy.allows) ?? true else { return }
        loading = true
        error = nil
        defer { if !Task.isCancelled { loading = false } }
        do {
            let result = try await catalog.browse(parent: library, offset: offset, sort: query.sort,
                                                  filter: query.filter, genre: genre, genreScope: genreScope)
            try Task.checkCancellation()
            let existing = offset == 0 ? [] : items
            var seen = Set(existing.map(\.id))
            items = existing + result.items.filter { seen.insert($0.id).inserted }
            loadedQuery = query
            nextOffset = offset + result.items.count
            canLoadMore = !result.items.isEmpty && (result.total.map { nextOffset < $0 } ?? (result.items.count >= MediaServer.pageSize))
        } catch where Task.isCancelled {
        } catch {
            self.error = error.localizedDescription
        }
    }
}

private struct LibraryGenresView: View {
    let catalog: CatalogModel
    let library: MediaItem
    let initialScope: GenreScope
    let open: (MediaItem) -> Void

    @State private var selection: GenreScope?
    @State private var genres: [GenreCategory]?
    @State private var error: String?
    @State private var retry = 0

    private var scope: GenreScope { selection ?? initialScope }

    private struct Query: Equatable {
        let scope: GenreScope
        let retry: Int
    }

    var body: some View {
        Group {
            if let error {
                ContentUnavailableView {
                    Label("Genres Unavailable", systemImage: "wifi.exclamationmark")
                } description: {
                    Text(error)
                } actions: {
                    Button("Try Again") { retry += 1 }
                }
            } else if let genres {
                if genres.isEmpty {
                    ContentUnavailableView("No Genres", systemImage: "square.grid.2x2")
                } else {
                    List(genres) { genre in
                        NavigationLink {
                            LibraryItemsView(catalog: catalog, library: library, open: open, genre: genre, genreScope: scope)
                        } label: {
                            LabeledContent(genre.name, value: genre.count.map { $0.formatted() } ?? "")
                        }
                        .accessibilityIdentifier("genre.\(genre.id)")
                    }
                }
            } else {
                ProgressView("Loading Genres")
            }
        }
        .navigationTitle("Genres")
        .toolbar {
            if initialScope == .albums {
                Picker("Media Type", selection: Binding(get: { scope }, set: { selection = $0 })) {
                    Text("Albums").tag(GenreScope.albums)
                    Text("Songs").tag(GenreScope.songs)
                }
                #if os(iOS)
                .pickerStyle(.menu)
                #endif
            }
        }
        .task(id: Query(scope: scope, retry: retry)) {
            let current = scope
            error = nil
            genres = nil
            do {
                let result = try await catalog.genres(parent: library, scope: current)
                try Task.checkCancellation()
                genres = result.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            } catch where !Task.isCancelled {
                self.error = error.localizedDescription
            } catch {}
        }
    }
}
