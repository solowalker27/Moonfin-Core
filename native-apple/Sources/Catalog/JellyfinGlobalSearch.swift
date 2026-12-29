import Foundation

struct JellyfinGlobalSearch: Sendable {
    enum Page: Equatable, Sendable {
        case initial
        case refill([String])

        var limit: Int {
            switch self {
            case .initial: 240
            case .refill: JellyfinGlobalSearch.visibleGroupLimit
            }
        }

        var includedTypes: String? {
            guard case .refill(let types) = self else { return nil }
            return types.joined(separator: ",")
        }

        // People and channels have independent requests. The untyped page also
        // lets Jellyfin return current TV programs alongside ordinary titles.
        var excludedTypes: String? {
            guard case .initial = self else { return nil }
            return "Person,Studio,Genre,MusicGenre,TvChannel"
        }
    }

    typealias Loader = @Sendable (Page) async throws -> [MediaItem]
    private typealias Category = NativeSearchSections.Category

    private struct ResultGroup: Sendable {
        let category: Category
        let types: [String]
    }

    static let visibleGroupLimit = 24
    private static let groups: [ResultGroup] = {
        let types = MediaServer.searchItemTypes + ["AlbumArtist", "CollectionFolder", "UserView"]
        let requested = Dictionary(grouping: types) { Category(type: $0) }
        return Category.allCases.compactMap { category in
            requested[category].map { ResultGroup(category: category, types: $0) }
        }
    }()
    private static let searchableCategories = Set(groups.map(\.category))

    func search(allowing isVisible: @Sendable (MediaItem) -> Bool = { _ in true },
                load: @escaping Loader) async throws -> [MediaItem] {
        let page = try await load(.initial)
        try Task.checkCancellation()
        let primary = Self.unique(page)
        guard page.count >= Page.initial.limit else { return Self.visible(primary, allowing: isVisible) }

        let counts = Dictionary(grouping: primary) { Category(type: $0.type) }.mapValues(\.count)
        let shortGroups = Self.groups.filter { counts[$0.category, default: 0] < Self.visibleGroupLimit }
        let supplemental = await refill(shortGroups, load: load)
        try Task.checkCancellation()
        return Self.visible(Self.unique(primary + supplemental), allowing: isVisible)
    }

    private func refill(_ groups: [ResultGroup], load: @escaping Loader) async -> [MediaItem] {
        await withTaskGroup(of: (Int, [MediaItem]).self) { tasks in
            for (index, group) in groups.enumerated() {
                tasks.addTask {
                    guard !Task.isCancelled,
                          let items = try? await load(.refill(group.types)) else { return (index, []) }
                    return (index, items.filter { Category(type: $0.type) == group.category })
                }
            }
            var responses = Array(repeating: [MediaItem](), count: groups.count)
            for await (index, items) in tasks { responses[index] = items }
            return responses.flatMap { $0 }
        }
    }

    private static func unique(_ items: [MediaItem]) -> [MediaItem] {
        var seen = Set<String>()
        return items.filter { !$0.id.isEmpty && seen.insert($0.id).inserted }
    }

    private static func visible(_ items: [MediaItem], allowing isVisible: (MediaItem) -> Bool) -> [MediaItem] {
        var counts: [Category: Int] = [:]
        return items.filter { item in
            let category = Category(type: item.type)
            guard searchableCategories.contains(category), counts[category, default: 0] < visibleGroupLimit,
                  isVisible(item) else { return false }
            counts[category, default: 0] += 1
            return true
        }
    }
}

extension MediaServer {
    func searchTitles(_ term: String, includingSeriesProgress: Bool = false, includingProviderIDs: Bool = false,
                      allowing isVisible: @escaping @Sendable (MediaItem) -> Bool) async throws -> [MediaItem] {
        guard session.kind == .jellyfin else { return try await page(.search(term)).items }
        guard let query = CatalogSearchTerm(term) else { throw MediaServerError.invalidURL }
        return try await JellyfinGlobalSearch().search(allowing: isVisible) { searchPage in
            try await page(.jellyfinSearch(query, page: searchPage, includingSeriesProgress: includingSeriesProgress,
                                         includingProviderIDs: includingProviderIDs)).items
        }
    }
}
