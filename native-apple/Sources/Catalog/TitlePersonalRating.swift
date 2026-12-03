import Foundation

struct TitlePersonalRating: Equatable, Sendable {
    static let scoreRange = 0.0...10.0
    private static let likedThreshold = 6.5
    private static let itemTypes: Set<String> = [
        "Movie", "Series", "Season", "Episode", "Video", "MusicVideo", "MusicAlbum",
        "MusicArtist", "Audio", "AudioBook", "Audiobook", "Book", "BoxSet"
    ]

    enum Change: Equatable, Sendable {
        case thumb(Bool)
        case score(Double)
        case clear

        var rating: TitlePersonalRating {
            switch self {
            case .thumb(let likes): .init(score: likes ? 10 : 1, likes: likes)
            case .score(let score): .init(score: score)
            case .clear: .init()
            }
        }
    }

    let score: Double?
    private let savedLikes: Bool?

    init(score: Double? = nil, likes: Bool? = nil) {
        self.score = score.flatMap { Self.scoreRange.contains($0) ? $0 : nil }
        savedLikes = likes
    }

    init(userData: MediaItem.UserData?) {
        self.init(score: userData?.rating, likes: userData?.likes)
    }

    var likes: Bool? { savedLikes ?? score.map { $0 >= Self.likedThreshold } }
    var hasRating: Bool { score != nil || likes != nil }

    static func supports(item: MediaItem, kind: ServerKind, kidsMode: Bool) -> Bool {
        !kidsMode && kind != .plex && itemTypes.contains(item.type)
    }
}

struct TitlePersonalRatingClient {
    let server: MediaServer

    func request(itemID: String, change: TitlePersonalRating.Change) throws -> URLRequest {
        guard server.session.kind != .plex, !server.session.token.isEmpty,
              !itemID.isEmpty, itemID.utf8.allSatisfy({
                  (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95
              }) else { throw MediaServerError.invalidURL }
        let emby = server.session.kind == .emby
        let path = emby ? ["Moonfin", "UserRatings", itemID] : ["UserItems", itemID, "Rating"]
        switch change {
        case .thumb(let likes):
            return try authenticated(path, query: [.init(name: "Likes", value: String(likes))], method: "POST")
        case .score(let score):
            guard TitlePersonalRating.scoreRange.contains(score) else { throw MediaServerError.invalidResponse }
            if emby {
                return try authenticated(path, query: [.init(name: "Rating", value: String(score))], method: "POST")
            }
            let data = try JSONEncoder().encode(["Rating": score])
            return try authenticated(["UserItems", itemID, "UserData"], method: "POST", body: data)
        case .clear:
            return try authenticated(path, method: "DELETE")
        }
    }

    func ratingsRequest() throws -> URLRequest {
        guard server.session.kind == .emby, !server.session.token.isEmpty else { throw MediaServerError.invalidURL }
        return try authenticated(["Moonfin", "UserRatings", "Mine"])
    }

    func ratings() async throws -> [String: TitlePersonalRating] {
        let data = try await server.send(ratingsRequest())
        return try Self.decodeRatings(data)
    }

    func change(_ change: TitlePersonalRating.Change, itemID: String) async throws -> TitlePersonalRating {
        let data = try await server.send(request(itemID: itemID, change: change))
        guard change != .clear, let result = try? JSONDecoder().decode(RatingPayload.self, from: data),
              result.state.hasRating else { return change.rating }
        return result.state
    }

    static func decodeRatings(_ data: Data) throws -> [String: TitlePersonalRating] {
        let list = try JSONDecoder().decode(RatingList.self, from: data)
        var ratings: [String: TitlePersonalRating] = [:]
        for entry in list.items {
            guard let id = entry.itemID, !id.isEmpty, entry.state.hasRating else { continue }
            ratings[id] = entry.state
        }
        return ratings
    }

    private func authenticated(_ path: [String], query: [URLQueryItem] = [], method: String = "GET",
                               body: Data? = nil) throws -> URLRequest {
        var request = try server.request(path: path, query: query, method: method, body: body)
        if let auth = request.value(forHTTPHeaderField: "Authorization"), auth.hasPrefix("Emby ") {
            request.setValue("MediaBrowser " + auth.dropFirst("Emby ".count), forHTTPHeaderField: "Authorization")
        }
        return request
    }

    private struct RatingList: Decodable {
        let items: [RatingPayload]
        enum CodingKeys: String, CodingKey { case items = "Items" }
    }

    private struct RatingPayload: Decodable {
        let itemID: String?
        let rating: Double?
        let likes: Bool?

        enum CodingKeys: String, CodingKey { case itemID = "ItemId", rating = "Rating", likes = "Likes" }

        var state: TitlePersonalRating { .init(score: rating, likes: likes) }
    }
}

struct PersonalRatingPreferences {
    static let storageKey = "personalRatingStylesByAccount"

    enum Style: String, CaseIterable, Codable, Identifiable {
        case thumbs, stars, numeric

        var id: Self { self }

        var title: String {
            switch self {
            case .thumbs: "Like and Dislike"
            case .stars: "Stars"
            case .numeric: "Score out of 10"
            }
        }
    }

    private var styles: [String: Style]

    init(data: Data = Data()) { styles = (try? JSONDecoder().decode([String: Style].self, from: data)) ?? [:] }

    var data: Data { (try? JSONEncoder().encode(styles)) ?? Data() }

    func style(accountID: String) -> Style { styles[accountID] ?? .thumbs }

    mutating func setStyle(_ style: Style, accountID: String) { styles[accountID] = style }
}
