import Foundation

enum SeerrRecentDiscovery {
    case recentlyAdded, recentRequests

    static let limit = 15
}

struct SeerrRecentMedia: Decodable, Sendable {
    let id: Int?
    let tmdbId: Int?
    let tvdbId: Int?
    let mediaType: String?
    let title: String?
    let name: String?
    let overview: String?
    let releaseDate: String?
    let firstAirDate: String?
    let posterPath: String?
    let status: Int?
    let status4k: Int?
    let adult: Bool?

    func title(kind: SeerrKind? = nil) -> SeerrTitle? {
        guard let tmdbId, tmdbId > 0, let kind = kind ?? mediaType.flatMap(SeerrKind.init(rawValue:)) else { return nil }
        return SeerrTitle(recentMedia: self, tmdbID: tmdbId, kind: kind)
    }
}

struct SeerrRecentMediaPage: Decodable {
    private let results: [SeerrRecentMedia]?

    var titles: [SeerrTitle] {
        SeerrManagedShelf.displayTitles((results ?? []).compactMap { $0.title() })
    }
}

struct SeerrRecentRequestPage: Decodable {
    private struct Request: Decodable {
        let type: String?
        let media: SeerrRecentMedia?
        let requestedBy: SeerrIssueUser?
    }

    private let results: [Request]?

    func titles(ownedBy userID: Int?) -> [SeerrTitle] {
        SeerrManagedShelf.displayTitles((results ?? []).compactMap { request -> SeerrTitle? in
            if let userID, let owner = request.requestedBy?.id, owner != userID { return nil }
            return request.media?.title(kind: request.type.flatMap(SeerrKind.init(rawValue:)))
        })
    }
}

extension SeerrClient {
    func recentDiscovery(_ source: SeerrRecentDiscovery, user: SeerrIssueUser) async throws -> [SeerrTitle] {
        let endpoint = Endpoint.recentDiscovery(source, user: user)
        let entries: [SeerrTitle]
        switch source {
        case .recentlyAdded:
            entries = try await send(endpoint, as: SeerrRecentMediaPage.self).titles
        case .recentRequests:
            entries = try await send(endpoint, as: SeerrRecentRequestPage.self).titles(ownedBy: user.requestOwnerScope)
        }

        var titles = entries
        for start in stride(from: 0, to: entries.count, by: 4) {
            try Task.checkCancellation()
            let end = min(start + 4, entries.count)
            await withTaskGroup(of: (Int, SeerrTitle?).self) { group in
                for index in start..<end {
                    let entry = entries[index]
                    group.addTask {
                        guard let kind = entry.kind,
                              let detail = try? await send(.detail(kind: kind, id: entry.tmdbID), as: SeerrTitle.self),
                              detail.id == entry.id else { return (index, nil) }
                        return (index, detail.preservingAdultSignal(from: entry))
                    }
                }
                for await (index, title) in group {
                    if let title { titles[index] = title }
                }
            }
        }
        try Task.checkCancellation()
        return SeerrManagedShelf.displayTitles(titles)
    }
}
