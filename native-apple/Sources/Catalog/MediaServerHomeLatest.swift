import Foundation

enum RecentlyReleasedSeriesType: String, Codable, CaseIterable, Identifiable, Sendable {
    case series, season, episode

    var id: Self { self }

    var title: String {
        switch self {
        case .series: "Series"
        case .season: "Seasons"
        case .episode: "Episodes"
        }
    }

    var itemType: String {
        switch self {
        case .series: "Series"
        case .season: "Season"
        case .episode: "Episode"
        }
    }
}

struct HomeRecentlyReleasedQuery: Sendable {
    let library: MediaItem
    let seriesType: RecentlyReleasedSeriesType
    let limit: Int
    let hidesWatched: Bool
    let includesProviderIDs: Bool
    let before: Date
    var compactFields = false

    var itemTypes: [String]? {
        switch library.collectionType?.lowercased() {
        case "tvshows", "shows": [seriesType.itemType]
        case "movies": ["Movie"]
        case "music": ["MusicAlbum"]
        case "books": ["Book", "AudioBook"]
        case "audiobooks": ["AudioBook", "Audio"]
        default: nil
        }
    }
}

extension MediaServer {
    struct LatestConfiguration: Decodable, Sendable {
        private struct Profile: Decodable {
            let configuration: LatestConfiguration?
            enum CodingKeys: String, CodingKey { case configuration = "Configuration", camelConfiguration = "configuration" }

            init(from decoder: Decoder) throws {
                let values = try decoder.container(keyedBy: CodingKeys.self)
                configuration = try values.decodeIfPresent(LatestConfiguration.self, forKey: .configuration)
                    ?? values.decodeIfPresent(LatestConfiguration.self, forKey: .camelConfiguration)
            }
        }

        var excluded: [String]?
        var hiddenViews: [String]?
        var orderedViews: [String]?

        enum CodingKeys: String, CodingKey {
            case excluded = "LatestItemsExcludes", hiddenViews = "MyMediaExcludes", orderedViews = "OrderedViews"
            case camelExcluded = "latestItemsExcludes", camelHiddenViews = "myMediaExcludes", camelOrderedViews = "orderedViews"
        }

        init(excluded: [String]? = nil, hiddenViews: [String]? = nil, orderedViews: [String]? = nil) {
            self.excluded = excluded
            self.hiddenViews = hiddenViews
            self.orderedViews = orderedViews
        }

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            excluded = try values.decodeIfPresent([String].self, forKey: .excluded)
                ?? values.decodeIfPresent([String].self, forKey: .camelExcluded)
            hiddenViews = try values.decodeIfPresent([String].self, forKey: .hiddenViews)
                ?? values.decodeIfPresent([String].self, forKey: .camelHiddenViews)
            orderedViews = try values.decodeIfPresent([String].self, forKey: .orderedViews)
                ?? values.decodeIfPresent([String].self, forKey: .camelOrderedViews)
        }

        static func decode(_ data: Data) throws -> Self {
            try JSONDecoder().decode(Profile.self, from: data).configuration ?? .init()
        }

        func excludes(_ library: MediaItem) -> Bool {
            !LatestLibraryVisibilityClient.includes(library, excluded: Set(excluded ?? []))
        }
    }

    func latestConfigurationRequest() throws -> URLRequest? {
        guard session.kind != .plex else { return nil }
        guard !session.token.isEmpty, !session.userID.isEmpty else { throw MediaServerError.http(401) }
        return try request(path: ["Users", session.kind == .emby ? session.userID : "Me"])
    }

    func latestConfiguration() async throws -> LatestConfiguration {
        guard let request = try latestConfigurationRequest() else { return .init() }
        return try LatestConfiguration.decode(await send(request))
    }

    func recentlyReleasedHomeItems(_ query: HomeRecentlyReleasedQuery) async throws -> [MediaItem] {
        do {
            return try await page(.recentlyReleasedForHome(query)).items
        } catch MediaServerError.http(let status) where status >= 500 && session.kind != .plex {
            var fallback = query
            fallback.compactFields = true
            return try await page(.recentlyReleasedForHome(fallback)).items
        }
    }

    func latestHomeAccess(configuration supplied: LatestConfiguration? = nil) async throws -> FederatedHomeLatest.Access {
        async let response = page(.latestLibraries)
        let configuration: LatestConfiguration
        if let supplied {
            configuration = supplied
        } else {
            configuration = (try? await latestConfiguration()) ?? .init()
        }
        var libraries = try await response.items
        if session.kind == .emby {
            let present = Set(libraries.flatMap { [$0.id] + [$0.guid].compactMap { $0 } })
            let missing = (configuration.hiddenViews ?? []).filter { !$0.isEmpty && !$0.contains(",") && !present.contains($0) }
            for start in stride(from: 0, to: missing.count, by: 100) {
                try Task.checkCancellation()
                let ids = missing[start..<min(start + 100, missing.count)]
                let requested = Set(ids)
                let detail = try request(path: ["Users", session.userID, "Items"], query: [
                    URLQueryItem(name: "Ids", value: ids.joined(separator: ","))
                ])
                if let data = try? await send(detail), let page = try? JSONDecoder().decode(MediaPage.self, from: data) {
                    libraries += page.items.filter {
                        !$0.name.isEmpty && (requested.contains($0.id) || $0.guid.map(requested.contains) == true)
                    }
                }
            }
            if !missing.isEmpty, let order = configuration.orderedViews, !order.isEmpty {
                let ranks = Dictionary(order.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: { first, _ in first })
                libraries = libraries.enumerated().sorted { left, right in
                    let a = ranks[left.element.id] ?? left.element.guid.flatMap { ranks[$0] } ?? Int.max
                    let b = ranks[right.element.id] ?? right.element.guid.flatMap { ranks[$0] } ?? Int.max
                    return a == b ? left.offset < right.offset : a < b
                }.map(\.element)
            }
        }
        try Task.checkCancellation()
        return .init(libraries: libraries, excluded: Set(configuration.excluded ?? []))
    }
}
