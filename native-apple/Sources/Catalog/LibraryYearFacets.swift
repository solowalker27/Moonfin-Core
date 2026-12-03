import Foundation

struct LibraryYearFacets: Sendable {
    struct Source: Equatable, Sendable {
        let session: ServerSession
        let parentID: String?
        let itemTypes: String?
    }

    typealias Loader = @Sendable (Source) async throws -> [Int]
    let load: Loader

    init(load: @escaping Loader = { source in
        let request = try Self.request(for: source)
        let data = try await MediaServer(session: source.session).send(request)
        return try Self.decode(data, kind: source.session.kind)
    }) {
        self.load = load
    }

    func available(in sources: [Source], authorized: [ServerSession]) async throws -> [Int] {
        let authorizedSources = sources.filter { authorized.contains($0.session) }
        let values = await withTaskGroup(of: [Int].self) { tasks in
            for source in authorizedSources {
                tasks.addTask { (try? await load(source)) ?? [] }
            }
            var union = Set<Int>()
            for await years in tasks { union.formUnion(years) }
            return union
        }
        try Task.checkCancellation()
        return values.filter(Self.isYear).sorted()
    }

    static func request(for source: Source) throws -> URLRequest {
        let server = MediaServer(session: source.session)
        guard !source.session.token.isEmpty else { throw MediaServerError.http(401) }
        if source.session.kind == .plex {
            guard let parentID = source.parentID, let section = PlexCatalog.sectionKey(parentID) else {
                throw MediaServerError.invalidURL
            }
            let type = source.itemTypes?.split(separator: ",").first.map(String.init).flatMap(PlexCatalog.itemTypeNumber)
            let query = type.map { [URLQueryItem(name: "type", value: $0)] } ?? []
            let url = try PlexCatalog.url(base: source.session.baseURL, path: "/library/sections/\(section)/year", query: query)
            var request = URLRequest(url: url)
            server.authorize(&request)
            return request
        }
        let values = [("UserId", Optional(source.session.userID)), ("ParentId", source.parentID),
                      ("IncludeItemTypes", source.itemTypes)]
        let query = values.compactMap { name, value in value.map { URLQueryItem(name: name, value: $0) } }
        return try server.request(path: ["Items", "Filters"], query: query)
    }

    static func decode(_ data: Data, kind: ServerKind) throws -> [Int] {
        let decoder = JSONDecoder()
        let values: [Year]
        if kind == .plex {
            values = try decoder.decode(PlexResponse.self, from: data).container.directory?.compactMap(\.key) ?? []
        } else {
            values = try decoder.decode(MediaResponse.self, from: data).years ?? []
        }
        return Set(values.compactMap(\.value).filter(Self.isYear)).sorted()
    }

    static func isYear(_ value: Int) -> Bool { (1...9999).contains(value) }

    private struct Year: Decodable {
        let value: Int?

        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            value = (try? container.decode(Int.self)) ?? (try? container.decode(String.self)).flatMap(Int.init)
        }
    }

    private struct MediaResponse: Decodable {
        let years: [Year]?
        enum CodingKeys: String, CodingKey { case years = "Years" }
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
        }
    }
}
