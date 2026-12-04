import Foundation

struct LibraryBrowseFacets: Sendable {
    struct Source: Equatable, Sendable {
        let session: ServerSession
        let parentID: String?
        let itemTypes: String?
    }

    struct Values: Equatable, Sendable {
        var years: [Int] = []
        var contentRatings: [String] = []
    }

    enum Facet: String, Sendable {
        case years = "year"
        case contentRatings = "contentRating"
    }

    typealias Loader = @Sendable (Source) async throws -> Values
    let load: Loader

    init(load: @escaping Loader = { source in try await Self.loadSource(source) }) {
        self.load = load
    }

    func available(in sources: [Source], authorized: [ServerSession]) async throws -> Values {
        let authorizedSources = sources.filter { authorized.contains($0.session) }
        let values = await withTaskGroup(of: Values.self) { tasks in
            for source in authorizedSources {
                tasks.addTask { (try? await load(source)) ?? Values() }
            }
            var years = Set<Int>()
            var ratings = Set<String>()
            for await values in tasks {
                years.formUnion(values.years)
                ratings.formUnion(values.contentRatings)
            }
            return Values(years: years.filter(Self.isYear).sorted(),
                          contentRatings: ratings.filter { !$0.isEmpty }.sorted())
        }
        try Task.checkCancellation()
        return values
    }

    private static func loadSource(_ source: Source) async throws -> Values {
        if source.session.kind != .plex {
            return try await loadFacet(.years, from: source)
        }
        async let years = try? loadFacet(.years, from: source)
        async let ratings = try? loadFacet(.contentRatings, from: source)
        return await Values(years: years?.years ?? [], contentRatings: ratings?.contentRatings ?? [])
    }

    private static func loadFacet(_ facet: Facet, from source: Source) async throws -> Values {
        let request = try request(for: source, facet: facet)
        let data = try await MediaServer.sendRequest(request)
        return try decode(data, kind: source.session.kind, facet: facet)
    }

    static func request(for source: Source, facet: Facet) throws -> URLRequest {
        let server = MediaServer(session: source.session)
        guard !source.session.token.isEmpty else { throw MediaServerError.http(401) }
        if source.session.kind == .plex {
            guard let parentID = source.parentID, let section = PlexCatalog.sectionKey(parentID) else {
                throw MediaServerError.invalidURL
            }
            let type = source.itemTypes?.split(separator: ",").first.map(String.init).flatMap(PlexCatalog.itemTypeNumber)
            let query = type.map { [URLQueryItem(name: "type", value: $0)] } ?? []
            let url = try PlexCatalog.url(base: source.session.baseURL, path: "/library/sections/\(section)/\(facet.rawValue)", query: query)
            var request = URLRequest(url: url)
            server.authorize(&request)
            return request
        }
        let values = [("UserId", Optional(source.session.userID)), ("ParentId", source.parentID),
                      ("IncludeItemTypes", source.itemTypes)]
        let query = values.compactMap { name, value in value.map { URLQueryItem(name: name, value: $0) } }
        return try server.request(path: ["Items", "Filters"], query: query)
    }

    static func decode(_ data: Data, kind: ServerKind, facet: Facet) throws -> Values {
        let decoder = JSONDecoder()
        if kind == .plex {
            let entries = try decoder.decode(PlexResponse.self, from: data).container.directory ?? []
            switch facet {
            case .years:
                return Values(years: Set(entries.compactMap { $0.key?.value }.filter(isYear)).sorted())
            case .contentRatings:
                return Values(contentRatings: Set(entries.compactMap(\.title).filter { !$0.isEmpty }).sorted())
            }
        }
        let response = try decoder.decode(MediaResponse.self, from: data)
        return Values(years: Set(response.years.compactMap(\.value).filter(isYear)).sorted(),
                      contentRatings: Set(response.ratings.compactMap(\.value).filter { !$0.isEmpty }).sorted())
    }

    static func isYear(_ value: Int) -> Bool { (1...9999).contains(value) }

    private struct Year: Decodable {
        let value: Int?

        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            value = (try? container.decode(Int.self)) ?? (try? container.decode(String.self)).flatMap(Int.init)
        }
    }

    private struct Rating: Decodable {
        let value: String?

        init(from decoder: Decoder) throws {
            value = try? decoder.singleValueContainer().decode(String.self)
        }
    }

    private struct MediaResponse: Decodable {
        let years: [Year]
        let ratings: [Rating]

        enum CodingKeys: String, CodingKey { case years = "Years", ratings = "OfficialRatings" }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            years = (try? container.decode([Year].self, forKey: .years)) ?? []
            ratings = (try? container.decode([Rating].self, forKey: .ratings)) ?? []
        }
    }

    private struct PlexResponse: Decodable {
        let container: Container
        enum CodingKeys: String, CodingKey { case container = "MediaContainer" }

        struct Container: Decodable {
            let directory: [Entry]?
            enum CodingKeys: String, CodingKey { case directory = "Directory" }
        }

        struct Entry: Decodable {
            let key: Year?
            let title: String?

            enum CodingKeys: String, CodingKey { case key, title }

            init(from decoder: Decoder) throws {
                let container = try decoder.container(keyedBy: CodingKeys.self)
                key = try? container.decode(Year.self, forKey: .key)
                title = try? container.decode(String.self, forKey: .title)
            }
        }
    }
}
