import Foundation

struct StudioBrowser: Sendable {
    struct Page: Sendable {
        let studios: [MediaItem]
        let nextOffset: Int?
    }

    struct SelectionCatalog: Sendable {
        let movies: [MediaItem]
        let series: [MediaItem]
        let all: [MediaItem]

        init(movies: [MediaItem], series: [MediaItem]) {
            self.movies = movies
            self.series = series
            var seen = Set<String>()
            all = (movies + series).filter { seen.insert($0.id).inserted }
                .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        }

        var ids: Set<String> { Set(all.map(\.id)) }

        func studios(in scope: GenreScope) -> [MediaItem] {
            switch scope {
            case .movies: movies
            case .shows: series
            default: all
            }
        }
    }

    let server: MediaServer

    func studiosRequest(section: String?, media: GenreScope?, options: HomeStudioShelf.Options, offset: Int, limit: Int,
                        includesFields: Bool = true) throws -> URLRequest {
        if server.session.kind == .plex {
            guard let section, let key = PlexCatalog.sectionKey(section) else { throw MediaServerError.invalidURL }
            let types = media?.itemTypes.components(separatedBy: ",").compactMap(PlexCatalog.itemTypeNumber)
            return try plexRequest("/library/sections/\(key)/studio", query: query([("type", types?.joined(separator: ","))]))
        }
        return try server.request(path: ["Studios"], query: query([
            ("ParentId", section), ("UserId", server.session.userID), ("Recursive", "true"),
            ("SortBy", options.sort.rawValue), ("SortOrder", options.descending ? "Descending" : "Ascending"),
            ("StartIndex", String(max(0, offset))), ("Limit", String(limit)), ("IncludeItemTypes", media?.itemTypes),
            ("Fields", includesFields ? "ItemCounts,PrimaryImageAspectRatio" : nil)
        ]))
    }

    func page(options: HomeStudioShelf.Options, offset: Int, limit: Int, media: GenreScope? = nil) async throws -> Page {
        if server.session.kind == .plex {
            let sections = try await server.page(.libraries).items
            var visited = Set<String>()
            var studios: [MediaItem] = []
            for section in sections {
                try Task.checkCancellation()
                if let request = try? studiosRequest(section: section.id, media: media, options: options, offset: 0, limit: limit),
                   let data = try? await server.send(request),
                   let response = try? JSONDecoder().decode(PlexStudios.self, from: data) {
                    studios += (response.container.directory ?? []).compactMap { entry in
                        guard !entry.key.isEmpty, !entry.title.isEmpty, visited.insert(entry.key).inserted else { return nil }
                        return MediaItem(id: entry.key, name: entry.title, type: "Studio")
                    }
                }
            }
            let sorted = options.sorted(studios, key: { $0 })
            let cards = Array(sorted.dropFirst(max(0, offset)).prefix(limit))
            let next = offset + cards.count
            return Page(studios: cards, nextOffset: cards.isEmpty || next >= sorted.count ? nil : next)
        }

        let request = try studiosRequest(section: nil, media: media, options: options, offset: offset, limit: limit)
        let data: Data
        do {
            data = try await server.send(request)
        } catch MediaServerError.http(let status) where status == 400 || status >= 500 {
            data = try await server.send(studiosRequest(section: nil, media: media, options: options,
                                                        offset: offset, limit: limit, includesFields: false))
        }
        let page = try JSONDecoder().decode(StudioPage.self, from: data)
        let rawCount = page.items.count
        let next = offset + rawCount
        let more = rawCount > 0 && (page.total.map { next < $0 } ?? (rawCount >= limit))
        let studios = page.items.compactMap(\.item).filter {
            !$0.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        return Page(studios: studios, nextOffset: more ? next : nil)
    }

    func selectionCatalog() async throws -> SelectionCatalog {
        async let movies = allSelectionStudios(media: .movies)
        async let series = allSelectionStudios(media: .shows)
        return try await SelectionCatalog(movies: movies, series: series)
    }

    private func allSelectionStudios(media: GenreScope) async throws -> [MediaItem] {
        var all: [MediaItem] = []
        var seen = Set<String>()
        var offset = 0
        while true {
            try Task.checkCancellation()
            let page = try await page(options: .init(), offset: offset, limit: 200, media: media)
            let additions = page.studios.filter { seen.insert($0.id).inserted }
            all.append(contentsOf: additions)
            guard !additions.isEmpty, let next = page.nextOffset, next > offset else { return all }
            offset = next
        }
    }

    func itemsRequest(studio: String, offset: Int, sort: LibrarySort, filters: LibraryBrowseFilters) throws -> URLRequest {
        if server.session.kind == .plex {
            let endpoint = MediaServer.Endpoint.items(parentID: nil, startIndex: offset, sort: sort, filter: .all, browseFilters: filters)
            let route = try PlexCatalog.route(for: endpoint)
            return try plexRequest(route.path, query: route.query.filter { $0.name != "type" } +
                                   query([("type", "1,2"), ("studio", studio)]))
        }
        return try server.request(path: ["Users", server.session.userID, "Items"], query: query([
            ("Studios", studio), ("Recursive", "true"), ("IncludeItemTypes", "Movie,Series"),
            ("ExcludeItemTypes", "Playlist,Episode,Season,Folder"),
            (server.session.kind == .emby ? "GroupItemsIntoCollections" : "CollapseBoxSetItems", "false"),
            ("StartIndex", String(max(0, offset))), ("Limit", String(MediaServer.pageSize)),
            ("SortBy", sort.mediaSortKey), ("SortOrder", sort.mediaSortOrder),
            ("Fields", sort.browseCardFields), ("EnableTotalRecordCount", "true")
        ]) + filters.requests(for: server.session.kind))
    }

    func items(studio: String, offset: Int, sort: LibrarySort, filters: LibraryBrowseFilters) async throws -> MediaPage {
        let data = try await server.send(itemsRequest(studio: studio, offset: offset, sort: sort, filters: filters))
        if server.session.kind == .plex {
            return try PlexCatalog.decodePage(data, endpoint: .items(parentID: nil, startIndex: offset, sort: sort, filter: .all))
        }
        return try JSONDecoder().decode(MediaPage.self, from: data)
    }

    func logosRequest() throws -> URLRequest? {
        guard server.session.kind != .plex else { return nil }
        return try server.request(path: ["Moonfin", "Tmdb", "StudioLogos"])
    }

    func logos() async -> [String: URL] {
        guard let request = try? logosRequest(), let data = try? await server.send(request),
              let logos = try? Self.decodeLogos(data) else { return [:] }
        return logos
    }

    static func decodeLogos(_ data: Data) throws -> [String: URL] {
        let payload = try JSONDecoder().decode(StudioLogos.self, from: data)
        guard payload.success == true, payload.error == nil else { return [:] }
        return (payload.companies ?? []).reduce(into: [:]) { logos, company in
            guard let name = company.name, let logo = company.logo, !logoKey(name).isEmpty,
                  let address = URLComponents(string: logo), address.scheme?.lowercased() == "https",
                  address.host?.lowercased() == "image.tmdb.org", address.path.hasPrefix("/t/p/"),
                  address.user == nil, address.password == nil, address.port == nil, address.query == nil,
                  let url = address.url else { return }
            logos[logoKey(name)] = url
        }
    }

    func artwork(for studio: MediaItem, logos: [String: URL]) -> URL? {
        if let url = logos[Self.logoKey(studio.name)] { return url }
        if let tag = studio.imageTags?["Primary"], !tag.isEmpty,
           let primary = server.artwork(for: studio, wide: false) { return primary }
        guard server.session.kind != .plex, let tag = studio.imageTags?["Thumb"], !tag.isEmpty else { return nil }
        return try? server.request(path: ["Items", studio.id, "Images", "Thumb"], query: query([
            ("maxWidth", "640"), ("quality", "88"), ("tag", tag), (server.session.kind.artworkTokenParameter, server.session.token)
        ])).url
    }

    private static func logoKey(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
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

private struct StudioPage: Decodable {
    struct Entry: Decodable {
        let item: MediaItem?

        init(from decoder: any Decoder) throws {
            var studio = try? MediaItem(from: decoder)
            if let row = try? ExternalChartWire(decoder), let primary = row.text("PrimaryImageTag"),
               studio?.imageTags?["Primary"] == nil {
                var tags = studio?.imageTags ?? [:]
                tags["Primary"] = primary
                studio?.imageTags = tags
            }
            item = studio
        }
    }

    let items: [Entry]
    let total: Int?
    enum CodingKeys: String, CodingKey { case items = "Items", total = "TotalRecordCount" }
}

private struct PlexStudios: Decodable {
    struct Entry: Decodable {
        let key: String
        let title: String

        enum CodingKeys: String, CodingKey { case key, title }

        init(from decoder: any Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            key = (try? fields.decode(String.self, forKey: .key)) ?? (try? fields.decode(Int.self, forKey: .key).description) ?? ""
            title = try fields.decode(String.self, forKey: .title)
        }
    }

    struct Container: Decodable {
        let directory: [Entry]?
        enum CodingKeys: String, CodingKey { case directory = "Directory" }
    }

    let container: Container
    enum CodingKeys: String, CodingKey { case container = "MediaContainer" }
}

private struct StudioLogos: Decodable {
    struct Company: Decodable {
        let name: String?
        let logo: String?

        init(from decoder: any Decoder) throws {
            let values = try? ExternalChartWire(decoder)
            name = values?.text("name")
            logo = values?.text("logoUrl")
        }
    }

    let success: Bool?
    let error: String?
    let companies: [Company]?
}
