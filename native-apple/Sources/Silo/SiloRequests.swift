import Foundation

struct SiloRequestTitle: Decodable, Identifiable, Sendable {
    enum Kind: String, Decodable, Sendable {
        case movie, series
    }

    struct ID: Hashable, Sendable {
        let kind: Kind
        let tmdbID: Int

        var accessibilityKey: String { "\(kind.rawValue).\(tmdbID)" }
    }

    enum Status: String, Decodable, Sendable {
        case pending, approved, processing, available, declined, cancelled, failed
        case partiallyAvailable = "partially_available"
    }

    private struct Request: Decodable {
        let state: Status?
    }

    let id: ID
    let title: String
    let overview: String?
    let year: Int?
    let requestStatus: Status?
    let isInLibrary: Bool

    enum CodingKeys: String, CodingKey {
        case kind = "media_type", tmdbID = "tmdb_id", libraryContentID = "library_content_id"
        case title, overview, year, request, availability
    }

    init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try fields.decode(Kind.self, forKey: .kind)
        let number = try fields.identifier(forKey: .tmdbID)
        guard number.utf8.allSatisfy({ (48...57).contains($0) }), let tmdbID = Int(number), tmdbID > 0 else {
            throw DecodingError.dataCorruptedError(forKey: .tmdbID, in: fields, debugDescription: "Missing valid Silo request title ID.")
        }
        id = ID(kind: kind, tmdbID: tmdbID)
        let name = try fields.decode(String.self, forKey: .title).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else {
            throw DecodingError.dataCorruptedError(forKey: .title, in: fields, debugDescription: "Missing Silo request title name.")
        }
        title = name
        overview = try? fields.decode(String.self, forKey: .overview)
        year = try? fields.decode(Int.self, forKey: .year)
        isInLibrary = fields.contains(.libraryContentID) && (try? fields.decodeNil(forKey: .libraryContentID)) == false
        if (try? fields.decode(Status.self, forKey: .availability)) == .available {
            requestStatus = .available
        } else {
            requestStatus = (try? fields.decode(Request.self, forKey: .request))?.state
        }
    }
}

struct SiloRequestsPage: Decodable, Sendable {
    private struct Entry: Decodable {
        let title: SiloRequestTitle?

        init(from decoder: any Decoder) throws { title = try? SiloRequestTitle(from: decoder) }
    }

    private let results: [Entry]
    fileprivate let page: Int
    private let totalPages: Int

    enum CodingKeys: String, CodingKey { case results, page, totalPages = "total_pages" }

    var items: [SiloRequestTitle] {
        var seen = Set<SiloRequestTitle.ID>()
        return results.compactMap(\.title).filter { !$0.isInLibrary && seen.insert($0.id).inserted }
    }

    var nextPage: Int? { page < totalPages ? page + 1 : nil }
}

extension SiloClient {
    func requestsAvailable(forProfile profile: ProfileIdentity) async throws -> Bool {
        struct Access: Decodable {
            let enabled: Bool
            let allowed: Bool?

            enum CodingKeys: String, CodingKey { case enabled = "requests_enabled", allowed }
        }

        do {
            let access: Access = try await decoded(["requests", "status"], fresh: true, forProfile: profile)
            return access.enabled && access.allowed != false
        } catch SiloClientError.http(403), SiloClientError.http(404) {
            return false
        }
    }

    func searchRequests(_ text: String, page: Int, forProfile profile: ProfileIdentity) async throws -> SiloRequestsPage {
        let term = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty, page > 0 else { throw SiloClientError.invalidItem }
        try await requireRequests(forProfile: profile)
        let result: SiloRequestsPage = try await decoded(["requests", "search"], query: [
            URLQueryItem(name: "q", value: term), URLQueryItem(name: "media_type", value: "all"),
            URLQueryItem(name: "page", value: String(page)),
        ], fresh: true, forProfile: profile)
        guard result.page == page else { throw SiloClientError.invalidResponse }
        return result
    }

    func requestTitle(_ id: SiloRequestTitle.ID, forProfile profile: ProfileIdentity) async throws -> SiloRequestTitle {
        guard id.tmdbID > 0 else { throw SiloClientError.invalidItem }
        try await requireRequests(forProfile: profile)
        let result: SiloRequestTitle = try await decoded(["requests", "detail", id.kind.rawValue, String(id.tmdbID)],
                                                       fresh: true, forProfile: profile)
        guard result.id == id else { throw SiloClientError.invalidResponse }
        return result
    }

    private func requireRequests(forProfile profile: ProfileIdentity) async throws {
        guard try await requestsAvailable(forProfile: profile) else { throw SiloClientError.http(403) }
    }
}
