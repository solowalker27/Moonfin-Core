import Foundation

extension SiloClient {
    func favorites(kind: SiloTitle.Kind, cursor: String? = nil) async throws -> SiloCatalogPage {
        guard [.movie, .series, .episode].contains(kind) else { return SiloCatalogPage(items: []) }
        let rule = #"[{"match":"any","rules":[{"field":"favorited","op":"is","value":true}]}]"#
        var query = [
            URLQueryItem(name: "groups", value: rule),
            URLQueryItem(name: "type", value: kind.rawValue),
            URLQueryItem(name: "sort", value: "title"),
            URLQueryItem(name: "image_size", value: "medium"),
            URLQueryItem(name: "limit", value: "100")
        ]
        if let cursor { query.append(URLQueryItem(name: "cursor", value: cursor)) }
        return try await decoded(["catalog"], query: query)
    }

    func setFavorite(_ title: SiloTitle, enabled: Bool) async throws {
        guard title.kind != .unknown else { throw SiloClientError.invalidItem }
        try await send(["favorites", title.id], method: enabled ? "PUT" : "DELETE")
    }

    func setPlayed(_ title: SiloTitle, enabled: Bool) async throws {
        guard title.kind != .unknown else { throw SiloClientError.invalidItem }
        try await send(["watched", title.id], method: enabled ? "POST" : "DELETE")
    }

    func setRating(_ title: SiloTitle, stars: Int?) async throws {
        guard title.kind != .unknown else { throw SiloClientError.invalidItem }
        if let stars {
            guard (1...5).contains(stars) else { throw SiloClientError.invalidRating }
            try await send(["ratings", title.id], method: "PUT", body: JSONEncoder().encode(["rating": stars]))
        } else {
            try await send(["ratings", title.id], method: "DELETE")
        }
    }
}
