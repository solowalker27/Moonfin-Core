import Foundation
import ImageIO

enum SiloIdentifyError: LocalizedError {
    case invalidSearch
    case changed
    case unconfirmed

    var errorDescription: String? {
        switch self {
        case .invalidSearch: "Enter a title or provider ID and a valid release year if you include one."
        case .changed: "The metadata match changed on the server. Search again and review the current candidate."
        case .unconfirmed: "Moonfin couldn’t confirm that Silo applied the match."
        }
    }
}

struct SiloIdentifyQuery: Equatable, Sendable {
    var title = ""
    var year = ""
    var tmdbID = ""
    var imdbID = ""
    var tvdbID = ""

    func body() throws -> Data {
        struct Request: Encodable {
            let title: String?
            let year: Int?
            let tmdb: String?
            let imdb: String?
            let tvdb: String?

            enum CodingKeys: String, CodingKey {
                case title, year
                case tmdb = "tmdb_id", imdb = "imdb_id", tvdb = "tvdb_id"
            }
        }
        func value(_ raw: String) -> String? {
            let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            return cleaned.isEmpty ? nil : cleaned
        }

        let title = value(title)
        let tmdb = value(tmdbID)
        let imdb = value(imdbID)
        let tvdb = value(tvdbID)
        let yearValue = value(year)
        let year = yearValue.flatMap(Int.init)
        guard [title, tmdb, imdb, tvdb].contains(where: { $0 != nil }),
              (title?.utf8.count ?? 0) <= 2_000,
              [tmdb, imdb, tvdb].allSatisfy({ ($0?.utf8.count ?? 0) <= 512 }),
              yearValue == nil || (year.map { (1...9_999).contains($0) } ?? false) else {
            throw SiloIdentifyError.invalidSearch
        }

        return try JSONEncoder().encode(Request(title: title, year: year, tmdb: tmdb, imdb: imdb, tvdb: tvdb))
    }
}

struct SiloIdentifyCandidate: Identifiable, Decodable, Sendable {
    struct ID: Hashable, Sendable {
        struct Provider: Hashable, Sendable {
            let name: String
            let identifier: Data
        }

        let type: String
        let title: Data
        let year: Int?
        let providers: [Provider]
    }

    let title: String
    let year: Int?
    let contentType: String
    let providerIDs: [String: String]
    let sources: [String]
    let overview: String?
    let imageURL: String?

    enum CodingKeys: String, CodingKey {
        case title, year, sources, overview
        case contentType = "content_type"
        case providerIDs = "provider_ids"
        case imageURL = "image_url"
    }

    var id: ID {
        ID(type: contentType, title: Data(title.utf8), year: year,
           providers: providerIDs.keys.sorted().map { key in
               ID.Provider(name: key, identifier: Data((providerIDs[key] ?? "").utf8))
           })
    }

    var displaySources: [String] { sources.map(Self.providerName) }
    var displayProviderIDs: String {
        providerIDs.keys.sorted().map { name in
            "\(Self.providerName(name)) \(providerIDs[name] ?? "")"
        }.joined(separator: ", ")
    }

    static func providerName(_ key: String) -> String {
        switch key {
        case "tmdb": "TheMovieDb"
        case "imdb": "IMDb"
        case "tvdb": "TheTVDB"
        default: key
        }
    }

    func matches(_ kind: SiloTitle.Kind) -> Bool {
        guard contentType == kind.rawValue, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !providerIDs.isEmpty else { return false }
        return providerIDs.allSatisfy { name, identifier in
            (1...100).contains(name.utf8.count) && name.utf8.allSatisfy { byte in
                (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte) || [45, 46, 95].contains(byte)
            } && (1...512).contains(identifier.utf8.count)
        }
    }
}

struct SiloIdentifyMatchClient: Sendable {
    private typealias Scope = ServerAdministrationClient.CurrentScope

    struct Listing: Decodable, Sendable {
        let candidates: [SiloIdentifyCandidate]
        let truncated: Bool
    }

    enum Outcome: Sendable {
        case adopt(SiloTitle)
        case updatedSeries
        case unverified
    }

    let server: SiloClient
    let openedTitle: SiloTitle
    let profile: SiloClient.ProfileIdentity

    static func canIdentify(_ title: SiloTitle) -> Bool {
        [.movie, .series].contains(title.kind) || (title.kind == .episode && title.seriesID?.isEmpty == false)
            || SiloSeasonScope(title) != nil
    }

    func target(isCurrent: @escaping ServerAdministrationClient.CurrentScope) async throws -> SiloTitle {
        try await requireCurrent(isCurrent)
        guard Self.canIdentify(openedTitle) else { throw SiloClientError.invalidItem }
        try await server.requireItemAdministration(forProfile: profile)
        if let season = SiloSeasonScope(openedTitle) {
            let rows = try await server.seriesSeasons(id: season.seriesID, fresh: true, forProfile: profile)
            let exact = rows.filter { $0.id.utf8.elementsEqual(openedTitle.id.utf8) }
            guard exact.count == 1, let canonical = exact.first, SiloSeasonScope(canonical) == season,
                  [openedTitle.seriesID, canonical.seriesID].compactMap({ $0 }).allSatisfy({
                      $0.utf8.elementsEqual(season.seriesID.utf8)
                  }) else { throw SiloClientError.invalidItem }
            return try await parentSeries(season.seriesID, isCurrent: isCurrent)
        }
        let current = try await server.detail(id: openedTitle.id, fresh: true, forProfile: profile)
        guard sameIdentity(current, openedTitle) else { throw SiloClientError.invalidItem }
        if current.kind == .episode {
            guard let seriesID = current.seriesID, let openedSeriesID = openedTitle.seriesID,
                  seriesID.utf8.elementsEqual(openedSeriesID.utf8) else { throw SiloClientError.invalidItem }
            return try await parentSeries(seriesID, isCurrent: isCurrent)
        }
        try await requireCurrent(isCurrent)
        return current
    }

    private func parentSeries(_ id: String, isCurrent: Scope) async throws -> SiloTitle {
        try await requireCurrent(isCurrent)
        let series = try await server.detail(id: id, fresh: true, forProfile: profile)
        guard series.id.utf8.elementsEqual(id.utf8), series.kind == .series else { throw SiloClientError.invalidItem }
        try await requireCurrent(isCurrent)
        return series
    }

    func search(_ query: SiloIdentifyQuery, target expected: SiloTitle,
                isCurrent: @escaping ServerAdministrationClient.CurrentScope) async throws -> Listing {
        let body = try query.body()
        let canonical = try await target(isCurrent: isCurrent)
        guard sameIdentity(canonical, expected) else { throw SiloClientError.invalidItem }
        let response = try await server.send(["admin", "items", canonical.id, "match", "search"], method: "POST", body: body,
                                             retryUnauthorized: false, fresh: true, expectingStatus: 200, forProfile: profile)
        guard let listing = try? JSONDecoder().decode(Listing.self, from: response) else { throw SiloClientError.invalidResponse }
        try await requireCurrent(isCurrent)
        var seen = Set<SiloIdentifyCandidate.ID>()
        let candidates = listing.candidates.prefix(100).filter {
            $0.matches(canonical.kind) && seen.insert($0.id).inserted
        }
        return Listing(candidates: candidates, truncated: listing.truncated || listing.candidates.count > 100)
    }

    func apply(_ selected: SiloIdentifyCandidate, from query: SiloIdentifyQuery, target expected: SiloTitle,
               isCurrent: @escaping ServerAdministrationClient.CurrentScope) async throws -> Outcome {
        let current = try await search(query, target: expected, isCurrent: isCurrent)
        guard let exact = current.candidates.first(where: { $0.id == selected.id }) else { throw SiloIdentifyError.changed }
        if openedTitle.kind == .season {
            let verified = try await target(isCurrent: isCurrent)
            guard sameIdentity(verified, expected) else { throw SiloClientError.invalidItem }
        }
        try await server.requireItemAdministration(forProfile: profile)
        try await requireCurrent(isCurrent)

        let body = try JSONEncoder().encode(["provider_ids": exact.providerIDs])
        let response = try await server.send(["admin", "items", expected.id, "match", "apply"], method: "POST", body: body,
                                             retryUnauthorized: false, expectingStatus: 200, forProfile: profile)
        struct Acknowledgment: Decodable {
            let contentID: String
            let updated: Bool
            enum CodingKeys: String, CodingKey { case contentID = "content_id", updated }
        }
        guard let result = try? JSONDecoder().decode(Acknowledgment.self, from: response), result.updated else {
            throw SiloIdentifyError.unconfirmed
        }
        try await requireCurrent(isCurrent)
        guard (1...1_024).contains(result.contentID.utf8.count) else { return .unverified }
        let verified: SiloTitle
        do {
            verified = try await server.detail(id: result.contentID, fresh: true, forProfile: profile)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            try await requireCurrent(isCurrent)
            return .unverified
        }
        try await requireCurrent(isCurrent)
        guard verified.id.utf8.elementsEqual(result.contentID.utf8), verified.kind == expected.kind else { return .unverified }
        return sameIdentity(openedTitle, expected) ? .adopt(verified) : .updatedSeries
    }

    func preview(_ candidate: SiloIdentifyCandidate, isCurrent: @escaping ServerAdministrationClient.CurrentScope) async throws -> CGImage {
        try await requireCurrent(isCurrent)
        guard let raw = candidate.imageURL, let url = await server.publicArtworkPreviewURL(raw, forProfile: profile) else {
            throw TitleArtworkError.invalidImage
        }
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.httpShouldHandleCookies = false
        return try await TitleArtworkClient.readRemotePreview(.init(request: request, requiresServerAuthorization: false),
                                                              thumbnail: true, allowPublicRedirects: false) {
            guard await isCurrent() else { return false }
            return await server.activeProfile == profile
        }
    }

    private func requireCurrent(_ isCurrent: Scope) async throws {
        guard await isCurrent(), await server.activeProfile == profile, !Task.isCancelled else { throw CancellationError() }
    }

    private func sameIdentity(_ first: SiloTitle, _ second: SiloTitle) -> Bool {
        first.id.utf8.elementsEqual(second.id.utf8) && first.kind == second.kind
    }
}
