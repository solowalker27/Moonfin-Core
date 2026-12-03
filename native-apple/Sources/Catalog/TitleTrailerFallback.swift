import Foundation

struct TitleTrailerFallback {
    struct Query: Equatable {
        enum Kind: String { case movie, tv }
        enum Provider: Equatable {
            case tmdb(Int)
            case imdb(String)

            var parameter: URLQueryItem {
                switch self {
                case .tmdb(let id): .init(name: "tmdbId", value: String(id))
                case .imdb(let id): .init(name: "imdbId", value: id)
                }
            }
        }

        let kind: Kind
        let provider: Provider

        init?(item: MediaItem, localTrailers: [MediaItem], allowsExternalLinks: Bool) {
            guard allowsExternalLinks, localTrailers.isEmpty,
                  TrailerChoice.make(local: [], remote: item.remoteTrailers ?? []).isEmpty else { return nil }
            switch item.type {
            case "Movie": kind = .movie
            case "Series": kind = .tv
            default: return nil
            }
            let ids = item.providerIDs ?? [:]
            let tmdb = Self.providerID("Tmdb", in: ids)
            if let tmdb, !tmdb.isEmpty, tmdb.utf8.allSatisfy({ (48...57).contains($0) }),
               let id = Int(tmdb), id > 0 {
                provider = .tmdb(id)
                return
            }
            guard let imdb = Self.providerID("Imdb", in: ids)?.lowercased(), imdb.hasPrefix("tt") else { return nil }
            let digits = imdb.utf8.dropFirst(2)
            guard !digits.isEmpty, digits.allSatisfy({ (48...57).contains($0) }), digits.contains(where: { $0 != 48 }) else { return nil }
            provider = .imdb(imdb)
        }

        private static func providerID(_ key: String, in ids: [String: String]) -> String? {
            (ids[key] ?? ids.first { $0.key.caseInsensitiveCompare(key) == .orderedSame }?.value)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    let context: MoonbaseFeatureContext

    private var connection: MoonbaseFeatureConnection {
        .init(server: MediaServer(session: context.session), companion: context.companion)
    }

    func request(_ query: Query) throws -> URLRequest {
        guard !context.session.token.isEmpty else { throw MediaServerError.http(401) }
        let parameters = [URLQueryItem(name: "type", value: query.kind.rawValue), query.provider.parameter]
        var request = try connection.request(path: ["Moonfin", "Tmdb", "Details"], query: parameters)
        if let auth = request.value(forHTTPHeaderField: "Authorization"), auth.hasPrefix("Emby ") {
            request.setValue("MediaBrowser " + auth.dropFirst("Emby ".count), forHTTPHeaderField: "Authorization")
        }
        request.timeoutInterval = 10
        return request
    }

    func trailer(_ query: Query) async throws -> TrailerChoice? {
        try Self.decode(await connection.send(request(query)))
    }

    static func decode(_ data: Data) throws -> TrailerChoice? {
        let response = try JSONDecoder().decode(Response.self, from: data)
        guard let trailer = response.trailerUrl,
              let parts = URLComponents(string: trailer.trimmingCharacters(in: .whitespacesAndNewlines)),
              parts.scheme?.lowercased() == "https", TrailerChoice.youtubeID(parts) != nil else { return nil }
        return TrailerChoice.make(local: [], remote: [.init(name: nil, address: trailer)]).first
    }

    private struct Response: Decodable {
        let trailerUrl: String?
    }
}

struct TrailerPlaybackPreferences {
    static let storageKey = "externalTrailersByAccount"

    private var externalAccounts: Set<String>

    init(data: Data = Data()) {
        externalAccounts = (try? JSONDecoder().decode(Set<String>.self, from: data)) ?? []
    }

    var data: Data { (try? JSONEncoder().encode(externalAccounts)) ?? Data() }

    func opensExternally(accountID: String) -> Bool { externalAccounts.contains(accountID) }

    mutating func setOpenExternally(_ enabled: Bool, accountID: String) {
        if enabled { externalAccounts.insert(accountID) } else { externalAccounts.remove(accountID) }
    }
}
