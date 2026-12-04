import Foundation

struct MediaBarMDBListClient: Sendable {
    struct Title: Hashable, Sendable {
        enum Kind: String, Sendable { case movie, show }
        let kind: Kind
        let tmdbID: Int

        init?(_ slide: NativeMediaBarSlide) {
            if let item = slide.localItem {
                let candidates = (item.providerIDs ?? [:]).compactMap { key, value in
                    key.caseInsensitiveCompare("tmdb") == .orderedSame ? Self.positiveID(value) : nil
                }
                let ids = Set(candidates)
                guard ids.count == 1, let id = ids.first, let kind = Self.kind(of: item.type) else { return nil }
                self.init(kind: kind, tmdbID: id)
            } else if let outside = slide.chartTitle, let id = outside.tmdbID, id > 0,
                      let kind = Self.kind(of: outside.libraryType) {
                self.init(kind: kind, tmdbID: id)
            } else {
                return nil
            }
        }

        private init(kind: Kind, tmdbID: Int) {
            self.kind = kind
            self.tmdbID = tmdbID
        }

        private static func kind(of libraryType: String) -> Kind? {
            switch libraryType {
            case "Movie": .movie
            case "Series": .show
            default: nil
            }
        }

        private static func positiveID(_ value: String) -> Int? {
            guard !value.isEmpty, value.utf8.allSatisfy({ (48...57).contains($0) }),
                  let id = Int(value), id > 0 else { return nil }
            return id
        }
    }

    typealias Scores = [NativeMediaBarRatingSource: Double]

    let context: MoonbaseFeatureContext

    private var connection: MoonbaseFeatureConnection {
        .init(server: MediaServer(session: context.session), companion: context.companion)
    }

    func request(_ title: Title, profile: MoonbaseHomeDeviceProfile = .current) throws -> URLRequest {
        guard !context.session.token.isEmpty else { throw MediaServerError.http(401) }
        var request = try connection.request(path: ["Moonfin", "MdbList", "Ratings"], query: [
            URLQueryItem(name: "type", value: title.kind.rawValue),
            URLQueryItem(name: "tmdbId", value: String(title.tmdbID)),
            URLQueryItem(name: "profile", value: profile.rawValue)
        ])
        if let authorization = request.value(forHTTPHeaderField: "Authorization"), authorization.hasPrefix("Emby ") {
            request.setValue("MediaBrowser " + authorization.dropFirst("Emby ".count), forHTTPHeaderField: "Authorization")
        }
        return request
    }

    func load(_ titles: [Title]) async -> [Title: Scores] {
        var results: [Title: Scores] = [:]
        for start in stride(from: 0, to: titles.count, by: 4) {
            guard !Task.isCancelled else { return [:] }
            let batch = titles[start..<min(start + 4, titles.count)]
            let unavailable = await withTaskGroup(of: (Title, Scores?, Bool).self, returning: Bool.self) { group in
                for title in batch {
                    group.addTask {
                        do { return (title, try await scores(for: title), false) }
                        catch MediaServerError.http(let status) where [401, 403, 404].contains(status) {
                            return (title, nil, true)
                        } catch {
                            return (title, nil, false)
                        }
                    }
                }
                var allUnavailable = true
                for await (title, scores, unavailable) in group {
                    if let scores { results[title] = scores }
                    allUnavailable = allUnavailable && unavailable
                }
                return allUnavailable
            }
            if unavailable { break }
        }
        return results
    }

    private func scores(for title: Title) async throws -> Scores {
        try Self.decode(await send(request(title)))
    }

    // The Jellyfin and Emby companions union per-surface settings before
    // filtering. Plex currently filters by its existing global rating sources.
    var canPublishMediaBarSources: Bool { context.session.kind != .plex }

    func sourceSettingsRequest(_ sources: [NativeMediaBarRatingSource],
                               profile: MoonbaseHomeDeviceProfile = .current) throws -> URLRequest {
        guard canPublishMediaBarSources else { throw MediaServerError.invalidURL }
        return try MoonbaseHomeSettingsClient(server: connection.server, companion: context.companion)
            .request(.publishRatingSources(profile, sources))
    }

    func publish(_ sources: [NativeMediaBarRatingSource]) async throws {
        try Self.validateSourceSettingsReceipt(await send(sourceSettingsRequest(sources)))
    }

    static func validateSourceSettingsReceipt(_ data: Data) throws {
        let envelope = try MoonbaseHomeJSON.object(data)
        guard MoonbaseHomeJSON.value("success", in: envelope) as? Bool == true,
              MoonbaseHomeJSON.value("error", in: envelope) == nil else { throw MediaServerError.invalidResponse }
    }

    private func send(_ request: URLRequest) async throws -> Data {
        let (data, response) = try await connection.response(for: request)
        guard response.url == request.url else { throw MediaServerError.invalidResponse }
        guard (200..<300).contains(response.statusCode) else { throw MediaServerError.http(response.statusCode) }
        return data
    }

    static func decode(_ data: Data) throws -> Scores {
        let response = try JSONDecoder().decode(Receipt.self, from: data)
        guard response.success, !response.hasError else { throw MediaServerError.invalidResponse }
        var scores: Scores = [:]
        for rating in response.ratings {
            guard let name = rating.source?.lowercased(),
                  let source = NativeMediaBarRatingSource(rawValue: name == "popcorn" ? "tomatoes_audience" : name),
                  source != .community else { continue }
            let score = source == .metacriticUser ? rating.score ?? rating.value : rating.value ?? rating.score
            if let score, source.accepts(score) { scores[source] = score }
        }
        return scores
    }

    private struct Receipt: Decodable {
        enum CodingKeys: String, CodingKey { case success, error, ratings }
        let success: Bool
        let hasError: Bool
        let ratings: [Rating]

        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            success = try fields.decode(Bool.self, forKey: .success)
            hasError = fields.contains(.error) ? try !fields.decodeNil(forKey: .error) : false
            ratings = try fields.decodeIfPresent([Rating].self, forKey: .ratings) ?? []
        }
    }

    private struct Rating: Decodable {
        enum CodingKeys: String, CodingKey { case source, value, score }
        let source: String?
        let value: Double?
        let score: Double?

        init(from decoder: Decoder) {
            let fields = try? decoder.container(keyedBy: CodingKeys.self)
            source = try? fields?.decode(String.self, forKey: .source)
            value = try? fields?.decode(Double.self, forKey: .value)
            score = try? fields?.decode(Double.self, forKey: .score)
        }
    }
}
