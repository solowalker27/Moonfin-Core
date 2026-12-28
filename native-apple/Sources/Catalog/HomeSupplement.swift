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

    var supportsFavoritePaging: Bool {
        self == .favoriteMovies || self == .favoriteShows || self == .favoriteAlbums || isJellyfinTVOnly
    }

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

    func favoritePage(server: MediaServer, options: HomeFavoriteRowOptions, offset: Int) async throws -> MediaPage {
        let request = try favoriteRequest(server: server, favoriteOptions: options, pageOffset: offset)
        let data = try await server.send(request)
        return try JSONDecoder().decode(MediaPage.self, from: data)
    }

    func favoriteRequest(server: MediaServer, favoriteOptions: HomeFavoriteRowOptions? = nil,
                         pageOffset: Int? = nil) throws -> URLRequest {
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
            URLQueryItem(name: "Fields", value: "Overview,Genres")
        ]
        if let options { query.append(URLQueryItem(name: "SortOrder", value: options.sortOrder)) }
        if let pageOffset {
            query.append(URLQueryItem(name: "StartIndex", value: String(pageOffset)))
            query.append(URLQueryItem(name: "EnableTotalRecordCount", value: "true"))
        }
        return try server.request(path: ["Users", server.session.userID, "Items"], query: query)
    }
}
