import Foundation

struct NativeMediaBarSourceSettings: Codable, Equatable, Sendable {
    enum Source: String, Codable, CaseIterable, Sendable {
        case random, recentlyAdded, recentlyReleased, newReleases

        var isDated: Bool { self == .recentlyAdded || self == .recentlyReleased }
    }

    enum Content: String, Codable, CaseIterable, Sendable {
        case both, movies
        case tvShows = "tvshows"

        var itemTypes: [String] {
            switch self {
            case .both: ["Movie", "Series"]
            case .movies: ["Movie"]
            case .tvShows: ["Series"]
            }
        }
    }

    enum ItemCount: Int, Codable, CaseIterable, Sendable {
        case five = 5, ten = 10, fifteen = 15, twenty = 20, twentyFive = 25, thirty = 30
    }

    enum ReleaseDays: Int, Codable, CaseIterable, Sendable {
        case seven = 7, fourteen = 14, thirty = 30, sixty = 60, ninety = 90

        func lowerBound(from now: Date) -> Date {
            now.addingTimeInterval(-Double(rawValue) * 86_400)
        }
    }

    var source: Source
    var content: Content
    var libraryIDs: Set<String>
    var releaseDays: ReleaseDays
    var collectionIDs: Set<String>
    var externalChartIDs: Set<String>
    var itemCount: ItemCount
    var excludedGenres: Set<String>

    private enum CodingKeys: String, CodingKey { case source, content, libraryIDs, releaseDays, collectionIDs, externalChartIDs, itemCount, excludedGenres }

    init(source: Source = .random, content: Content = .both, libraryIDs: Set<String> = [],
         releaseDays: ReleaseDays = .thirty, collectionIDs: Set<String> = [], externalChartIDs: Set<String> = [],
         itemCount: ItemCount = .ten, excludedGenres: Set<String> = []) {
        self.source = source
        self.content = content
        self.libraryIDs = libraryIDs
        self.releaseDays = releaseDays
        self.collectionIDs = collectionIDs
        self.externalChartIDs = externalChartIDs
        self.itemCount = itemCount
        self.excludedGenres = excludedGenres
    }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        self.init(source: (try? fields.decode(Source.self, forKey: .source)) ?? .random,
                  content: (try? fields.decode(Content.self, forKey: .content)) ?? .both,
                  libraryIDs: (try? fields.decode(Set<String>.self, forKey: .libraryIDs)) ?? [],
                  releaseDays: (try? fields.decode(ReleaseDays.self, forKey: .releaseDays)) ?? .thirty,
                  collectionIDs: (try? fields.decode(Set<String>.self, forKey: .collectionIDs)) ?? [],
                  externalChartIDs: (try? fields.decode(Set<String>.self, forKey: .externalChartIDs)) ?? [],
                  itemCount: (try? fields.decode(ItemCount.self, forKey: .itemCount)) ?? .ten,
                  excludedGenres: (try? fields.decode(Set<String>.self, forKey: .excludedGenres)) ?? [])
    }

    static func eligibleLibraries(in libraries: [MediaItem]) -> [MediaItem] {
        var seen = Set<String>()
        return libraries.filter {
            let name = normalized($0.name)
            let type = normalized($0.collectionType)
            return !$0.id.isEmpty && $0.type != "BoxSet" && !["folders", "recordings"].contains(name)
                && ["", "mixed", "unknown", "movies", "tvshows"].contains(type)
                && seen.insert($0.id).inserted
        }
    }

    static func eligibleCollections(in collections: [MediaItem]) -> [MediaItem] {
        var seen = Set<String>()
        return collections.filter { !$0.id.isEmpty && $0.type == "BoxSet" && seen.insert($0.id).inserted }
    }

    func itemTypes(in parent: MediaItem) -> [String] {
        if parent.type == "BoxSet" { return content.itemTypes }
        return switch Self.normalized(parent.collectionType) {
        case "movies": content == .tvShows ? [] : ["Movie"]
        case "tvshows": content == .movies ? [] : ["Series"]
        default: content.itemTypes
        }
    }

    func libraries(in authorizedLibraries: [MediaItem]) -> [MediaItem] {
        parents(libraries: authorizedLibraries, collections: [])
    }

    func parents(libraries: [MediaItem], collections: [MediaItem]) -> [MediaItem] {
        let available = Self.eligibleLibraries(in: libraries).filter { !itemTypes(in: $0).isEmpty }
        let selectedLibraries = available.filter { libraryIDs.contains($0.id) }
        let selectedCollections = Self.eligibleCollections(in: collections).filter { collectionIDs.contains($0.id) }
        let selected = selectedLibraries + selectedCollections
        return selected.isEmpty ? available : selected
    }

    static func includesGenres(_ genres: [String]?, excluding names: Set<String>) -> Bool {
        guard !names.isEmpty, let genres else { return true }
        return genres.allSatisfy { !names.contains($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
    }

    static func eligibleTitles(in items: [MediaItem], types: [String], hidesWatched: Bool,
                               excludedGenres: Set<String> = []) -> [MediaItem] {
        var seen = Set<String>()
        return items.filter { item in
            guard !item.id.isEmpty, types.contains(item.type),
                  item.backdropImageTags?.contains(where: { !$0.isEmpty }) == true,
                  includesGenres(item.genres, excluding: excludedGenres) else { return false }
            let watched = item.userData?.played == true ||
                (item.type == "Series" && (item.childCount.map { $0 > 0 } ?? true)
                    && item.userData?.unplayedItemCount.map { $0 <= 0 } == true)
            return (!hidesWatched || !watched) && seen.insert(item.id).inserted
        }
    }

    static func isPresentEpisode(_ item: MediaItem) -> Bool {
        item.type == "Episode" && normalized(item.locationType) != "virtual"
            && item.isVirtualItem != true && item.isMissing != true && item.isPlaceholder != true
    }

    static func recentlyAired(_ episode: MediaItem, now: Date, days: ReleaseDays) -> Date? {
        guard isPresentEpisode(episode), let released = date(episode.premiereDate),
              (days.lowerBound(from: now)...now).contains(released) else { return nil }
        return released
    }

    static func recentSeriesIDs(in episodes: [MediaItem], now: Date, days: ReleaseDays) -> [String] {
        let present = episodes.compactMap { episode -> (id: String, airDate: Date)? in
            guard let id = episode.seriesID, !id.isEmpty, !id.contains(","),
                  let aired = recentlyAired(episode, now: now, days: days) else { return nil }
            return (id, aired)
        }.sorted { $0.airDate > $1.airDate }
        var seen = Set<String>()
        return Array(present.filter { seen.insert($0.id).inserted }.map(\.id).prefix(NativeMediaBarQuery.titleLimit))
    }

    static func date(_ value: String?) -> Date? {
        guard let value else { return nil }
        if value.count == 10 {
            let day = Date.ISO8601FormatStyle().year().month().day().dateSeparator(.dash)
            return try? day.parse(value)
        }
        return try? Date.ISO8601FormatStyle(includingFractionalSeconds: value.contains(".")).parse(value)
    }

    private static func normalized(_ value: String?) -> String {
        value?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
    }
}

enum NativeMediaBarQuery: Sendable {
    enum Parent: Sendable {
        case library(String)
        case collection(String)

        init(_ item: MediaItem) {
            self = item.type == "BoxSet" ? .collection(item.id) : .library(item.id)
        }

        var id: String {
            switch self {
            case .library(let id), .collection(let id): id
            }
        }
    }

    enum ReleaseEpisodes: Sendable {
        case series(String, since: Date)
        case season(String)
    }

    static let titleLimit = 40
    static let episodeLimit = 300
    static let collectionLimit = 200

    case titles(parent: Parent, types: [String], source: NativeMediaBarSourceSettings.Source, now: Date, hidesWatched: Bool)
    case episodes(parent: Parent, since: Date)
    case series(ids: [String])
    case releaseEpisodes(ReleaseEpisodes)
}

extension MediaServer {
    func mediaBarGenreNames() async throws -> [String] {
        let libraries = session.kind == .plex ? try await navigationLibraries() : []
        let available = try await GenreBrowser(server: self).allGenres(libraries: libraries)
        let names = available.map { $0.name.trimmingCharacters(in: .whitespacesAndNewlines) }
        return Set(names.filter { !$0.isEmpty }).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    func mediaBarCollections() async throws -> [MediaItem] {
        let lists = try await LibraryListsClient(server: self).lists(.collection, limit: NativeMediaBarQuery.collectionLimit)
        return Array(NativeMediaBarSourceSettings.eligibleCollections(in: lists).prefix(NativeMediaBarQuery.collectionLimit))
    }

    func mediaBarTitles(_ settings: NativeMediaBarSourceSettings, hidesWatched: Bool,
                        now: Date = .now) async throws -> [MediaItem] {
        let collections = settings.collectionIDs.isEmpty ? [] : try await mediaBarCollections()
        let hasSelectedCollections = collections.contains { settings.collectionIDs.contains($0.id) }
        let libraries = settings.libraryIDs.isEmpty && hasSelectedCollections ? [] : try await navigationLibraries()
        let parents = settings.parents(libraries: libraries, collections: collections)
        let ordered = settings.source == .random || settings.source == .newReleases ? parents.shuffled() : parents
        let minimumPool = settings.itemCount.rawValue * 2
        let recent = try await mediaBarBatches(ordered, minimumPool: minimumPool) { parent in
            let itemTypes = settings.itemTypes(in: parent)
            if settings.source == .newReleases {
                guard itemTypes.contains("Series") else { return [] }
                let episodes = try await page(.mediaBar(.episodes(parent: .init(parent),
                    since: settings.releaseDays.lowerBound(from: now)))).items
                let ids = NativeMediaBarSourceSettings.recentSeriesIDs(in: episodes, now: now, days: settings.releaseDays)
                guard !ids.isEmpty else { return [] }
                let series = try await page(.mediaBar(.series(ids: ids))).items
                let allowed = Set(ids)
                return NativeMediaBarSourceSettings.eligibleTitles(in: series.filter { allowed.contains($0.id) },
                                                                   types: ["Series"], hidesWatched: false,
                                                                   excludedGenres: settings.excludedGenres)
            }
            return try await mediaBarTitles(in: parent, types: itemTypes, source: settings.source,
                                           now: now, hidesWatched: hidesWatched, excludedGenres: settings.excludedGenres)
        }
        let items: [MediaItem]
        if settings.source == .newReleases && recent.items.isEmpty {
            items = try await mediaBarBatches(recent.accessible, minimumPool: minimumPool) { parent in
                try await mediaBarTitles(in: parent, types: settings.itemTypes(in: parent), source: .random,
                                         now: now, hidesWatched: false, excludedGenres: settings.excludedGenres)
            }.items
        } else {
            items = recent.items
        }
        return FeaturedMediaBarSelection.titles(in: items, limit: settings.itemCount)
    }

    private func mediaBarTitles(in parent: MediaItem, types: [String], source: NativeMediaBarSourceSettings.Source,
                                now: Date, hidesWatched: Bool, excludedGenres: Set<String>) async throws -> [MediaItem] {
        let items = try await page(.mediaBar(.titles(parent: .init(parent), types: types, source: source,
                                                    now: now, hidesWatched: hidesWatched))).items
        let eligible = NativeMediaBarSourceSettings.eligibleTitles(in: items, types: types,
                                                                   hidesWatched: hidesWatched && source.isDated,
                                                                   excludedGenres: excludedGenres)
        switch source {
        case .random: return eligible.shuffled()
        case .recentlyReleased:
            return eligible.filter { item in
                NativeMediaBarSourceSettings.date(item.premiereDate).map { $0 <= now } ?? false
            }
        case .recentlyAdded, .newReleases: return eligible
        }
    }

    private func mediaBarBatches(_ parents: [MediaItem], minimumPool: Int,
                                 load: @escaping @Sendable (MediaItem) async throws -> [MediaItem]) async throws
        -> (items: [MediaItem], accessible: [MediaItem]) {
        var result: [MediaItem] = []
        var accessible: [MediaItem] = []
        for start in stride(from: 0, to: parents.count, by: 4) {
            try Task.checkCancellation()
            let end = min(start + 4, parents.count)
            let batch = await withTaskGroup(of: (Int, [MediaItem]?).self) { group in
                for index in start..<end {
                    let parent = parents[index]
                    group.addTask {
                        do {
                            return (index, try await load(parent))
                        } catch MediaServerError.http(let status) where status == 401 || status == 403 {
                            return (index, nil)
                        } catch {
                            return (index, [])
                        }
                    }
                }
                var completed: [(Int, [MediaItem])] = []
                for await (index, items) in group {
                    if let items { completed.append((index, items)) }
                }
                return completed.sorted { $0.0 < $1.0 }
            }
            for (index, items) in batch {
                result += items
                accessible.append(parents[index])
            }
            if Set(result.map(\.id)).count >= minimumPool { break }
        }
        try Task.checkCancellation()
        return (result, accessible)
    }
}
