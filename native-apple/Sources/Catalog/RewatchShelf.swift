import Foundation

struct RewatchOptions: Codable, Hashable, Sendable {
    enum Sort: String, Codable, CaseIterable, Identifiable, Sendable {
        case recentlyWatched, shuffle
        var id: Self { self }
        var title: String { self == .recentlyWatched ? "Recently Watched" : "Shuffle" }
    }

    var movies = true
    var shows = true
    var collections = true
    var sort = Sort.recentlyWatched
}

enum RewatchSelection {
    static func historyParents(in libraries: [MediaItem], for scope: HomeRecommendationOptions.Scope) -> [String?] {
        let types: Set<String>
        switch scope {
        case .movies: types = ["movies"]
        case .shows: types = ["tvshows"]
        case .both: types = ["movies", "tvshows"]
        }
        var seen = Set<String>()
        let ids = libraries.compactMap { library -> String? in
            let type = library.collectionType?.lowercased() ?? ""
            guard !library.id.isEmpty, type.isEmpty || types.contains(type), seen.insert(library.id).inserted else { return nil }
            return library.id
        }
        return ids.isEmpty ? [nil] : ids.map(Optional.some)
    }

    struct Entry: Sendable {
        let item: MediaItem
        let date: Date?
    }

    static func firstEpisode(in episodes: [MediaItem]) -> MediaItem? {
        let available = episodes.filter {
            $0.type == "Episode" && !$0.id.isEmpty && $0.isVirtualItem != true && $0.isMissing != true && $0.locationType != "Virtual"
        }
        guard available.allSatisfy({ $0.userData?.played == true }) else { return nil }
        return available.min { first, second in
            let season = first.parentIndexNumber ?? Int.max
            let otherSeason = second.parentIndexNumber ?? Int.max
            if season != otherSeason { return season < otherSeason }
            let episode = first.indexNumber ?? Int.max
            let otherEpisode = second.indexNumber ?? Int.max
            if episode != otherEpisode { return episode < otherEpisode }
            return first.name.localizedStandardCompare(second.name) == .orderedAscending
        }
    }

    static func isCompletedCollection(_ children: [MediaItem]) -> Bool {
        !children.isEmpty && children.allSatisfy { $0.userData?.played == true }
    }

    static func latestWatch(in items: [MediaItem]) -> Date? {
        items.compactMap { $0.userData?.lastPlayed }.max()
    }

    static func items(_ entries: [Entry], sort: RewatchOptions.Sort) -> [MediaItem] {
        let ordered: [Entry]
        if sort == .shuffle {
            ordered = entries.shuffled()
        } else {
            ordered = entries.sorted {
                let lhs = $0.date ?? .distantPast
                let rhs = $1.date ?? .distantPast
                if lhs != rhs { return lhs > rhs }
                return $0.item.name.localizedStandardCompare($1.item.name) == .orderedAscending
            }
        }
        var seen = Set<String>()
        let distinct = ordered.filter { seen.insert($0.item.id).inserted }
        return distinct.prefix(15).map(\.item)
    }
}

struct RewatchClient: Sendable {
    let server: MediaServer

    func items(_ options: RewatchOptions, honorsLibraryVisibility: Bool = false) async -> [MediaItem] {
        let libraries = honorsLibraryVisibility && (options.movies || options.shows) ? await visibleLibraries() : []
        async let movies = options.movies ? watched(.movies, in: libraries) : []
        async let shows = options.shows ? showEntries(in: libraries) : []
        async let collections = options.collections ? collectionEntries() : []
        let movieEntries = await movies.filter { $0.type == "Movie" && $0.userData?.played == true }.map {
            RewatchSelection.Entry(item: $0, date: $0.userData?.lastPlayed)
        }
        let entries = await movieEntries + shows + collections
        return RewatchSelection.items(entries, sort: options.sort)
    }

    private func visibleLibraries() async -> [MediaItem] {
        guard server.session.kind == .jellyfin,
              let configuration = try? await LibraryProfileConfigurationClient(server: server).load(),
              configuration.hiddenViews?.isEmpty == false else { return [] }
        return (try? await server.navigationLibraries(configuration: configuration)) ?? []
    }

    private func watched(_ scope: HomeRecommendationOptions.Scope, in libraries: [MediaItem]) async -> [MediaItem] {
        let options = HomeRecommendationOptions(scope: scope)
        let pages = await resolve(RewatchSelection.historyParents(in: libraries, for: scope)) { parent in
            try? await server.page(.recommendationSeeds(options, parentID: parent)).items
        }
        return pages.flatMap { $0 }
    }

    private func showEntries(in libraries: [MediaItem]) async -> [RewatchSelection.Entry] {
        let episodes = await watched(.shows, in: libraries).filter { $0.type == "Episode" && $0.seriesID?.isEmpty == false }
        let groups = Dictionary(grouping: episodes) { $0.seriesID ?? "" }
        return await resolve(Array(groups.keys)) { id in
            guard let episodes = try? await server.page(.episodes(seriesID: id, seasonID: nil)).items,
                  let item = RewatchSelection.firstEpisode(in: episodes) else { return nil }
            return RewatchSelection.Entry(item: item, date: RewatchSelection.latestWatch(in: groups[id] ?? []))
        }
    }

    private func collectionEntries() async -> [RewatchSelection.Entry] {
        let client = LibraryListsClient(server: server)
        guard let lists = try? await client.lists(.collection) else { return [] }
        return await resolve(Array(lists.prefix(50))) { item in
            guard let children = try? await LibraryListsClient(server: server).entries(in: item, kind: .collection),
                  RewatchSelection.isCompletedCollection(children) else { return nil }
            return RewatchSelection.Entry(item: item, date: RewatchSelection.latestWatch(in: children))
        }
    }

    private func resolve<Item: Sendable, Result: Sendable>(_ items: [Item],
        body: @escaping @Sendable (Item) async -> Result?
    ) async -> [Result] {
        var result: [Result] = []
        for offset in stride(from: 0, to: items.count, by: 5) {
            guard !Task.isCancelled else { break }
            let batch = items.dropFirst(offset).prefix(5)
            let resolved = await withTaskGroup(of: Result?.self) { group in
                for item in batch { group.addTask { await body(item) } }
                var entries: [Result] = []
                for await entry in group { if let entry { entries.append(entry) } }
                return entries
            }
            result += resolved
        }
        return result
    }
}
