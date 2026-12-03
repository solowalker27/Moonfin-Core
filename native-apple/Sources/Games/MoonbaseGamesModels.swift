import Foundation

struct MoonbaseGameLibrary: Decodable, Identifiable, Hashable, Sendable {
    let id: String
    let name: String

    private enum CodingKeys: String, CodingKey { case id, name }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        id = try fields.decode(String.self, forKey: .id)
        name = (try? fields.decode(String.self, forKey: .name)) ?? "Games"
    }
}

struct MoonbaseGameSystem: Decodable, Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let gameCount: Int

    private enum CodingKeys: String, CodingKey { case id, name, gameCount }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        id = try fields.decode(String.self, forKey: .id)
        name = (try? fields.decode(String.self, forKey: .name)) ?? id
        gameCount = max(0, (try? fields.decode(Int.self, forKey: .gameCount)) ?? 0)
    }
}

struct MoonbaseGameFirmware: Decodable, Hashable, Sendable {
    let id: String
    let fileName: String
    let sizeBytes: Int

    private enum CodingKeys: String, CodingKey { case id, fileName, sizeBytes }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        id = try fields.decode(String.self, forKey: .id)
        fileName = try fields.decode(String.self, forKey: .fileName)
        sizeBytes = try fields.decodeIfPresent(Int.self, forKey: .sizeBytes) ?? 0
    }
}

struct MoonbaseGame: Decodable, Identifiable, Hashable, Sendable {
    let id: String
    let title: String
    let system: String?
    let core: String?
    let fileName: String?
    let sizeBytes: Int64?
    let bios: [MoonbaseGameFirmware]
    let genre: String?
    let developer: String?
    let publisher: String?
    let franchise: String?
    let region: String?
    let year: Int?
    let players: Int?
    let overview: String?
    let rating: Double?

    private enum CodingKeys: String, CodingKey {
        case id, title, system, core, fileName, sizeBytes, genre, developer, publisher, franchise, region
        case year, players, overview, rating, bios
    }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        id = try fields.decode(String.self, forKey: .id)
        title = (try? fields.decode(String.self, forKey: .title)) ?? id
        system = try? fields.decode(String.self, forKey: .system)
        core = try? fields.decode(String.self, forKey: .core)
        fileName = try? fields.decode(String.self, forKey: .fileName)
        sizeBytes = try? fields.decode(Int64.self, forKey: .sizeBytes)
        bios = try fields.decodeIfPresent([MoonbaseGameFirmware].self, forKey: .bios) ?? []
        genre = try? fields.decode(String.self, forKey: .genre)
        developer = try? fields.decode(String.self, forKey: .developer)
        publisher = try? fields.decode(String.self, forKey: .publisher)
        franchise = try? fields.decode(String.self, forKey: .franchise)
        region = try? fields.decode(String.self, forKey: .region)
        year = try? fields.decode(Int.self, forKey: .year)
        players = try? fields.decode(Int.self, forKey: .players)
        overview = try? fields.decode(String.self, forKey: .overview)
        rating = try? fields.decode(Double.self, forKey: .rating)
    }

    func relatedGames(in systemCatalog: [Self]) -> [Self] {
        Array(systemCatalog.lazy.filter { $0.id != id }.prefix(20))
    }
}

enum RommAccountAction: String {
    case read = "GET"
    case start = "POST"
    case unlink = "DELETE"
}

struct RommAccount: Decodable, Equatable, Sendable {
    let available: Bool
    let linked: Bool
    let username: String?
    let pending: RommLinkCode?
    let error: String?

    static let unavailable = RommAccount(available: false, linked: false, username: nil, pending: nil, error: nil)

    private enum CodingKeys: String, CodingKey { case available, linked, username, pending, error }

    private init(available: Bool, linked: Bool, username: String?, pending: RommLinkCode?, error: String?) {
        self.available = available
        self.linked = linked
        self.username = username
        self.pending = pending
        self.error = error
    }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        available = (try? fields.decode(Bool.self, forKey: .available)) == true
        linked = available && (try? fields.decode(Bool.self, forKey: .linked)) == true
        username = linked ? try? fields.decode(String.self, forKey: .username) : nil
        pending = available && !linked ? try? fields.decode(RommLinkCode.self, forKey: .pending) : nil
        error = available ? try? fields.decode(String.self, forKey: .error) : nil
    }
}

struct RommLinkCode: Decodable, Equatable, Sendable {
    let userCode: String
    let verificationURL: URL
    let approvalURL: URL
    let pollInterval: Duration

    private enum CodingKeys: String, CodingKey {
        case userCode, verificationUrl, verificationUrlComplete, intervalSeconds
    }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        let code = try fields.decode(String.self, forKey: .userCode)
        let address = try fields.decode(String.self, forKey: .verificationUrl)
        guard !code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let url = Self.webURL(address) else { throw MediaServerError.invalidResponse }
        let complete = (try? fields.decode(String.self, forKey: .verificationUrlComplete)).flatMap(Self.webURL)
        userCode = code
        verificationURL = url
        approvalURL = complete.flatMap { Self.sameOrigin(url, $0) ? $0 : nil } ?? url
        let seconds = (try? fields.decode(Int.self, forKey: .intervalSeconds)) ?? 5
        pollInterval = .seconds(max(2, min(seconds, 600)))
    }

    private static func webURL(_ address: String) -> URL? {
        guard let parts = URLComponents(string: address),
              let scheme = parts.scheme?.lowercased(), ["https", "http"].contains(scheme),
              let host = parts.host, !host.isEmpty, parts.user == nil, parts.password == nil else { return nil }
        return parts.url
    }

    private static func sameOrigin(_ first: URL, _ second: URL) -> Bool {
        func port(_ url: URL) -> Int { url.port ?? (url.scheme?.lowercased() == "https" ? 443 : 80) }
        return first.scheme?.lowercased() == second.scheme?.lowercased() &&
            first.host?.lowercased() == second.host?.lowercased() && port(first) == port(second)
    }
}
