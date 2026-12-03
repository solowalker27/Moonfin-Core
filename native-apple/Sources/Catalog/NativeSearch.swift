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
        let values = try decoder.container(keyedBy: CodingKeys.self)
        guard try values.decodeIfPresent(Bool.self, forKey: .ready) == true else {
            items = []
            seerr = []
            return
        }
        var catalogIDs = Set<String>()
        items = (try values.decodeIfPresent([MediaItem].self, forKey: .items) ?? []).filter { catalogIDs.insert($0.id).inserted }
        var requestIDs = Set<String>()
        seerr = (try values.decodeIfPresent([SeerrTitle].self, forKey: .seerr) ?? []).filter {
            $0.kind != nil && requestIDs.insert($0.id).inserted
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

    let server: MediaServer

    static func shouldSearch(_ value: String) -> Bool {
        let query = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return !query.lowercased().hasPrefix("studio:") && query.split(whereSeparator: \.isWhitespace).count >= 2
    }

    func availability() async -> Availability? {
        guard server.session.kind != .plex else { return nil }
        guard let request = try? make(["Moonfin", "Ping"]),
              let data = try? await server.send(request) else { return nil }
        return try? JSONDecoder().decode(Availability.self, from: data)
    }

    func search(_ term: String) async throws -> NativeSmartSearchResult {
        let data = try await server.send(request(term))
        return try JSONDecoder().decode(NativeSmartSearchResult.self, from: data)
    }

    func request(_ term: String) throws -> URLRequest {
        try make(["Moonfin", "SmartSearch"], query: [
            URLQueryItem(name: "query", value: term),
            URLQueryItem(name: "limit", value: "20")
        ])
    }

    private func make(_ path: [String], query: [URLQueryItem] = []) throws -> URLRequest {
        guard server.session.kind != .plex else { throw MediaServerError.invalidURL }
        var request = try server.request(path: path, query: query)
        if let auth = request.value(forHTTPHeaderField: "Authorization"), auth.hasPrefix("Emby ") {
            request.setValue("MediaBrowser " + auth.dropFirst("Emby ".count), forHTTPHeaderField: "Authorization")
        }
        request.timeoutInterval = 10
        return request
    }
}
