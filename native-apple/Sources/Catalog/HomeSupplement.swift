import Foundation

struct HomeLibraryListRowOptions: Codable, Equatable, Sendable {
    static let limit = 18

    enum Sort: Codable, Hashable, CaseIterable, Identifiable, Sendable {
        case playlistOrder
        case items(HomeStudioShelf.Sort)
        case myRating

        static let allCases: [Sort] = [.playlistOrder] + HomeStudioShelf.Sort.allCases.flatMap { field in
            field == .communityRating ? [.items(field), .myRating] : [.items(field)]
        }

        var id: Self { self }

        var title: String {
            switch self {
            case .playlistOrder: String(localized: "Playlist Order")
            case .items(let field): field.title
            case .myRating: String(localized: "My Rating")
            }
        }

        var sortBy: String { memberSortBy ?? "SortName" }

        var memberSortBy: String? {
            guard case .items(let field) = self else { return nil }
            return field.rawValue
        }
    }

    var sort: Sort = .playlistOrder
    var descending = false

    var sortOrder: String { descending ? "Descending" : "Ascending" }
}

struct HomeFavoriteRowOptions: Codable, Equatable, Sendable {
    var sort: HomeStudioShelf.Sort = .name
    var descending = false

    var sortOrder: String { descending ? "Descending" : "Ascending" }
}

struct HomeFavoriteShelfScope: Equatable, Sendable {
    let session: ServerSession
    let profileRevision: UUID
    let section: HomeSupplement
    let options: HomeFavoriteRowOptions
}

typealias HomeFavoriteShelfPaging = HomeFocusedShelfPaging<HomeFavoriteShelfScope>

enum HomeSupplement: String, CaseIterable, Hashable, Identifiable, Sendable {
    case favoriteMovies, favoriteShows, favoriteEpisodes, favoritePeople, favoriteArtists, favoriteMusicVideos
    case favoriteAlbums, favoriteSongs, playlists, collections

    static let favoritePageSize = 15

    var supportsFavoritePaging: Bool { isFavorite }

    var isJellyfinTVOnly: Bool {
        self == .favoriteEpisodes || self == .favoritePeople || self == .favoriteArtists || self == .favoriteMusicVideos
    }

    var id: String { "supplement:" + rawValue }

    var isFavorite: Bool { self != .playlists && self != .collections }

    var title: String {
        switch self {
        case .favoriteMovies: "Favorite Movies"
        case .favoriteShows: "Favorite Shows"
        case .favoriteEpisodes: String(localized: "Favorite Episodes")
        case .favoritePeople: String(localized: "Favorite People")
        case .favoriteArtists: String(localized: "Favorite Artists")
        case .favoriteMusicVideos: String(localized: "Favorite Music Videos")
        case .favoriteAlbums: "Favorite Albums"
        case .favoriteSongs: "Favorite Songs"
        case .playlists: "Playlists"
        case .collections: "Collections"
        }
    }

    var mediaType: String {
        switch self {
        case .favoriteMovies: "Movie"
        case .favoriteShows: "Series"
        case .favoriteEpisodes: "Episode"
        case .favoritePeople: "Person"
        case .favoriteArtists: "MusicArtist"
        case .favoriteMusicVideos: "MusicVideo"
        case .favoriteAlbums: "MusicAlbum"
        case .favoriteSongs: "Audio"
        case .playlists: "Playlist"
        case .collections: "BoxSet"
        }
    }

    func load(server: MediaServer, favoriteOptions: HomeFavoriteRowOptions? = nil) async throws -> [MediaItem] {
        if self == .playlists || self == .collections {
            return Array(try await LibraryListsClient(server: server).lists(self == .playlists ? .playlist : .collection).prefix(18))
        }
        let request = try favoriteRequest(server: server, favoriteOptions: favoriteOptions)
        let data = try await server.send(request)
        if server.session.kind == .plex {
            let page = try PlexCatalog.decodePage(data, endpoint: .items(parentID: nil, startIndex: 0, sort: .title, filter: .favorite))
            return Array(page.items.prefix(18))
        }
        let page = try JSONDecoder().decode(MediaPage.self, from: data)
        return Array(page.items.prefix(18))
    }

    func favoritePage(server: MediaServer, options: HomeFavoriteRowOptions, offset: Int,
                      additionalFields: [String] = []) async throws -> MediaPage {
        let request = try favoriteRequest(server: server, favoriteOptions: options, pageOffset: offset,
                                          additionalFields: additionalFields)
        let data = try await server.send(request)
        return try JSONDecoder().decode(MediaPage.self, from: data)
    }

    func favoriteRequest(server: MediaServer, favoriteOptions: HomeFavoriteRowOptions? = nil,
                         pageOffset: Int? = nil, additionalFields: [String] = []) throws -> URLRequest {
        guard isFavorite, !isJellyfinTVOnly || server.session.kind == .jellyfin else {
            throw MediaServerError.invalidURL
        }
        if let pageOffset, server.session.kind != .jellyfin || !supportsFavoritePaging || pageOffset < 0 {
            throw MediaServerError.invalidURL
        }
        if server.session.kind == .plex {
            let plexType = switch self {
            case .favoriteMovies: "1"
            case .favoriteShows: "2"
            case .favoriteAlbums: "9"
            default: "10"
            }
            let base = try PlexCatalog.route(for: .items(parentID: nil, startIndex: 0, sort: .title, filter: .favorite))
            let query = base.query.filter { !["type", "X-Plex-Container-Size"].contains($0.name) } + [
                URLQueryItem(name: "type", value: plexType),
                URLQueryItem(name: "X-Plex-Container-Size", value: "18")
            ]
            var request = URLRequest(url: try PlexCatalog.url(base: server.session.baseURL, path: base.path, query: query))
            server.authorize(&request)
            return request
        }
        let options = server.session.kind == .jellyfin ? favoriteOptions : nil
        var query = [
            URLQueryItem(name: "IncludeItemTypes", value: mediaType),
            URLQueryItem(name: "Recursive", value: "true"),
            URLQueryItem(name: "Filters", value: "IsFavorite"),
            URLQueryItem(name: "SortBy", value: options?.sort.rawValue ?? "SortName"),
            URLQueryItem(name: "Limit", value: pageOffset == nil ? "18" : String(Self.favoritePageSize)),
            URLQueryItem(name: "Fields", value: (["Overview", "Genres"] + additionalFields).joined(separator: ","))
        ]
        if let options { query.append(URLQueryItem(name: "SortOrder", value: options.sortOrder)) }
        if let pageOffset {
            query.append(URLQueryItem(name: "StartIndex", value: String(pageOffset)))
            query.append(URLQueryItem(name: "EnableTotalRecordCount", value: "true"))
        }
        return try server.request(path: ["Users", server.session.userID, "Items"], query: query)
    }
}

struct LinkedFavorites: Sendable {
    static let sections: [HomeSupplement] = [.favoriteMovies, .favoriteShows, .favoriteEpisodes]
    static let pageSize = HomeSupplement.favoritePageSize
    private static let itemLimit = 100
    private static let focusLookAhead = 8

    struct Scope: Equatable, Sendable {
        let section: HomeSupplement
        let sources: [ServerSession]
        let profileRevision: UUID
        let options: HomeFavoriteRowOptions
    }

    struct Snapshot: Sendable {
        let scope: Scope
        fileprivate var origins: [Origin]
        fileprivate(set) var hits: [FederatedSearch.Hit] = []

        var canLoadMore: Bool {
            hits.count < LinkedFavorites.itemLimit
                && origins.contains { !$0.pending.isEmpty || $0.nextOffset != nil }
        }

        var hasFailure: Bool { origins.contains(where: \.failed) }

        func shouldLoad(near focused: FederatedSearch.Hit.ID) -> Bool {
            !hasFailure && hits.suffix(LinkedFavorites.focusLookAhead).contains { $0.id == focused }
        }
    }

    fileprivate struct Origin: Sendable {
        let source: ServerSession
        var cursor = HomeShelfPageCursor(pageSize: LinkedFavorites.pageSize, firstPage: nil)
        var pending: [FederatedSearch.Hit] = []
        var rawIDs: Set<String> = []
        var stoppedOnDuplicates = false
        var failed = false

        var nextOffset: Int? { stoppedOnDuplicates ? nil : cursor.nextOffset }

        mutating func consume(_ page: MediaPage, offset: Int, mediaType: String) {
            var advanced = false
            for item in page.items where rawIDs.insert(item.id).inserted {
                advanced = true
                if item.type == mediaType, item.userData?.isFavorite != false {
                    pending.append(.init(session: source, item: item))
                }
            }
            stoppedOnDuplicates = !page.items.isEmpty && !advanced
            cursor.consume(page, offset: offset)
        }
    }

    typealias Loader = @Sendable (ServerSession, HomeSupplement, HomeFavoriteRowOptions, Int) async throws -> MediaPage
    var load: Loader = { source, section, options, offset in
        try await section.favoritePage(server: MediaServer(session: source), options: options,
                                       offset: offset, additionalFields: ["DateCreated"])
    }

    func firstPage(_ scope: Scope) async throws -> Snapshot {
        guard Self.sections.contains(scope.section) else { throw MediaServerError.invalidURL }
        return try await nextPage(.init(scope: scope, origins: scope.sources.map { Origin(source: $0) }))
    }

    func nextPage(_ snapshot: Snapshot) async throws -> Snapshot {
        guard snapshot.canLoadMore else { return snapshot }
        var next = await withTaskGroup(of: (Int, Int, MediaPage?).self) { group in
            for (index, origin) in snapshot.origins.enumerated() {
                guard let offset = origin.nextOffset, origin.pending.count < Self.pageSize else { continue }
                group.addTask {
                    (index, offset, try? await load(origin.source, snapshot.scope.section, snapshot.scope.options, offset))
                }
            }
            var next = snapshot
            for await (index, offset, page) in group {
                next.origins[index].failed = page == nil
                if let page {
                    next.origins[index].consume(page, offset: offset, mediaType: snapshot.scope.section.mediaType)
                }
            }
            return next
        }
        try Task.checkCancellation()

        let options = next.scope.options
        let sort = HomeStudioShelf.Options(sort: options.sort, descending: options.descending)
        let pending = sort.sorted(next.origins.flatMap(\.pending), key: \.item)
        let added = pending.prefix(min(Self.pageSize, Self.itemLimit - next.hits.count))
        next.hits += added
        if options.sort != .random { next.hits = sort.sorted(next.hits, key: \.item) }
        let consumed = Set(added.map(\.id))
        for index in next.origins.indices {
            next.origins[index].pending.removeAll { consumed.contains($0.id) }
        }
        return next
    }
}
