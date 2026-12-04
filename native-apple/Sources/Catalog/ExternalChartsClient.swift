import Foundation

struct ExternalChartsClient: Sendable {
    let server: MediaServer
    var companion: PlexMoonbaseEndpoint? = nil
    private let libraryIndex: ExternalChartLibraryIndex?

    init(server: MediaServer, companion: PlexMoonbaseEndpoint? = nil, libraryIndex: ExternalChartLibraryIndex? = nil) {
        self.server = server
        self.companion = companion
        self.libraryIndex = libraryIndex
    }

    init(context: MoonbaseFeatureContext, libraryIndex: ExternalChartLibraryIndex? = nil) {
        self.init(server: MediaServer(session: context.session), companion: context.companion, libraryIndex: libraryIndex)
    }

    private var connection: MoonbaseFeatureConnection { .init(server: server, companion: companion) }
    var seerr: SeerrClient { .init(server: server, companion: companion) }

    func availability() async throws -> ExternalChartsAvailability {
        let ping = try request(path: ["Moonfin", "Ping"])
        let decoder = JSONDecoder()
        let status = try decoder.decode(ExternalChartsAvailability.self, from: await connection.send(ping))
        if server.session.kind == .plex, status.installed != true { throw MediaServerError.invalidResponse }
        guard status.installed != false, status.syncEnabled != false, !status.tmdb || !status.mdblist else { return status }
        // The chart handler resolves existing account keys on Moonbase. This
        // check keeps only availability flags and never stores the keys.
        if let profile = try? request(path: ["Moonfin", "Settings", "Resolved", "global"]),
           let data = try? await connection.send(profile),
           let keys = try? decoder.decode(ExternalChartProfileKeys.self, from: data) {
            return status.addingPersonalKeys(keys)
        }
        return status
    }

    func request(chart: ExternalChart, region: String?, language: String?, refresh: Bool = false) throws -> URLRequest {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let parameters = try encoder.encode(chart.parameters(region: region))
        var query = [URLQueryItem(name: "source", value: chart.source.rawValue),
                     URLQueryItem(name: "type", value: chart.type),
                     URLQueryItem(name: "params", value: String(decoding: parameters, as: UTF8.self))]
        if let language, !language.isEmpty { query.append(URLQueryItem(name: "language", value: language)) }
        if refresh { query.append(URLQueryItem(name: "refresh", value: "true")) }
        if server.session.kind == .plex { query.append(URLQueryItem(name: "includeLocalItemIds", value: "true")) }
        return try request(path: ["Moonfin", "CustomRows", "Items"], query: query)
    }

    func load(chart: ExternalChart, region: String?, language: String?, refresh: Bool = false) async throws -> [ExternalChartTitle] {
        let request = try request(chart: chart, region: region, language: language, refresh: refresh)
        let titles = try Self.decode(await connection.send(request))
        return chart.sorting.apply(to: titles, order: chart.order)
    }

    func mediaBarArtworkRequest(for title: ExternalChartTitle, requiresGenres: Bool = false) throws -> URLRequest? {
        guard title.backdropURL == nil || (requiresGenres && title.genres.isEmpty) else { return nil }
        let id: URLQueryItem
        if let tmdb = title.tmdbID, tmdb > 0 {
            id = URLQueryItem(name: "tmdbId", value: String(tmdb))
        } else if let imdb = title.imdbID?.validIMDbID {
            id = URLQueryItem(name: "imdbId", value: imdb)
        } else {
            return nil
        }
        var request = try request(path: ["Moonfin", "Tmdb", "Details"], query: [
            URLQueryItem(name: "type", value: title.kind.rawValue), id
        ])
        request.timeoutInterval = 10
        return request
    }

    func mediaBarDetails(for title: ExternalChartTitle, requiresGenres: Bool) async throws -> ExternalChartMediaBarDetails? {
        guard let request = try mediaBarArtworkRequest(for: title, requiresGenres: requiresGenres) else { return nil }
        return try JSONDecoder().decode(ExternalChartMediaBarDetails.self, from: await connection.send(request))
    }

    func ownedTitles(_ titles: [ExternalChartTitle]) async throws -> [String: MediaItem] {
        guard !titles.isEmpty else { return [:] }
        let candidates: [MediaItem]
        switch server.session.kind {
        case .plex:
            return [:]
        case .emby:
            candidates = try await readLibraryBatches(embyProviderMatchRequests(for: titles))
        case .jellyfin:
            let index = libraryIndex ?? ExternalChartLibraryIndex()
            let indexed = try await index.candidates(for: titles, session: server.session) { offset in
                try await libraryPage(libraryProviderPageRequest(at: offset))
            }
            var seen = Set<String>()
            let ids = titles.flatMap { indexed[$0.id] ?? [] }
                .filter { !$0.isEmpty && !$0.contains(",") && seen.insert($0).inserted }
            let hydrated = try await readLibraryBatches(Self.batches(ids).map(libraryHydrationRequest))
            let byID = Dictionary(hydrated.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            candidates = ids.compactMap { byID[$0] }
        }
        return Self.libraryCopies(for: titles, candidates: candidates)
    }

    static func libraryCopies(for titles: [ExternalChartTitle], candidates: [MediaItem]) -> [String: MediaItem] {
        var byProvider: [String: MediaItem] = [:]
        for item in candidates {
            for key in item.chartLibraryProviderKeys where byProvider[key] == nil { byProvider[key] = item }
        }
        var found: [String: MediaItem] = [:]
        for title in titles {
            if let item = title.libraryProviderKeys.lazy.compactMap({ byProvider[$0] }).first {
                found[title.id] = item
            }
        }
        return found
    }

    private static func batches(_ values: [String]) -> [[String]] {
        stride(from: 0, to: values.count, by: 100).map { start in
            Array(values[start..<min(start + 100, values.count)])
        }
    }

    private func readLibraryBatches(_ requests: [URLRequest]) async throws -> [MediaItem] {
        let pages = await withTaskGroup(of: (Int, [MediaItem]).self) { tasks in
            for (index, request) in requests.enumerated() {
                tasks.addTask { (index, (try? await libraryPage(request).items) ?? []) }
            }
            var results = Array(repeating: [MediaItem](), count: requests.count)
            for await (index, items) in tasks { results[index] = items }
            return results
        }
        try Task.checkCancellation()
        return pages.flatMap { $0 }
    }

    func libraryHydrationRequest(ids: [String]) throws -> URLRequest {
        guard server.session.kind == .jellyfin, (1...100).contains(ids.count),
              ids.allSatisfy({ !$0.isEmpty && !$0.contains(",") }) else { throw MediaServerError.invalidURL }
        return try libraryRequest(types: "Movie,Series", limit: ids.count, filters: [
            .init(name: "Ids", value: ids.joined(separator: ",")),
            .init(name: "EnableImageTypes", value: "Primary"),
            .init(name: "ImageTypeLimit", value: "1")
        ])
    }

    func embyProviderMatchRequests(for titles: [ExternalChartTitle]) throws -> [URLRequest] {
        guard server.session.kind == .emby else { return [] }
        var seen = Set<String>()
        let ids = titles.flatMap(embyProviderIDs).filter { seen.insert($0).inserted }
        return try Self.batches(ids).map { batch in
            try libraryRequest(types: "Movie,Series", limit: batch.count * 2, filters: [
                .init(name: "AnyProviderIdEquals", value: batch.joined(separator: ",")),
                .init(name: "EnableImageTypes", value: "Primary"),
                .init(name: "ImageTypeLimit", value: "1")
            ])
        }
    }

    func ownedTitle(_ title: ExternalChartTitle) async throws -> MediaItem? {
        try Task.checkCancellation()
        let session = server.session
        guard !session.token.isEmpty, !session.userID.isEmpty else { throw MediaServerError.http(401) }
        let trustsMappedID = session.kind == .plex || title.libraryProviderKeys.isEmpty
        if let id = title.localItemID,
           let item = try await checkedLibraryItem(id, matching: title, trustsMappedID: trustsMappedID) {
            return item
        }
        guard !title.libraryProviderKeys.isEmpty else { return nil }
        switch session.kind {
        case .plex:
            return nil
        case .emby:
            guard let request = try embyProviderMatchRequest(for: title) else { return nil }
            let page = try await libraryPage(request)
            return page.items.prefix(title.libraryProviderKeys.count * 2).first(where: title.matchesLibraryItem)
        case .jellyfin:
            let search = URLQueryItem(name: "SearchTerm", value: title.title)
            let page = try await libraryPage(libraryRequest(types: title.libraryType, limit: 24, filters: [search]))
            if let matching = page.items.first(where: title.matchesLibraryItem) { return matching }
            let index = libraryIndex ?? ExternalChartLibraryIndex()
            let candidateIDs = try await index.candidates(for: title, session: session) { offset in
                try await libraryPage(libraryProviderPageRequest(at: offset))
            }
            for id in candidateIDs {
                if let item = try await checkedLibraryItem(id, matching: title) { return item }
            }
            return nil
        }
    }

    func libraryProviderPageRequest(at offset: Int) throws -> URLRequest {
        guard server.session.kind == .jellyfin, offset >= 0 else { throw MediaServerError.invalidResponse }
        return try libraryRequest(types: "Movie,Series", limit: 1000, filters: [
            URLQueryItem(name: "ImageTypeLimit", value: "0"), URLQueryItem(name: "StartIndex", value: String(offset))
        ])
    }

    func embyProviderMatchRequest(for title: ExternalChartTitle) throws -> URLRequest? {
        guard server.session.kind == .emby else { return nil }
        let ids = embyProviderIDs(for: title)
        guard !ids.isEmpty else { return nil }
        let filter = URLQueryItem(name: "AnyProviderIdEquals", value: ids.joined(separator: ","))
        return try libraryRequest(types: title.libraryType, limit: ids.count * 2, filters: [filter])
    }

    private func embyProviderIDs(for title: ExternalChartTitle) -> [String] {
        [title.tmdbID.map { "tmdb.\($0)" }, title.imdbID.map { "imdb.\($0)" }].compactMap { $0 }
    }

    private func libraryRequest(types: String, limit: Int, filters: [URLQueryItem]) throws -> URLRequest {
        let session = server.session
        guard !session.token.isEmpty, !session.userID.isEmpty else { throw MediaServerError.http(401) }
        let query = [URLQueryItem(name: "Recursive", value: "true"),
                     URLQueryItem(name: "IncludeItemTypes", value: types),
                     URLQueryItem(name: "Fields", value: "ProviderIds"),
                     URLQueryItem(name: "EnableTotalRecordCount", value: "false"),
                     URLQueryItem(name: "Limit", value: String(limit))] + filters
        return try server.request(path: ["Users", session.userID, "Items"], query: query)
    }

    private func libraryPage(_ request: URLRequest) async throws -> MediaPage {
        try Task.checkCancellation()
        let page = try JSONDecoder().decode(MediaPage.self, from: await server.send(request))
        try Task.checkCancellation()
        return page
    }

    private func checkedLibraryItem(_ id: String, matching title: ExternalChartTitle, trustsMappedID: Bool = false) async throws -> MediaItem? {
        try Task.checkCancellation()
        do {
            let item = try await server.item(id)
            try Task.checkCancellation()
            guard item.id == id else { return nil }
            let matches = trustsMappedID ? title.matchesMappedLibraryItem(item) : title.matchesLibraryItem(item)
            return matches ? item : nil
        } catch MediaServerError.http(401) {
            throw MediaServerError.http(401)
        } catch {
            try Task.checkCancellation()
            return nil
        }
    }

    private func request(path: [String], query: [URLQueryItem] = []) throws -> URLRequest {
        guard !server.session.token.isEmpty else { throw MediaServerError.http(401) }
        var request = try connection.request(path: path, query: query)
        if let authorization = request.value(forHTTPHeaderField: "Authorization"), authorization.hasPrefix("Emby ") {
            request.setValue("MediaBrowser " + authorization.dropFirst("Emby ".count), forHTTPHeaderField: "Authorization")
        }
        return request
    }

    static func decode(_ data: Data) throws -> [ExternalChartTitle] {
        let response = try JSONDecoder().decode(ExternalChartResponse.self, from: data)
        guard response.success else { throw ExternalChartLoadError.unavailable }
        var represented = Set<String>()
        return response.items.compactMap(\.entry).filter { title in
            let keys = title.providerKeys
            guard represented.isDisjoint(with: keys) else { return false }
            represented.formUnion(keys)
            return true
        }
    }
}

private enum ExternalChartLoadError: LocalizedError {
    case unavailable
    var errorDescription: String? { "Moonbase couldn’t load this chart." }
}

struct ExternalChartTitle: Identifiable, Hashable, Sendable {
    let title: String
    let kind: SeerrKind
    let tmdbID: Int?
    let imdbID: String?
    let localItemID: String?
    let posterURL: URL?
    let year: Int?
    let rating: String?
    let userRating: String?
    let averageRating: Double?
    let popularity: Double?
    let overview: String?
    let genres: [String]
    var backdropURL: URL? = nil

    var id: String { providerKeys[0] }

    var libraryType: String { kind == .tv ? "Series" : "Movie" }

    var libraryProviderKeys: [String] {
        [tmdbID.map { "\(kind.rawValue):tmdb:\($0)" }, imdbID.map { "\(kind.rawValue):imdb:\($0)" }].compactMap { $0 }
    }

    fileprivate var providerKeys: [String] {
        libraryProviderKeys + [localItemID.map { "\(kind.rawValue):local:\($0)" }].compactMap { $0 }
    }

    func matchesLibraryItem(_ item: MediaItem) -> Bool {
        !Set(libraryProviderKeys).isDisjoint(with: item.chartLibraryProviderKeys)
    }

    fileprivate func matchesMappedLibraryItem(_ item: MediaItem) -> Bool {
        item.id == localItemID && item.type == libraryType && item.isAvailableChartLibraryItem
    }
}

extension MediaItem {
    fileprivate var isAvailableChartLibraryItem: Bool {
        !id.isEmpty && isMissing != true && isVirtualItem != true && isPlaceholder != true && locationType?.lowercased() != "virtual"
    }

    var chartLibraryProviderKeys: [String] {
        guard isAvailableChartLibraryItem, let providerIDs else { return [] }
        let kind: SeerrKind
        switch type {
        case "Movie": kind = .movie
        case "Series": kind = .tv
        default: return []
        }
        return providerIDs.compactMap { key, value in
            switch key.lowercased() {
            case "tmdb": Int(value).flatMap { $0 > 0 ? "\(kind.rawValue):tmdb:\($0)" : nil }
            case "imdb": value.lowercased().validIMDbID.map { "\(kind.rawValue):imdb:\($0)" }
            default: nil
            }
        }
    }
}

private struct ExternalChartResponse: Decodable {
    let success: Bool
    let items: [ExternalChartRecord]

    init(from decoder: any Decoder) throws {
        let data = try ExternalChartWire(decoder)
        success = data.value("success", as: Bool.self) == true
        items = data.value("items", as: [ExternalChartRecord].self) ?? []
    }
}

private struct ExternalChartRecord: Decodable {
    let entry: ExternalChartTitle?

    init(from decoder: any Decoder) throws {
        guard let row = try? ExternalChartWire(decoder),
              let title = row.text("name"),
              let kind = Self.kind(for: row.text("type")) else { entry = nil; return }
        let providers = row.value("providerIds", as: Identifiers.self)
        let tmdbID = providers?.tmdb
        let imdbID = providers?.imdb
        let localID = row.text("localItemId")
        guard tmdbID != nil || imdbID != nil || localID != nil else { entry = nil; return }
        entry = ExternalChartTitle(title: title, kind: kind, tmdbID: tmdbID, imdbID: imdbID, localItemID: localID,
                                   posterURL: Self.artwork(row.text("posterUrl") ?? row.text("poster_path"), size: "w500"),
                                   year: row.value("productionYear", as: Int.self) ?? row.value("year", as: Int.self),
                                   rating: row.text("officialRating"), userRating: row.text("userRating"),
                                   averageRating: row.value("rating", as: Double.self), popularity: row.value("popularity", as: Double.self),
                                   overview: row.text("overview"),
                                   genres: row.value("genres", as: [String].self) ?? [],
                                   backdropURL: Self.artwork(row.text("backdropUrl") ?? row.text("backdropPath")
                                                            ?? row.text("backdrop_path"), size: "w1280"))
    }

    private static func kind(for raw: String?) -> SeerrKind? {
        switch raw?.lowercased() {
        case "movie": .movie
        case "series", "tv", "show": .tv
        default: nil
        }
    }

    static func artwork(_ raw: String?, size: String) -> URL? {
        guard let raw else { return nil }
        if raw.range(of: #"^/[A-Za-z0-9_.-]+\.(jpg|jpeg|png|webp)$"#, options: [.regularExpression, .caseInsensitive]) != nil {
            return URL(string: "https://image.tmdb.org/t/p/" + size + raw)
        }
        guard let parts = URLComponents(string: raw), let scheme = parts.scheme?.lowercased(),
              ["https", "http"].contains(scheme), let host = parts.host, !host.isEmpty,
              parts.user == nil, parts.password == nil else { return nil }
        return parts.url
    }

    private struct Identifiers: Decodable {
        let tmdb: Int?
        let imdb: String?

        init(from decoder: any Decoder) throws {
            let values = try ExternalChartWire(decoder)
            let id = values.value("tmdb", as: Int.self) ?? values.text("tmdb").flatMap(Int.init)
            tmdb = id.flatMap { $0 > 0 ? $0 : nil }
            imdb = values.text("imdb")?.lowercased().validIMDbID
        }
    }
}

struct ExternalChartMediaBarDetails: Decodable {
    let backdrop: URL?
    let genres: [String]

    init(from decoder: any Decoder) throws {
        let details = try ExternalChartWire(decoder)
        backdrop = ExternalChartRecord.artwork(details.text("backdropPath") ?? details.text("backdropUrl"), size: "w1280")
        genres = details.value("genres", as: [String].self) ?? []
    }
}

private extension String {
    var validIMDbID: String? {
        range(of: #"^tt[0-9]+$"#, options: .regularExpression) == nil ? nil : self
    }
}

struct ExternalChartWire {
    private let fields: KeyedDecodingContainer<Key>
    private let names: [String: Key]

    struct Key: CodingKey {
        let stringValue: String
        var intValue: Int? { nil }

        init?(intValue: Int) { return nil }
        init?(stringValue: String) { self.stringValue = stringValue }
    }

    init(_ decoder: any Decoder) throws {
        fields = try decoder.container(keyedBy: Key.self)
        names = Dictionary(fields.allKeys.map { ($0.stringValue.lowercased(), $0) }, uniquingKeysWith: { first, _ in first })
    }

    func value<T: Decodable>(_ name: String, as type: T.Type) -> T? {
        guard let key = names[name.lowercased()] else { return nil }
        return try? fields.decode(type, forKey: key)
    }

    func text(_ name: String) -> String? {
        guard let value = value(name, as: String.self)?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        return value
    }
}
