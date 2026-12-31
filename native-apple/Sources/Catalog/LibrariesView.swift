import SwiftUI

struct LibrariesView: View {
    private struct MergedLoad: Equatable {
        let sources: [ServerSession]
        let localOrder: [String]
    }

    private struct DiscoveryLoad: Equatable {
        let context: MoonbaseFeatureContext?
        let signedOut: Bool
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

    private var showsLibraryNavigationRow: Bool {
        #if os(tvOS)
        catalog.server?.session.kind == .jellyfin
        #else
        false
        #endif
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

    @ViewBuilder
    private func localLibraryLink(_ library: MediaItem) -> some View {
        #if os(tvOS)
        if let session = catalog.server?.session, accounts.active == session, session.kind == .jellyfin,
           !kidsModePolicy.enabled, library.type == "CollectionFolder",
           JellyfinFolderBrowse.LibraryKind(collectionType: library.collectionType) != nil {
            NavigationLink(value: TVJellyfinFolderRoute(items: [library], accountID: session.accountID,
                                                       profileRevision: accounts.activeProfileRevision)) {
                Label(library.name, systemImage: library.artworkSymbol)
            }
        } else {
            NavigationLink(value: library) { Label(library.name, systemImage: library.artworkSymbol) }
        }
        #else
        NavigationLink(value: library) { Label(library.name, systemImage: library.artworkSymbol) }
        #endif
    }

    var body: some View {
        let discovery = mergeSources.isEmpty || loadedSources != mergeSources ? nil : merged
        let discoverContext = kidsModePolicy.allows(.requests) ? featureContext : nil
        let signedOut = discoverContext.map {
            SeerrAccountState.shared.isSignedOut(SeerrAccountScope(session: $0.session, companion: $0.companion))
        } ?? false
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
                                mergedGroupLink(group)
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
                                localLibraryLink(library)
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
                    if showsLibraryNavigationRow, let navigationSettingsClient {
                        Section { libraryNavigationLink(navigationSettingsClient) }
                    }
                    Section("Browse") {
                        allGenresLink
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
                                savedListLink(kind, server: server)
                            }
                        }
                    }
                    if let server = catalog.server, showsDiscover || showsCalendar {
                        Section {
                            if showsDiscover, let seerr {
                                NavigationLink {
                                    let client = SeerrClient(server: server, companion: discoverContext?.companion)
                                    SeerrView(client: client, status: seerr, accountIsCurrent: { [accounts] in
                                        accounts.active == server.session && !accounts.kidsMode.isEnabled
                                            && accounts.featureMoonbaseContext(for: server.session) == discoverContext
                                    }, librarySearch: SearchView(catalog: catalog, accounts: accounts, open: open,
                                                                 requestsFirstScope: client.accountScope))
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
        .task(id: DiscoveryLoad(context: discoverContext, signedOut: signedOut)) {
            await loadSeerrStatus(discoverContext)
        }
        .task(id: discoverContext) { await externalCharts.discover(context: discoverContext) }
        .task(id: calendarContext) { await loadCalendarAvailability(calendarContext) }
        .navigationTitle("Libraries")
        .toolbar {
            if !showsLibraryNavigationRow, let navigationSettingsClient {
                ToolbarItem { libraryNavigationLink(navigationSettingsClient) }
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
        .navigationDestination(for: LocalGenreLibraryRoute.self, destination: localGenreDestination)
        .navigationDestination(for: FederatedLibrary.Kind.self) { kind in
            if let group = discovery?.groups.first(where: { $0.kind == kind }) {
                FederatedLibraryBrowseView(group: group, catalog: catalog, accounts: accounts, open: open)
            } else {
                ContentUnavailableView("Open Servers Have Changed", systemImage: "server.rack",
                                       description: Text("Return to Libraries to see the servers you can browse."))
            }
        }
        .navigationDestination(for: LibraryListKind.self) { kind in
            if let server = catalog.server, usesTypedSavedList(kind, server: server),
               accounts.active == server.session, kidsModePolicy.allows(.libraries) {
                LibraryListsView(client: LibraryListsClient(server: server), kind: kind)
            }
        }
    }

    @ViewBuilder private var allGenresLink: some View {
        let label = Label("All Genres", systemImage: "square.grid.2x2")
        if GenreLibraryFilterView.isAvailable(catalog: catalog, accounts: accounts, policy: kidsModePolicy) {
            NavigationLink(value: LocalGenreLibraryRoute.genres) { label }
        } else {
            NavigationLink {
                LibraryGenresView(catalog: catalog, library: nil, initialScope: .moviesAndShows, open: open)
            } label: {
                label
            }
        }
    }

    @ViewBuilder private func localGenreDestination(_ route: LocalGenreLibraryRoute) -> some View {
        if GenreLibraryFilterView.isAvailable(catalog: catalog, accounts: accounts, policy: kidsModePolicy) {
            switch route {
            case .genres:
                LibraryGenresView(catalog: catalog, library: nil, initialScope: .moviesAndShows, open: open,
                                  offersLibraryFilter: true)
            case .titles(let genre):
                GenreLibraryFilterView(catalog: catalog, accounts: accounts, genre: genre, open: open)
            }
        }
    }

    @ViewBuilder
    private func savedListLink(_ kind: LibraryListKind, server: MediaServer) -> some View {
        if usesTypedSavedList(kind, server: server) {
            // Keep the list and its Details on the same value-based navigation path.
            NavigationLink(value: kind) {
                Label(kind.title, systemImage: kind.icon)
            }
        } else {
            savedListDestinationLink(kind, server: server)
        }
    }

    private func usesTypedSavedList(_ kind: LibraryListKind, server: MediaServer) -> Bool {
        guard server.session.kind == .jellyfin else { return false }
        #if os(iOS)
        return kind == .playlist && UIDevice.current.userInterfaceIdiom == .phone
        #elseif os(tvOS)
        return true
        #else
        return false
        #endif
    }

    private func savedListDestinationLink(_ kind: LibraryListKind, server: MediaServer) -> some View {
        NavigationLink {
            LibraryListsView(client: LibraryListsClient(server: server), kind: kind)
        } label: {
            Label(kind.title, systemImage: kind.icon)
        }
    }

    private func libraryNavigationLink(_ client: LibraryNavigationSettingsClient) -> some View {
        NavigationLink {
            navigationSettings(client)
        } label: {
            Label("Library Navigation", systemImage: "slider.horizontal.3")
        }
        .accessibilityIdentifier("catalog.libraries.navigation-settings")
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

    @ViewBuilder private func mergedGroupLink(_ group: FederatedLibrary.Group) -> some View {
        let label = Label(group.kind.title, systemImage: group.kind.icon)
        #if os(iOS)
        let supportsGroupedRoute = UIDevice.current.userInterfaceIdiom == .phone
        #else
        let supportsGroupedRoute = true
        #endif
        if supportsGroupedRoute && group.isJellyfinGroup {
            NavigationLink(value: group.kind) { label }
        } else {
            NavigationLink {
                FederatedLibraryBrowseView(group: group, catalog: catalog, accounts: accounts, open: open)
            } label: {
                label
            }
        }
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

struct JellyfinFolderBrowse {
    let server: MediaServer

    enum Group {
        case directories
        case media(offset: Int)
    }

    enum LibraryKind: Equatable {
        case mixed
        case homeVideos
        case movies
        case series

        init?(collectionType: String?) {
            switch collectionType?.lowercased() ?? "" {
            case "", "mixed": self = .mixed
            case "homevideos": self = .homeVideos
            case "movies": self = .movies
            case "tvshows": self = .series
            default: return nil
            }
        }

        var titleItemType: String? {
            switch self {
            case .movies: "Movie"
            case .series: "Series"
            case .mixed, .homeVideos: nil
            }
        }
    }

    struct LibraryMode: Equatable {
        let kind: LibraryKind
        let folderView: Bool
        let directoriesFirst: Bool
        let groupsItemsIntoCollections: Bool

        var activitySortScope: GenreScope? {
            guard !folderView, !groupsItemsIntoCollections else { return nil }
            switch kind {
            case .movies: return .movies
            case .series: return .shows
            case .mixed, .homeVideos: return nil
            }
        }

        init(kind: LibraryKind, options: LibraryBrowsingPreferences.Options, allowsCollectionGrouping: Bool = false,
             collectionGroupingDefault: Bool = false) {
            self.kind = kind
            folderView = options.folderView ?? (kind.titleItemType == nil)
            directoriesFirst = folderView && (options.folderOrder.map { $0 == .directoriesFirst } ?? (options.sort == .title))
            groupsItemsIntoCollections = allowsCollectionGrouping && !folderView &&
                kind.titleItemType != nil && (options.collectionGroupingOverride ?? collectionGroupingDefault)
        }
    }

    struct LibraryRequest {
        let mode: LibraryMode
        let sort: LibrarySort
        let filters: LibraryBrowseFilters
        var includesSeriesProgress = false
    }

    struct Scope {
        let session: ServerSession
        let profileRevision: UUID

        func permits(active: ServerSession?, revision: UUID, restricted: Bool) -> Bool {
            !restricted && active == session && profileRevision == revision
        }
    }

    struct Contents {
        var items: [MediaItem] = []
        var nextOffset = 0
        var hasMore = false

        func applying(directories: [MediaItem], media: MediaPage, offset: Int, pageSize: Int = MediaServer.pageSize) -> Self {
            let existing = offset == 0 ? [] : items
            var seen = Set(existing.map(\.id))
            let merged = existing + (directories + media.items).filter { seen.insert($0.id).inserted }
            let nextOffset = offset + media.items.count
            let hasMore = !media.items.isEmpty &&
                (media.total.map { nextOffset < $0 } ?? (media.items.count >= pageSize))
            return Self(items: merged, nextOffset: nextOffset, hasMore: hasMore)
        }
    }

    func request(folderID: String, group: Group, library: LibraryRequest? = nil) throws -> URLRequest {
        guard server.session.kind == .jellyfin, !folderID.isEmpty else { throw MediaServerError.invalidURL }
        guard !server.session.userID.isEmpty, !server.session.token.isEmpty else { throw MediaServerError.http(401) }
        let directoryTypes = "Folder,CollectionFolder,UserView,PhotoAlbum"
        let sort: LibrarySort = library.map {
            let scope = $0.mode.activitySortScope
            return $0.mode.directoriesFirst ? .title :
                $0.sort.limitingActivity(to: scope).limitingRandom(to: scope != nil)
        } ?? .title
        let sortKey = sort.mediaSortKey
        let sortBy = sort == .random || sortKey.contains("SortName") ? sortKey : sortKey + ",SortName"
        let cardFields = sort.browseCardFields
        var fields = cardFields.contains("SortName") ? cardFields : cardFields + ",SortName"
        let flatTitleType = library.flatMap { $0.mode.folderView ? nil : $0.mode.kind.titleItemType }
        let groupCollections: Bool
        if case .media = group, flatTitleType != nil {
            fields += ",Studios"
            if flatTitleType == "Series", library?.includesSeriesProgress == true {
                fields += ",RecursiveItemCount"
            }
            groupCollections = library?.mode.groupsItemsIntoCollections == true
        } else {
            groupCollections = false
        }
        var parameters = [
            ("ParentId", folderID), ("Recursive", library?.mode.folderView == false ? "true" : "false"),
            ("SortBy", sortBy), ("SortOrder", sort.mediaSortOrder), ("Fields", fields),
        ]
        if library != nil { parameters.append(("CollapseBoxSetItems", groupCollections ? "true" : "false")) }
        let filters: LibraryBrowseFilters?
        switch group {
        case .directories:
            parameters += [("IncludeItemTypes", directoryTypes), ("EnableTotalRecordCount", "false")]
            filters = library.map {
                LibraryBrowseFilters(playedStatus: $0.filters.playedStatus, favoritesOnly: $0.filters.favoritesOnly,
                                     myRating: $0.filters.myRating)
            }
        case .media(let offset):
            parameters += [("EnableTotalRecordCount", "true"), ("StartIndex", String(offset)),
                           ("Limit", String(MediaServer.pageSize))]
            if let flatTitleType {
                parameters.append(("IncludeItemTypes", groupCollections ? flatTitleType + ",BoxSet" : flatTitleType))
                if !groupCollections { parameters.append(("ExcludeItemTypes", "BoxSet")) }
            } else if library?.mode.folderView != true || library?.mode.directoriesFirst == true {
                parameters.append(("ExcludeItemTypes", directoryTypes))
            }
            filters = library?.filters
        }
        let query = parameters.map { URLQueryItem(name: $0.0, value: $0.1) }
            + (filters?.requests(for: .jellyfin) ?? [])
        return try server.request(path: ["Users", server.session.userID, "Items"], query: query)
    }

    func page(folderID: String, offset: Int, library: LibraryRequest? = nil) async throws -> (directories: [MediaItem], media: MediaPage) {
        if offset > 0 || library?.mode.directoriesFirst == false {
            return try await ([], fetch(folderID: folderID, group: .media(offset: offset), library: library))
        }
        async let directories = fetch(folderID: folderID, group: .directories, library: library)
        async let media = fetch(folderID: folderID, group: .media(offset: 0), library: library)
        return try await (directories.items, media)
    }

    private func fetch(folderID: String, group: Group, library: LibraryRequest?) async throws -> MediaPage {
        let data = try await server.send(request(folderID: folderID, group: group, library: library))
        return try JSONDecoder().decode(MediaPage.self, from: data)
    }
}

#if os(tvOS)
struct TVJellyfinFolderRoute: Hashable {
    let items: [MediaItem]
    let accountID: String
    let profileRevision: UUID

    func permits(active: ServerSession?, revision: UUID?, restricted: Bool) -> Bool {
        !restricted && active?.kind == .jellyfin && active?.accountID == accountID && revision == profileRevision
    }
}

struct TVJellyfinFolderNavigation {
    struct ReturnFocus: Equatable {
        let id = UUID()
        let destinationID: String
        let childID: String
        let profileRevision: UUID
    }

    let ancestors: ArraySlice<MediaItem>
    let returnFocus: ReturnFocus?
    let jump: (String) -> Void
    let consumeFocus: (UUID) -> Void
}

extension EnvironmentValues {
    @Entry var tvJellyfinFolderNavigation: TVJellyfinFolderNavigation?
}
#endif

#if os(iOS)
struct IPadMovieFolderRoute: Hashable {
    var folder: MediaItem
    let libraryID: String
    let accountID: String
    let profileRevision: UUID
}
#endif

struct JellyfinFolderView: View {
    let catalog: CatalogModel
    let folder: MediaItem
    let scope: JellyfinFolderBrowse.Scope
    let open: (MediaItem) -> Void
    @Environment(Accounts.self) private var accounts
    @Environment(\.kidsModePolicy) private var kidsModePolicy
    @State private var contents: JellyfinFolderBrowse.Contents?
    @State private var work: Task<Void, Never>?
    @State private var loading = false
    @State private var error: String?
    #if os(tvOS)
    @Environment(\.tvJellyfinFolderNavigation) private var folderNavigation
    @Environment(\.resetFocus) private var resetFolderFocus
    @FocusState private var focusedFolderItem: String?
    @State private var placedInitialFolderFocus = false
    @Namespace private var folderFocusScope
    #endif

    private var authorized: Bool {
        catalog.server?.session == scope.session &&
            scope.permits(active: accounts.active, revision: accounts.activeProfileRevision, restricted: kidsModePolicy.enabled)
    }

    var body: some View {
        Group {
            #if os(tvOS)
            if authorized, let navigation = folderNavigation {
                VStack(alignment: .leading) {
                    breadcrumbRow(navigation)
                    folderContent
                }
                .focusScope(folderFocusScope)
                .defaultFocus($focusedFolderItem, navigation.returnFocus?.childID ?? contents?.items.first?.id,
                              priority: .userInitiated)
                .task(id: contents?.items.first?.id) {
                    guard !placedInitialFolderFocus, navigation.returnFocus == nil,
                          let first = contents?.items.first?.id else { return }
                    await Task.yield()
                    guard authorized, !Task.isCancelled else { return }
                    placedInitialFolderFocus = true
                    resetFolderFocus(in: folderFocusScope)
                    focusedFolderItem = first
                }
            } else {
                folderContent
            }
            #else
            folderContent
            #endif
        }
        .navigationTitle(folder.name)
        .task {
            if contents == nil { load(offset: 0) }
            await work?.value
        }
        .onDisappear { cancelLoad() }
        .onChange(of: authorized) { _, allowed in
            if !allowed {
                cancelLoad()
                contents = nil
                error = nil
            }
        }
    }

    @ViewBuilder
    private var folderContent: some View {
        if !authorized {
            ContentUnavailableView("Library Unavailable", systemImage: "lock")
        } else if let contents, !contents.items.isEmpty {
            contentsList(contents)
        } else if let error {
            ContentUnavailableView {
                Label("Library Unavailable", systemImage: "wifi.exclamationmark")
            } description: {
                Text(error)
            } actions: {
                Button("Try Again") { load(offset: 0) }
            }
        } else if contents != nil, !loading {
            ContentUnavailableView("This folder is empty", systemImage: "folder")
        } else {
            ProgressView("Loading \(folder.name)")
        }
    }

    @ViewBuilder
    private func contentsList(_ contents: JellyfinFolderBrowse.Contents) -> some View {
        #if os(tvOS)
        ScrollViewReader { proxy in
            contentsRows(contents)
                .task(id: folderNavigation?.returnFocus) {
                    guard let navigation = folderNavigation, let request = navigation.returnFocus,
                          contents.items.contains(where: { $0.id == request.childID }) else { return }
                    await Task.yield()
                    guard !Task.isCancelled, authorized else { return }
                    proxy.scrollTo(request.childID, anchor: .center)
                    await Task.yield()
                    guard !Task.isCancelled, authorized else { return }
                    resetFolderFocus(in: folderFocusScope)
                    focusedFolderItem = request.childID
                    navigation.consumeFocus(request.id)
                }
        }
        #else
        contentsRows(contents)
        #endif
    }

    #if os(tvOS)
    @ViewBuilder
    private func breadcrumbRow(_ navigation: TVJellyfinFolderNavigation) -> some View {
        if !navigation.ancestors.isEmpty {
            ScrollView(.horizontal) {
                HStack(spacing: 12) {
                    ForEach(navigation.ancestors) { ancestor in
                        Button(ancestor.name) {
                            if authorized { navigation.jump(ancestor.id) }
                        }
                        .buttonStyle(.bordered)
                        .accessibilityIdentifier("catalog.folder.ancestor.\(ancestor.id)")
                    }
                }
                .padding(.horizontal)
            }
            .scrollIndicators(.hidden)
            .focusSection()
        }
    }
    #endif

    private func contentsRows(_ contents: JellyfinFolderBrowse.Contents) -> some View {
        List {
            ForEach(contents.items) { item in
                Button {
                    if authorized { open(catalog.resolved(item)) }
                } label: {
                    HStack {
                        Label(item.name, systemImage: item.artworkSymbol)
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("catalog.item.\(item.id)")
                #if os(tvOS)
                .focused($focusedFolderItem, equals: item.id)
                .id(item.id)
                #endif
            }
            if let error { Text(error).font(.footnote).foregroundStyle(.secondary) }
            if contents.hasMore {
                Button("Load More") { load(offset: contents.nextOffset) }
                    .disabled(loading)
            }
        }
        .refreshable {
            cancelLoad()
            load(offset: 0)
            await work?.value
        }
    }

    private func cancelLoad() {
        work?.cancel()
        work = nil
        loading = false
    }

    private func load(offset: Int) {
        guard authorized, !loading, let server = catalog.server else { return }
        loading = true
        error = nil
        work = Task {
            defer { if !Task.isCancelled { loading = false } }
            do {
                let page = try await JellyfinFolderBrowse(server: server).page(folderID: folder.id, offset: offset)
                guard !Task.isCancelled, authorized else { return }
                contents = (contents ?? .init()).applying(directories: page.directories, media: page.media, offset: offset)
            } catch where !Task.isCancelled && authorized {
                self.error = error.localizedDescription
            } catch {
                return
            }
        }
    }
}

private enum TypedLibraryGenreRoute: Hashable {
    case genres
    case titles(GenreCategory)
}

struct LibraryGenreCollectionScope: Equatable {
    let session: ServerSession
    let profileRevision: UUID
    let libraryID: String
    let genre: GenreCategory
    let type: GenreScope
    let collectionID: String

    func permits(active: ServerSession?, revision: UUID?, restricted: Bool) -> Bool {
        !restricted && session.kind == .jellyfin && active == session && revision == profileRevision
    }
}

extension EnvironmentValues {
    @Entry var libraryGenreCollectionScope: LibraryGenreCollectionScope?
}

#if os(tvOS)
enum TVFavoriteLibraryType: String, CaseIterable, Identifiable {
    case all, movie, series, episode

    static let pageSize = 30
    var id: Self { self }

    var title: LocalizedStringResource {
        switch self {
        case .all: "All"
        case .movie: "Movies"
        case .series: "TV Shows"
        case .episode: "Episodes"
        }
    }

    var mediaType: String? {
        switch self {
        case .all: nil
        case .movie: "Movie"
        case .series: "Series"
        case .episode: "Episode"
        }
    }
}

struct TVFavoriteLibraryScope: Equatable {
    let viewer: ServerSession
    let profileRevision: UUID
    let type: TVFavoriteLibraryType
}
#endif

struct LibraryItemsView: View {
    let catalog: CatalogModel
    let library: MediaItem?
    var initialFilter: LibraryFilter = .all
    let open: (MediaItem) -> Void
    var genre: GenreCategory? = nil
    var studio: MediaItem? = nil
    var genreScope: GenreScope? = nil
    var usesTypedGenreGrouping = false
    var genreLibraryScopeMenu: GenreLibraryScopeMenu? = nil
    @Environment(\.kidsModePolicy) private var kidsModePolicy
    @Environment(Accounts.self) private var accounts: Accounts?
    @Environment(\.catalogDetailDestination) private var genreCollectionDestination
    @State private var genreCollection: (item: MediaItem, scope: LibraryGenreCollectionScope)?
    @Environment(\.catalogPlayLibraryMovie) private var catalogPlayLibraryMovie
    @Environment(\.catalogPlayLibrarySeries) private var catalogPlayLibrarySeries
    @State private var seriesPlaylist: SeriesPlaylistSelection?
    @AppStorage("resumePlayback") private var resumePlayback = true
    @AppStorage(HomeVisibility.storageKey) private var hiddenHomeTitles = Data()
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
    @Environment(\.openIPadMovieFolder) private var openIPadMovieFolder
    @State private var selectedLibraryCategory: String?
    @State private var iPadAlphabetPosition = ScrollPosition(idType: String.self)
    @AppStorage(LibraryPosterPreferences.storageKey) private var libraryPosterData = Data()
    #elseif os(tvOS)
    @Environment(\.tvPlaybackIsPresented) private var tvPlaybackIsPresented
    @Environment(\.tvJellyfinFolderNavigation) private var folderNavigation
    @State private var tvFacetSearch: TVFacetSearch?
    @State private var tvFavoriteType = TVFavoriteLibraryType.all
    @State private var tvFavoriteDetailReturn: (id: String, query: Query)?
    @State private var tvBookReturn: (scope: JellyfinBookSeries.Scope, focus: BrowseFocus)?
    private enum BrowseFocus: Hashable {
        case alphabet
        case bookSeries
        case bookTitles
        case bookAuthors
        case bookFavorites
        case favoriteMediaType
        case genreLibraryScope
        case genres
        case options
        case title(String, groupID: String? = nil)
    }

    @FocusState private var browseFocus: BrowseFocus?
    @State private var moviePlaybackReturn: TitleCardSelection?
    @State private var seriesPlaybackReturn: (card: TitleCardSelection, grouping: LibraryBrowsingPreferences.Grouping)?
    @State private var moviePlaylistReturn: MoviePlaylistSelection?
    @State private var seriesPlaylistReturn: SeriesPlaylistSelection?
    @State private var deferredTVLetter: (letter: String, query: Query)?
    #endif

    #if os(tvOS)
    private struct TVFacetSearch: Identifiable {
        let id = UUID()
        let kind: TVLibraryFacetKind
        let session: ServerSession
        let revision: UUID
        let libraryID: String
    }

    private func permitsTVFacetSearch(_ request: TVFacetSearch) -> Bool {
        searchScope?.profileRevision == request.revision
            && catalog.server?.session == request.session
            && library?.id == request.libraryID
            && folderMode?.folderView == false
            && folderMode?.kind.titleItemType != nil
    }

    @ViewBuilder
    private func localTVFacetMenu(_ kind: TVLibraryFacetKind, facets: LibraryBrowseFacets.Values) -> some View {
        let choices = kind.values(in: facets)
        let keyPath = (\LibraryBrowsingPreferences.Options.filters).appending(path: kind.filter)
        let selection = option(keyPath)
        let request = searchScope.flatMap { scope in
            catalog.server.map { TVFacetSearch(kind: kind, session: $0.session, revision: scope.profileRevision,
                                              libraryID: library?.id ?? "") }
        }
        let search = request.flatMap { request -> (() -> Void)? in
            guard choices.count >= 10, permitsTVFacetSearch(request) else { return nil }
            return {
                if permitsTVFacetSearch(request) { tvFacetSearch = request }
            }
        }
        LibraryFacetFilterMenu(title: kind.title, choices: choices, selection: selection, search: search) { $0 }
    }

    @ViewBuilder
    private func tvFacetSearchPicker(_ request: TVFacetSearch) -> some View {
        if permitsTVFacetSearch(request) {
            let current = request.kind.values(in: facetOptions.choices(for: facetSources))
            TVLibraryFacetPicker(kind: request.kind, choices: current, selected: options.filters[keyPath: request.kind.filter]) { value in
                guard permitsTVFacetSearch(request) else { return }
                let selected = options.filters[keyPath: request.kind.filter]
                guard selected.contains(value) || request.kind.values(in: facetOptions.choices(for: facetSources)).contains(value) else { return }
                updateOptions {
                    if selected.contains(value) { $0.filters[keyPath: request.kind.filter].remove(value) }
                    else { $0.filters[keyPath: request.kind.filter].insert(value) }
                }
            }
        } else {
            ContentUnavailableView("Library Unavailable", systemImage: "lock")
        }
    }
    #endif

    private struct TitleCardSelection: Equatable {
        let itemID: String
        let scope: LibraryBrowseTextQuery.Scope
        let search: LibraryBrowseTextQuery?
        let groupID: String?

        #if os(tvOS)
        var focus: BrowseFocus { .title(itemID, groupID: groupID) }
        #endif
    }

    private struct SeriesPlaylistSelection: Identifiable {
        let id = UUID()
        let series: MediaItem
        let card: TitleCardSelection
        let grouping: LibraryBrowsingPreferences.Grouping
    }

    private struct MoviePlaylistSelection: Identifiable {
        let movie: MediaItem
        let card: TitleCardSelection
        let grouping: LibraryBrowsingPreferences.Grouping

        #if os(iOS)
        let id = UUID()
        #else
        var id: String { movie.id }
        #endif
    }

    private enum TitleCardMutation {
        case watched(Bool)
        case favorite(Bool)

        var errorTitle: LocalizedStringKey {
            switch self {
            case .watched: "Could Not Update Watched Status"
            case .favorite: "Could Not Update Favorites"
            }
        }

        func removesTitle(from filters: LibraryBrowseFilters) -> Bool {
            switch self {
            case .favorite(let favorite):
                return filters.favoritesOnly && !favorite
            case .watched(let watched):
                return switch filters.playedStatus {
                case .all: false
                case .played: !watched
                case .unplayed: watched
                case .inProgress: true
                }
            }
        }
    }

    @State private var cardPlaybackTask: Task<Void, Never>?
    @State private var cardMutationTask: Task<Void, Never>?
    @State private var moviePlaylist: MoviePlaylistSelection?
    @State private var cardMutationError: (title: LocalizedStringKey, message: String)?
    @State private var groupedPageRequest: UUID?
    @AppStorage(LibraryBrowsingPreferences.storageKey) private var browsingData = Data()
    @AppStorage(LibraryCollectionGroupingDefaults.storageKey) private var collectionGroupingDefaultData = Data()

    @State private var items: [MediaItem] = []
    @State private var loading = false
    @State private var nextOffset = 0
    @State private var canLoadMore = false
    @State private var error: String?
    @State private var queryTask: Task<Void, Never>?
    @State private var loadedQuery: Query?
    @State private var facetOptions = LibraryBrowseFacetOptions()
    @State private var showsAlphabetPicker = false
    @State private var jumpRequestID: UUID?
    @State private var scrollTarget: ScrollTarget?
    @State private var searchText = ""
    @State private var loadingSearchPage = false
    @State private var refreshingFirstPage = false

    struct Query: Equatable {
        let sort: LibrarySort
        let filters: LibraryBrowseFilters
        let session: ServerSession?
        let libraryID: String?
        var genre: GenreCategory?
        var genreScope: GenreScope?
        var studioName: String?
        var restricted = false
        var folderMode: JellyfinFolderBrowse.LibraryMode?
        var folderProfileRevision: UUID?
        var genreGroupingProfileRevision: UUID?
        var collapsesGenreCollections = false
        #if os(tvOS)
        var favoriteScope: TVFavoriteLibraryScope?
        #endif
    }

    private struct ScrollTarget: Equatable {
        let requestID: UUID
        let itemID: String
        let query: Query
    }

    private var title: String { genre?.name ?? studio?.name ?? library?.name ?? "Favorites" }

    #if os(tvOS)
    private var tvFavoriteScope: TVFavoriteLibraryScope? {
        guard initialFilter == .favorite, library == nil, genre == nil, studio == nil,
              !kidsModePolicy.enabled, let accounts, let viewer = catalog.server?.session,
              viewer.kind == .jellyfin, accounts.active == viewer else { return nil }
        return TVFavoriteLibraryScope(viewer: viewer, profileRevision: accounts.activeProfileRevision, type: tvFavoriteType)
    }
    #endif
    private var preferenceScope: LibraryBrowsingPreferences.Scope {
        .init(accountID: catalog.server?.session.accountID ?? "demo", libraryID: library?.id, genreID: genre?.id,
              restricted: kidsModePolicy.enabled, studioID: studio?.id)
    }
    private var options: LibraryBrowsingPreferences.Options {
        LibraryBrowsingPreferences(data: browsingData).options(scope: preferenceScope, initialFilter: initialFilter)
    }

    private var folderMode: JellyfinFolderBrowse.LibraryMode? {
        guard let library, library.type == "CollectionFolder",
              catalog.server?.session.kind == .jellyfin, genre == nil, studio == nil,
              initialFilter == .all, !kidsModePolicy.enabled,
              let kind = JellyfinFolderBrowse.LibraryKind(collectionType: library.collectionType) else { return nil }
        #if os(iOS)
        guard UIDevice.current.userInterfaceIdiom == .phone || supportsIPadMovieFolderView else { return nil }
        #endif
        return .init(kind: kind, options: options, allowsCollectionGrouping: allowsCollectionGrouping,
                     collectionGroupingDefault: collectionGroupingDefault)
    }

    private var collectionGroupingDefault: Bool {
        guard let viewer = accounts?.active, viewer.kind == .jellyfin, viewer == catalog.server?.session else { return false }
        return LibraryCollectionGroupingDefaults(data: collectionGroupingDefaultData).isEnabled(for: viewer.accountID)
    }

    private var collectionGroupingSelection: Binding<Bool> {
        Binding(get: { options.collectionGroupingOverride ?? collectionGroupingDefault }, set: { enabled in
            guard folderProfileRevision != nil, allowsCollectionGrouping else { return }
            updateOptions { $0.collectionGroupingOverride = enabled }
        })
    }

    private var supportsTypedLibraryGrouping: Bool {
        #if os(iOS)
        UIDevice.current.userInterfaceIdiom == .phone
        #else
        true
        #endif
    }

    private var allowsCollectionGrouping: Bool {
        supportsTypedLibraryGrouping && options.filters == LibraryBrowseFilters() &&
            searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var folderProfileRevision: UUID? {
        guard folderMode != nil, let accounts, accounts.active == catalog.server?.session else { return nil }
        return accounts.activeProfileRevision
    }

    private var folderViewSelection: Binding<Bool> {
        Binding(get: { folderMode?.folderView ?? false }, set: { enabled in
            guard folderProfileRevision != nil else { return }
            updateOptions { $0.folderView = enabled }
        })
    }

    private var browseSortSelection: Binding<LibrarySort> {
        Binding(get: { options.sort }, set: { selected in
            updateOptions {
                $0.sort = selected
                if folderMode != nil { $0.folderOrder = .selectedSort }
            }
        })
    }

    private func selectDirectoriesFirst() {
        updateOptions {
            $0.sort = .title
            $0.folderOrder = .directoriesFirst
        }
    }

    private var videoProviders: [ServerKind] {
        guard !kidsModePolicy.enabled, let kind = catalog.server?.session.kind,
              LibraryVideoQuality.supports(scope: genreScope, collectionType: library?.collectionType) else { return [] }
        return [kind]
    }

    private var videoQualityOptions: [LibraryVideoQuality] { LibraryVideoQuality.available(for: videoProviders) }
    private var videoFeatureOptions: [LibraryVideoFeature] { LibraryVideoFeature.available(for: videoProviders) }
    private var videoSourceOptions: [LibraryVideoSource] { LibraryVideoSource.available(for: videoProviders) }
    private var seriesStatusOptions: [LibrarySeriesStatus] {
        let isSeries = LibrarySeriesStatus.supports(scope: genreScope, collectionType: library?.collectionType)
        return LibrarySeriesStatus.available(for: videoProviders, isSeries: isSeries)
    }


    private var myRatingOptions: [LibraryMyRating] {
        guard !kidsModePolicy.enabled, let kind = catalog.server?.session.kind else { return [] }
        return LibraryMyRating.available(for: [kind])
    }

    private var supportsCriticRating: Bool {
        guard let kind = catalog.server?.session.kind else { return false }
        return LibrarySort.supportsCriticRating(for: [kind], genreScope: genreScope, collectionType: library?.collectionType)
    }

    private var activitySortScope: GenreScope? {
        #if os(iOS) || os(tvOS)
        #if os(iOS)
        guard UIDevice.current.userInterfaceIdiom == .phone else { return nil }
        #endif
        guard folderProfileRevision != nil else { return nil }
        return folderMode?.activitySortScope
        #else
        return nil
        #endif
    }

    private var supportsRandomSort: Bool {
        #if os(iOS) || os(tvOS)
        activitySortScope != nil
        #else
        false
        #endif
    }

    private var effectiveSort: LibrarySort {
        options.sort.limitingCriticRating(to: supportsCriticRating).limitingActivity(to: activitySortScope)
            .limitingRandom(to: supportsRandomSort)
    }

    private var query: Query {
        let filters = options.filters.restrictingVideoQuality(to: videoQualityOptions)
            .restrictingVideoFeatures(to: videoFeatureOptions)
            .restrictingVideoSources(to: videoSourceOptions)
            .restrictingSeriesStatus(to: seriesStatusOptions)
            .restrictingMyRating(to: myRatingOptions)
        let base = Query(sort: effectiveSort, filters: filters, session: catalog.server?.session, libraryID: library?.id,
                         genre: genre, genreScope: genreScope, studioName: studio?.name, restricted: kidsModePolicy.enabled,
                         folderMode: folderMode, folderProfileRevision: folderProfileRevision,
                         genreGroupingProfileRevision: genreGroupingProfileRevision,
                         collapsesGenreCollections: groupsTypedGenreCollections)
        #if os(tvOS)
        var scoped = base
        scoped.favoriteScope = tvFavoriteScope
        return scoped
        #else
        return base
        #endif
    }
    private var alphabetApplies: Bool {
        folderMode?.directoriesFirst != true && LibraryAlphabet.applies(sort: effectiveSort, genreScope: genreScope)
    }
    private var showsAlphabet: Bool {
        if showsGroupedResults { return false }
        return alphabetApplies && options.showsAlphabet && activeSearch == nil
    }

    #if os(iOS) || os(tvOS)
    private var localBooksScope: JellyfinBookSeries.Scope? {
        #if os(iOS)
        guard UIDevice.current.userInterfaceIdiom == .phone else { return nil }
        #endif
        guard genre == nil, studio == nil, initialFilter == .all,
              let accounts, !kidsModePolicy.enabled, !accounts.kidsMode.isEnabled,
              let viewer = catalog.server?.session, viewer.kind == .jellyfin, accounts.active == viewer,
              let library, library.type == "CollectionFolder", library.collectionType == "books", !library.id.isEmpty,
              catalog.libraries.contains(where: { $0.id == library.id && $0.type == "CollectionFolder" && $0.collectionType == "books" })
        else { return nil }
        return JellyfinBookSeries.Scope(viewer: viewer, revision: accounts.activeProfileRevision, libraryID: library.id)
    }
    #endif

    private var typedLibraryGenreScope: GenreScope? {
        #if os(iOS)
        guard UIDevice.current.userInterfaceIdiom == .phone else { return nil }
        #endif
        guard !kidsModePolicy.enabled, let session = catalog.server?.session,
              session.kind == .jellyfin, accounts?.active == session,
              let library, library.type == "CollectionFolder", !library.id.isEmpty, studio == nil,
              let scope = GenreScope.library(library.collectionType), scope == .movies || scope == .shows else { return nil }
        return scope
    }

    private var genreGroupingProfileRevision: UUID? {
        guard usesTypedGenreGrouping, let genre, !genre.id.isEmpty,
              let scope = typedLibraryGenreScope, genreScope == scope else { return nil }
        return accounts?.activeProfileRevision
    }

    private var canGroupLibrary: Bool {
        genreGroupingProfileRevision != nil ||
            (supportsTypedLibraryGrouping && folderProfileRevision != nil &&
                folderMode?.kind.titleItemType != nil && folderMode?.folderView == false)
    }

    private var groupsTypedGenreCollections: Bool {
        guard genreGroupingProfileRevision != nil, allowsCollectionGrouping, initialFilter == .all else { return false }
        let scope = LibraryBrowsingPreferences.Scope(accountID: preferenceScope.accountID, libraryID: library?.id, genreID: nil)
        let base = LibraryBrowsingPreferences(data: browsingData).options(scope: scope, initialFilter: .all)
        return base.collectionGroupingOverride ?? collectionGroupingDefault
    }

    private var groupsItemsIntoCollections: Bool {
        folderMode?.groupsItemsIntoCollections == true || groupsTypedGenreCollections
    }
    private var activeGrouping: LibraryBrowsingPreferences.Grouping {
        canGroupLibrary && !groupsItemsIntoCollections ? options.grouping : .none
    }
    private var showsGroupedResults: Bool { activeGrouping != .none }

    private var groupedFillScope: LibraryBrowseTextQuery.Scope? {
        guard showsGroupedResults, activeSearch == nil, loadedQuery == query, canLoadMore,
              !refreshingFirstPage, jumpRequestID == nil, error == nil else { return nil }
        return groupedBrowsingScope
    }

    private var groupedBrowsingScope: LibraryBrowseTextQuery.Scope? {
        if let revision = genreGroupingProfileRevision {
            return .init(query: query, profileRevision: revision)
        }
        return searchScope
    }

    private var searchScope: LibraryBrowseTextQuery.Scope? {
        guard let accounts, let session = catalog.server?.session, session.kind == .jellyfin,
              accounts.active == session, library?.type == "CollectionFolder", genre == nil,
              studio == nil, !kidsModePolicy.enabled else { return nil }
        return .init(query: query, profileRevision: accounts.activeProfileRevision)
    }

    private var activeSearch: LibraryBrowseTextQuery? {
        searchScope.flatMap { LibraryBrowseTextQuery(text: searchText, scope: $0) }
    }

    private var canClearLibraryFilters: Bool {
        guard options.filters != LibraryBrowseFilters(legacy: initialFilter) else { return false }
        #if os(iOS)
        return UIDevice.current.userInterfaceIdiom == .phone && searchScope != nil
        #elseif os(tvOS)
        return catalog.server?.session.kind == .jellyfin && library?.type == "CollectionFolder"
            && genre == nil && studio == nil && initialFilter == .all && !kidsModePolicy.enabled
        #else
        return false
        #endif
    }

    private var pendingSearch: LibraryBrowseTextQuery? {
        !refreshingFirstPage && loadedQuery == query && canLoadMore && error == nil ? activeSearch : nil
    }

    private var facetSources: [LibraryBrowseFacets.Source] {
        guard !kidsModePolicy.enabled, let session = catalog.server?.session else { return [] }
        if session.kind == .plex, library == nil { return [] }
        let scope = studio == nil ? (genreScope ?? library.flatMap { GenreScope.library($0.collectionType) }) : .moviesAndShows
        return [.init(session: session, parentID: library?.id, itemTypes: scope?.itemTypes)]
    }

    private var visibleItems: [MediaItem] {
        guard loadedQuery == query else { return [] }
        let permitted = kidsModePolicy.visibleItems(items)
        return activeSearch.map { permitted.filter($0.matches) } ?? permitted
    }
    private var canJump: Bool {
        showsAlphabet && loadedQuery == query && (!visibleItems.isEmpty || canLoadMore)
    }

    #if os(iOS)
    private var supportsIPadMovieFolderView: Bool {
        guard UIDevice.current.userInterfaceIdiom == .pad, openIPadMovieFolder != nil,
              let session = catalog.server?.session, session.kind == .jellyfin, accounts?.active == session,
              let library, !library.id.isEmpty, library.type == "CollectionFolder",
              JellyfinFolderBrowse.LibraryKind(collectionType: library.collectionType) == .movies else { return false }
        return catalog.libraries.contains { $0.id == library.id && $0.type == library.type && $0.collectionType == library.collectionType }
    }

    private var supportsLocalIPadAlphabetRail: Bool {
        guard UIDevice.current.userInterfaceIdiom == .pad, searchScope != nil else { return false }
        let kind = GenreScope.library(library?.collectionType)
        return kind == .movies || kind == .shows
    }

    @ViewBuilder private func iPadAlphabetScrolling<Content: View>(_ scroll: Content) -> some View {
        if supportsLocalIPadAlphabetRail {
            scroll
                .scrollPosition($iPadAlphabetPosition)
                .onScrollPhaseChange { _, phase in
                    guard phase == .interacting else { return }
                    if jumpRequestID != nil { cancelBrowseWork() }
                    scrollTarget = nil
                }
        } else {
            scroll
        }
    }
    #endif

    @ViewBuilder var body: some View {
        if searchScope != nil {
            browseContent
                #if os(iOS)
                .searchable(text: $searchText, placement: .navigationBarDrawer(displayMode: .always))
                #endif
                .navigationDestination(for: TypedLibraryGenreRoute.self, destination: typedGenreDestination)
        } else {
            browseContent
        }
    }

    private let browseTop = "catalog.library.top"

    private var browseContent: some View {
        ScrollViewReader { proxy in
            catalogScroll
                #if os(iOS)
                .onChange(of: selectedLibraryCategory) { _, _ in
                    if showsGroupedResults { proxy.scrollTo(browseTop, anchor: .top) }
                }
                .onChange(of: activeGrouping) { _, _ in
                    selectedLibraryCategory = nil
                    if showsGroupedResults { proxy.scrollTo(browseTop, anchor: .top) }
                }
                .onChange(of: activeSearch) { _, search in
                    if search?.scope.query.sort == .random { proxy.scrollTo(browseTop, anchor: .top) }
                }
                #endif
                #if os(tvOS)
                .onChange(of: tvFavoriteType) { _, _ in
                    tvFavoriteDetailReturn = nil
                    proxy.scrollTo(browseTop, anchor: .top)
                }
                .task {
                    guard let selection = tvFavoriteDetailReturn, selection.query == query,
                          tvFavoriteScope != nil, visibleItems.contains(where: { $0.id == selection.id }) else { return }
                    await Task.yield()
                    guard !Task.isCancelled, selection.query == query, tvFavoriteDetailReturn?.id == selection.id else { return }
                    proxy.scrollTo(selection.id, anchor: .center)
                    await Task.yield()
                    guard !Task.isCancelled, selection.query == query, tvFavoriteDetailReturn?.id == selection.id else { return }
                    tvFavoriteDetailReturn = nil
                    browseFocus = .title(selection.id)
                }
                .task {
                    guard let returning = tvBookReturn, returning.scope == localBooksScope else { return }
                    await Task.yield()
                    guard !Task.isCancelled, returning.scope == localBooksScope else { return }
                    tvBookReturn = nil
                    browseFocus = returning.focus
                }
                .task(id: folderNavigation?.returnFocus) {
                    guard let navigation = folderNavigation, let request = navigation.returnFocus,
                          request.destinationID == library?.id,
                          visibleItems.contains(where: { $0.id == request.childID && $0.type == "Folder" }) else { return }
                    await Task.yield()
                    guard !Task.isCancelled else { return }
                    proxy.scrollTo(request.childID, anchor: .center)
                    await Task.yield()
                    guard !Task.isCancelled else { return }
                    browseFocus = .title(request.childID)
                    navigation.consumeFocus(request.id)
                }
                #endif
                .task(id: scrollTarget) {
                    guard let target = scrollTarget else { return }
                    #if os(iOS)
                    let scope = searchScope
                    #endif
                    await Task.yield()
                    guard !Task.isCancelled, scrollTarget == target, target.query == query, showsAlphabet else { return }
                    #if os(iOS)
                    if supportsLocalIPadAlphabetRail {
                        guard scope == searchScope else { return }
                        iPadAlphabetPosition.scrollTo(id: target.itemID, anchor: .top)
                        return
                    }
                    #endif
                    proxy.scrollTo(target.itemID, anchor: .top)
                    #if os(tvOS)
                    await Task.yield()
                    if !Task.isCancelled, target == scrollTarget { browseFocus = .title(target.itemID) }
                    #endif
                }
        }
        .navigationTitle(title)
        #if os(iOS)
        .toolbar { browseActions }
        #endif
        #if os(iOS) || os(tvOS)
        .navigationDestination(for: JellyfinBookSeries.Scope.self) { scope in
            #if os(tvOS)
            JellyfinBookSeriesView(scope: scope, isCurrent: { localBooksScope == scope }, open: open, catalog: catalog)
                .onAppear {
                    if localBooksScope == scope { tvBookReturn = (scope, .bookSeries) }
                }
            #else
            JellyfinBookSeriesView(scope: scope, isCurrent: { localBooksScope == scope }, open: open)
            #endif
        }
        .navigationDestination(for: JellyfinBookTitles.Route.self) { route in
            JellyfinBookTitlesView(scope: route.scope, kind: route.kind, isCurrent: { localBooksScope == route.scope }, open: open)
                #if os(tvOS)
                .onAppear {
                    if localBooksScope == route.scope {
                        tvBookReturn = (route.scope, route.kind == .favorites ? .bookFavorites : .bookTitles)
                    }
                }
                #endif
        }
        #endif
        #if os(tvOS)
        .navigationDestination(for: JellyfinBookAuthors.Route.self) { route in
            JellyfinBookAuthorsView(scope: route.scope, isCurrent: { localBooksScope == route.scope }, open: open)
                .onAppear {
                    if localBooksScope == route.scope { tvBookReturn = (route.scope, .bookAuthors) }
                }
        }
        #endif
        .navigationDestination(isPresented: Binding(get: { genreCollection != nil }, set: { if !$0 { closeGenreCollection() } })) {
            if let selection = genreCollection, let genreCollectionDestination, groupsTypedGenreCollections,
               selection.scope.libraryID == library?.id, selection.scope.genre.id == genre?.id, selection.scope.type == genreScope,
               selection.scope.permits(active: accounts?.active, revision: accounts?.activeProfileRevision,
                                       restricted: kidsModePolicy.enabled) {
                genreCollectionDestination(selection.item)
                    .environment(\.libraryGenreCollectionScope, selection.scope)
                    #if os(tvOS)
                    .onExitCommand(perform: closeGenreCollection)
                    #endif
            } else {
                ContentUnavailableView("Collection Unavailable", systemImage: "rectangle.stack")
            }
        }
        #if os(tvOS)
        .sheet(isPresented: $showsAlphabetPicker, onDismiss: {
            guard let selection = deferredTVLetter else { return }
            deferredTVLetter = nil
            if selection.query == query { jump(selection.letter) }
        }) { alphabetPicker }
        #endif
        .task(id: facetSources) { await facetOptions.load(sources: facetSources) }
        .task(id: pendingSearch) { await fillSearch(pendingSearch) }
        .task(id: groupedFillScope) { await fillGroupedResults(groupedFillScope) }
        .onChange(of: showsGroupedResults) { _, grouped in
            if !grouped, groupedPageRequest != nil { cancelBrowseWork() }
        }
        .onChange(of: activeSearch?.scope) { _, _ in
            if loadingSearchPage { cancelBrowseWork() }
            if groupedPageRequest != nil { cancelBrowseWork() }
        }
        .onChange(of: accounts?.activeProfileRevision) { _, _ in
            searchText = ""
            #if os(tvOS)
            tvFacetSearch = nil
            tvFavoriteType = .all
            tvFavoriteDetailReturn = nil
            tvBookReturn = nil
            #endif
            #if os(iOS)
            selectedLibraryCategory = nil
            if supportsLocalIPadAlphabetRail {
                cancelBrowseWork()
                iPadAlphabetPosition = .init(idType: String.self)
            }
            #endif
        }
        .task(id: query) {
            guard loadedQuery != query else { return }
            cancelBrowseWork()
            #if os(iOS)
            if supportsLocalIPadAlphabetRail { iPadAlphabetPosition = .init(idType: String.self) }
            #endif
            loadedQuery = nil
            items = []
            nextOffset = 0
            canLoadMore = false
            await loadPage(offset: 0, query: query)
        }
        #if os(iOS)
        .refreshable {
            loadFirstPage()
            await queryTask?.value
        }
        #endif
        .onChange(of: showsAlphabet) { _, enabled in
            guard !enabled else { return }
            if jumpRequestID != nil { cancelBrowseWork() }
            showsAlphabetPicker = false
            scrollTarget = nil
            #if os(iOS)
            if supportsLocalIPadAlphabetRail { iPadAlphabetPosition = .init(idType: String.self) }
            #endif
        }
        .alert(cardMutationError?.title ?? "Could Not Update Movie", isPresented: Binding(
            get: { cardMutationError != nil },
            set: { if !$0 { cardMutationError = nil } }
        ), presenting: cardMutationError) { _ in
            Button("OK", role: .cancel) {}
        } message: { error in
            Text(error.message)
        }
        #if os(tvOS)
        .sheet(item: $moviePlaylist, onDismiss: restoreMoviePlaylistFocus) { selection in
            if let server = catalog.server, authorizesTVMoviePlaylist(selection) {
                AddToLibraryListView(client: LibraryListsClient(server: server), kind: .playlist, item: selection.movie,
                                     privatePlaylistIsCurrent: { authorizesTVMoviePlaylist(selection) },
                                     allowsPrivatePlaylistCreation: true)
            }
        }
        .sheet(item: $seriesPlaylist, onDismiss: restoreSeriesPlaylistFocus, content: seriesPlaylistPicker)
        .sheet(item: $tvFacetSearch, onDismiss: {
            if searchScope != nil { browseFocus = .options }
        }, content: tvFacetSearchPicker)
        .onDisappear { cardMutationTask?.cancel() }
        .task(id: tvPlaybackIsPresented) {
            if let selection = seriesPlaybackReturn {
                browseFocus = nil
                guard !tvPlaybackIsPresented else { return }
                await Task.yield()
                guard !Task.isCancelled else { return }
                seriesPlaybackReturn = nil
                if authorizesSeriesCard(selection.card, grouping: selection.grouping) { browseFocus = selection.card.focus }
                return
            }
            guard let selection = moviePlaybackReturn else { return }
            browseFocus = nil
            guard !tvPlaybackIsPresented else { return }
            await Task.yield()
            guard !Task.isCancelled else { return }
            moviePlaybackReturn = nil
            if authorizesMovieCard(selection) { browseFocus = selection.focus }
        }
        #elseif os(iOS)
        .sheet(item: $moviePlaylist) { selection in
            if let server = catalog.server, authorizesPhoneMoviePlaylist(selection) {
                AddToLibraryListView(client: LibraryListsClient(server: server), kind: .playlist, item: selection.movie,
                                     privatePlaylistIsCurrent: { authorizesPhoneMoviePlaylist(selection) },
                                     verifiesPrivatePlaylistMembership: true, allowsPrivatePlaylistCreation: true)
            }
        }
        .sheet(item: $seriesPlaylist, content: seriesPlaylistPicker)
        #endif
        .onDisappear {
            cancelBrowseWork()
            cardPlaybackTask?.cancel()
            #if os(iOS)
            cardMutationTask?.cancel()
            #endif
        }
    }

    @ViewBuilder private var browseActions: some View {
        #if os(iOS)
        if let localBooksScope {
            NavigationLink(value: JellyfinBookTitles.Route(scope: localBooksScope)) {
                Label("Titles", systemImage: "list.bullet")
            }
            .accessibilityIdentifier("catalog.library.books-titles")
            NavigationLink(value: localBooksScope) {
                Label("Series", systemImage: "books.vertical")
            }
            .accessibilityIdentifier("catalog.library.books-series")
            NavigationLink(value: JellyfinBookTitles.Route(scope: localBooksScope, kind: .favorites)) {
                Label("Favorites", systemImage: "heart")
            }
            .accessibilityIdentifier("catalog.library.books-favorites")
        }
        #endif
        #if os(tvOS)
        if let localBooksScope {
            NavigationLink(value: JellyfinBookTitles.Route(scope: localBooksScope)) {
                Label("Titles", systemImage: "list.bullet")
            }
            .accessibilityIdentifier("catalog.library.books-titles")
            .focused($browseFocus, equals: .bookTitles)
            NavigationLink(value: localBooksScope) {
                Label("Series", systemImage: "books.vertical")
            }
            .accessibilityIdentifier("catalog.library.books-series")
            .focused($browseFocus, equals: .bookSeries)
            NavigationLink(value: JellyfinBookTitles.Route(scope: localBooksScope, kind: .favorites)) {
                Label("Favorites", systemImage: "heart")
            }
            .accessibilityIdentifier("catalog.library.books-favorites")
            .focused($browseFocus, equals: .bookFavorites)
            NavigationLink(value: JellyfinBookAuthors.Route(scope: localBooksScope)) {
                Label("Authors", systemImage: "person.2")
            }
            .accessibilityIdentifier("catalog.library.books-authors")
            .focused($browseFocus, equals: .bookAuthors)
        }
        if tvFavoriteScope != nil {
            Menu {
                Picker("Media Type", selection: $tvFavoriteType) {
                    ForEach(TVFavoriteLibraryType.allCases) { type in
                        Text(type.title).tag(type)
                    }
                }
                .pickerStyle(.inline)
            } label: {
                Label("Media Type", systemImage: "rectangle.3.group")
            }
            .accessibilityValue(Text(tvFavoriteType.title))
            .accessibilityIdentifier("catalog.favorites.media-type")
            .focused($browseFocus, equals: .favoriteMediaType)
        }
        if let genreLibraryScopeMenu {
            genreLibraryScopeMenu.focused($browseFocus, equals: .genreLibraryScope)
        }
        #endif
        if let library, library.collectionType == "photos", items.contains(where: { $0.type == "Photo" }) {
            PhotoGalleryButton(catalog: catalog, album: library)
        }
        if genre == nil, let library, let scope = GenreScope.library(library.collectionType) {
            genreBrowseLink(library: library, scope: scope)
                .accessibilityIdentifier("catalog.genres")
                #if os(tvOS)
                .focused($browseFocus, equals: .genres)
                #endif
        }
        Menu {
            #if os(tvOS)
            if !showsGroupedResults { libraryLayoutPicker }
            #else
            libraryLayoutPicker
            #endif
            if canGroupLibrary {
                LibraryGroupByMenu(grouping: option(\.grouping))
                    .disabled(groupsItemsIntoCollections)
            }
            if folderProfileRevision != nil {
                Toggle("Folder View", isOn: folderViewSelection)
                if supportsTypedLibraryGrouping, folderMode?.folderView == false, folderMode?.kind.titleItemType != nil {
                    Toggle("Group Items into Collections", isOn: collectionGroupingSelection)
                        .disabled(!allowsCollectionGrouping)
                        .accessibilityIdentifier("catalog.library.group-collections")
                    if options.collectionGroupingOverride != nil, allowsCollectionGrouping {
                        Button("Use Libraries Default", systemImage: "arrow.uturn.backward") {
                            guard folderProfileRevision != nil, allowsCollectionGrouping else { return }
                            updateOptions { $0.collectionGroupingOverride = nil }
                        }
                        .accessibilityIdentifier("catalog.library.group-collections-default")
                    }
                }
            }
            LibrarySortMenu(selection: browseSortSelection, supportsCriticRating: supportsCriticRating,
                            activityScope: activitySortScope, supportsRandom: supportsRandomSort,
                            folderOrdering: folderMode?.folderView == true
                              ? (folderMode?.directoriesFirst == true, selectDirectoriesFirst) : nil)
            if alphabetApplies { Toggle("Show Alphabet", isOn: option(\.showsAlphabet)) }
            LibraryPlayedFilterMenu(filters: option(\.filters), showsFavoriteToggle: initialFilter != .favorite)
            LibraryVideoFilterMenu(qualities: videoQualityOptions, features: videoFeatureOptions,
                                   sources: videoSourceOptions, seriesStatuses: seriesStatusOptions,
                                   filters: option(\.filters))
            let facets = facetOptions.choices(for: facetSources)
            LibraryFacetFilterMenu(title: "Years", choices: facets.years, selection: option(\.filters.years)) { String($0) }
            if !kidsModePolicy.enabled {
                #if os(tvOS)
                localTVFacetMenu(.genres, facets: facets)
                #else
                LibraryFacetFilterMenu(title: "Genres", choices: facets.genres,
                                       selection: option(\.filters.genres)) { $0 }
                #endif
                LibraryRatingFilterMenu(contentRatings: facets.contentRatings, myRatings: myRatingOptions,
                                        filters: option(\.filters))
                #if os(tvOS)
                localTVFacetMenu(.tags, facets: facets)
                #else
                LibraryFacetFilterMenu(title: "Tags", choices: facets.tags,
                                       selection: option(\.filters.tags)) { $0 }
                #endif
                LibraryLanguageFilterMenu(title: "Audio Language", choices: facets.audioLanguages,
                                          selection: option(\.filters.audioLanguages))
                LibraryLanguageFilterMenu(title: "Subtitle Language", choices: facets.subtitleLanguages,
                                          selection: option(\.filters.subtitleLanguages))
            }
            if canClearLibraryFilters {
                Button("Clear Filters", systemImage: "arrow.counterclockwise") {
                    guard canClearLibraryFilters else { return }
                    updateOptions { $0.filter = initialFilter }
                }
                .accessibilityIdentifier("catalog.clear-filters")
            }
        } label: {
            Label("View Options", systemImage: "line.3.horizontal.decrease")
        }
        .accessibilityIdentifier("catalog.view-options")
        #if os(tvOS)
        .focused($browseFocus, equals: .options)
        #endif
        if canJump {
            Button("Jump to Letter", systemImage: "textformat.abc") { showsAlphabetPicker = true }
                .accessibilityIdentifier("catalog.alphabet.jump")
                #if os(tvOS)
                .focused($browseFocus, equals: .alphabet)
                #else
                .popover(isPresented: $showsAlphabetPicker, arrowEdge: .top) {
                    alphabetPicker.presentationDetents([.medium])
                }
                #endif
        }
    }

    @ViewBuilder
    private func genreBrowseLink(library: MediaItem, scope: GenreScope) -> some View {
        let label = Label("Genres", systemImage: "square.grid.2x2")
        if typedLibraryGenreScope == scope {
            NavigationLink(value: TypedLibraryGenreRoute.genres) { label }
        } else {
            NavigationLink {
                LibraryGenresView(catalog: catalog, library: library, initialScope: scope, open: open)
            } label: {
                label
            }
        }
    }

    @ViewBuilder
    private func typedGenreDestination(_ route: TypedLibraryGenreRoute) -> some View {
        if let library, let scope = typedLibraryGenreScope {
            switch route {
            case .genres:
                LibraryGenresView(catalog: catalog, library: library, initialScope: scope, open: open,
                                  usesTypedRoutes: true)
            case .titles(let genre):
                LibraryItemsView(catalog: catalog, library: library, open: open, genre: genre, genreScope: scope,
                                 usesTypedGenreGrouping: true)
            }
        }
    }

    private var libraryLayoutPicker: some View {
        Picker("View As", selection: option(\.layout)) {
            ForEach(LibraryBrowsingPreferences.Layout.allCases) { Text($0.rawValue).tag($0) }
        }
    }

    private var alphabetPicker: some View {
        LibraryAlphabetPicker { letter in
            #if os(tvOS)
            deferredTVLetter = (letter, query)
            showsAlphabetPicker = false
            #else
            showsAlphabetPicker = false
            jump(letter)
            #endif
        }
    }

    private var loadMoreButton: some View {
        Button("Load More") { loadMore() }
            .buttonStyle(.bordered)
            .disabled(loading || jumpRequestID != nil)
            .padding(.top)
    }

    private var catalogScroll: some View {
        let visible = visibleItems
        #if os(iOS)
        let groups = showsGroupedResults ? LibraryTitleGroup.sections(for: visible, grouping: activeGrouping) : []
        let currentGroup = groups.first { $0.id == selectedLibraryCategory } ?? groups.first
        #else
        let currentGroup: LibraryTitleGroup<MediaItem>? = nil
        #endif
        let scroll = ScrollView {
            #if os(iOS)
            if showsGroupedResults || query.sort == .random {
                Color.clear.frame(height: 0).accessibilityHidden(true).id(browseTop)
            }
            #elseif os(tvOS)
            if tvFavoriteScope != nil {
                Color.clear.frame(height: 0).accessibilityHidden(true).id(browseTop)
            }
            #endif
            if let error, items.isEmpty {
                ContentUnavailableView {
                    Label("Library Unavailable", systemImage: "wifi.exclamationmark")
                } description: {
                    Text(error)
                } actions: {
                    Button("Try Again") { loadFirstPage() }
                }
            } else if activeSearch != nil {
                #if os(tvOS)
                results(visible, selectedGroup: currentGroup)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .focusSection()
                #else
                results(visible, selectedGroup: currentGroup)
                #endif
                if let error {
                    Text(error).font(.footnote).foregroundStyle(.secondary)
                } else if loading || pendingSearch != nil {
                    ProgressView().padding(.vertical)
                } else if visible.isEmpty {
                    ContentUnavailableView.search(text: searchText)
                }
            } else if visible.isEmpty {
                if loading {
                    ProgressView("Loading \(title)").padding(.top, 60)
                } else {
                    ContentUnavailableView("No Titles", systemImage: "rectangle.stack", description: Text("Try another filter or add media to this library."))
                }
            } else {
                results(visible, selectedGroup: currentGroup)
                if let error { Text(error).font(.footnote).foregroundStyle(.secondary) }
            }
            if canLoadMore, loadedQuery == query, pendingSearch == nil {
                #if os(tvOS)
                if tvFavoriteScope?.type.mediaType != nil {
                    loadMoreButton
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .focusSection()
                } else {
                    loadMoreButton
                }
                #else
                loadMoreButton
                #endif
            }
        }
        .contentMargins(.horizontal, CatalogLayout.inset, for: .scrollContent)
        .contentMargins(.bottom, CatalogLayout.inset, for: .scrollContent)
        #if os(tvOS)
        return scroll.safeAreaInset(edge: .top, spacing: 0) {
            HStack(spacing: CatalogLayout.spacing) {
                browseActions
                if searchScope != nil {
                    TextField("Search", text: $searchText)
                        .frame(maxWidth: 460)
                        .accessibilityIdentifier("catalog.library.search")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, CatalogLayout.inset)
            .padding(.vertical, 8)
            .focusSection()
        }
        #else
        return iPadAlphabetScrolling(scroll).safeAreaInset(edge: .top, spacing: 0) {
            if let currentGroup {
                LibraryGroupedCategoryMenu(current: currentGroup, groups: groups, selection: $selectedLibraryCategory)
            }
        }
        .safeAreaInset(edge: .trailing, spacing: 0) {
            if canJump, horizontalSizeClass == .compact || supportsLocalIPadAlphabetRail,
               !dynamicTypeSize.isAccessibilitySize, !voiceOverEnabled {
                LibraryAlphabetRail(jump: jump)
                    .padding(.trailing, 4)
            }
        }
        #endif
    }

    @ViewBuilder private func results(_ items: [MediaItem], selectedGroup: LibraryTitleGroup<MediaItem>? = nil) -> some View {
        #if os(tvOS)
        if showsGroupedResults {
            groupedResults(items)
        } else {
            flatResults(items)
        }
        #else
        if let selectedGroup {
            flatResults(selectedGroup.items, groupID: selectedGroup.id)
        } else {
            flatResults(items)
        }
        #endif
    }

    #if os(tvOS)
    private func groupedResults(_ items: [MediaItem]) -> some View {
        LazyVStack(alignment: .leading, spacing: CatalogLayout.spacing) {
            ForEach(LibraryTitleGroup.sections(for: items, grouping: activeGrouping)) { group in
                let identifier = "catalog.library.\(group.id)"
                VStack(alignment: .leading, spacing: 8) {
                    Text(group.title)
                        .font(.title2.bold())
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier(identifier)
                        .padding(.horizontal, CatalogLayout.inset)
                    NativeHomeMediaRow(items: group.items, style: .classic, prefersWide: false,
                                       identifier: identifier, media: { $0 }) { item, _, _ in
                        let hasMultipleOccurrences = activeGrouping == .genres || activeGrouping == .studio
                        browseTile(item, groupID: hasMultipleOccurrences ? group.id : nil) { _ in
                            MediaTile(catalog: catalog, item: item, boundsArtworkInteraction: usesTypedGenreGrouping,
                                      accessibilityID: hasMultipleOccurrences ? "\(identifier).item.\(item.id)" : nil, open: open)
                        }
                    }
                }
                .focusSection()
            }
        }
    }
    #endif

    private func openFlatBrowseItem(_ item: MediaItem) {
        #if os(iOS)
        if supportsIPadMovieFolderView, item.type == "Folder" {
            guard folderMode?.folderView == true, loadedQuery == query, !item.id.isEmpty,
                  visibleItems.contains(where: { $0.id == item.id && $0.type == item.type }),
                  let library, let scope = searchScope, let viewer = catalog.server?.session else { return }
            openIPadMovieFolder?(IPadMovieFolderRoute(folder: item, libraryID: library.id, accountID: viewer.accountID,
                                                     profileRevision: scope.profileRevision))
            return
        }
        #endif
        #if os(tvOS)
        if let scope = tvFavoriteScope, let type = scope.type.mediaType {
            let current = query
            guard loadedQuery == current, item.type == type,
                  visibleItems.contains(where: { $0.id == item.id && $0.type == type }) else { return }
            tvFavoriteDetailReturn = (item.id, current)
        }
        #endif
        if item.type == "BoxSet", groupsTypedGenreCollections {
            guard loadedQuery == query, visibleItems.contains(where: { $0.id == item.id && $0.type == "BoxSet" }),
                  let viewer = catalog.server?.session, let revision = genreGroupingProfileRevision,
                  let library, let genre, let genreScope else { return }
            genreCollection = (item, .init(session: viewer, profileRevision: revision, libraryID: library.id,
                                           genre: genre, type: genreScope, collectionID: item.id))
            return
        }
        open(item)
    }

    private func closeGenreCollection() {
        guard let selection = genreCollection else { return }
        genreCollection = nil
        #if os(tvOS)
        let origin = query
        browseFocus = nil
        Task { @MainActor in
            await Task.yield()
            guard genreCollection == nil, query == origin, groupsTypedGenreCollections,
                  selection.scope.permits(active: accounts?.active, revision: accounts?.activeProfileRevision,
                                          restricted: kidsModePolicy.enabled),
                  visibleItems.contains(where: { $0.id == selection.item.id && $0.type == "BoxSet" }) else { return }
            browseFocus = .title(selection.item.id)
        }
        #endif
    }

    private var libraryPosterPresentation: LibraryPosterPresentation? {
        #if os(iOS)
        guard UIDevice.current.userInterfaceIdiom == .phone, let accounts,
              !kidsModePolicy.enabled, !accounts.kidsMode.isEnabled,
              let viewer = catalog.server?.session, viewer == accounts.active, viewer.kind == .jellyfin,
              !viewer.token.isEmpty, !viewer.userID.isEmpty, let library, !library.id.isEmpty,
              library.type == "CollectionFolder",
              catalog.libraries.contains(where: { $0.id == library.id && $0.type == library.type && $0.collectionType == library.collectionType })
        else { return nil }
        let flatLibrary = folderMode?.folderView == false && folderMode?.kind.titleItemType != nil
        guard flatLibrary || genreGroupingProfileRevision != nil else { return nil }
        return LibraryPosterPreferences(data: libraryPosterData).presentation(for: viewer.accountID)
        #else
        nil
        #endif
    }

    @ViewBuilder private func flatResults(_ items: [MediaItem], groupID: String? = nil) -> some View {
        #if os(iOS)
        let boundsArtworkInteraction = usesTypedGenreGrouping || groupsItemsIntoCollections
            || phoneMovieActionScope != nil || seriesCardScope != nil
        let boundsGridArtworkInteraction = boundsArtworkInteraction || (showsAlphabet && supportsLocalIPadAlphabetRail)
            || (supportsIPadMovieFolderView && folderMode?.folderView == true)
        #else
        let boundsArtworkInteraction = usesTypedGenreGrouping || groupsItemsIntoCollections
        let boundsGridArtworkInteraction = boundsArtworkInteraction
        #endif
        switch options.layout {
        case .grid:
            let poster = libraryPosterPresentation
            LazyVGrid(columns: [GridItem(.adaptive(minimum: CatalogLayout.gridMinimum), spacing: CatalogLayout.spacing, alignment: .top)], spacing: 22) {
                ForEach(items) { item in
                    browseTile(item, groupID: groupID) { _ in
                        MediaTile(catalog: catalog, item: item, boundsArtworkInteraction: boundsGridArtworkInteraction,
                                  accessibilityID: groupID.map { "catalog.library.\($0).item.\(item.id)" },
                                  libraryPoster: ["Movie", "Series"].contains(item.type) ? poster : nil,
                                  open: openFlatBrowseItem)
                    }
                }
            }
            #if os(iOS)
            .scrollTargetLayout(isEnabled: supportsLocalIPadAlphabetRail && showsAlphabet)
            #endif
        case .list:
            LazyVStack(spacing: 8) {
                ForEach(items) { item in
                    let current = catalog.resolved(item)
                    browseTile(current, groupID: groupID) { showsFavorite in
                        Button {
                            openFlatBrowseItem(current)
                        } label: {
                            HStack(spacing: 12) {
                                MediaArtwork(catalog: catalog, item: current, wide: false)
                                    .allowsHitTesting(!boundsArtworkInteraction)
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
                                if showsFavorite {
                                    Image(systemName: "heart.fill")
                                        .foregroundStyle(.secondary)
                                        .accessibilityHidden(true)
                                }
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
                        .accessibilityIdentifier(groupID.map { "catalog.library.\($0).item.\(current.id)" } ?? "catalog.item.\(current.id)")
                    }
                }
            }
            #if os(iOS)
            .scrollTargetLayout(isEnabled: supportsLocalIPadAlphabetRail && showsAlphabet)
            #endif
        }
    }

    private func authorizesMovieCard(_ selection: TitleCardSelection) -> Bool {
        searchScope == selection.scope && activeSearch == selection.search &&
            visibleItems.contains { $0.id == selection.itemID && $0.type == "Movie" }
    }

    private func authorizesMovieActivityCard(_ selection: TitleCardSelection,
                                             grouping: LibraryBrowsingPreferences.Grouping) -> Bool {
        guard library?.collectionType?.lowercased() == "movies", folderMode?.folderView != true,
              accounts?.kidsMode.isEnabled != true, activeGrouping == grouping else { return false }
        #if os(iOS)
        return authorizesPhoneMovieCard(selection)
        #elseif os(tvOS)
        return authorizesTVMovieOccurrence(selection, grouping: grouping)
        #endif
    }

    #if os(tvOS)
    private func authorizesTVMovieOccurrence(_ selection: TitleCardSelection,
                                             grouping: LibraryBrowsingPreferences.Grouping) -> Bool {
        guard authorizesMovieCard(selection), activeGrouping == grouping else { return false }
        guard let groupID = selection.groupID else { return true }
        return LibraryTitleGroup.sections(for: visibleItems, grouping: grouping).contains { group in
            group.id == groupID && group.items.contains { $0.id == selection.itemID }
        }
    }

    private func authorizesTVMoviePlaylist(_ selection: MoviePlaylistSelection) -> Bool {
        moviePlaylist?.card == selection.card && kidsModePolicy.allows(.editLibrary)
            && authorizesTVMovieOccurrence(selection.card, grouping: selection.grouping)
    }
    #endif

    private var movieActivityActionInProgress: Bool {
        let handlingAction = cardPlaybackTask != nil || cardMutationTask != nil || moviePlaylist != nil
        #if os(tvOS)
        return tvPlaybackIsPresented || handlingAction
        #else
        return handlingAction
        #endif
    }

    @ViewBuilder private func movieActivityAction(_ movie: MediaItem, selection: TitleCardSelection,
                                                   grouping: LibraryBrowsingPreferences.Grouping) -> some View {
        if let server = catalog.server, server.session == selection.scope.query.session,
           HomeVisibility.hasResumeBookmark(movie),
           HomeVisibility(data: hiddenHomeTitles).showsInContinueWatching(movie, accountID: server.session.accountID) {
            Button("Hide from Continue Watching", systemImage: "eye.slash") {
                guard !movieActivityActionInProgress, authorizesMovieActivityCard(selection, grouping: grouping) else { return }
                cardMutationTask = Task {
                    defer { cardMutationTask = nil }
                    do {
                        let current = try await server.item(selection.itemID)
                        try Task.checkCancellation()
                        guard authorizesMovieActivityCard(selection, grouping: grouping) else { return }
                        guard current.id == selection.itemID, current.seriesID == nil,
                              NativeMediaBarActivation.libraryPlayableMovie(current, policy: kidsModePolicy) != nil else {
                            throw MediaServerError.invalidResponse
                        }
                        guard HomeVisibility.hasResumeBookmark(current) else { return }
                        var visibility = HomeVisibility(data: hiddenHomeTitles)
                        let accountID = server.session.accountID
                        guard visibility.showsInContinueWatching(current, accountID: accountID) else { return }
                        visibility.hide(current, accountID: accountID)
                        hiddenHomeTitles = visibility.data
                    } catch where !Task.isCancelled && authorizesMovieActivityCard(selection, grouping: grouping) {
                        cardMutationError = ("Couldn’t Hide the Title", error.localizedDescription)
                    } catch {}
                }
            }
            .accessibilityIdentifier("catalog.library.hide-resume.\(movie.id)")
            .disabled(movieActivityActionInProgress)
        }
    }

    #if os(tvOS)
    private var returnsToTVAlphabet: Bool {
        canJump && catalog.server?.session.kind == .jellyfin && library?.type == "CollectionFolder"
            && genre == nil && studio == nil && initialFilter == .all
    }

    private func focusTVAlphabet() {
        browseFocus = .alphabet
    }
    #endif

    private var seriesCardScope: LibraryBrowseTextQuery.Scope? {
        #if os(iOS)
        guard UIDevice.current.userInterfaceIdiom == .phone else { return nil }
        #endif
        guard library?.collectionType?.lowercased() == "tvshows", folderMode?.folderView != true,
              accounts?.kidsMode.isEnabled != true else { return nil }
        return searchScope
    }

    private func authorizesSeriesCard(_ selection: TitleCardSelection, grouping: LibraryBrowsingPreferences.Grouping) -> Bool {
        guard seriesCardScope == selection.scope, activeSearch == selection.search, activeGrouping == grouping,
              let item = visibleItems.first(where: { $0.id == selection.itemID && $0.type == "Series" }),
              NativeMediaBarActivation.searchPlayableTVTitle(item, policy: kidsModePolicy) != nil else { return false }
        #if os(iOS)
        if !showsGroupedResults { return selection.groupID == nil }
        let categories = LibraryTitleGroup.sections(for: visibleItems, grouping: grouping)
        let current = categories.first { $0.id == selectedLibraryCategory } ?? categories.first
        return current?.id == selection.groupID && current?.items.contains { $0.id == selection.itemID } == true
        #elseif os(tvOS)
        guard let groupID = selection.groupID else { return true }
        return LibraryTitleGroup.sections(for: visibleItems, grouping: grouping).contains { group in
            group.id == groupID && group.items.contains { $0.id == selection.itemID }
        }
        #endif
    }

    private func authorizesSeriesPlaylist(_ selection: SeriesPlaylistSelection) -> Bool {
        seriesPlaylist?.id == selection.id && kidsModePolicy.allows(.editLibrary)
            && authorizesSeriesCard(selection.card, grouping: selection.grouping)
    }

    @ViewBuilder private func seriesPlaylistPicker(_ selection: SeriesPlaylistSelection) -> some View {
        if let server = catalog.server, authorizesSeriesPlaylist(selection) {
            AddToLibraryListView(client: LibraryListsClient(server: server), kind: .playlist, item: selection.series,
                                 privatePlaylistIsCurrent: { authorizesSeriesPlaylist(selection) },
                                 allowsPrivatePlaylistCreation: true,
                                 addsSeriesToPrivatePlaylist: true)
        }
    }

    #if os(tvOS)
    private func restoreSeriesPlaylistFocus() {
        guard let selection = seriesPlaylistReturn else { return }
        seriesPlaylistReturn = nil
        guard authorizesSeriesCard(selection.card, grouping: selection.grouping) else { return }
        browseFocus = nil
        Task {
            await Task.yield()
            guard seriesPlaylist == nil, authorizesSeriesCard(selection.card, grouping: selection.grouping) else { return }
            browseFocus = selection.card.focus
        }
    }
    #endif

    private var seriesActionInProgress: Bool {
        let handlingAction = cardPlaybackTask != nil || cardMutationTask != nil || seriesPlaylist != nil
        #if os(tvOS)
        return tvPlaybackIsPresented || handlingAction
        #else
        return handlingAction
        #endif
    }

    @ViewBuilder private func seriesContextActions(_ series: MediaItem, selection: TitleCardSelection,
                                                    grouping: LibraryBrowsingPreferences.Grouping) -> some View {
        let disabled = seriesActionInProgress
        let favorite = series.userData?.isFavorite == true
        let identifier = "catalog.library.series."
        if let catalogPlayLibrarySeries, let viewer = selection.scope.query.session {
            let isResume = resumePlayback && NativeSearchSections.Match.hasTVTitlePlaybackProgress(for: series)
            Button(isResume ? "Resume" : "Play", systemImage: "play.fill") {
                guard !seriesActionInProgress else { return }
                let intent = NativeMediaBarActivation.Intent(item: series, accountID: viewer.accountID, source: .searchTVTitle) {
                    authorizesSeriesCard(selection, grouping: grouping)
                }
                guard intent.eligible(policy: kidsModePolicy) else { return }
                #if os(tvOS)
                seriesPlaybackReturn = (selection, grouping)
                #endif
                cardPlaybackTask = Task {
                    defer { cardPlaybackTask = nil }
                    #if os(tvOS)
                    if !(await catalogPlayLibrarySeries(intent)) { seriesPlaybackReturn = nil }
                    #else
                    _ = await catalogPlayLibrarySeries(intent)
                    #endif
                }
            }
            .accessibilityIdentifier(identifier + "play." + series.id)
            .disabled(disabled)
        }
        if kidsModePolicy.allows(.markWatched), let watched = series.userData?.played,
           let total = series.recursiveItemCount, total > 0,
           let unwatched = series.userData?.unplayedItemCount, (0...total).contains(unwatched) {
            Button(watched ? "Mark Unwatched" : "Mark Watched", systemImage: watched ? "eye.slash" : "eye") {
                updateSeriesCard(.watched(!watched), selection: selection, grouping: grouping)
            }
            .accessibilityIdentifier(identifier + "watched." + series.id)
            .disabled(disabled)
        }
        Button(favorite ? "Remove from Favorites" : "Add to Favorites", systemImage: favorite ? "heart.fill" : "heart") {
            updateSeriesCard(.favorite(!favorite), selection: selection, grouping: grouping)
        }
        .accessibilityIdentifier(identifier + "favorite." + series.id)
        .disabled(disabled)
        if kidsModePolicy.allows(.editLibrary) {
            Button("Add to Playlist", systemImage: "music.note.list") {
                guard !seriesActionInProgress, authorizesSeriesCard(selection, grouping: grouping) else { return }
                let playlist = SeriesPlaylistSelection(series: series, card: selection, grouping: grouping)
                #if os(tvOS)
                seriesPlaylistReturn = playlist
                #endif
                seriesPlaylist = playlist
            }
            .accessibilityIdentifier(identifier + "playlist." + series.id)
            .disabled(disabled)
        }
    }

    private func updateSeriesCard(_ mutation: TitleCardMutation, selection: TitleCardSelection,
                                  grouping: LibraryBrowsingPreferences.Grouping) {
        func isCurrent() -> Bool { authorizesSeriesCard(selection, grouping: grouping) }
        guard !seriesActionInProgress, isCurrent() else { return }
        cardMutationTask = Task {
            defer { cardMutationTask = nil }
            do {
                switch mutation {
                case .watched(let watched):
                    try await catalog.updateJellyfinSeriesWatched(itemID: selection.itemID, enabled: watched, isCurrent: isCurrent)
                case .favorite(let favorite):
                    try await catalog.updateJellyfinFavorite(itemID: selection.itemID, type: "Series", enabled: favorite, isCurrent: isCurrent)
                }
                guard !Task.isCancelled, isCurrent(), mutation.removesTitle(from: selection.scope.query.filters) else { return }
                #if os(tvOS)
                removeTitleFromFilteredResults(selection, groupingAtSelection: grouping)
                #elseif os(iOS)
                removePhoneTitleFromFilteredResults(selection)
                #endif
            } catch where !Task.isCancelled && isCurrent() {
                cardMutationError = (mutation.errorTitle, error.localizedDescription)
            } catch {}
        }
    }

    #if os(tvOS)
    private func startMoviePlayback(_ item: MediaItem, scope: LibraryBrowseTextQuery.Scope, groupID: String?) {
        guard let catalogPlayLibraryMovie, let session = scope.query.session,
              !tvPlaybackIsPresented, cardPlaybackTask == nil else { return }
        let selection = TitleCardSelection(itemID: item.id, scope: scope, search: activeSearch, groupID: groupID)
        let intent = NativeMediaBarActivation.Intent(item: item, accountID: session.accountID, source: .libraryMovie) {
            authorizesMovieCard(selection)
        }
        guard intent.eligible(policy: kidsModePolicy) else { return }
        moviePlaybackReturn = selection
        cardPlaybackTask = Task {
            if !(await catalogPlayLibraryMovie(intent)) { moviePlaybackReturn = nil }
            cardPlaybackTask = nil
        }
    }
    private func selectMoviePlaylist(for item: MediaItem, scope: LibraryBrowseTextQuery.Scope, groupID: String?) {
        let selection = TitleCardSelection(itemID: item.id, scope: scope, search: activeSearch, groupID: groupID)
        guard authorizesMovieCard(selection), kidsModePolicy.allows(.editLibrary),
              moviePlaylist == nil, cardMutationTask == nil, !tvPlaybackIsPresented else { return }
        let playlist = MoviePlaylistSelection(movie: item, card: selection, grouping: activeGrouping)
        moviePlaylistReturn = playlist
        moviePlaylist = playlist
    }

    private func restoreMoviePlaylistFocus() {
        guard let selection = moviePlaylistReturn else { return }
        moviePlaylistReturn = nil
        guard authorizesTVMovieOccurrence(selection.card, grouping: selection.grouping) else { return }
        browseFocus = nil
        Task {
            await Task.yield()
            guard moviePlaylist == nil, authorizesTVMovieOccurrence(selection.card, grouping: selection.grouping) else { return }
            browseFocus = selection.card.focus
        }
    }

    private func updateMovieCard(_ mutation: TitleCardMutation, item: MediaItem, scope: LibraryBrowseTextQuery.Scope, groupID: String?) {
        let selection = TitleCardSelection(itemID: item.id, scope: scope, search: activeSearch, groupID: groupID)
        guard authorizesMovieCard(selection), cardMutationTask == nil else { return }
        let groupingAtSelection = activeGrouping
        cardMutationTask = Task {
            defer { cardMutationTask = nil }
            do {
                let exact = try await catalog.details(for: item)
                try Task.checkCancellation()
                guard authorizesMovieCard(selection),
                      NativeMediaBarActivation.libraryPlayableMovie(exact, policy: kidsModePolicy) != nil else { return }
                switch mutation {
                case .watched(let watched):
                    try await catalog.updatePlayed(for: item, enabled: watched)
                case .favorite(let favorite):
                    try await catalog.updateFavorite(for: item, enabled: favorite)
                }
                guard !Task.isCancelled, authorizesMovieCard(selection) else { return }
                if mutation.removesTitle(from: selection.scope.query.filters) {
                    removeTitleFromFilteredResults(selection, groupingAtSelection: groupingAtSelection)
                }
            } catch where !Task.isCancelled && authorizesMovieCard(selection) {
                cardMutationError = (mutation.errorTitle, error.localizedDescription)
            } catch {}
        }
    }

    private func removeTitleFromFilteredResults(_ selection: TitleCardSelection,
                                                groupingAtSelection: LibraryBrowsingPreferences.Grouping) {
        guard visibleItems.contains(where: { $0.id == selection.itemID }) else { return }
        let returnsFocus = browseFocus == selection.focus || (!showsGroupedResults && browseFocus == nil)
        let replacement = returnsFocus && groupingAtSelection == activeGrouping ? titleFocusAfterRemoval(selection) : nil
        cancelBrowseWork()
        items.removeAll { $0.id == selection.itemID }
        // Every following server result shifts one position when the title leaves this filter.
        nextOffset = max(0, nextOffset - 1)
        if let replacement { browseFocus = replacement }
    }

    private func titleFocusAfterRemoval(_ selection: TitleCardSelection) -> BrowseFocus? {
        func nextCard(in cards: [MediaItem]) -> MediaItem? {
            guard let index = cards.firstIndex(where: { $0.id == selection.itemID }) else { return nil }
            let remaining = cards.filter { $0.id != selection.itemID }
            return remaining.indices.contains(index) ? remaining[index] : remaining.last
        }

        let visible = visibleItems
        guard showsGroupedResults else {
            if let next = nextCard(in: visible) { return .title(next.id) }
            return .options
        }
        let rails = LibraryTitleGroup.sections(for: visible, grouping: activeGrouping)
        guard let index = rails.firstIndex(where: { rail in
            (selection.groupID == nil || selection.groupID == rail.id) &&
                rail.items.contains { $0.id == selection.itemID }
        }) else { return nil }
        if let next = nextCard(in: rails[index].items) {
            return .title(next.id, groupID: selection.groupID)
        }

        // A Movie may leave several rails. Skip empty ones and keep the current grouping order.
        func hasSurvivor(_ rail: LibraryTitleGroup<MediaItem>) -> Bool {
            rail.items.contains { $0.id != selection.itemID }
        }
        let adjacent = rails.dropFirst(index + 1).first(where: hasSurvivor) ?? rails.prefix(index).last(where: hasSurvivor)
        guard let adjacent, let next = adjacent.items.first(where: { $0.id != selection.itemID }) else { return .options }
        return .title(next.id, groupID: selection.groupID == nil ? nil : adjacent.id)
    }
    #endif

    #if os(iOS)
    private var phoneMovieActionScope: LibraryBrowseTextQuery.Scope? {
        guard UIDevice.current.userInterfaceIdiom == .phone, library?.collectionType?.lowercased() == "movies",
              accounts?.kidsMode.isEnabled != true, folderMode?.folderView != true else { return nil }
        return searchScope
    }

    private func authorizesPhoneMovieCard(_ selection: TitleCardSelection) -> Bool {
        guard phoneMovieActionScope == selection.scope, authorizesMovieCard(selection) else { return false }
        if !showsGroupedResults { return selection.groupID == nil }
        let categories = LibraryTitleGroup.sections(for: visibleItems, grouping: activeGrouping)
        let category = categories.first { $0.id == selectedLibraryCategory } ?? categories.first
        return category?.id == selection.groupID && category?.items.contains { $0.id == selection.itemID } == true
    }

    private func authorizesPhoneMoviePlaylist(_ selection: MoviePlaylistSelection) -> Bool {
        moviePlaylist?.id == selection.id && kidsModePolicy.allows(.editLibrary) && authorizesPhoneMovieCard(selection.card)
    }

    private var phoneMovieActionInProgress: Bool {
        cardPlaybackTask != nil || cardMutationTask != nil || moviePlaylist != nil
    }

    @ViewBuilder private func phoneMovieContextActions(_ movie: MediaItem, selection: TitleCardSelection) -> some View {
        let watched = movie.userData?.played == true
        let favorite = movie.userData?.isFavorite == true
        let hasProgress = (movie.userData?.positionTicks ?? 0) > 0 && !watched
        let identifier = "catalog.library.movie."
        if let catalogPlayLibraryMovie, let viewer = selection.scope.query.session {
            Button(resumePlayback && hasProgress ? "Resume" : "Play", systemImage: "play.fill") {
                guard !phoneMovieActionInProgress else { return }
                let intent = NativeMediaBarActivation.Intent(item: movie, accountID: viewer.accountID, source: .libraryMovie) {
                    authorizesPhoneMovieCard(selection)
                }
                guard intent.eligible(policy: kidsModePolicy) else { return }
                cardPlaybackTask = Task {
                    defer { cardPlaybackTask = nil }
                    _ = await catalogPlayLibraryMovie(intent)
                }
            }
            .accessibilityIdentifier(identifier + "play." + movie.id)
            .disabled(phoneMovieActionInProgress)
        }
        Button(watched ? "Mark Unwatched" : "Mark Watched", systemImage: watched ? "eye.slash" : "eye") {
            updatePhoneMovieCard(.watched(!watched), selection: selection)
        }
        .accessibilityIdentifier(identifier + "watched." + movie.id)
        .disabled(phoneMovieActionInProgress)
        Button(favorite ? "Remove from Favorites" : "Add to Favorites", systemImage: favorite ? "heart.fill" : "heart") {
            updatePhoneMovieCard(.favorite(!favorite), selection: selection)
        }
        .accessibilityIdentifier(identifier + "favorite." + movie.id)
        .disabled(phoneMovieActionInProgress)
        if kidsModePolicy.allows(.editLibrary) {
            Button("Add to Playlist", systemImage: "music.note.list") {
                guard !phoneMovieActionInProgress, authorizesPhoneMovieCard(selection) else { return }
                moviePlaylist = MoviePlaylistSelection(movie: movie, card: selection, grouping: activeGrouping)
            }
            .accessibilityIdentifier(identifier + "playlist." + movie.id)
            .disabled(phoneMovieActionInProgress)
        }
    }

    private func updatePhoneMovieCard(_ mutation: TitleCardMutation, selection: TitleCardSelection) {
        func isCurrent() -> Bool { authorizesPhoneMovieCard(selection) }
        guard !phoneMovieActionInProgress, isCurrent() else { return }
        cardMutationTask = Task {
            defer { cardMutationTask = nil }
            do {
                switch mutation {
                case .watched(let watched):
                    try await catalog.updateJellyfinMovieWatched(itemID: selection.itemID, enabled: watched, isCurrent: isCurrent)
                case .favorite(let favorite):
                    try await catalog.updateJellyfinFavorite(itemID: selection.itemID, type: "Movie", enabled: favorite, isCurrent: isCurrent)
                }
                guard !Task.isCancelled, isCurrent(), mutation.removesTitle(from: selection.scope.query.filters) else { return }
                removePhoneTitleFromFilteredResults(selection)
            } catch where !Task.isCancelled && isCurrent() {
                cardMutationError = (mutation.errorTitle, error.localizedDescription)
            } catch {}
        }
    }

    private func removePhoneTitleFromFilteredResults(_ selection: TitleCardSelection) {
        cancelBrowseWork()
        items.removeAll { $0.id == selection.itemID }
        // Every following result shifts one server position when the title leaves the current filter.
        nextOffset = max(0, nextOffset - 1)
    }
    #endif

    @ViewBuilder private func browseTile<Content: View>(_ item: MediaItem, groupID: String? = nil,
                                           @ViewBuilder content: (Bool) -> Content) -> some View {
        #if os(tvOS)
        let scope = searchScope
        let movie = library?.collectionType?.lowercased() == "movies" && scope != nil
            ? NativeMediaBarActivation.libraryPlayableMovie(catalog.resolved(item), policy: kidsModePolicy)
            : nil
        let seriesScope = seriesCardScope
        let series = item.type == "Series" && seriesScope != nil
            ? NativeMediaBarActivation.searchPlayableTVTitle(catalog.resolved(item), policy: kidsModePolicy) : nil
        let watched = (movie ?? series)?.userData?.played == true
        let favorite = (movie ?? series)?.userData?.isFavorite == true
        let watchedStatus = Text("Watched")
        let favoriteStatus = Text("Favorite")
        let status = switch (watched, favorite) {
        case (true, true): Text("\(watchedStatus), \(favoriteStatus)")
        case (true, false): watchedStatus
        case (false, true): favoriteStatus
        case (false, false): Text("")
        }
        return content(favorite)
            .overlay(alignment: .topLeading) {
                if watched {
                    Image(systemName: "checkmark")
                        .font(.caption.weight(.semibold))
                        .padding(7)
                        .foregroundStyle(.white)
                        .background(.ultraThinMaterial, in: .circle)
                        .padding(6)
                        .accessibilityHidden(true)
                        .allowsHitTesting(false)
                }
            }
            .accessibilityValue(status)
            .focused($browseFocus, equals: .title(item.id, groupID: groupID))
            .onExitCommand(perform: returnsToTVAlphabet ? focusTVAlphabet : nil)
            .contextMenu {
                if let scope, let movie {
                    if catalogPlayLibraryMovie != nil {
                        let hasBookmark = (movie.userData?.positionTicks ?? 0) > 0 && !watched
                        let title: LocalizedStringKey = hasBookmark ? "Resume" : "Play"
                        Button(title, systemImage: "play.fill") { startMoviePlayback(movie, scope: scope, groupID: groupID) }
                            .accessibilityIdentifier("catalog.library.play")
                    }
                    let selection = TitleCardSelection(itemID: movie.id, scope: scope, search: activeSearch, groupID: groupID)
                    movieActivityAction(movie, selection: selection, grouping: activeGrouping)
                    let watchTitle = watched
                        ? LocalizedStringKey("Mark Unwatched") : LocalizedStringKey("Mark Watched")
                    Button(watchTitle, systemImage: watched ? "eye.slash" : "eye") {
                        updateMovieCard(.watched(!watched), item: movie, scope: scope, groupID: groupID)
                    }
                    .disabled(cardMutationTask != nil)
                    let favoriteTitle = favorite
                        ? LocalizedStringKey("Remove from Favorites") : LocalizedStringKey("Add to Favorites")
                    Button(favoriteTitle, systemImage: favorite ? "heart.fill" : "heart") {
                        updateMovieCard(.favorite(!favorite), item: movie, scope: scope, groupID: groupID)
                    }
                    .disabled(cardMutationTask != nil)
                    if kidsModePolicy.allows(.editLibrary) {
                        Button("Add to Playlist", systemImage: "music.note.list") {
                            selectMoviePlaylist(for: movie, scope: scope, groupID: groupID)
                        }
                        .disabled(cardMutationTask != nil)
                    }
                } else if let series, let seriesScope {
                    let selection = TitleCardSelection(itemID: series.id, scope: seriesScope, search: activeSearch, groupID: groupID)
                    seriesContextActions(series, selection: selection, grouping: activeGrouping)
                }
            }
            .id(groupID.map { "catalog.library.\($0).item.\(item.id)" } ?? item.id)
        #elseif os(iOS)
        let identifier = groupID.map { "catalog.library.\($0).item.\(item.id)" } ?? item.id
        if let scope = phoneMovieActionScope,
           let movie = NativeMediaBarActivation.libraryPlayableMovie(catalog.resolved(item), policy: kidsModePolicy) {
            let selection = TitleCardSelection(itemID: movie.id, scope: scope, search: activeSearch, groupID: groupID)
            content(movie.userData?.isFavorite == true)
                .contextMenu {
                    phoneMovieContextActions(movie, selection: selection)
                    movieActivityAction(movie, selection: selection, grouping: activeGrouping)
                }
                .id(identifier)
        } else if let scope = seriesCardScope, item.type == "Series",
                  let series = NativeMediaBarActivation.searchPlayableTVTitle(catalog.resolved(item), policy: kidsModePolicy) {
            let selection = TitleCardSelection(itemID: series.id, scope: scope, search: activeSearch, groupID: groupID)
            content(series.userData?.isFavorite == true)
                .contextMenu { seriesContextActions(series, selection: selection, grouping: activeGrouping) }
                .id(identifier)
        } else {
            content(false).id(identifier)
        }
        #endif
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
            updateOptions { $0[keyPath: keyPath] = new }
        })
    }

    private func updateOptions(_ change: (inout LibraryBrowsingPreferences.Options) -> Void) {
        var updated = options
        change(&updated)
        var records = LibraryBrowsingPreferences(data: browsingData)
        records.save(updated, scope: preferenceScope)
        browsingData = records.data
    }

    private func cancelBrowseWork() {
        queryTask?.cancel()
        groupedPageRequest = nil
        jumpRequestID = nil
        scrollTarget = nil
        loading = false
        loadingSearchPage = false
        refreshingFirstPage = false
    }

    private func loadFirstPage() {
        cancelBrowseWork()
        let current = query
        refreshingFirstPage = true
        queryTask = Task {
            defer { if !Task.isCancelled { refreshingFirstPage = false } }
            _ = await loadPage(offset: 0, query: current)
        }
    }

    private func loadMore(search: LibraryBrowseTextQuery? = nil) {
        guard loadedQuery == query, !loading, !loadingSearchPage, jumpRequestID == nil else { return }
        guard groupedPageRequest == nil else { return }
        let current = query
        let offset = nextOffset
        loadingSearchPage = search != nil
        queryTask = Task {
            defer { if !Task.isCancelled { loadingSearchPage = false } }
            _ = await loadPage(offset: offset, query: current, search: search)
        }
    }

    private func fillSearch(_ search: LibraryBrowseTextQuery?) async {
        guard let search else { return }
        do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
        while !Task.isCancelled, pendingSearch == search {
            let offset = nextOffset
            loadMore(search: search)
            await queryTask?.value
            if nextOffset <= offset { return }
        }
    }

    private func fillGroupedResults(_ scope: LibraryBrowseTextQuery.Scope?) async {
        guard let scope, scope == groupedFillScope, !loading, !Task.isCancelled else { return }
        let request = UUID()
        groupedPageRequest = request
        defer {
            if groupedPageRequest == request {
                groupedPageRequest = nil
                loading = false
            }
        }
        func isCurrent() -> Bool {
            !Task.isCancelled && groupedPageRequest == request && showsGroupedResults
                && groupedBrowsingScope == scope && activeSearch == nil
        }
        while isCurrent(), canLoadMore {
            let offset = nextOffset
            let count = items.count
            guard await loadPage(offset: offset, query: scope.query, whileCurrent: isCurrent),
                  nextOffset > offset, scope.query.sort == .random || items.count > count else { return }
        }
    }

    private func jump(_ letter: String) {
        guard canJump else { return }
        cancelBrowseWork()
        let current = query
        let requestID = UUID()
        jumpRequestID = requestID
        queryTask = Task {
            defer {
                if jumpRequestID == requestID { jumpRequestID = nil }
            }
            let itemID = await LibraryAlphabet.find(letter, items: { visibleItems }, loadNextPage: {
                guard canLoadMore else { return false }
                return await loadPage(offset: nextOffset, query: current)
            }, isCurrent: {
                jumpRequestID == requestID && current == query && showsAlphabet
            })
            if let itemID { scrollTarget = ScrollTarget(requestID: requestID, itemID: itemID, query: current) }
        }
    }

    @discardableResult
    private func loadPage(offset: Int, query: Query, search: LibraryBrowseTextQuery? = nil,
                          whileCurrent: () -> Bool = { true }) async -> Bool {
        guard !Task.isCancelled, query == self.query, library.map(kidsModePolicy.allows) ?? true,
              studio == nil || !kidsModePolicy.enabled, search?.canApplyPage(to: activeSearch) ?? true,
              whileCurrent() else { return false }
        loading = true
        error = nil
        defer { if !Task.isCancelled { loading = false } }
        do {
            let favorite: (page: MediaPage, limit: Int)?
            #if os(tvOS)
            if let scope = query.favoriteScope, scope.type.mediaType != nil {
                guard scope == tvFavoriteScope, let server = catalog.server, server.session == scope.viewer else { return false }
                let page = try await server.favoriteTitlePage(type: scope.type, offset: offset, sort: query.sort,
                                                              filters: query.filters)
                favorite = (page, TVFavoriteLibraryType.pageSize)
            } else {
                favorite = nil
            }
            #else
            favorite = nil
            #endif
            let directories: [MediaItem]
            let result: MediaPage
            if let favorite {
                directories = []
                result = favorite.page
            } else if let mode = query.folderMode {
                guard query.folderProfileRevision != nil, let server = catalog.server, let id = query.libraryID else { return false }
                let includesSeriesProgress = seriesCardScope?.query == query
                (directories, result) = try await JellyfinFolderBrowse(server: server).page(
                    folderID: id, offset: offset, library: .init(mode: mode, sort: query.sort, filters: query.filters,
                                                                includesSeriesProgress: includesSeriesProgress))
            } else {
                directories = []
                result = try await catalog.browse(parent: library, offset: offset, sort: query.sort,
                                                  filter: .all, genre: query.genre, genreScope: query.genreScope,
                                                  browseFilters: query.filters, studioName: query.studioName,
                                                  includesGenreGroupingMetadata: query.genreGroupingProfileRevision != nil,
                                                  collapsesGenreCollections: query.collapsesGenreCollections)
            }
            try Task.checkCancellation()
            guard query == self.query, search?.canApplyPage(to: activeSearch) ?? true, whileCurrent() else { return false }
            let contents = JellyfinFolderBrowse.Contents(items: items)
                .applying(directories: directories, media: result, offset: offset, pageSize: favorite?.limit ?? MediaServer.pageSize)
            items = contents.items
            loadedQuery = query
            nextOffset = contents.nextOffset
            canLoadMore = contents.hasMore
            return true
        } catch where Task.isCancelled {
        } catch {
            if query == self.query, search?.canApplyPage(to: activeSearch) ?? true, whileCurrent() {
                self.error = error.localizedDescription
            }
        }
        return false
    }

}

struct LibraryGroupByMenu: View {
    @Binding var grouping: LibraryBrowsingPreferences.Grouping

    var body: some View {
        Menu {
            Picker("Group By", selection: $grouping) {
                Text("None").tag(LibraryBrowsingPreferences.Grouping.none)
                Text("Genres").tag(LibraryBrowsingPreferences.Grouping.genres)
                Text("Decade (Year)").tag(LibraryBrowsingPreferences.Grouping.decade)
                Text("Parental Rating").tag(LibraryBrowsingPreferences.Grouping.parentalRating)
                Text("Studio").tag(LibraryBrowsingPreferences.Grouping.studio)
            }
            .pickerStyle(.inline)
        } label: {
            Label("Group By", systemImage: "rectangle.3.group")
        }
        .accessibilityIdentifier("catalog.library.group")
    }
}

#if os(iOS)
struct LibraryGroupedCategoryMenu<Entry>: View {
    let current: LibraryTitleGroup<Entry>
    let groups: [LibraryTitleGroup<Entry>]
    @Binding var selection: String?

    var body: some View {
        Menu {
            Picker("Category", selection: Binding(get: { current.id }, set: { selection = $0 })) {
                ForEach(groups) { group in Text(group.title).tag(group.id) }
            }
            .pickerStyle(.inline)
        } label: {
            Label(current.title, systemImage: "chevron.down")
        }
        .accessibilityLabel(current.title)
        .accessibilityIdentifier("catalog.library.category")
        .padding(.horizontal, CatalogLayout.inset)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.bar)
    }
}
#endif

struct LibraryBrowseTextQuery: Equatable {
    struct Scope: Equatable {
        let query: LibraryItemsView.Query
        let profileRevision: UUID
    }

    let scope: Scope
    private let term: String

    init?(text: String, scope: Scope) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        self.scope = scope
        term = Self.fold(trimmed)
    }

    func canApplyPage(to current: Self?) -> Bool {
        scope == current?.scope
    }

    func matches(_ item: MediaItem) -> Bool {
        Self.fold(item.name).contains(term) || (item.sortName.map { Self.fold($0).contains(term) } ?? false)
    }

    private static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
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

private enum LocalGenreLibraryRoute: Hashable {
    case genres
    case titles(GenreCategory)
}

struct GenreLibraryFilterView: View {
    let catalog: CatalogModel
    let accounts: Accounts
    let genre: GenreCategory
    let open: (MediaItem) -> Void

    @Environment(\.kidsModePolicy) private var kidsModePolicy
    @State private var selectedLibraryID: String?

    static func isAvailable(catalog: CatalogModel, accounts: Accounts, policy: KidsModePolicy) -> Bool {
        #if os(iOS)
        guard UIDevice.current.userInterfaceIdiom == .phone else { return false }
        #endif
        guard let session = catalog.server?.session else { return false }
        return session.kind == .jellyfin && accounts.active == session && !policy.enabled
    }

    private var libraries: [MediaItem] {
        catalog.libraries.filter {
            $0.type == "CollectionFolder" && !$0.id.isEmpty &&
                ($0.collectionType == "movies" || $0.collectionType == "tvshows")
        }
    }

    var body: some View {
        let available = Self.isAvailable(catalog: catalog, accounts: accounts, policy: kidsModePolicy)
        let library = libraries.first { $0.id == selectedLibraryID }
        let menu = available && (!libraries.isEmpty || selectedLibraryID != nil)
            ? GenreLibraryScopeMenu(libraries: libraries, library: library, selection: $selectedLibraryID)
            : nil
        Group {
            if available && (selectedLibraryID == nil || library != nil) {
                LibraryItemsView(catalog: catalog, library: library, open: open, genre: genre,
                                 genreScope: library.flatMap { GenreScope.library($0.collectionType) } ?? .moviesAndShows,
                                 usesTypedGenreGrouping: library != nil, genreLibraryScopeMenu: menu)
                    .id(selectedLibraryID)
            } else {
                ContentUnavailableView("Libraries Unavailable", systemImage: "rectangle.stack")
                    .navigationTitle(genre.name)
                    #if os(tvOS)
                    .safeAreaInset(edge: .top) {
                        if let menu {
                            menu.frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, CatalogLayout.inset)
                        }
                    }
                    #endif
            }
        }
        #if os(iOS)
        .toolbar {
            if let menu {
                ToolbarItem { menu }
            }
        }
        #endif
    }
}

struct GenreLibraryScopeMenu: View {
    let libraries: [MediaItem]
    let library: MediaItem?
    @Binding var selection: String?

    var body: some View {
        Menu {
            Picker("Library", selection: $selection) {
                Text("All Libraries").tag(nil as String?)
                ForEach(libraries) { library in
                    Text(library.name).tag(Optional(library.id))
                }
            }
            .pickerStyle(.inline)
        } label: {
            Label(library?.name ?? String(localized: "All Libraries"), systemImage: "rectangle.stack")
        }
        .accessibilityIdentifier("catalog.genre.library-filter")
    }
}

private struct LibraryGenresView: View {
    let catalog: CatalogModel
    let library: MediaItem?
    let initialScope: GenreScope
    let open: (MediaItem) -> Void
    var usesTypedRoutes = false
    var offersLibraryFilter = false

    @State private var selection: GenreScope?
    @State private var genres: [GenreCategory]?
    @State private var error: String?
    @State private var retry = 0

    private var scope: GenreScope { selection ?? initialScope }

    private struct Query: Equatable {
        let scope: GenreScope
        let retry: Int
    }

    @ViewBuilder
    private func genreLink(_ genre: GenreCategory) -> some View {
        let label = LabeledContent(genre.name, value: genre.count.map { $0.formatted() } ?? "")
        if offersLibraryFilter {
            NavigationLink(value: LocalGenreLibraryRoute.titles(genre)) { label }
        } else if usesTypedRoutes {
            NavigationLink(value: TypedLibraryGenreRoute.titles(genre)) { label }
        } else {
            NavigationLink {
                LibraryItemsView(catalog: catalog, library: library, open: open, genre: genre, genreScope: scope)
            } label: {
                label
            }
        }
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
                        genreLink(genre)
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
