import SwiftUI

struct LibrariesView: View {
    private struct MergedLoad: Equatable {
        let sources: [ServerSession]
        let localOrder: [String]
    }

    let catalog: CatalogModel
    let accounts: Accounts
    let open: (MediaItem) -> Void
    @Environment(\.kidsModePolicy) private var kidsModePolicy
    @AppStorage(HomeLayout.storageKey) private var layoutData = Data()
    @AppStorage(ReleaseCalendarPreferences.storageKey) private var calendarPreferencesData = Data()
    @AppStorage("mergeOpenServerLibraries") private var mergeOpenServerLibraries = false
    @State private var seerr: (MoonbaseFeatureContext, SeerrAccountStatus)?
    @State private var externalCharts = ExternalChartHome()
    @State private var calendar: (MoonbaseFeatureContext, ReleaseCalendarAvailability)?
    @State private var merged: FederatedLibrary.Discovery?
    @State private var loadedSources: [ServerSession] = []

    private var accountID: String { catalog.server?.session.accountID ?? "demo" }
    private var mergeAllowed: Bool { !kidsModePolicy.enabled && accounts.federatedSearchSources.count > 1 }
    private var mergeSources: [ServerSession] { mergeAllowed && mergeOpenServerLibraries ? accounts.federatedSearchSources : [] }

    private var mergeLoad: MergedLoad {
        let sources = mergeSources
        return MergedLoad(sources: sources, localOrder: sources.isEmpty ? [] : catalog.libraries.map(\.id))
    }

    private var navigationSettingsClient: LibraryNavigationSettingsClient? {
        guard !kidsModePolicy.enabled, let server = catalog.server, accounts.active == server.session,
              LibraryNavigationSettingsClient.supports(server.session.kind) else { return nil }
        return LibraryNavigationSettingsClient(server: server)
    }

    private var featureContext: MoonbaseFeatureContext? {
        accounts.featureMoonbaseContext(for: catalog.server?.session)
    }

    static let favorites = MediaItem(id: "moonfin-favorites", name: "Favorites", type: "CollectionFolder")

    var body: some View {
        let discovery = mergeSources.isEmpty || loadedSources != mergeSources ? nil : merged
        let discoverContext = kidsModePolicy.allows(.requests) ? featureContext : nil
        let calendarContext = kidsModePolicy.allows(.calendar) ? featureContext : nil
        let seerr = self.seerr?.0 == discoverContext ? self.seerr?.1 : nil
        let calendar = self.calendar?.0 == calendarContext ? self.calendar?.1 : nil
        let showsDiscover = seerr?.enabled == true
        let charts = externalCharts.charts(context: discoverContext, kidsMode: kidsModePolicy)
        let calendarPreferences = ReleaseCalendarPreferences(data: calendarPreferencesData).options(accountID: accountID)
        let showsCalendar = calendarPreferences.allowsNavigation(available: calendar?.isAvailable == true,
                                                                  allowed: kidsModePolicy.allows(.calendar))
        Group {
            if !kidsModePolicy.allows(.libraries) {
                ContentUnavailableView("Open Libraries from My Media", systemImage: "rectangle.stack")
            } else if catalog.loadingLibraries && catalog.libraries.isEmpty {
                ProgressView("Loading Libraries")
            } else if let error = catalog.libraryError, catalog.libraries.isEmpty, discovery?.groups.isEmpty != false {
                ContentUnavailableView {
                    Label("Libraries Unavailable", systemImage: "wifi.exclamationmark")
                } description: {
                    Text(error)
                } actions: {
                    Button("Try Again") { Task { await catalog.loadLibraries(force: true) } }
                }
            } else {
                List {
                    if let discovery {
                        Section("Open Servers") {
                            ForEach(discovery.groups) { group in
                                NavigationLink {
                                    FederatedLibraryBrowseView(group: group, catalog: catalog, accounts: accounts, open: open)
                                } label: {
                                    Label(group.kind.title, systemImage: group.kind.icon)
                                }
                                .accessibilityIdentifier("catalog.merged-library.\(group.kind.rawValue)")
                            }
                            if discovery.failedServerCount > 0 {
                                Label("Some servers couldn’t be reached.", systemImage: "wifi.exclamationmark")
                                    .font(.footnote).foregroundStyle(.secondary)
                            } else if discovery.groups.isEmpty {
                                Text("Open servers don’t share any movie or TV show libraries.")
                                    .font(.footnote).foregroundStyle(.secondary)
                            }
                        }
                    }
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
                    Section("Browse") {
                        NavigationLink {
                            LibraryGenresView(catalog: catalog, library: nil, initialScope: .moviesAndShows, open: open)
                        } label: {
                            Label("All Genres", systemImage: "square.grid.2x2")
                        }
                        .accessibilityIdentifier("catalog.genres.all")
                        if let discoverContext, !charts.isEmpty {
                            NavigationLink {
                                ExternalChartDirectory(charts: charts,
                                                       client: ExternalChartsClient(context: discoverContext, libraryIndex: catalog.externalChartLibraryIndex))
                            } label: {
                                Label("External Charts", systemImage: "chart.bar.xaxis")
                            }
                            .accessibilityIdentifier("catalog.external-charts")
                        }
                        if kidsModePolicy.allows(.externalLinks) { LibriVoxDiscoveryLink() }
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
                    if let server = catalog.server, showsDiscover || showsCalendar {
                        Section {
                            if showsDiscover, let seerr {
                                NavigationLink {
                                    SeerrView(client: SeerrClient(server: server, companion: discoverContext?.companion), status: seerr)
                                } label: {
                                    Label("Discover and Request", systemImage: "sparkle.magnifyingglass")
                                }
                                .accessibilityIdentifier("catalog.seerr")
                            }
                            if showsCalendar, let calendar {
                                NavigationLink {
                                    ReleaseCalendarView(client: ReleaseCalendarClient(server: server, companion: calendarContext?.companion),
                                                        libraries: catalog.libraries, availability: calendar)
                                } label: {
                                    Label("Release Calendar", systemImage: "calendar")
                                }
                                .accessibilityIdentifier("catalog.release-calendar")
                            }
                        }
                    }
                }
                #if os(iOS)
                .refreshable {
                    await catalog.loadLibraries(force: true)
                    await loadMergedLibraries(mergeSources)
                }
                #endif
            }
        }
        .task { await catalog.loadLibraries() }
        .task(id: mergeLoad) { await loadMergedLibraries(mergeLoad.sources) }
        .task(id: discoverContext) { await loadSeerrStatus(discoverContext) }
        .task(id: discoverContext) { await externalCharts.discover(context: discoverContext) }
        .task(id: calendarContext) { await loadCalendarAvailability(calendarContext) }
        .navigationTitle("Libraries")
        .toolbar {
            if let navigationSettingsClient {
                ToolbarItem {
                    NavigationLink {
                        navigationSettings(navigationSettingsClient)
                    } label: {
                        Label("Library Navigation", systemImage: "slider.horizontal.3")
                    }
                    .accessibilityIdentifier("catalog.libraries.navigation-settings")
                }
            }
            if mergeAllowed {
                ToolbarItem {
                    Menu("Library Scope", systemImage: "server.rack") {
                        Toggle("Merge Movie and TV Libraries", isOn: $mergeOpenServerLibraries)
                    }
                    .accessibilityIdentifier("catalog.libraries.scope")
                }
            }
        }
        .navigationDestination(for: LibriVoxRoute.self) { LibriVoxDestinationView(route: $0) }
    }

    private func navigationSettings(_ client: LibraryNavigationSettingsClient) -> some View {
        let session = client.server.session
        let isActive: @MainActor @Sendable () -> Bool = { accounts.active == session }
        return LibraryNavigationSettingsView(isActive: isActive, loadSettings: { try await client.load() },
            saveVisibility: { try await client.setVisible($0, for: $1, whileActive: isActive) },
            saveOrder: { try await client.setOrder($0, whileActive: isActive) },
            onSaved: { snapshot in
                guard isActive() else { return }
                catalog.applyLibraryNavigation(snapshot, owner: session)
                Task {
                    guard isActive() else { return }
                    await catalog.loadHome(force: true)
                }
            })
    }

    private func loadMergedLibraries(_ sources: [ServerSession]) async {
        guard !sources.isEmpty else {
            merged = nil
            loadedSources = []
            return
        }
        let discovery = try? await FederatedLibrary().discover(sources)
        guard !Task.isCancelled, sources == mergeSources else { return }
        loadedSources = sources
        merged = discovery
    }

    private func loadSeerrStatus(_ context: MoonbaseFeatureContext?) async {
        guard let context, let server = catalog.server, server.session == context.session else { return }
        let client = SeerrClient(server: server, companion: context.companion)
        if let status = try? await client.establishAccount(), !Task.isCancelled, context == featureContext {
            seerr = (context, status)
        }
    }

    private func loadCalendarAvailability(_ context: MoonbaseFeatureContext?) async {
        guard let context, let server = catalog.server, server.session == context.session else { return }
        let client = ReleaseCalendarClient(server: server, companion: context.companion)
        if let availability = try? await client.availability(), !Task.isCancelled, context == featureContext {
            calendar = (context, availability)
        }
    }
}

struct LibraryItemsView: View {
    let catalog: CatalogModel
    let library: MediaItem?
    var initialFilter: LibraryFilter = .all
    let open: (MediaItem) -> Void
    var genre: GenreCategory? = nil
    var studio: MediaItem? = nil
    var genreScope: GenreScope? = nil
    @Environment(\.kidsModePolicy) private var kidsModePolicy
    @AppStorage(LibraryBrowsingPreferences.storageKey) private var browsingData = Data()

    @State private var items: [MediaItem] = []
    @State private var loading = false
    @State private var nextOffset = 0
    @State private var canLoadMore = false
    @State private var error: String?
    @State private var queryTask: Task<Void, Never>?
    @State private var loadedQuery: Query?
    @State private var yearOptions = LibraryYearOptions()

    private struct Query: Equatable {
        let sort: LibrarySort
        let filters: LibraryBrowseFilters
    }

    private var title: String { genre?.name ?? studio?.name ?? library?.name ?? "Favorites" }
    private var preferenceScope: LibraryBrowsingPreferences.Scope {
        .init(accountID: catalog.server?.session.accountID ?? "demo", libraryID: library?.id, genreID: genre?.id,
              restricted: kidsModePolicy.enabled, studioID: studio?.id)
    }
    private var options: LibraryBrowsingPreferences.Options {
        LibraryBrowsingPreferences(data: browsingData).options(scope: preferenceScope, initialFilter: initialFilter)
    }
    private var query: Query { Query(sort: options.sort, filters: options.filters) }

    private var yearSources: [LibraryYearFacets.Source] {
        guard !kidsModePolicy.enabled, let session = catalog.server?.session else { return [] }
        if session.kind == .plex, library == nil { return [] }
        let scope = studio == nil ? (genreScope ?? library.flatMap { GenreScope.library($0.collectionType) }) : .moviesAndShows
        return [.init(session: session, parentID: library?.id, itemTypes: scope?.itemTypes)]
    }

    var body: some View {
        let visibleItems = loadedQuery == query ? kidsModePolicy.visibleItems(items) : []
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
                results(visibleItems)
                if let error { Text(error).font(.footnote).foregroundStyle(.secondary) }
            }
            if canLoadMore, loadedQuery == query {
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
                Picker("View As", selection: option(\.layout)) {
                    ForEach(LibraryBrowsingPreferences.Layout.allCases) { Text($0.rawValue).tag($0) }
                }
                Picker("Sort By", selection: option(\.sort)) {
                    ForEach(LibrarySort.allCases) { Text($0.title).tag($0) }
                }
                LibraryPlayedFilterMenu(filters: option(\.filters), showsFavoriteToggle: initialFilter != .favorite)
                LibraryYearFilterMenu(choices: yearOptions.choices(for: yearSources), selection: option(\.filters.years))
            } label: {
                Label("View Options", systemImage: "line.3.horizontal.decrease")
            }
            .accessibilityIdentifier("catalog.view-options")
        }
        .task(id: yearSources) { await yearOptions.load(sources: yearSources) }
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

    @ViewBuilder private func results(_ items: [MediaItem]) -> some View {
        switch options.layout {
        case .grid:
            LazyVGrid(columns: [GridItem(.adaptive(minimum: CatalogLayout.gridMinimum), spacing: CatalogLayout.spacing, alignment: .top)], spacing: 22) {
                ForEach(items) { item in MediaTile(catalog: catalog, item: item, open: open) }
            }
        case .list:
            LazyVStack(spacing: 8) {
                ForEach(items) { item in
                    let current = catalog.resolved(item)
                    Button {
                        open(current)
                    } label: {
                        HStack(spacing: 12) {
                            MediaArtwork(catalog: catalog, item: current, wide: false)
                                .frame(width: rowArtworkWidth, height: rowArtworkWidth * 1.35)
                                .clipShape(.rect(cornerRadius: 7))
                            VStack(alignment: .leading, spacing: 4) {
                                Text(current.name).font(.headline)
                                if !current.metadata.isEmpty {
                                    Text(current.metadata).font(.subheadline).foregroundStyle(.secondary)
                                }
                            }
                            .multilineTextAlignment(.leading)
                            Spacer()
                            Image(systemName: "chevron.right").foregroundStyle(.secondary).accessibilityHidden(true)
                        }
                        .padding(.vertical, 4)
                        .contentShape(.rect)
                    }
                    #if os(tvOS)
                    .buttonStyle(.card)
                    #else
                    .buttonStyle(.plain)
                    #endif
                    .accessibilityIdentifier("catalog.item.\(current.id)")
                }
            }
        }
    }

    private var rowArtworkWidth: CGFloat {
        #if os(tvOS)
        70
        #else
        44
        #endif
    }

    private func option<Value>(_ keyPath: WritableKeyPath<LibraryBrowsingPreferences.Options, Value>) -> Binding<Value> {
        Binding(get: { options[keyPath: keyPath] }, set: { new in
            var updated = options
            updated[keyPath: keyPath] = new
            var records = LibraryBrowsingPreferences(data: browsingData)
            records.save(updated, scope: preferenceScope)
            browsingData = records.data
        })
    }

    private func loadFirstPage() {
        queryTask?.cancel()
        queryTask = Task { await loadPage(offset: 0, query: query) }
    }

    private func loadMore() {
        guard loadedQuery == query, !loading else { return }
        queryTask = Task { await loadPage(offset: nextOffset, query: query) }
    }

    private func loadPage(offset: Int, query: Query) async {
        guard query == self.query, library.map(kidsModePolicy.allows) ?? true,
              studio == nil || !kidsModePolicy.enabled else { return }
        loading = true
        error = nil
        defer { if !Task.isCancelled { loading = false } }
        do {
            let result = try await catalog.browse(parent: library, offset: offset, sort: query.sort,
                                                  filter: .all, genre: genre, genreScope: genreScope, browseFilters: query.filters,
                                                  studioName: studio?.name)
            try Task.checkCancellation()
            guard query == self.query else { return }
            let existing = offset == 0 ? [] : items
            var seen = Set(existing.map(\.id))
            items = existing + result.items.filter { seen.insert($0.id).inserted }
            loadedQuery = query
            nextOffset = offset + result.items.count
            canLoadMore = !result.items.isEmpty && (result.total.map { nextOffset < $0 } ?? (result.items.count >= MediaServer.pageSize))
        } catch where Task.isCancelled {
        } catch {
            if query == self.query { self.error = error.localizedDescription }
        }
    }
}

struct LibraryPlayedFilterMenu: View {
    @Binding var filters: LibraryBrowseFilters
    var showsFavoriteToggle = true

    var body: some View {
        Picker("Filter", selection: $filters.playedStatus) {
            ForEach(LibraryBrowseFilters.PlayedStatus.allCases) { Text($0.title).tag($0) }
        }
        if showsFavoriteToggle {
            Toggle("Favorites Only", isOn: $filters.favoritesOnly)
        }
    }
}

private struct LibraryGenresView: View {
    let catalog: CatalogModel
    let library: MediaItem?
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
