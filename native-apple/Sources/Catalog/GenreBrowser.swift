import Foundation

enum GenreScope: String, CaseIterable, Codable, Identifiable, Sendable {
    case movies, shows, moviesAndShows, albums, songs, books, video

    var id: Self { self }

    static func library(_ collectionType: String?) -> Self? {
        switch collectionType {
        case "movies": .movies
        case "tvshows": .shows
        case "music": .albums
        case "books", "audiobooks": .books
        case "photos": nil
        default: .video
        }
    }

    var itemTypes: String {
        switch self {
        case .movies: "Movie"
        case .shows: "Series"
        case .moviesAndShows: "Movie,Series"
        case .albums: "MusicAlbum"
        case .songs: "Audio"
        case .books: "Book,AudioBook,Audio"
        case .video: "Movie,Series,Video"
        }
    }

    fileprivate var plexTypes: String {
        switch self {
        case .movies: "1"
        case .shows: "2"
        case .moviesAndShows: "1,2"
        case .albums: "9"
        case .songs: "10"
        case .books: "10"
        case .video: "1,2"
        }
    }
}

struct GenreCategory: Hashable, Identifiable, Sendable {
    let id: String
    let name: String
    let count: Int?
    var primaryImageTag: String?
    var primaryImageAspectRatio: Double?
    var providerGenreKey: String?
    var sortValue: Double?

    fileprivate var hasPortraitArtwork: Bool {
        guard let primaryImageTag, !primaryImageTag.isEmpty, let primaryImageAspectRatio else { return false }
        return primaryImageAspectRatio > 0 && primaryImageAspectRatio < 1
    }
}

struct GenreBrowser: Sendable {
    let server: MediaServer

    func genres(parentID: String?, scope: GenreScope) async throws -> [GenreCategory] {
        let response = try await server.send(genreRequest(parentID: parentID, scope: scope))
        return try Self.decodeGenres(response, kind: server.session.kind, scope: scope)
    }

    func items(parentID: String?, genre: GenreCategory, scope: GenreScope, offset: Int,
               sort: LibrarySort, filter: LibraryFilter, browseFilters: LibraryBrowseFilters? = nil,
               includesGroupingMetadata: Bool = false, collapsesCollections: Bool = false) async throws -> MediaPage {
        let data = try await server.send(itemRequest(parentID: parentID, genre: genre, scope: scope,
                                                     offset: offset, sort: sort, filter: filter, browseFilters: browseFilters,
                                                     includesGroupingMetadata: includesGroupingMetadata,
                                                     collapsesCollections: collapsesCollections))
        if server.session.kind == .plex {
            return try PlexCatalog.decodePage(data, endpoint: .items(parentID: parentID, startIndex: offset, sort: sort, filter: filter))
        }
        return try JSONDecoder().decode(MediaPage.self, from: data)
    }

    func genreRequest(parentID: String?, scope: GenreScope) throws -> URLRequest {
        if server.session.kind == .plex {
            guard let parentID else { throw MediaServerError.invalidURL }
            let path = try plexSection(parentID) + "/genre"
            return try plexRequest(path, query: [URLQueryItem(name: "type", value: scope.plexTypes)])
        }
        return try server.request(path: ["Genres"], query: query([
            ("ParentId", parentID), ("UserId", server.session.userID), ("Recursive", "true"),
            ("SortBy", "SortName"), ("SortOrder", "Ascending"), ("IncludeItemTypes", scope.itemTypes)
        ]))
    }

    func homeGenreRequest(options: FederatedHomeGenres.Options, offset: Int, limit: Int) throws -> URLRequest {
        try server.request(path: ["Genres"], query: query([
            ("UserId", server.session.userID), ("Recursive", "true"), ("SortBy", options.rowSort.rawValue),
            ("SortOrder", options.sortOrder),
            ("IncludeItemTypes", options.videoScope.itemTypes), ("StartIndex", String(max(0, offset))),
            ("Limit", String(limit)), ("Fields", "ItemCounts,PrimaryImageAspectRatio")
        ]))
    }

    func homeGenrePage(options: FederatedHomeGenres.Options, offset: Int, limit: Int) async throws -> FederatedHomeGenres.Page {
        let data = try await server.send(homeGenreRequest(options: options, offset: offset, limit: limit))
        let page = try JSONDecoder().decode(MediaGenres.self, from: data)
        let rawCount = page.items.count
        let nextOffset = offset + rawCount
        let more = rawCount > 0 && (page.total.map { nextOffset < $0 } ?? (rawCount >= limit))
        return .init(genres: Self.mediaGenres(page.items, scope: options.videoScope, sort: options.rowSort),
                     nextOffset: more ? nextOffset : nil)
    }

    func discoveredJellyfinHomeGenres(scope: GenreScope) async throws -> [GenreCategory] {
        guard server.session.kind == .jellyfin else { return [] }
        let options = FederatedHomeGenres.Options(scope: scope)
        var offset = 0
        var seen = Set<String>()
        var genres: [GenreCategory] = []
        while true {
            let page = try await homeGenrePage(options: options, offset: offset, limit: 250)
            try Task.checkCancellation()
            let additions = page.genres.filter { seen.insert($0.id.lowercased()).inserted }
            genres.append(contentsOf: additions)
            guard !additions.isEmpty, let next = page.nextOffset, next > offset else { return genres }
            offset = next
        }
    }

    func discoveredJellyfinHomeGenreMembers(_ genre: GenreCategory, scope: GenreScope,
                                           options: FederatedHomeGenres.Options, offset: Int = 0) async throws -> MediaPage {
        let request = try discoveredJellyfinHomeGenreMembersRequest(genre, scope: scope, options: options, offset: offset)
        return try JSONDecoder().decode(MediaPage.self, from: await server.send(request))
    }

    func discoveredJellyfinHomeGenreMembersRequest(_ genre: GenreCategory, scope: GenreScope,
                                                  options: FederatedHomeGenres.Options, offset: Int = 0) throws -> URLRequest {
        guard server.session.kind == .jellyfin else { throw MediaServerError.invalidURL }
        return try catalogItemsRequest(parentID: nil, genre: genre, scope: scope, offset: offset,
                                       sortBy: options.rowSort.rawValue, sortOrder: options.sortOrder,
                                       fields: LibrarySort.title.browseCardFields, filters: [],
                                       limit: FederatedHomeGenres.pageSize, excludesEpisodes: true)
    }

    func homeGenreArtworkRequest(genre: GenreCategory, scope: GenreScope) throws -> URLRequest {
        if server.session.kind == .plex {
            guard let key = genre.providerGenreKey else { throw MediaServerError.invalidURL }
            return try plexRequest("/library/all", query: query([
                ("genre", key), ("type", scope.plexTypes), ("sort", "random"),
                ("X-Plex-Container-Start", "0"), ("X-Plex-Container-Size", "10")
            ]))
        }
        return try server.request(path: ["Users", server.session.userID, "Items"], query: query([
            ("GenreIds", genre.id), ("Recursive", "true"), ("IncludeItemTypes", scope.itemTypes),
            ("ExcludeItemTypes", "Episode"), ("SortBy", "Random"), ("SortOrder", "Ascending"),
            ("Limit", "10"), ("EnableImageTypes", "Primary"), ("ImageTypeLimit", "1")
        ]))
    }

    func homeGenreArtwork(for genre: GenreCategory, scope: GenreScope) async -> URL? {
        let data: Data?
        if genre.hasPortraitArtwork {
            data = nil
        } else {
            data = try? await server.send(homeGenreArtworkRequest(genre: genre, scope: scope))
        }
        return homeGenreArtworkURL(for: genre, from: data, scope: scope)
    }

    func homeGenreArtworkURL(for genre: GenreCategory, from data: Data?, scope: GenreScope) -> URL? {
        if genre.hasPortraitArtwork { return primaryArtwork(id: genre.id, tag: genre.primaryImageTag) }

        let types = Set(scope.itemTypes.components(separatedBy: ","))
        if let data {
            if server.session.kind == .plex {
                let endpoint = MediaServer.Endpoint.items(parentID: nil, startIndex: 0, sort: .title, filter: .all)
                if let page = try? PlexCatalog.decodePage(data, endpoint: endpoint) {
                    for item in page.items.prefix(10) where types.contains(item.type) {
                        if let tag = item.imageTags?["Primary"], !tag.isEmpty,
                           let image = server.artwork(for: item, wide: false) { return image }
                    }
                }
            } else if let page = try? JSONDecoder().decode(GenreArtworkSamples.self, from: data) {
                for item in page.items.prefix(10) where types.contains(item.type ?? "") {
                    if let image = primaryArtwork(id: item.id, tag: item.primaryTag) { return image }
                }
            }
        }
        return primaryArtwork(id: genre.id, tag: genre.primaryImageTag)
    }

    private func primaryArtwork(id: String?, tag: String?) -> URL? {
        guard let id, !id.isEmpty, let tag, !tag.isEmpty else { return nil }
        let item = MediaItem(id: id, name: "", type: "", imageTags: ["Primary": tag])
        return server.artwork(for: item, wide: false)
    }

    func itemRequest(parentID: String?, genre: GenreCategory, scope: GenreScope, offset: Int,
                     sort: LibrarySort, filter: LibraryFilter, browseFilters: LibraryBrowseFilters? = nil,
                     limit: Int = MediaServer.pageSize, excludesEpisodes: Bool = false,
                     includesGroupingMetadata: Bool = false, collapsesCollections: Bool = false) throws -> URLRequest {
        if server.session.kind == .plex {
            let browsing = try PlexCatalog.route(for: .items(parentID: parentID, startIndex: offset, sort: sort, filter: filter,
                                                              browseFilters: browseFilters))
            let filters = browsing.query.filter { $0.name != "type" }
            let genreValue = parentID == nil ? genre.name : genre.id
            return try plexRequest(browsing.path, query: filters + query([("type", scope.plexTypes), ("genre", genreValue)]))
        }
        let includesStudios = includesGroupingMetadata && server.session.kind == .jellyfin
            && parentID?.isEmpty == false && (scope == .movies || scope == .shows)
        let fields = includesStudios ? sort.browseCardFields + ",Studios" : sort.browseCardFields
        let collapses = collapsesCollections && server.session.kind == .jellyfin && parentID?.isEmpty == false &&
            !genre.id.isEmpty && (scope == .movies || scope == .shows) && filter == .all &&
            (browseFilters ?? .init()) == .init()
        return try catalogItemsRequest(parentID: parentID, genre: genre, scope: scope, offset: offset,
                                       sortBy: sort.mediaSortKey, sortOrder: sort.mediaSortOrder, fields: fields,
                                       filters: filter.queryItems(for: server.session.kind, browseFilters: browseFilters),
                                       limit: limit, excludesEpisodes: excludesEpisodes, collapsesCollections: collapses)
    }

    func collectionMembersRequest(collectionID: String, genre: GenreCategory, scope: GenreScope, offset: Int) throws -> URLRequest {
        guard server.session.kind == .jellyfin, !collectionID.isEmpty, !genre.id.isEmpty,
              scope == .movies || scope == .shows else { throw MediaServerError.invalidURL }
        return try catalogItemsRequest(parentID: collectionID, genre: genre, scope: scope, offset: offset,
                                       sortBy: LibrarySort.title.mediaSortKey, sortOrder: LibrarySort.title.mediaSortOrder,
                                       fields: LibrarySort.title.browseCardFields, filters: [], limit: MediaServer.pageSize,
                                       excludesEpisodes: false, recursive: false)
    }

    func movieCollectionPlaybackRequest(collectionID: String, genre: GenreCategory) throws -> URLRequest {
        guard server.session.kind == .jellyfin, !server.session.userID.isEmpty, !server.session.token.isEmpty,
              !collectionID.isEmpty, !genre.id.isEmpty else { throw MediaServerError.invalidURL }
        return try catalogItemsRequest(parentID: collectionID, genre: genre, scope: .movies, offset: 0,
            sortBy: LibrarySort.title.mediaSortKey, sortOrder: LibrarySort.title.mediaSortOrder,
            fields: LibrarySort.title.browseCardFields + ",UserData,MediaSources", filters: [], limit: nil,
            excludesEpisodes: false, recursive: false)
    }

    // A single complete response gives playback one ordered membership snapshot.
    static func completeMovieCollectionPlaybackMembers(_ page: MediaPage) throws -> [MediaItem] {
        guard page.total == page.items.count,
              page.items.allSatisfy({ $0.type == "Movie" && !$0.id.isEmpty && !$0.hasChildren }),
              Set(page.items.map { $0.id.lowercased() }).count == page.items.count else {
            throw MediaServerError.invalidResponse
        }
        return page.items
    }

    @MainActor
    func collectionMembers(collectionID: String, genre: GenreCategory, scope: GenreScope,
                           whileCurrent: () -> Bool) async throws -> [MediaItem] {
        var members: [MediaItem] = []
        var seen = Set<String>()
        var offset = 0
        while true {
            try Task.checkCancellation()
            guard whileCurrent() else { throw CancellationError() }
            let request = try collectionMembersRequest(collectionID: collectionID, genre: genre, scope: scope, offset: offset)
            let page = try JSONDecoder().decode(MediaPage.self, from: await server.send(request))
            try Task.checkCancellation()
            guard whileCurrent() else { throw CancellationError() }
            guard page.items.allSatisfy({ $0.type == scope.itemTypes }) else { throw MediaServerError.invalidResponse }
            let additions = page.items.filter { seen.insert($0.id).inserted }
            guard !additions.isEmpty else { return members }
            members.append(contentsOf: additions)
            offset += page.items.count
            if page.total.map({ offset >= $0 }) ?? (page.items.count < MediaServer.pageSize) { return members }
        }
    }

    private func catalogItemsRequest(parentID: String?, genre: GenreCategory, scope: GenreScope, offset: Int,
                                     sortBy: String, sortOrder: String, fields: String, filters: [URLQueryItem],
                                     limit: Int?, excludesEpisodes: Bool, recursive: Bool = true,
                                     collapsesCollections: Bool = false) throws -> URLRequest {
        let parameters = query([
            ("ParentId", parentID), ("Recursive", recursive ? "true" : "false"),
            ("IncludeItemTypes", collapsesCollections ? scope.itemTypes + ",BoxSet" : scope.itemTypes),
            ("GenreIds", genre.id), ("ExcludeItemTypes", excludesEpisodes ? "Episode" : nil),
            ("CollapseBoxSetItems", collapsesCollections ? "true" : nil),
            ("StartIndex", String(max(0, offset))), ("Limit", limit.map(String.init)),
            ("SortBy", sortBy), ("SortOrder", sortOrder), ("Fields", fields), ("EnableTotalRecordCount", "true")
        ])
        return try server.request(path: ["Users", server.session.userID, "Items"], query: parameters + filters)
    }

    static func decodeGenres(_ data: Data, kind: ServerKind, scope: GenreScope) throws -> [GenreCategory] {
        let decoder = JSONDecoder()
        let entries: [GenreCategory]
        if kind == .plex {
            entries = try decoder.decode(PlexGenres.self, from: data).container.directory?.map {
                GenreCategory(id: $0.key, name: $0.title, count: nil)
            } ?? []
        } else {
            entries = Self.mediaGenres(try decoder.decode(MediaGenres.self, from: data).items, scope: scope)
        }
        var seen = Set<String>()
        return entries.filter { !$0.id.isEmpty && !$0.name.isEmpty && seen.insert($0.id).inserted }
    }

    private static func mediaGenres(_ entries: [MediaGenres.Entry], scope: GenreScope,
                                    sort: HomeStudioShelf.Sort = .name) -> [GenreCategory] {
        entries.compactMap { genre in
            let count = genre.count(in: scope)
            guard !genre.id.isEmpty, !genre.name.isEmpty, count != 0 else { return nil }
            return GenreCategory(id: genre.id, name: genre.name, count: count,
                                 primaryImageTag: genre.primaryTag, primaryImageAspectRatio: genre.primaryImageAspectRatio,
                                 sortValue: genre.sortValue(sort))
        }
    }

    func allGenres(libraries: [MediaItem], scope: GenreScope = .moviesAndShows) async throws -> [GenreCategory] {
        if server.session.kind != .plex { return try await genres(parentID: nil, scope: scope) }
        let collectionTypes = switch scope {
        case .movies: ["movies"]
        case .shows: ["tvshows"]
        default: ["movies", "tvshows"]
        }
        let sections = libraries.filter { collectionTypes.contains($0.collectionType ?? "") }
        guard !sections.isEmpty else { return [] }
        let results = await withTaskGroup(of: (Int, [GenreCategory])?.self) { group in
            for (index, library) in sections.enumerated() {
                let scope: GenreScope = library.collectionType == "movies" ? .movies : .shows
                group.addTask {
                    guard let values = try? await genres(parentID: library.id, scope: scope) else { return nil }
                    return (index, values)
                }
            }
            var loaded: [(Int, [GenreCategory])] = []
            for await section in group { if let section { loaded.append(section) } }
            return loaded.sorted { $0.0 < $1.0 }
        }
        try Task.checkCancellation()
        guard !results.isEmpty else { throw MediaServerError.invalidResponse }
        return Self.mergePlexGenres(results.flatMap(\.1))
    }

    static func mergePlexGenres(_ genres: [GenreCategory]) -> [GenreCategory] {
        let locale = Locale(identifier: "en_US_POSIX")
        var known = Set<String>()
        return genres.compactMap { genre -> GenreCategory? in
            let name = genre.name.trimmingCharacters(in: .whitespacesAndNewlines)
            let key = name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: locale)
            guard !key.isEmpty, known.insert(key).inserted else { return nil }
            return GenreCategory(id: key, name: name, count: nil, providerGenreKey: genre.id)
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private func plexSection(_ parentID: String) throws -> String {
        let prefix = "plex-section:"
        guard parentID.hasPrefix(prefix) else { throw MediaServerError.invalidURL }
        let section = parentID.dropFirst(prefix.count)
        guard !section.isEmpty, section.utf8.allSatisfy({ (48...57).contains($0) }) else {
            throw MediaServerError.invalidURL
        }
        return "/library/sections/\(section)"
    }

    private func plexRequest(_ path: String, query: [URLQueryItem]) throws -> URLRequest {
        var request = URLRequest(url: try PlexCatalog.url(base: server.session.baseURL, path: path, query: query))
        server.authorize(&request)
        return request
    }

    private func query(_ parameters: [(String, String?)]) -> [URLQueryItem] {
        parameters.compactMap { name, value in value.map { URLQueryItem(name: name, value: $0) } }
    }
}

private struct MediaGenres: Decodable {
    let items: [Entry]
    let total: Int?
    enum CodingKeys: String, CodingKey { case items = "Items", total = "TotalRecordCount" }

    struct Entry: Decodable {
        let id: String
        let name: String
        let movies: Int?
        let shows: Int?
        let albums: Int?
        let songs: Int?
        let primaryImageTag: String?
        let primaryImageAspectRatio: Double?
        let imageTags: [String: String]?
        let dateCreated: String?
        let premiereDate: String?
        let runtimeTicks: Int64?
        let communityRating: Double?
        let criticScore: MediaItem.CriticScore?

        func sortValue(_ sort: HomeStudioShelf.Sort) -> Double? {
            guard sort != .name && sort != .random else { return nil }
            var item = MediaItem(id: id, name: name, type: "Genre")
            item.dateCreated = dateCreated
            item.premiereDate = premiereDate
            item.runtimeTicks = runtimeTicks
            item.communityRating = communityRating
            item.criticScore = criticScore
            let value = sort.value(item)
            return value.isFinite ? value : nil
        }

        var primaryTag: String? {
            [imageTags?["Primary"], primaryImageTag].compactMap { $0 }.first { !$0.isEmpty }
        }

        enum CodingKeys: String, CodingKey {
            case id = "Id", name = "Name", movies = "MovieCount", shows = "SeriesCount"
            case albums = "AlbumCount", songs = "SongCount"
            case dateCreated = "DateCreated", premiereDate = "PremiereDate", runtimeTicks = "RunTimeTicks"
            case communityRating = "CommunityRating", criticScore = "CriticRating"
            case primaryImageTag = "PrimaryImageTag", primaryImageAspectRatio = "PrimaryImageAspectRatio", imageTags = "ImageTags"
        }

        func count(in scope: GenreScope) -> Int? {
            switch scope {
            case .movies: return movies
            case .shows: return shows
            case .moviesAndShows:
                if let movies, let shows, movies >= 0, shows >= 0 {
                    let result = movies.addingReportingOverflow(shows)
                    return result.overflow ? nil : result.partialValue
                }
                return nil
            case .albums: return albums
            case .songs: return songs
            case .books, .video: return nil
            }
        }
    }
}

private struct GenreArtworkSamples: Decodable {
    let items: [Entry]
    enum CodingKeys: String, CodingKey { case items = "Items" }

    struct Entry: Decodable {
        let id: String?
        let type: String?
        let primaryImageTag: String?
        let imageTags: [String: String]?

        var primaryTag: String? {
            [primaryImageTag, imageTags?["Primary"]].compactMap { $0 }.first { !$0.isEmpty }
        }

        enum CodingKeys: String, CodingKey {
            case id = "Id", type = "Type", primaryImageTag = "PrimaryImageTag", imageTags = "ImageTags"
        }
    }
}

private struct PlexGenres: Decodable {
    let container: Container
    enum CodingKeys: String, CodingKey { case container = "MediaContainer" }

    struct Container: Decodable {
        let directory: [Entry]?
        enum CodingKeys: String, CodingKey { case directory = "Directory" }
    }

    struct Entry: Decodable {
        let key: String
        let title: String

        enum CodingKeys: String, CodingKey { case key, title }

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            if let string = try? values.decode(String.self, forKey: .key) {
                key = string
            } else {
                key = String(try values.decode(Int.self, forKey: .key))
            }
            title = try values.decode(String.self, forKey: .title)
        }
    }
}
