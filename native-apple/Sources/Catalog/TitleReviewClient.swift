import Foundation

struct TitleReviewQuery: Equatable {
    enum Kind: String { case movie, tv }

    let tmdbID: Int
    let kind: Kind
    let language: String

    init?(item: MediaItem, language: String) {
        switch item.type {
        case "Movie": kind = .movie
        case "Series": kind = .tv
        default: return nil
        }
        let provider = item.providerIDs?["Tmdb"] ??
            item.providerIDs?.first { $0.key.caseInsensitiveCompare("Tmdb") == .orderedSame }?.value
        guard let provider, let id = Int(provider.trimmingCharacters(in: .whitespacesAndNewlines)), id > 0 else { return nil }
        tmdbID = id
        self.language = language
    }
}

struct TitleReview: Decodable, Identifiable {
    let id: String
    let author: String
    let rating: Double?
    let content: String
    let date: Date?
    let avatarURL: URL?
    let pageURL: URL?

    enum CodingKeys: String, CodingKey {
        case id, author, rating, content, createdAt
        case avatarURL = "avatarUrl", pageURL = "url"
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let text = try values.decode(String.self, forKey: .content)
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw DecodingError.dataCorruptedError(forKey: .content, in: values, debugDescription: "Empty review")
        }
        content = text
        author = (try? values.decode(String.self, forKey: .author)) ?? ""
        id = (try? values.decode(String.self, forKey: .id)) ?? author + "|" + text
        let score = try? values.decode(Double.self, forKey: .rating)
        rating = score.flatMap { (0...10).contains($0) ? $0 : nil }
        let timestamp = try? values.decode(String.self, forKey: .createdAt)
        date = timestamp.flatMap { value in
            try? Date.ISO8601FormatStyle(includingFractionalSeconds: value.contains(".")).parse(value)
        }
        avatarURL = Self.url(
            try? values.decode(String.self, forKey: .avatarURL),
            hosts: ["image.tmdb.org", "media.themoviedb.org", "www.themoviedb.org", "themoviedb.org",
                    "gravatar.com", "www.gravatar.com", "secure.gravatar.com"]
        )
        pageURL = Self.url(try? values.decode(String.self, forKey: .pageURL),
                           hosts: ["themoviedb.org", "www.themoviedb.org"])
    }

    var displayAuthor: String { author.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "TMDB Member" : author }

    var teaser: AttributedString { markdown(allowLinks: false) }
    var body: AttributedString { markdown(allowLinks: true) }

    private func markdown(allowLinks: Bool) -> AttributedString {
        var text = (try? AttributedString(
            markdown: content, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        )) ?? AttributedString(content)
        let blockedLinks = text.runs.compactMap { run in
            guard let url = run.link else { return nil as Range<AttributedString.Index>? }
            return !allowLinks || !Self.isHTTPS(url) ? run.range : nil
        }
        for range in blockedLinks { text[range].link = nil }
        return text
    }

    private static func isHTTPS(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "https" && url.host() != nil && url.user() == nil && url.password() == nil
    }

    private static func url(_ value: String?, hosts: Set<String>) -> URL? {
        guard let value, let url = URL(string: value), isHTTPS(url),
              let host = url.host()?.lowercased(), hosts.contains(host) else { return nil }
        return url
    }
}

struct TitleReviewsResponse: Decodable {
    let success: Bool?
    let reviews: [TitleReview]

    enum CodingKeys: String, CodingKey { case success, reviews, error }

    private struct Entry: Decodable {
        let review: TitleReview?
        init(from decoder: Decoder) { review = try? TitleReview(from: decoder) }
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let error = values.contains(.error) && (try? values.decodeNil(forKey: .error)) != true
        success = error ? false : try values.decodeIfPresent(Bool.self, forKey: .success)
        reviews = (try? values.decode([Entry].self, forKey: .reviews))?.compactMap(\.review) ?? []
    }
}

struct TitleReviewCapability: Decodable {
    let supportsReviews: Bool

    private enum CodingKeys: String, CodingKey {
        case tmdbReviewsSupported
        case capitalized = "TmdbReviewsSupported"
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        supportsReviews = (try? values.decode(Bool.self, forKey: .tmdbReviewsSupported))
            ?? (try? values.decode(Bool.self, forKey: .capitalized)) ?? false
    }
}

struct TitleReviewClient {
    let server: MediaServer

    func supportsJellyfinReviews() async -> Bool {
        guard server.session.kind == .jellyfin, !server.session.token.isEmpty,
              var request = try? server.request(path: ["Moonfin", "Ping"]) else { return false }
        request.timeoutInterval = 10
        guard let payload = try? await server.send(request), !Task.isCancelled,
              let capability = try? JSONDecoder().decode(TitleReviewCapability.self, from: payload) else { return false }
        return capability.supportsReviews
    }

    func request(_ query: TitleReviewQuery) throws -> URLRequest {
        guard server.session.kind != .plex, !server.session.token.isEmpty else { throw MediaServerError.invalidURL }
        let parameters = [
            URLQueryItem(name: "tmdbId", value: String(query.tmdbID)),
            URLQueryItem(name: "type", value: query.kind.rawValue),
            URLQueryItem(name: "language", value: query.language)
        ]
        var request = try server.request(path: ["Moonfin", "Tmdb", "Reviews"], query: parameters)
        if let auth = request.value(forHTTPHeaderField: "Authorization"), auth.hasPrefix("Emby ") {
            request.setValue("MediaBrowser " + auth.dropFirst("Emby ".count), forHTTPHeaderField: "Authorization")
        }
        request.timeoutInterval = 10
        return request
    }

    func reviews(_ query: TitleReviewQuery) async throws -> [TitleReview] {
        let data = try await server.send(request(query))
        let result = try JSONDecoder().decode(TitleReviewsResponse.self, from: data)
        return result.success == true ? result.reviews : []
    }
}
