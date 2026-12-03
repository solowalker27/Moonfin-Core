import Foundation

struct ExternalChartsClient: Sendable {
    let server: MediaServer
    var companion: PlexMoonbaseEndpoint? = nil

    init(server: MediaServer, companion: PlexMoonbaseEndpoint? = nil) {
        self.server = server
        self.companion = companion
    }

    init(context: MoonbaseFeatureContext) {
        self.init(server: MediaServer(session: context.session), companion: context.companion)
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

    func ownedTitle(_ title: ExternalChartTitle) async throws -> MediaItem? {
        if let id = title.localItemID,
           let item = try? await server.item(id), item.id == id, title.matchesLibraryItem(item) {
            return item
        }
        guard server.session.kind != .plex else { return nil }
        let kind = title.kind == .tv ? "Series" : "Movie"
        let filter: URLQueryItem
        if server.session.kind == .emby {
            let providers = [title.tmdbID.map { "tmdb.\($0)" }, title.imdbID.map { "imdb.\($0)" }].compactMap { $0 }
            guard !providers.isEmpty else { return nil }
            filter = URLQueryItem(name: "AnyProviderIdEquals", value: providers.joined(separator: ","))
        } else {
            // Jellyfin ignores AnyProviderIdEquals. Bound the title search and
            // accept it only when the result carries the same provider ID.
            filter = URLQueryItem(name: "SearchTerm", value: title.title)
        }
        let query = [filter, URLQueryItem(name: "Recursive", value: "true"),
                     URLQueryItem(name: "IncludeItemTypes", value: kind),
                     URLQueryItem(name: "Fields", value: "ProviderIds"),
                     URLQueryItem(name: "EnableTotalRecordCount", value: "false"),
                     URLQueryItem(name: "Limit", value: "24")]
        let request = try server.request(path: ["Users", server.session.userID, "Items"], query: query)
        let page = try JSONDecoder().decode(MediaPage.self, from: await server.send(request))
        return page.items.first(where: title.matchesLibraryItem)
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

struct ExternalChartTitle: Identifiable, Equatable, Sendable {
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

    var id: String { providerKeys[0] }

    fileprivate var providerKeys: [String] {
        [tmdbID.map { "\(kind.rawValue):tmdb:\($0)" },
         imdbID.map { "\(kind.rawValue):imdb:\($0)" },
         localItemID.map { "\(kind.rawValue):local:\($0)" }].compactMap { $0 }
    }

    func matchesLibraryItem(_ item: MediaItem) -> Bool {
        guard item.type == (kind == .tv ? "Series" : "Movie"),
              item.isMissing != true, item.isVirtualItem != true, item.isPlaceholder != true else { return false }
        if item.id == localItemID { return true }
        return (item.providerIDs ?? [:]).contains { key, value in
            switch key.lowercased() {
            case "tmdb": tmdbID.map { Int(value) == $0 } == true
            case "imdb": imdbID == value.lowercased()
            default: false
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
                                   posterURL: Self.poster(row.text("posterUrl") ?? row.text("poster_path")),
                                   year: row.value("productionYear", as: Int.self) ?? row.value("year", as: Int.self),
                                   rating: row.text("officialRating"), userRating: row.text("userRating"),
                                   averageRating: row.value("rating", as: Double.self), popularity: row.value("popularity", as: Double.self),
                                   overview: row.text("overview"),
                                   genres: row.value("genres", as: [String].self) ?? [])
    }

    private static func kind(for raw: String?) -> SeerrKind? {
        switch raw?.lowercased() {
        case "movie": .movie
        case "series", "tv", "show": .tv
        default: nil
        }
    }

    private static func poster(_ raw: String?) -> URL? {
        guard let raw else { return nil }
        if raw.range(of: #"^/[A-Za-z0-9_.-]+\.(jpg|jpeg|png|webp)$"#, options: [.regularExpression, .caseInsensitive]) != nil {
            return URL(string: "https://image.tmdb.org/t/p/w500" + raw)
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
