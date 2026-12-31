import Foundation
import Observation

@MainActor @Observable
final class CatalogModel {
    struct Shelf: Identifiable {
        let title: String
        let items: [MediaItem]
        var wide = false
        var stableID: String?
        var id: String { stableID ?? title }
    }

    let server: MediaServer?
    let externalChartLibraryIndex = ExternalChartLibraryIndex()
    private(set) var libraries: [MediaItem] = []
    private(set) var featuredTitles: [MediaItem] = []
    var featured: MediaItem? { featuredTitles.first }
    private(set) var shelves: [Shelf] = []
    private(set) var homeResumePage: MediaPage?
    private(set) var homeNextUpPage: MediaPage?
    private(set) var homeNextUpCutoff: Date?
    var homeNextUp: [MediaItem] { homeNextUpPage?.items ?? [] }
    private(set) var homeError: String?
    private(set) var libraryError: String?
    private(set) var loadingHome = false
    private(set) var homeRevision = 0
    @ObservationIgnored private(set) var homeResumeRevision = 0
    @ObservationIgnored var homeAvailability = HomeAvailabilityRecovery()
    private(set) var loadingLibraries = false
    private var loadedHome = false
    private var homeNextUpWindow = HomeNextUpWindow.unlimited
    private(set) var homeNextUpWindowRevision = 0
    private var refreshHomeAfterLoad = false
    private var loadedLibraries = false
    private var libraryNavigationRevision = 0
    private struct ProgressOverride {
        var positionTicks: Int64
        var played: Bool?
        var seriesCounts: (total: Int, unwatched: Int)? = nil
    }

    private var favorites: [String: Bool] = [:]
    private var playback: [String: ProgressOverride] = [:]
    private var ratingChanges: [String: TitlePersonalRating] = [:]
    private var embyRatings: [String: TitlePersonalRating]?

    var isDemo: Bool { server == nil }

    init(session: ServerSession) {
        server = MediaServer(session: session)
        if HomeNextUpWindow.supports(session.kind) {
            let layout = HomeLayout(data: UserDefaults.standard.data(forKey: HomeLayout.storageKey) ?? Data())
            homeNextUpWindow = layout.nextUpWindow(accountID: session.accountID)
        }
    }

    private init() {
        server = nil
        libraries = Self.demoLibraries
        featuredTitles = [Self.demoMovie, Self.demoSeries, Self.demoFilm]
        shelves = [
            Shelf(title: "Continue Watching", items: [Self.demoEpisode], wide: true, stableID: HomeLayout.resume),
            Shelf(title: "Recently Added", items: [Self.demoMovie, Self.demoSeries, Self.demoFilm], stableID: HomeLayout.latest),
            Shelf(title: "New Music", items: [Self.demoAlbum], stableID: HomeLayout.latestInLibrary("music"))
        ]
        loadedHome = true
        loadedLibraries = true
    }

    static func demo() -> CatalogModel { CatalogModel() }

    func loadLibraries(force: Bool = false, configuration: MediaServer.LatestConfiguration? = nil,
                       whileCurrent: () -> Bool = { true }) async {
        guard let server, whileCurrent(), !loadingLibraries, !loadedLibraries || force else { return }
        let revision = libraryNavigationRevision
        loadingLibraries = true
        libraryError = nil
        defer { loadingLibraries = false }
        do {
            let updated = try await server.navigationLibraries(configuration: configuration)
            guard !Task.isCancelled, whileCurrent(), revision == libraryNavigationRevision else { return }
            libraries = updated
            loadedLibraries = true
        } catch is CancellationError {
        } catch {
            if !Task.isCancelled, whileCurrent(), revision == libraryNavigationRevision {
                libraryError = error.localizedDescription
            }
        }
    }

    func applyLibraryNavigation(_ snapshot: LibraryNavigationSettingsClient.Snapshot, owner: ServerSession) {
        guard server?.session == owner else { return }
        libraryNavigationRevision += 1
        libraries = LibraryNavigationSettingsClient.arranged(snapshot.libraries, configuration: snapshot.configuration,
                                                            includeHidden: false)
        loadedLibraries = true
        libraryError = nil
    }

    func updateHomeNextUpWindow(_ window: HomeNextUpWindow) async {
        guard let server, HomeNextUpWindow.supports(server.session.kind), homeNextUpWindow != window else { return }
        homeNextUpWindow = window
        homeNextUpWindowRevision += 1
        homeNextUpPage = nil
        homeNextUpCutoff = nil
        shelves.removeAll { $0.id == HomeLayout.nextUp }
        await loadHome(force: true)
    }

    func loadHome(force: Bool = false, whileCurrent: @escaping () -> Bool = { true }) async {
        guard let server, whileCurrent(), !loadedHome || force else { return }
        if loadingHome {
            if force { refreshHomeAfterLoad = true }
            return
        }
        loadingHome = true
        homeError = nil
        let windowRevision = homeNextUpWindowRevision
        let cutoff = homeNextUpWindow.cutoff(at: .now)
        defer {
            loadingHome = false
            if refreshHomeAfterLoad {
                refreshHomeAfterLoad = false
                if !Task.isCancelled && whileCurrent() {
                    Task { await loadHome(force: true, whileCurrent: whileCurrent) }
                }
            }
        }
        async let resume = loadHomeResume(server)
        async let nextUp = loadHomeNextUp(server, cutoff: cutoff)
        async let latest = optionalPage(server, .latest(parentID: nil))
        async let latestConfiguration = try? server.latestConfiguration()
        let configuration = await latestConfiguration
        await loadLibraries(force: force, configuration: configuration, whileCurrent: whileCurrent)
        let (resumeRead, nextUpRead, recentlyAdded) = await (resume, nextUp, latest)
        guard !Task.isCancelled, whileCurrent(), windowRevision == homeNextUpWindowRevision else { return }
        let continuing = resumeRead.page?.items
        let next = nextUpRead.page?.items
        let resumeIDs = Set(continuing?.map(\.id) ?? [])
        let nextItems = next?.filter { !resumeIDs.contains($0.id) } ?? []
        let latestItems = recentlyAdded ?? []
        var updated = [
            Shelf(title: "Continue Watching", items: continuing ?? [], wide: true, stableID: HomeLayout.resume),
            Shelf(title: "Next Up", items: nextItems, wide: true, stableID: HomeLayout.nextUp),
            Shelf(title: "Recently Added", items: latestItems, stableID: HomeLayout.latest)
        ].filter { !$0.items.isEmpty }
        let recentLibraries: [MediaItem]
        if LatestLibraryVisibilityClient.supports(server.session.kind), let configuration,
           let access = try? await server.latestHomeAccess(configuration: configuration) {
            recentLibraries = access.libraries
        } else {
            recentLibraries = libraries
        }
        let includedLibraries = recentLibraries.filter {
            LatestLibraryVisibilityClient.isEligible($0) && configuration?.excludes($0) != true
        }
        let libraryShelves = await withTaskGroup(of: (Int, Shelf)?.self) { group in
            for (position, library) in includedLibraries.prefix(6).enumerated() {
                group.addTask {
                    guard let items = try? await server.page(.latest(parentID: library.id)).items, !items.isEmpty else { return nil }
                    return (position, Shelf(title: "Latest in \(library.name)", items: items,
                                            stableID: HomeLayout.latestInLibrary(library.id)))
                }
            }
            var result: [(Int, Shelf)] = []
            for await entry in group { if let entry { result.append(entry) } }
            return result.sorted { $0.0 < $1.0 }.map(\.1)
        }
        guard !Task.isCancelled, whileCurrent(), windowRevision == homeNextUpWindowRevision else { return }
        updated.append(contentsOf: libraryShelves)
        featuredTitles = FeaturedMediaBarSelection.titles(in: latestItems + libraryShelves.flatMap(\.items))
        homeResumePage = resumeRead.page
        if resumeRead.fresh { homeResumeRevision += 1 }
        homeNextUpPage = nextUpRead.page
        homeNextUpCutoff = nextUpRead.cutoff
        shelves = updated
        homeError = updated.isEmpty && continuing == nil && next == nil && recentlyAdded == nil
            ? (libraryError ?? "Moonfin couldn’t load the server’s home rows.") : nil
        loadedHome = homeError == nil
        homeRevision += 1
    }

    private func loadHomeResume(_ server: MediaServer) async -> (page: MediaPage?, fresh: Bool) {
        do {
            return (try await server.page(.resume(startIndex: nil)), true)
        } catch {
            guard keepsJellyfinHomePage(after: error, from: server),
                  let currentPage = homeResumePage, !currentPage.items.isEmpty else { return (nil, false) }
            return (currentPage, false)
        }
    }

    private func loadHomeNextUp(_ server: MediaServer, cutoff: Date?) async -> (page: MediaPage?, cutoff: Date?) {
        do {
            return (try await server.page(.nextUp(startIndex: nil, cutoff: cutoff)), cutoff)
        } catch {
            guard keepsJellyfinHomePage(after: error, from: server),
                  let currentPage = homeNextUpPage, !currentPage.items.isEmpty else { return (nil, cutoff) }
            return (currentPage, homeNextUpCutoff)
        }
    }

    private func keepsJellyfinHomePage(after error: any Error, from server: MediaServer) -> Bool {
        guard !Task.isCancelled, server.session.kind == .jellyfin else { return false }
        switch error {
        case MediaServerError.http(let status) where status == 408 || status == 429 || (500..<600).contains(status):
            return true
        case let connection as URLError:
            return HomeAvailabilityRecovery.isConnectionLoss(connection.code)
        default:
            return false
        }
    }

    func recommendationShelves(_ options: HomeRecommendationOptions, extendsRail: Bool,
                               honorsLibraryVisibility: Bool = false) async -> [HomeRecommendationShelf] {
        if let server {
            return await HomeRecommendationClient(server: server).rows(
                options, extendsRail: extendsRail, honorsLibraryVisibility: honorsLibraryVisibility
            )
        }
        guard let id = options.rowIDs.first else { return [] }
        return [HomeRecommendationShelf(id: id, anchor: Self.demoMovie, items: [Self.demoFilm])]
    }

    func search(_ term: String) async throws -> [MediaItem] {
        if let server { return try await server.page(.search(term)).items }
        guard let query = CatalogSearchTerm(term) else { return [] }
        switch query {
        case .title(let name):
            return Self.demoItems.filter { $0.name.localizedStandardContains(name) }
        case .studio(let name):
            return Self.demoItems.filter { item in
                item.studios?.contains { $0.name.caseInsensitiveCompare(name) == .orderedSame } == true
            }
        }
    }

    func genres(parent: MediaItem?, scope: GenreScope) async throws -> [GenreCategory] {
        if let server {
            let browser = GenreBrowser(server: server)
            if let parent { return try await browser.genres(parentID: parent.id, scope: scope) }
            return try await browser.allGenres(libraries: libraries)
        }
        let counts = Self.demoItems.filter { scope.itemTypes.split(separator: ",").contains(Substring($0.type)) }
            .flatMap { $0.genres ?? [] }.reduce(into: [String: Int]()) { $0[$1, default: 0] += 1 }
        return counts.keys.sorted().map { GenreCategory(id: $0, name: $0, count: counts[$0]) }
    }

    func browse(parent: MediaItem?, offset: Int, sort: LibrarySort, filter: LibraryFilter,
                genre: GenreCategory? = nil, genreScope: GenreScope? = nil,
                browseFilters: LibraryBrowseFilters? = nil, studioName: String? = nil,
                includesGenreGroupingMetadata: Bool = false, collapsesGenreCollections: Bool = false) async throws -> MediaPage {
        if let server, let studioName {
            return try await StudioBrowser(server: server).items(studio: studioName, offset: offset, sort: sort,
                                                                 filters: browseFilters ?? .init(legacy: filter))
        }
        if let server, let genre, let genreScope {
            return try await GenreBrowser(server: server).items(parentID: parent?.id, genre: genre, scope: genreScope,
                                                               offset: offset, sort: sort, filter: filter, browseFilters: browseFilters,
                                                               includesGroupingMetadata: includesGenreGroupingMetadata,
                                                               collapsesCollections: collapsesGenreCollections)
        }
        if let server {
            return try await server.page(.items(parentID: parent?.id, startIndex: offset, sort: sort, filter: filter,
                                                browseFilters: browseFilters))
        }
        let items: [MediaItem]
        switch (parent?.id, genreScope) {
        case ("music", .songs): items = [Self.demoSong, Self.demoNextSong]
        case ("movies", _): items = [Self.demoMovie, Self.demoFilm]
        case ("shows", _): items = [Self.demoSeries]
        case ("music", _): items = [Self.demoAlbum]
        case (nil, .moviesAndShows): items = Self.demoItems.filter { ["Movie", "Series"].contains($0.type) }
        default: items = Self.demoItems
        }
        let filters = browseFilters ?? .init(legacy: filter)
        let matching = items.map(resolved).filter { item in
            (genre.map { item.genres?.contains($0.name) == true } ?? true) && filters.includes(item)
        }
        let sorted = switch sort {
        case .title, .random, .playCount, .playCountDescending, .dateEpisodeAdded, .dateEpisodeAddedDescending:
            matching.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        case .newest, .released: matching.sorted { ($0.productionYear ?? 0) > ($1.productionYear ?? 0) }
        case .rating: matching.sorted { ($0.communityRating ?? 0) > ($1.communityRating ?? 0) }
        case .lastPlayed, .lastPlayedDescending, .runtime, .runtimeDescending, .criticRating, .criticRatingDescending:
            matching.sorted { LibraryDirectionalSortOrdering.compare($0, $1, sort: sort) == .orderedAscending }
        }
        return MediaPage(items: Array(sorted.dropFirst(offset).prefix(MediaServer.pageSize)), total: sorted.count)
    }

    func details(for item: MediaItem) async throws -> MediaItem {
        guard let server, !(server.session.kind == .plex && item.type == "Person") else { return resolved(item) }
        let detail = try await server.item(item.id)
        if server.session.kind == .jellyfin, detail.id.caseInsensitiveCompare(item.id) != .orderedSame {
            throw MediaServerError.invalidResponse
        }
        return resolved(detail)
    }

    func photos(album: MediaItem?, alongside photo: MediaItem?) async throws -> [MediaItem] {
        guard let server, let parent = album?.id ?? photo?.parentID else { return photo.map { [$0] } ?? [] }
        var offset = 0
        var result: [MediaItem] = []
        var seen = Set<String>()
        while !Task.isCancelled {
            let page = try await server.page(.items(parentID: parent, startIndex: offset, sort: .title, filter: .all))
            let unique = page.items.filter { seen.insert($0.id).inserted }
            guard !unique.isEmpty else { break }
            result.append(contentsOf: unique.filter { $0.type == "Photo" })
            offset += page.items.count
            if offset >= (page.total ?? Int.max) || page.total == nil && page.items.count < MediaServer.pageSize { break }
        }
        try Task.checkCancellation()
        if let photo, !result.contains(where: { $0.id == photo.id }) { result.insert(photo, at: 0) }
        return result
    }

    func children(of item: MediaItem) async throws -> [MediaItem] {
        guard let server else {
            switch item.id {
            case Self.demoSeries.id: return [Self.demoSeason]
            case Self.demoSeason.id: return Self.demoEpisodes
            case Self.demoAlbum.id: return [Self.demoSong, Self.demoNextSong]
            default: return []
            }
        }
        let route: MediaServer.Endpoint
        switch item.type {
        #if os(tvOS)
        case "BoxSet" where server.session.kind == .jellyfin:
            return try await jellyfinCollectionMembers(item.id, server: server)
        #endif
        case "Series": route = .seasons(item.id)
        case "Season" where item.seriesID != nil: return try await episodes(seriesID: item.seriesID ?? "", seasonID: item.id)
        case "Playlist": route = .playlist(item.id)
        case "MusicArtist": route = .artistItems(item.id)
        case "MusicAlbum": route = .albumTracks(item.id)
        case "Person": route = .person(item.id)
        default: route = .items(parentID: item.id, startIndex: 0, sort: .title, filter: .all)
        }
        return try await server.page(route).items
    }

    #if os(tvOS)
    private func pagedCollectionItems(_ fetch: (Int) async throws -> MediaPage) async throws -> [MediaItem] {
        var members: [MediaItem] = []
        var seen = Set<String>()
        var offset = 0
        while true {
            try Task.checkCancellation()
            let page = try await fetch(offset)
            let unique = page.items.filter { seen.insert($0.id).inserted }
            guard !unique.isEmpty else { break }
            members.append(contentsOf: unique)
            offset += page.items.count
            if let total = page.total {
                if offset >= total { break }
            } else if page.items.count < MediaServer.pageSize {
                break
            }
        }
        try Task.checkCancellation()
        return members
    }

    private func jellyfinCollectionMembers(_ id: String, server: MediaServer) async throws -> [MediaItem] {
        let members = try await pagedCollectionItems { offset in
            try await server.page(.items(parentID: id, startIndex: offset, sort: .title, filter: .all))
        }
        return Self.collectionReleaseOrder(members)
    }

    func jellyfinCollectionOffersResume(_ item: MediaItem, policy: KidsModePolicy) async -> Bool {
        guard let server, ContainerPlaybackPlan.Kind(item, serverKind: server.session.kind) == .collection,
              let entries = try? await jellyfinCollectionPlayable(item.id, server: server, policy: policy) else { return false }
        let hasWatched = entries.contains { $0.userData?.played == true }
        return entries.contains {
            $0.userData?.played != true && (hasWatched || ($0.userData?.positionTicks ?? 0) > 0)
        }
    }

    private func jellyfinCollectionPlayable(_ id: String, server: MediaServer, policy: KidsModePolicy) async throws -> [MediaItem] {
        let types = ["Episode", "Movie", "Video", "Audio"]
        let entries = try await jellyfinCollectionItems(id, server: server, itemTypes: types)
        return policy.visibleItems(entries).filter {
            types.contains($0.type) && $0.isPlayable && ($0.type != "Episode" || EpisodeQueuePlanner.isEligible($0))
        }
    }

    private func jellyfinCollectionItems(_ id: String, server: MediaServer, itemTypes: [String] = []) async throws -> [MediaItem] {
        let query = [URLQueryItem(name: "ParentId", value: id),
                     URLQueryItem(name: "Recursive", value: itemTypes.isEmpty ? "false" : "true"),
                     URLQueryItem(name: "EnableTotalRecordCount", value: "true"),
                     URLQueryItem(name: "Fields", value: "Overview,Genres,UserData")]
            + (itemTypes.isEmpty ? [] : [URLQueryItem(name: "IncludeItemTypes", value: itemTypes.joined(separator: ",")),
                                       URLQueryItem(name: "SortBy", value: "PremiereDate,ProductionYear,SortName"),
                                       URLQueryItem(name: "SortOrder", value: "Ascending")])
        return try await pagedCollectionItems { offset in
            try await jellyfinCollectionPage(["Users", server.session.userID, "Items"], query: query, offset: offset, server: server)
        }
    }

    private func jellyfinCollectionPage(_ path: [String], query: [URLQueryItem],
                                        offset: Int, server: MediaServer) async throws -> MediaPage {
        let paging = [URLQueryItem(name: "StartIndex", value: String(offset)),
                      URLQueryItem(name: "Limit", value: String(MediaServer.pageSize))]
        let request = try server.request(path: path, query: query + paging)
        return try JSONDecoder().decode(MediaPage.self, from: await server.send(request))
    }

    typealias JellyfinCollectionPlaylistIndex = (defaultItems: [MediaItem], serverItems: [MediaItem])

    func jellyfinCollectionPlaylistIndex(for item: MediaItem, policy: KidsModePolicy) async throws -> JellyfinCollectionPlaylistIndex {
        guard let server, ContainerPlaybackPlan.Kind(item, serverKind: server.session.kind) == .collection else { return ([], []) }
        return try await jellyfinCollectionPlaybackOrders(item, server: server, policy: policy,
                                                         readsSavedOrder: true, includesServerOrder: true)
    }

    func jellyfinPlaylistRowPlayback(for item: MediaItem, displayed: [MediaItem], index: Int,
                                    policy: KidsModePolicy) async throws -> ContainerPlaybackPlan? {
        guard let server, server.session.kind == .jellyfin, item.type == "Playlist",
              displayed.indices.contains(index) else { return nil }
        let playlist = try await server.item(item.id)
        try Task.checkCancellation()
        guard playlist.type == "Playlist", playlist.id.caseInsensitiveCompare(item.id) == .orderedSame,
              policy.allows(playlist), self.server?.session == server.session else { return nil }
        let page = try await server.page(.playlist(playlist.id))
        try Task.checkCancellation()
        guard self.server?.session == server.session else { return nil }
        let ordered = policy.visibleItems(page.items)
        guard ContainerPlaybackPlanner.matchesPlaylistRows(ordered, displayed: displayed) else { return nil }
        return ContainerPlaybackPlanner.playlistRow(in: ordered.map(resolved), at: index)
    }

    func jellyfinCollectionPlaylistPlayback(for item: MediaItem, row: MediaItem, orderedIDs: [String],
                                           resume: Bool, policy: KidsModePolicy) async throws -> ContainerPlaybackPlan? {
        guard let server, ContainerPlaybackPlan.Kind(item, serverKind: server.session.kind) == .collection else { return nil }
        let collection = try await details(for: item)
        guard collection.type == "BoxSet", policy.allows(collection) else { return nil }
        let playable = try await jellyfinCollectionPlayable(collection.id, server: server, policy: policy)
        // Keep the displayed order, with fresh membership from the authorized collection.
        var members = Dictionary(playable.map { ($0.id.lowercased(), $0) }, uniquingKeysWith: { first, _ in first })
        let entries = orderedIDs.compactMap { members.removeValue(forKey: $0.lowercased()) }.map(resolved)
        guard let selected = entries.first(where: { $0.id.caseInsensitiveCompare(row.id) == .orderedSame }),
              selected.type == row.type,
              let plan = ContainerPlaybackPlanner.plan(for: collection, entries: entries, resume: resume,
                                                       startingAt: selected.id, serverKind: server.session.kind) else { return nil }
        return ContainerPlaybackPlan(kind: plan.kind, first: plan.first,
                                     preceding: Array(entries.prefix { $0.id != plan.first.id }),
                                     upcoming: plan.upcoming, resumeTicks: plan.resumeTicks)
    }

    private func jellyfinCollectionPlaybackOrders(_ item: MediaItem, server: MediaServer, policy: KidsModePolicy,
                                                  readsSavedOrder: Bool, includesServerOrder: Bool = false) async throws
        -> JellyfinCollectionPlaylistIndex {
        let collection = try await details(for: item)
        guard collection.type == "BoxSet", policy.allows(collection) else { return ([], []) }
        async let topLevel = jellyfinCollectionItems(collection.id, server: server)
        async let savedOrder = readsSavedOrder ? jellyfinSavedCollectionOrder(collection.id, server: server) : []
        let playable = try await jellyfinCollectionPlayable(collection.id, server: server, policy: policy)
        guard !playable.isEmpty else { return ([], []) }
        let savedIDs = await savedOrder
        try Task.checkCancellation()
        let preferred = Self.applyingSavedCollectionOrder(savedIDs, to: playable)
        if let preferred, !includesServerOrder { return (preferred, []) }
        let members = policy.visibleItems((try? await topLevel) ?? [])
        var rankedIDs: [String: Int] = [:]
        for member in members {
            try Task.checkCancellation()
            let memberIDs: [String]
            if member.type == "Series" {
                let path = ["Shows", member.id, "Episodes"]
                let query = [URLQueryItem(name: "UserId", value: server.session.userID)]
                let episodes = try? await pagedCollectionItems { offset in
                    try await jellyfinCollectionPage(path, query: query, offset: offset, server: server)
                }
                memberIDs = episodes?.filter { $0.type == "Episode" }.map(\.id) ?? []
            } else {
                memberIDs = [member.id]
            }
            for id in memberIDs.map({ $0.lowercased() }) where rankedIDs[id] == nil {
                rankedIDs[id] = rankedIDs.count
            }
        }
        try Task.checkCancellation()
        let ordered = playable.sorted {
            rankedIDs[$0.id.lowercased(), default: Int.max] < rankedIDs[$1.id.lowercased(), default: Int.max]
        }
        return (preferred ?? ordered, ordered)
    }

    private static func applyingSavedCollectionOrder(_ savedIDs: [String], to playable: [MediaItem]) -> [MediaItem]? {
        guard !savedIDs.isEmpty else { return nil }
        // The saved list supplies ranks. Only the current viewer's authorized collection supplies members.
        var unranked = Dictionary(playable.map { ($0.id.lowercased(), $0) }, uniquingKeysWith: { first, _ in first })
        let ranked = savedIDs.compactMap { unranked.removeValue(forKey: $0.lowercased()) }
        guard !ranked.isEmpty else { return nil }
        let remaining = playable.compactMap { unranked.removeValue(forKey: $0.id.lowercased()) }
        return ranked + collectionReleaseOrder(remaining)
    }

    static func jellyfinCollectionPlaylistItems(_ index: JellyfinCollectionPlaylistIndex,
                                                sortedBy sort: JellyfinCollectionPlaylistSort) -> [MediaItem] {
        switch sort {
        case .automatic: index.defaultItems
        case .server: index.serverItems
        case .title:
            index.serverItems.sorted { $0.name.lowercased().utf16.lexicographicallyPrecedes($1.name.lowercased().utf16) }
        case .releaseAscending: collectionReleaseOrder(index.serverItems)
        case .releaseDescending: collectionReleaseOrder(index.serverItems, descending: true)
        }
    }

    private func jellyfinSavedCollectionOrder(_ id: String, server: MediaServer) async -> [String] {
        guard !server.session.token.isEmpty,
              var request = try? server.request(path: ["Moonfin", "Collections", id, "Order"]) else { return [] }
        request.timeoutInterval = 10
        request.cachePolicy = .reloadIgnoringLocalCacheData
        guard let data = try? await server.send(request) else { return [] }
        return (try? JSONDecoder().decode([String].self, from: data)) ?? []
    }

    private func jellyfinCollectionShuffle(_ item: MediaItem, displayedMembers: [MediaItem], server: MediaServer,
                                           policy: KidsModePolicy) async throws -> [MediaItem] {
        let collection = try await details(for: item)
        guard collection.type == "BoxSet", policy.allows(collection) else { return [] }
        let candidates: [MediaItem]
        if displayedMembers.count > 1 {
            let displayedIDs = Set(displayedMembers.map { $0.id.lowercased() })
            let currentMembers = try await jellyfinCollectionItems(collection.id, server: server)
            candidates = currentMembers.filter { displayedIDs.contains($0.id.lowercased()) }
        } else {
            candidates = try await jellyfinCollectionPlayable(collection.id, server: server, policy: policy)
        }
        let now = Date.now
        return policy.visibleItems(candidates).filter {
            $0.isPlayable && !$0.hasChildren && EpisodeQueuePlanner.hasAvailableMedia($0, now: now)
        }
    }

    private static func collectionReleaseOrder(_ members: [MediaItem], descending: Bool = false) -> [MediaItem] {
        // Moonfin compares release dates, with January 1 as the year-only fallback.
        let keyedMembers = members.map { (item: $0, release: collectionReleaseDate($0), name: $0.name.lowercased()) }
        return keyedMembers.sorted {
            let (lhs, rhs) = descending ? ($1, $0) : ($0, $1)
            switch (lhs.release, rhs.release) {
            case let (left?, right?) where left != right: return left < right
            case (_?, nil): return true
            case (nil, _?): return false
            default: return lhs.name.utf16.lexicographicallyPrecedes(rhs.name.utf16)
            }
        }.map(\.item)
    }

    private static func collectionReleaseDate(_ item: MediaItem) -> Date? {
        if let premiere = item.premiereDate {
            let timestamp = premiere.count == 10 ? premiere + "T00:00:00Z" : premiere
            let format = Date.ISO8601FormatStyle(includingFractionalSeconds: timestamp.contains("."))
            if let date = try? format.parse(timestamp) { return date }
        }
        guard let year = item.productionYear else { return nil }
        return Calendar(identifier: .gregorian).date(from: DateComponents(timeZone: .gmt, year: year, month: 1, day: 1))
    }
    #endif

    func episodes(seriesID: String, seasonID: String? = nil) async throws -> [MediaItem] {
        guard let server else {
            return Self.demoEpisodes.filter { $0.seriesID == seriesID && (seasonID == nil || $0.seasonID == seasonID) }
        }
        return try await server.page(.episodes(seriesID: seriesID, seasonID: seasonID)).items
    }

    func jellyfinSearchSeriesPlayback(for series: MediaItem, resume: Bool, policy: KidsModePolicy,
                                     authorizes: () -> Bool) async throws -> ContainerPlaybackPlan? {
        guard let server, server.session.kind == .jellyfin, series.type == "Series", authorizes() else { return nil }
        let members = try await episodes(seriesID: series.id).map(resolved).filter { episode in
            !episode.id.isEmpty && episode.seriesID?.caseInsensitiveCompare(series.id) == .orderedSame
                && policy.allows(episode) && EpisodeQueuePlanner.isEligible(episode)
        }
        guard authorizes() else { return nil }
        let continues = series.userData?.played != true && members.contains { $0.userData?.played == true }
            && members.contains { $0.userData?.played != true }
        let resumes = resume && continues
        let scopedNextUp = continues ? try? await server.page(.jellyfinSeriesNextUp(series.id)) : nil
        guard authorizes() else { return nil }
        let nextID = scopedNextUp?.items.first { episode in
            episode.seriesID?.caseInsensitiveCompare(series.id) == .orderedSame && EpisodeQueuePlanner.isEligible(episode)
                && members.contains { $0.id == episode.id && $0.userData?.played != true }
        }?.id
        let next = nextID.flatMap {
            ContainerPlaybackPlanner.plan(for: series, entries: members, resume: resumes, startingAt: $0)
        }
        guard let plan = next ?? ContainerPlaybackPlanner.plan(for: series, entries: members, resume: resumes,
                                                              startsAtFirstEntry: !continues) else { return nil }
        let member = try await details(for: plan.first)
        guard authorizes(), member.id == plan.first.id, member.seriesID?.caseInsensitiveCompare(series.id) == .orderedSame,
              policy.allows(member), EpisodeQueuePlanner.isEligible(member) else { return nil }
        let bookmark = resumes && member.userData?.played != true ? max(0, member.userData?.positionTicks ?? 0) : 0
        return .init(kind: plan.kind, first: member, preceding: plan.preceding, upcoming: plan.upcoming, resumeTicks: bookmark)
    }

    func containerPlayback(
        for container: MediaItem, resume: Bool, loadedChildren: [MediaItem], startsAtFirstEntry: Bool = false,
        policy: KidsModePolicy = .init(enabled: false), startingAtCollectionMember selected: MediaItem? = nil,
        collectionSort: JellyfinCollectionPlaylistSort = .automatic
    ) async throws -> ContainerPlaybackPlan? {
        #if os(tvOS)
        if let server, ContainerPlaybackPlan.Kind(container, serverKind: server.session.kind) == .collection {
            // Shuffle prepares the entire candidate list at index zero before the view shuffles it.
            let entries = if startsAtFirstEntry {
                try await jellyfinCollectionShuffle(container, displayedMembers: loadedChildren, server: server, policy: policy)
            } else {
                Self.jellyfinCollectionPlaylistItems(
                    try await jellyfinCollectionPlaybackOrders(container, server: server, policy: policy,
                                                              readsSavedOrder: collectionSort == .automatic),
                    sortedBy: collectionSort
                )
            }
            let firstID: String?
            if let selected {
                guard let member = entries.first(where: { $0.id.caseInsensitiveCompare(selected.id) == .orderedSame }),
                      member.type == selected.type, ContainerPlaybackPlanner.isPlayableCollectionVideo(member) else { return nil }
                firstID = member.id
            } else {
                firstID = nil
            }
            return ContainerPlaybackPlanner.plan(for: container, entries: entries.map(resolved), resume: resume,
                                                 startingAt: firstID, startsAtFirstEntry: startsAtFirstEntry,
                                                 serverKind: server.session.kind)
        }
        #endif
        guard selected == nil else { return nil }
        let entries: [MediaItem]
        if container.type == "Series" {
            entries = try await episodes(seriesID: container.id)
        } else if !loadedChildren.isEmpty {
            entries = loadedChildren
        } else {
            entries = try await children(of: container)
        }
        return ContainerPlaybackPlanner.plan(for: container, entries: entries.map(resolved), resume: resume,
                                             startsAtFirstEntry: startsAtFirstEntry)
    }

    func episodeQueue(after episode: MediaItem) async -> [MediaItem] {
        guard episode.type == "Episode", let seriesID = episode.seriesID, !seriesID.isEmpty,
              let seasonNumber = episode.seasonContextNumber ?? episode.parentIndexNumber else { return [] }
        let now = Date.now
        guard let server else {
            return EpisodeQueuePlanner.successors(
                after: episode, in: Self.demoEpisodes, now: now
            ) ?? []
        }

        async let seasonIndex = optionalPage(server, .seasons(seriesID))
        let seasonID: String?
        if let id = episode.seasonContextID ?? episode.seasonID, !id.isEmpty {
            seasonID = id
        } else {
            seasonID = await seasonIndex?.first { $0.indexNumber == seasonNumber }?.id
        }
        guard let seasonID, !Task.isCancelled,
              let episodes = await optionalPage(server, .episodes(seriesID: seriesID, seasonID: seasonID)),
              var upcoming = EpisodeQueuePlanner.successors(after: episode, in: episodes, now: now) else { return [] }

        let seasons = await seasonIndex ?? []
        var cursor = seasonNumber
        // Preload the next two seasons so ordinary season finales can play
        // through without waiting for a server round trip at the end.
        for _ in 0..<2 {
            guard !Task.isCancelled,
                  let next = EpisodeQueuePlanner.nextSeason(after: cursor, in: seasons),
                  let number = next.indexNumber,
                  let episodes = await optionalPage(server, .episodes(seriesID: seriesID, seasonID: next.id)) else { break }
            let available = EpisodeQueuePlanner.ordered(episodes.filter {
                $0.seriesID == seriesID && EpisodeQueuePlanner.isEligible($0, now: now)
            })
            guard !available.isEmpty else { break }
            upcoming.append(contentsOf: available)
            cursor = number
        }
        guard !Task.isCancelled else { return [] }
        return upcoming.map(resolved)
    }

    func related(to item: MediaItem) async -> [MediaItem] {
        guard ["Movie", "Series", "MusicAlbum"].contains(item.type) else { return [] }
        guard let server else { return item.type == "Movie" ? [Self.demoMovie, Self.demoFilm].filter { $0.id != item.id } : [] }
        return await optionalPage(server, .similar(item.id)) ?? []
    }

    func extras(for item: MediaItem) async -> [MediaItem] {
        guard let server, ["Movie", "Series"].contains(item.type) else { return [] }
        return await optionalPage(server, .specialFeatures(item.id)) ?? []
    }

    func trailers(for item: MediaItem) async -> [MediaItem] {
        guard let server, ["Movie", "Series"].contains(item.type) else { return [] }
        return await optionalPage(server, .localTrailers(item.id)) ?? []
    }

    func personalRating(for item: MediaItem) -> TitlePersonalRating {
        if let updated = ratingChanges[item.id] { return updated }
        if let embyRatings { return embyRatings[item.id] ?? TitlePersonalRating() }
        return TitlePersonalRating(userData: item.userData)
    }

    func loadPersonalRatings() async throws {
        guard let server, server.session.kind == .emby, embyRatings == nil else { return }
        let ratings = try await TitlePersonalRatingClient(server: server).ratings()
        try Task.checkCancellation()
        if embyRatings == nil { embyRatings = ratings }
    }

    func updatePersonalRating(for item: MediaItem, change: TitlePersonalRating.Change) async throws {
        guard let server, TitlePersonalRating.supports(item: item, kind: server.session.kind, kidsMode: false) else {
            throw MediaServerError.invalidURL
        }
        let rating = try await TitlePersonalRatingClient(server: server).change(change, itemID: item.id)
        ratingChanges[item.id] = rating
    }

    func updateFavorite(for item: MediaItem, enabled desiredState: Bool? = nil) async throws {
        let enabled = desiredState ?? (resolved(item).userData?.isFavorite != true)
        if let server { _ = try await server.send(server.request(for: .favorite(item.id, enabled: enabled))) }
        favorites[item.id] = enabled
    }

    #if os(iOS) || os(tvOS)
    func playbackFavorite(for itemID: String, initial: Bool) -> Bool {
        favorites[itemID] ?? initial
    }

    func updateJellyfinFavorite(itemID: String, type: String, seriesID: String? = nil, seasonID: String? = nil, enabled: Bool,
                                isCurrent: () -> Bool) async throws {
        guard let server, server.session.kind == .jellyfin else { throw MediaServerError.invalidURL }
        func readFavorite() async throws -> Bool {
            guard isCurrent() else { throw CancellationError() }
            let item = try await server.item(itemID)
            try Task.checkCancellation()
            guard isCurrent() else { throw CancellationError() }
            guard item.id == itemID, item.type == type, seriesID == nil || item.seriesID == seriesID,
                  seasonID == nil || item.seasonID == seasonID,
                  let favorite = item.userData?.isFavorite else {
                throw MediaServerError.invalidResponse
            }
            return favorite
        }

        if try await readFavorite() != enabled {
            try await sendJellyfinCardMutation(.favorite(itemID, enabled: enabled), server: server, isCurrent: isCurrent)
            guard try await readFavorite() == enabled else { throw MediaServerError.invalidResponse }
        }
        guard isCurrent() else { throw CancellationError() }
        favorites[itemID] = enabled
    }

    func updateJellyfinMovieWatched(itemID: String, enabled: Bool, isCurrent: () -> Bool) async throws {
        guard let server, server.session.kind == .jellyfin else { throw MediaServerError.invalidURL }
        func readMovie() async throws -> MediaItem.UserData {
            guard isCurrent() else { throw CancellationError() }
            let movie = try await server.item(itemID)
            try Task.checkCancellation()
            guard isCurrent() else { throw CancellationError() }
            guard movie.id == itemID, movie.type == "Movie", !movie.isTrailer,
                  let userData = movie.userData, userData.played != nil else {
                throw MediaServerError.invalidResponse
            }
            return userData
        }

        var state = try await readMovie()
        if state.played != enabled {
            try await sendJellyfinCardMutation(.played(itemID, enabled: enabled), server: server, isCurrent: isCurrent)
            state = try await readMovie()
            guard state.played == enabled else { throw MediaServerError.invalidResponse }
        }
        guard isCurrent() else { throw CancellationError() }
        playback[itemID] = ProgressOverride(positionTicks: state.positionTicks ?? 0, played: enabled)
    }

    func updateJellyfinEpisodeWatched(itemID: String, seriesID: String, seasonID: String? = nil,
                                     enabled: Bool, isCurrent: () -> Bool) async throws {
        guard let server, server.session.kind == .jellyfin else { throw MediaServerError.invalidURL }
        func readEpisode() async throws -> MediaItem.UserData {
            guard isCurrent() else { throw CancellationError() }
            let episode = try await server.item(itemID)
            try Task.checkCancellation()
            guard isCurrent() else { throw CancellationError() }
            guard episode.id == itemID, episode.type == "Episode", episode.seriesID == seriesID,
                  seasonID == nil || episode.seasonID == seasonID,
                  let userData = episode.userData, userData.played != nil else {
                throw MediaServerError.invalidResponse
            }
            return userData
        }

        var state = try await readEpisode()
        if state.played != enabled {
            try await sendJellyfinCardMutation(.played(itemID, enabled: enabled), server: server, isCurrent: isCurrent)
            state = try await readEpisode()
            guard state.played == enabled else { throw MediaServerError.invalidResponse }
        }
        guard isCurrent() else { throw CancellationError() }
        playback[itemID] = ProgressOverride(positionTicks: state.positionTicks ?? 0, played: enabled)
    }

    func updateJellyfinSeriesWatched(itemID: String, enabled: Bool, isCurrent: () -> Bool) async throws {
        guard let server, server.session.kind == .jellyfin else { throw MediaServerError.invalidURL }

        func readSeriesScope() async throws -> (container: ProgressOverride, episodes: [String: ProgressOverride]) {
            try Task.checkCancellation()
            guard isCurrent() else { throw CancellationError() }
            let request = try server.request(
                path: ["Users", server.session.userID, "Items", itemID],
                query: [URLQueryItem(name: "Fields", value: "RecursiveItemCount")]
            )
            let data = try await server.send(request)
            let series = try JSONDecoder().decode(MediaItem.self, from: data)
            try Task.checkCancellation()
            guard isCurrent() else { throw CancellationError() }
            guard series.id == itemID, series.type == "Series", !series.isTrailer,
                  let watched = series.userData?.played, let unwatched = series.userData?.unplayedItemCount,
                  let total = series.recursiveItemCount, total > 0 else { throw MediaServerError.invalidResponse }
            let page = try await server.page(.episodes(seriesID: itemID, seasonID: nil))
            try Task.checkCancellation()
            guard isCurrent() else { throw CancellationError() }
            let items = page.items
            let itemIDs = Set(items.map { $0.id.lowercased() })
            guard items.count == total, page.total == nil || page.total == total, itemIDs.count == total,
                  items.allSatisfy({
                      $0.type == "Episode" && !$0.id.isEmpty && $0.id.caseInsensitiveCompare(itemID) != .orderedSame
                          && $0.seriesID?.caseInsensitiveCompare(itemID) == .orderedSame && $0.userData?.played != nil
                  }), items.filter({ $0.userData?.played == false }).count == unwatched,
                  watched == (unwatched == 0) else { throw MediaServerError.invalidResponse }
            let container = ProgressOverride(positionTicks: series.userData?.positionTicks ?? 0, played: watched,
                                             seriesCounts: (total, unwatched))
            let episodes = Dictionary(uniqueKeysWithValues: items.map {
                ($0.id, ProgressOverride(positionTicks: $0.userData?.positionTicks ?? 0, played: $0.userData?.played))
            })
            return (container, episodes)
        }

        let previous = try await readSeriesScope()
        var state = previous
        if state.container.played != enabled || state.episodes.values.contains(where: { $0.played != enabled }) {
            try await sendJellyfinCardMutation(.played(itemID, enabled: enabled), server: server, isCurrent: isCurrent)
            state = try await readSeriesScope()
            guard Set(state.episodes.keys) == Set(previous.episodes.keys), state.container.played == enabled,
                  state.episodes.values.allSatisfy({ $0.played == enabled }) else { throw MediaServerError.invalidResponse }
        }
        guard isCurrent() else { throw CancellationError() }
        playback[itemID] = state.container
        for (episodeID, progress) in state.episodes { playback[episodeID] = progress }
    }

    #if os(tvOS)
    func markJellyfinEpisodeWatched(itemID: String, seriesID: String, isCurrent: () -> Bool) async throws {
        try await updateJellyfinEpisodeWatched(itemID: itemID, seriesID: seriesID, enabled: true, isCurrent: isCurrent)
    }
    #endif

    private func sendJellyfinCardMutation(_ endpoint: MediaServer.Endpoint, server: MediaServer,
                                         isCurrent: () -> Bool) async throws {
        var request = try server.request(for: endpoint)
        guard let url = request.url, PlaybackHTTP.sameOrigin(url, server.session.baseURL) else {
            throw MediaServerError.invalidURL
        }
        request.httpShouldHandleCookies = false
        try Task.checkCancellation()
        guard isCurrent() else { throw CancellationError() }
        let (bytes, response) = try await MediaServer.stream(for: request, allowsRedirects: false)
        bytes.task.cancel()
        guard response.url == url else { throw MediaServerError.invalidResponse }
        guard (200..<300).contains(response.statusCode) else { throw MediaServerError.http(response.statusCode) }
        try Task.checkCancellation()
    }
    #endif

    func updatePlayed(for item: MediaItem, enabled desiredState: Bool? = nil) async throws {
        let enabled = desiredState ?? (resolved(item).userData?.played != true)
        if let server { _ = try await server.send(server.request(for: .played(item.id, enabled: enabled))) }
        playback[item.id] = ProgressOverride(positionTicks: 0, played: enabled)
    }

    #if os(iOS)
    func applyVerifiedBookReadState(_ item: MediaItem, session: ServerSession) {
        guard server?.session == session, JellyfinBookReadScope(session: session, item: item) != nil,
              let played = item.userData?.played else { return }
        playback[item.id] = ProgressOverride(positionTicks: item.userData?.positionTicks ?? 0, played: played)
    }
    #endif

    func updateLocalProgress(itemID: String, ticks: Int64, finished: Bool) {
        let played = finished ? true : playback[itemID]?.played
        playback[itemID] = ProgressOverride(positionTicks: finished ? 0 : max(0, ticks), played: played)
    }

    func resolved(_ item: MediaItem) -> MediaItem {
        let favorite = favorites[item.id]
        let progress = playback[item.id]
        guard favorite != nil || progress != nil else { return item }
        var result = item
        var data = item.userData ?? MediaItem.UserData()
        if let favorite { data.isFavorite = favorite }
        if let progress {
            if data.positionTicks != progress.positionTicks || progress.seriesCounts != nil {
                data.playedPercentage = nil
            }
            data.positionTicks = progress.positionTicks
            if let played = progress.played { data.played = played }
            if let counts = progress.seriesCounts {
                result.recursiveItemCount = counts.total
                data.unplayedItemCount = counts.unwatched
            }
        }
        result.userData = data
        return result
    }

    private func optionalPage(_ server: MediaServer, _ route: MediaServer.Endpoint) async -> [MediaItem]? {
        try? await server.page(route).items
    }
}

private extension CatalogModel {
    static let demoMovie = MediaItem(id: "silent-coast", name: "The Silent Coast", type: "Movie",
        overview: "A lighthouse keeper finds a long-lost recording that sends her searching the coast for the family who left it behind.",
        productionYear: 2025, officialRating: "PG", communityRating: 8.2, runtimeTicks: 180_000_000,
        genres: ["Mystery", "Drama"])
    static let demoFilm = MediaItem(id: "last-observatory", name: "The Last Observatory", type: "Movie",
        overview: "Two astronomers spend one final night charting the skies from a soon-to-close mountain observatory.",
        productionYear: 2024, officialRating: "PG", runtimeTicks: 180_000_000, genres: ["Documentary"])
    static let demoSeries = MediaItem(id: "harbor-lights", name: "Harbor Lights", type: "Series",
        overview: "Life on a small island changes as ferries begin returning after a winter-long closure.", productionYear: 2025,
        officialRating: "TV-PG", genres: ["Drama"])
    static let demoSeason = MediaItem(id: "harbor-lights-1", name: "Season 1", type: "Season", seriesName: "Harbor Lights", seriesID: demoSeries.id)
    static let demoEpisode = MediaItem(id: "harbor-lights-pilot", name: "Landfall", type: "Episode", runtimeTicks: 180_000_000,
        indexNumber: 1, parentIndexNumber: 1, seriesName: "Harbor Lights", seriesID: demoSeries.id, seasonID: demoSeason.id,
        userData: MediaItem.UserData(positionTicks: 40_000_000))
    static let demoNextEpisode = MediaItem(id: "harbor-lights-night-watch", name: "Night Watch", type: "Episode",
        runtimeTicks: 180_000_000, indexNumber: 2, parentIndexNumber: 1, seriesName: "Harbor Lights",
        seriesID: demoSeries.id, seasonID: demoSeason.id)
    static let demoThirdEpisode = MediaItem(id: "harbor-lights-breakwater", name: "The Breakwater", type: "Episode",
        runtimeTicks: 180_000_000, indexNumber: 3, parentIndexNumber: 1, seriesName: "Harbor Lights",
        seriesID: demoSeries.id, seasonID: demoSeason.id)
    static let demoEpisodes = [demoEpisode, demoNextEpisode, demoThirdEpisode]
    static let demoAlbum = MediaItem(id: "soundings", name: "Soundings", type: "MusicAlbum", productionYear: 2025,
        artists: ["Low Atlas"], mediaType: "Audio")
    static let demoSong = MediaItem(id: "outgoing-tide", name: "Outgoing Tide", type: "Audio", runtimeTicks: 180_000_000,
        indexNumber: 1, album: "Soundings", artists: ["Low Atlas"])
    static let demoNextSong = MediaItem(id: "return-current", name: "Return Current", type: "Audio", runtimeTicks: 180_000_000,
        indexNumber: 2, album: "Soundings", artists: ["Low Atlas"])
    static let demoLibraries = [
        MediaItem(id: "movies", name: "Movies", type: "CollectionFolder", collectionType: "movies"),
        MediaItem(id: "shows", name: "TV Shows", type: "CollectionFolder", collectionType: "tvshows"),
        MediaItem(id: "music", name: "Music", type: "CollectionFolder", collectionType: "music")
    ]
    static let demoItems = [demoMovie, demoFilm, demoSeries] + demoEpisodes + [demoAlbum, demoSong, demoNextSong]
}

struct HomeAvailabilityRecovery {
    struct Scope: Equatable {
        let session: ServerSession
        let profileRevision: UUID
    }

    struct Observation: Equatable {
        let scope: Scope
        fileprivate let id = UUID()
    }

    enum Probe {
        case reachable, unreachable, inconclusive
    }

    private var observation: Observation?
    private var unavailableRevision: Int?
    private var retryStep = 0
    private var recovering = false

    var interval: Duration {
        unavailableRevision == nil ? .seconds(30) : .seconds(min(5 << retryStep, 30))
    }

    mutating func begin(_ scope: Scope) -> Observation {
        if observation?.scope != scope {
            unavailableRevision = nil
            retryStep = 0
        }
        let next = Observation(scope: scope)
        observation = next
        recovering = false
        return next
    }

    func isCurrent(_ candidate: Observation) -> Bool { observation == candidate }

    mutating func receive(_ probe: Probe, from candidate: Observation, resumeRevision: Int,
                          isRefreshing: Bool = false) -> Bool {
        guard isCurrent(candidate) else { return false }
        switch probe {
        case .unreachable:
            if unavailableRevision == nil {
                unavailableRevision = resumeRevision
                retryStep = 0
            } else {
                retryStep = min(retryStep + 1, 3)
            }
        case .inconclusive:
            if unavailableRevision != nil { retryStep = min(retryStep + 1, 3) }
        case .reachable:
            guard let revision = unavailableRevision else { return false }
            retryStep = 0
            if revision != resumeRevision {
                unavailableRevision = nil
            } else if !recovering && !isRefreshing {
                recovering = true
                return true
            }
        }
        return false
    }

    mutating func complete(_ candidate: Observation, committed: Bool) {
        guard isCurrent(candidate) else { return }
        recovering = false
        if committed { unavailableRevision = nil }
    }

    static func probe(_ server: MediaServer) async -> Probe {
        for _ in 0..<2 {
            guard !Task.isCancelled else { return .inconclusive }
            do {
                var request = try server.request(path: ["System", "Ping"])
                request.cachePolicy = .reloadIgnoringLocalCacheData
                request.timeoutInterval = 4
                _ = try await server.send(request)
                return .reachable
            } catch let error as URLError where isConnectionLoss(error.code) {
                continue
            } catch {
                return .inconclusive
            }
        }
        return Task.isCancelled ? .inconclusive : .unreachable
    }

    static func isConnectionLoss(_ code: URLError.Code) -> Bool {
        switch code {
        case .timedOut, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed, .networkConnectionLost, .notConnectedToInternet:
            true
        default:
            false
        }
    }
}
