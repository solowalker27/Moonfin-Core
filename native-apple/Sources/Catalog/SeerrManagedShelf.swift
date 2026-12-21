import Foundation

struct SeerrManagedShelves: Decodable, Sendable {
    let shelves: [SeerrManagedShelf]

    init(from decoder: Decoder) throws {
        var values = try decoder.unkeyedContainer()
        var included: Set<String> = []
        var shelves: [SeerrManagedShelf] = []
        while !values.isAtEnd {
            let value = try values.superDecoder()
            if let shelf = try? SeerrManagedShelf(from: value), shelf.isSupported,
               included.insert(shelf.homeRowID).inserted {
                shelves.append(shelf)
            }
        }
        self.shelves = shelves
    }
}

struct SeerrManagedShelf: Decodable, Hashable, Sendable {
    static let homeRowPrefix = "seerr:shelf:"

    enum Kind: Int, Decodable, Hashable, Sendable {
        case movieKeyword = 13, movieGenre, seriesKeyword, seriesGenre, search, studio, network
        case movieStreaming, seriesStreaming
    }

    struct Route {
        let path: [String]
        let query: [URLQueryItem]

        init(_ path: [String], _ query: [URLQueryItem] = []) {
            self.path = path
            self.query = query
        }
    }

    let id: Int
    let kind: Kind
    let title: String
    let data: String
    let enabled: Bool

    private enum CodingKeys: String, CodingKey { case id, kind = "type", title, data, enabled }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(Int.self, forKey: .id)
        kind = try values.decode(Kind.self, forKey: .kind)
        title = (try values.decodeIfPresent(String.self, forKey: .title) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let text = try? values.decode(String.self, forKey: .data) {
            data = text.trimmingCharacters(in: .whitespacesAndNewlines)
        } else if let number = try? values.decode(Int.self, forKey: .data) {
            data = String(number)
        } else {
            data = ""
        }
        enabled = try values.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
    }

    var homeRowID: String { Self.homeRowPrefix + "\(id):\(kind.rawValue)" }
    var isSupported: Bool { id > 0 && enabled && !title.isEmpty && route != nil }

    var route: Route? {
        guard !data.isEmpty else { return nil }
        let movie = ["discover", "movies"]
        let series = ["discover", "tv"]
        switch kind {
        case .movieKeyword:
            return Route(movie, [URLQueryItem(name: "keywords", value: data)])
        case .movieGenre:
            return Route(movie, [URLQueryItem(name: "genre", value: data)])
        case .seriesKeyword:
            return Route(series, [URLQueryItem(name: "keywords", value: data)])
        case .seriesGenre:
            return Route(series, [URLQueryItem(name: "genre", value: data)])
        case .search:
            return Route(["search"], [URLQueryItem(name: "query", value: data)])
        case .studio, .network:
            guard let id = Int(data) else { return nil }
            let company: SeerrCompanyKind = kind == .studio ? .studio : .network
            return company.path(providerID: id).map { Route($0) }
        case .movieStreaming, .seriesStreaming:
            let parts = data.split(separator: ",", omittingEmptySubsequences: false)
            guard parts.count >= 2 else { return nil }
            let region = parts[0].trimmingCharacters(in: .whitespacesAndNewlines)
            let providers = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
            guard !region.isEmpty, !providers.isEmpty else { return nil }
            return Route(kind == .movieStreaming ? movie : series, [
                URLQueryItem(name: "watchRegion", value: region), URLQueryItem(name: "watchProviders", value: providers)
            ])
        }
    }

    static func displayTitles(_ items: [SeerrTitle]) -> [SeerrTitle] {
        var seen: Set<String> = []
        return items.filter { item in
            item.isVisibleInSeerrDiscovery && seen.insert(item.id).inserted
        }
    }

    static func excludingAvailable(_ items: [SeerrTitle]) -> [SeerrTitle] {
        items.filter { ![4, 5].contains($0.mediaInfo?.status ?? 0) }
    }

    static func inlinePreview(_ page: SeerrPage, policy: SeerrDiscoverContentPolicy) -> [SeerrTitle] {
        Array(displayTitles(excludingAvailable(policy.visible(page.media))).prefix(10))
    }
}

struct SeerrPagedTitleResults {
    private(set) var items: [SeerrTitle] = []
    private(set) var nextPage: Int? = 1

    mutating func append(_ page: SeerrPage, requestedPage: Int, kind: SeerrKind? = nil, excludesAvailable: Bool = false) {
        guard nextPage == requestedPage else { return }
        let media = excludesAvailable ? SeerrManagedShelf.excludingAvailable(page.media) : page.media
        let incoming = kind.map { kind in media.filter { $0.kind == kind } } ?? media
        items = SeerrManagedShelf.displayTitles(items + incoming)
        nextPage = requestedPage < (page.totalPages ?? requestedPage) ? requestedPage + 1 : nil
    }
}
