import Foundation
import ImageIO

struct SiloTitleArtworkSource: RemoteTitleArtworkSource {
    private typealias Artwork = TitleArtworkClient
    private typealias Scope = ServerAdministrationClient.CurrentScope

    private struct ImagePage: Decodable {
        struct Entry: Decodable {
            let providerID: String?
            let url: String
            let originalURL: String
            let type: String
            let language: String?
            let width: Int?
            let height: Int?
            let rating: Double?

            enum CodingKeys: String, CodingKey {
                case url, type, language, width, height, rating
                case providerID = "provider_id"
                case originalURL = "original_url"
            }
        }

        struct Cursor: Decodable {
            let next: String?
            enum CodingKeys: String, CodingKey { case next = "next_cursor" }
        }

        let items: [Entry]
        let page: Cursor
    }

    private struct Selection: Encodable {
        let originalURL: String
        let type: String
        let providerID: String?

        enum CodingKeys: String, CodingKey {
            case type
            case originalURL = "original_url"
            case providerID = "provider_id"
        }
    }

    let server: SiloClient
    let profile: SiloClient.ProfileIdentity
    let itemID: String
    let kind: SiloTitle.Kind

    private static let providerLabels = ["tmdb": "TheMovieDb", "imdb": "IMDb", "tvdb": "TheTVDB"]

    func remoteKinds(for itemType: String) -> [TitleArtworkClient.Kind] {
        guard itemType == kind.rawValue else { return [] }
        switch kind {
        case .movie, .series: return [.primary, .backdrop, .logo]
        case .episode: return [.primary]
        case .season, .unknown: return []
        }
    }

    func remoteImages(itemID: String, type: TitleArtworkClient.Kind,
                      isCurrent: @escaping ServerAdministrationClient.CurrentScope) async throws -> TitleArtworkClient.RemoteChoices {
        guard itemID.utf8.elementsEqual(self.itemID.utf8), remoteKinds(for: kind.rawValue).contains(type),
              let serverType = serverType(for: type) else { throw TitleArtworkError.unavailableCategory }
        try await requireCurrent(isCurrent)
        try await server.requireItemAdministration(forProfile: profile)
        let canonical = try await server.detail(id: itemID, fresh: true, forProfile: profile)
        guard canonical.id.utf8.elementsEqual(itemID.utf8), canonical.kind == kind else { throw SiloClientError.invalidItem }

        var images: [Artwork.RemoteImage] = []
        var choices = Set<Artwork.RemoteImage.ID>()
        var cursors = Set<String>()
        var cursor: String?
        // Silo refetches the providers using each cursor. Keep the same bounded page size and count as Moonfin.
        for _ in 0..<5 {
            try await requireCurrent(isCurrent)
            var query = [URLQueryItem(name: "limit", value: "200")]
            if let cursor { query.append(URLQueryItem(name: "cursor", value: cursor)) }
            let result: ImagePage = try await server.decoded(["admin", "items", itemID, "images"], query: query,
                                                            fresh: true, forProfile: profile)
            for row in result.items.prefix(200) where row.type == serverType {
                guard (1...8_192).contains(row.originalURL.utf8.count), (row.providerID?.utf8.count ?? 0) <= 512,
                      await server.publicArtworkPreviewURL(row.url, forProfile: profile) != nil else { continue }
                let provider = row.providerID ?? ""
                let id = Artwork.RemoteImage.ID(itemID: itemID, type: type, provider: provider,
                                                url: row.url, originalKey: row.originalURL)
                guard choices.insert(id).inserted else { continue }
                images.append(.init(id: id, thumbnailURL: nil, width: row.width, height: row.height, language: row.language,
                                    communityRating: row.rating, voteCount: nil, providerLabel: Self.providerLabels[provider]))
            }
            guard let next = result.page.next else { break }
            guard !next.isEmpty, cursors.insert(next).inserted else { throw SiloClientError.invalidResponse }
            cursor = next
        }
        try await requireCurrent(isCurrent)
        let providers = Set(images.map(\.provider).filter { !$0.isEmpty }).sorted()
        return .init(providers: providers, images: images)
    }

    func useRemoteImage(itemID: String, image: TitleArtworkClient.RemoteImage,
                        isCurrent: @escaping ServerAdministrationClient.CurrentScope) async throws {
        guard let originalURL = image.id.originalKey, let type = serverType(for: image.type) else {
            throw TitleArtworkError.unavailableCategory
        }
        let fresh = try await remoteImages(itemID: itemID, type: image.type, isCurrent: isCurrent)
        guard fresh.images.contains(where: { $0.id == image.id }) else { throw TitleArtworkError.changed }
        try await server.requireItemAdministration(forProfile: profile)
        try await requireCurrent(isCurrent)

        let selection = Selection(originalURL: originalURL, type: type,
                                  providerID: image.id.provider.isEmpty ? nil : image.id.provider)
        let body = try JSONEncoder().encode(selection)
        let response = try await server.send(["admin", "items", itemID, "images", "apply"], method: "POST", body: body,
                                             retryUnauthorized: false, forProfile: profile)
        struct Applied: Decodable {
            let id: String
            enum CodingKeys: String, CodingKey { case id = "content_id" }
            init(from decoder: Decoder) throws {
                id = try decoder.container(keyedBy: CodingKeys.self).identifier(forKey: .id)
            }
        }
        guard let applied = try? JSONDecoder().decode(Applied.self, from: response),
              applied.id.utf8.elementsEqual(itemID.utf8) else { throw SiloClientError.invalidResponse }
        try await requireCurrent(isCurrent)
    }

    func remotePreview(for image: TitleArtworkClient.RemoteImage, thumbnail: Bool,
                       isCurrent: @escaping ServerAdministrationClient.CurrentScope) async throws -> CGImage {
        try await requireCurrent(isCurrent)
        guard image.id.itemID.utf8.elementsEqual(itemID.utf8),
              let url = await server.publicArtworkPreviewURL(image.id.url, forProfile: profile) else {
            throw TitleArtworkError.invalidImage
        }
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.httpShouldHandleCookies = false
        return try await Artwork.readRemotePreview(.init(request: request, requiresServerAuthorization: false),
                                                    thumbnail: thumbnail, allowPublicRedirects: false) {
            guard await isCurrent() else { return false }
            return await server.activeProfile == profile
        }
    }

    private func requireCurrent(_ isCurrent: Scope) async throws {
        guard await isCurrent(), await server.activeProfile == profile, !Task.isCancelled else { throw CancellationError() }
    }

    private func serverType(for kind: Artwork.Kind) -> String? {
        switch kind {
        case .primary: "poster"
        case .backdrop: "backdrop"
        case .logo: "logo"
        default: nil
        }
    }
}
