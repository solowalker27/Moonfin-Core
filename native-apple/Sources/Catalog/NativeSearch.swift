import Foundation

struct NativeSearchHistory {
    static let storageKey = "recentSearchesByAccount"
    private var accounts: [String: [String]]

    init(data: Data = Data()) {
        accounts = (try? JSONDecoder().decode([String: [String]].self, from: data)) ?? [:]
    }

    var data: Data { (try? JSONEncoder().encode(accounts)) ?? Data() }

    func recent(for accountID: String) -> [String] {
        var seen = Set<String>()
        let items = (accounts[accountID] ?? []).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        return Array(items.filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }.prefix(12))
    }

    mutating func add(_ query: String, accountID: String) {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return }
        let remaining = recent(for: accountID).filter { $0.caseInsensitiveCompare(term) != .orderedSame }
        accounts[accountID] = Array(([term] + remaining).prefix(12))
    }

    mutating func clear(accountID: String) { accounts[accountID] = nil }
}

struct NativeSmartSearchResult: Decodable, Sendable {
    let items: [MediaItem]
    let seerr: [SeerrTitle]

    enum CodingKeys: String, CodingKey { case ready = "Ready", items = "Items", seerr = "Seerr" }

    init(from decoder: Decoder) throws {
        try self.init(from: decoder, usesPlexMetadata: false)
    }

    static func decode(_ data: Data, provider: ServerKind) throws -> NativeSmartSearchResult {
        let decoder = JSONDecoder()
        if provider == .plex {
            return try decoder.decode(PlexPayload.self, from: data).result
        }
        return try decoder.decode(Self.self, from: data)
    }

    private init(from decoder: Decoder, usesPlexMetadata: Bool) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        guard try values.decodeIfPresent(Bool.self, forKey: .ready) == true else {
            items = []
            seerr = []
            return
        }
        let catalog: [MediaItem]
        if usesPlexMetadata {
            catalog = try values.decodeIfPresent([PlexRow].self, forKey: .items)?.compactMap(\.item) ?? []
        } else {
            catalog = try values.decodeIfPresent([MediaItem].self, forKey: .items) ?? []
        }
        var catalogIDs = Set<String>()
        items = catalog.filter { catalogIDs.insert($0.id).inserted }
        var requestIDs = Set<String>()
        seerr = (try values.decodeIfPresent([SeerrTitle].self, forKey: .seerr) ?? []).filter {
            $0.kind != nil && requestIDs.insert($0.id).inserted
        }
    }

    private struct PlexPayload: Decodable {
        let result: NativeSmartSearchResult

        init(from decoder: Decoder) throws {
            result = try NativeSmartSearchResult(from: decoder, usesPlexMetadata: true)
        }
    }

    private struct PlexRow: Decodable {
        let item: MediaItem?

        init(from decoder: Decoder) throws {
            item = PlexCatalog.decodeSmartSearchItem(from: decoder)
        }
    }
}

struct NativeSmartSearch: Sendable {
    struct Availability: Decodable, Equatable, Sendable {
        let installed: Bool?
        let settingsSyncEnabled: Bool?
        let smartSearchEnabled: Bool?
        let seerrEnabled: Bool?

        var enabled: Bool { installed != false && settingsSyncEnabled != false && smartSearchEnabled == true }
    }

    struct Query: Equatable, Sendable {
        let term: String
        let context: MoonbaseFeatureContext

        init?(term: String, context: MoonbaseFeatureContext) {
            guard let term = NativeSmartSearch.normalizedQuery(term) else { return nil }
            self.term = term
            self.context = context
        }

        var client: NativeSmartSearch {
            NativeSmartSearch(server: MediaServer(session: context.session), companion: context.companion)
        }
    }

    struct Answer: Sendable {
        let query: Query
        let value: NativeSmartSearchResult

        func result(for current: Query?) -> NativeSmartSearchResult? {
            query == current ? value : nil
        }
    }

    let server: MediaServer
    var companion: PlexMoonbaseEndpoint? = nil

    private var connection: MoonbaseFeatureConnection {
        MoonbaseFeatureConnection(server: server, companion: companion)
    }

    static func shouldSearch(_ value: String) -> Bool {
        normalizedQuery(value) != nil
    }

    private static func normalizedQuery(_ value: String) -> String? {
        guard case .title(let query)? = CatalogSearchTerm(value),
              query.split(whereSeparator: \.isWhitespace).count >= 2 else { return nil }
        return query
    }

    func availability() async -> Availability? {
        guard let request = try? make(["Moonfin", "Ping"]),
              let data = try? await connection.send(request),
              let status = try? JSONDecoder().decode(Availability.self, from: data),
              server.session.kind != .plex || status.installed == true else { return nil }
        return status
    }

    func search(_ term: String) async throws -> NativeSmartSearchResult {
        let data = try await connection.send(request(term))
        try Task.checkCancellation()
        return try NativeSmartSearchResult.decode(data, provider: server.session.kind)
    }

    func request(_ term: String) throws -> URLRequest {
        try make(["Moonfin", "SmartSearch"], query: [
            URLQueryItem(name: "query", value: term),
            URLQueryItem(name: "limit", value: "20")
        ])
    }

    private func make(_ path: [String], query: [URLQueryItem] = []) throws -> URLRequest {
        var request = try connection.request(path: path, query: query)
        if let auth = request.value(forHTTPHeaderField: "Authorization"), auth.hasPrefix("Emby ") {
            request.setValue("MediaBrowser " + auth.dropFirst("Emby ".count), forHTTPHeaderField: "Authorization")
        }
        request.timeoutInterval = 10
        return request
    }
}
