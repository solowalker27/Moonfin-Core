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

    private enum CodingKeys: String, CodingKey { case source, content, libraryIDs, releaseDays }

    init(source: Source = .random, content: Content = .both, libraryIDs: Set<String> = [],
         releaseDays: ReleaseDays = .thirty) {
        self.source = source
        self.content = content
        self.libraryIDs = libraryIDs
        self.releaseDays = releaseDays
    }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        self.init(source: (try? fields.decode(Source.self, forKey: .source)) ?? .random,
                  content: (try? fields.decode(Content.self, forKey: .content)) ?? .both,
                  libraryIDs: (try? fields.decode(Set<String>.self, forKey: .libraryIDs)) ?? [],
                  releaseDays: (try? fields.decode(ReleaseDays.self, forKey: .releaseDays)) ?? .thirty)
    }

    static func eligibleLibraries(in libraries: [MediaItem]) -> [MediaItem] {
        var seen = Set<String>()
        return libraries.filter {
            let name = normalized($0.name)
            let type = normalized($0.collectionType)
            return !$0.id.isEmpty && !["folders", "recordings"].contains(name)
                && ["", "mixed", "unknown", "movies", "tvshows"].contains(type)
                && seen.insert($0.id).inserted
        }
    }

    func itemTypes(in library: MediaItem) -> [String] {
        switch Self.normalized(library.collectionType) {
        case "movies": content == .tvShows ? [] : ["Movie"]
        case "tvshows": content == .movies ? [] : ["Series"]
        default: content.itemTypes
        }
    }

    func libraries(in authorizedLibraries: [MediaItem]) -> [MediaItem] {
        let available = Self.eligibleLibraries(in: authorizedLibraries).filter { !itemTypes(in: $0).isEmpty }
        let selected = available.filter { libraryIDs.contains($0.id) }
        return selected.isEmpty ? available : selected
    }

    static func eligibleTitles(in items: [MediaItem], types: [String], hidesWatched: Bool) -> [MediaItem] {
        var seen = Set<String>()
        return items.filter { item in
            guard !item.id.isEmpty, types.contains(item.type),
                  item.backdropImageTags?.contains(where: { !$0.isEmpty }) == true else { return false }
            let watched = item.userData?.played == true ||
                (item.type == "Series" && (item.childCount.map { $0 > 0 } ?? true)
                    && item.userData?.unplayedItemCount.map { $0 <= 0 } == true)
            return (!hidesWatched || !watched) && seen.insert(item.id).inserted
        }
    }

    static func recentSeriesIDs(in episodes: [MediaItem], now: Date, days: ReleaseDays) -> [String] {
        let first = days.lowerBound(from: now)
        let present = episodes.compactMap { episode -> (id: String, airDate: Date)? in
            guard episode.type == "Episode", normalized(episode.locationType) != "virtual",
                  episode.isVirtualItem != true, episode.isMissing != true, episode.isPlaceholder != true,
                  let id = episode.seriesID, !id.isEmpty, !id.contains(","),
                  let aired = date(episode.premiereDate), (first...now).contains(aired) else { return nil }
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
    static let titleLimit = 40
    static let episodeLimit = 300

    case titles(libraryID: String, types: [String], source: NativeMediaBarSourceSettings.Source, now: Date, hidesWatched: Bool)
    case episodes(libraryID: String, since: Date)
    case series(ids: [String])
}

extension MediaServer {
    func mediaBarTitles(_ settings: NativeMediaBarSourceSettings, hidesWatched: Bool,
                        now: Date = .now) async throws -> [MediaItem] {
        let libraries = settings.libraries(in: try await navigationLibraries())
        let settingsOrder = settings.source == .random || settings.source == .newReleases ? libraries.shuffled() : libraries
        let recent = try await mediaBarBatches(settingsOrder) { library in
            let itemTypes = settings.itemTypes(in: library)
            if settings.source == .newReleases {
                guard itemTypes.contains("Series") else { return [] }
                let episodes = try await page(.mediaBar(.episodes(libraryID: library.id,
                    since: settings.releaseDays.lowerBound(from: now)))).items
                let ids = NativeMediaBarSourceSettings.recentSeriesIDs(in: episodes, now: now, days: settings.releaseDays)
                guard !ids.isEmpty else { return [] }
                let series = try await page(.mediaBar(.series(ids: ids))).items
                let allowed = Set(ids)
                return NativeMediaBarSourceSettings.eligibleTitles(in: series.filter { allowed.contains($0.id) },
                                                                   types: ["Series"], hidesWatched: false)
            }
            return try await mediaBarTitles(in: library, types: itemTypes, source: settings.source,
                                           now: now, hidesWatched: hidesWatched)
        }
        let items: [MediaItem]
        if settings.source == .newReleases && recent.items.isEmpty {
            items = try await mediaBarBatches(recent.accessible) { library in
                try await mediaBarTitles(in: library, types: settings.itemTypes(in: library), source: .random,
                                         now: now, hidesWatched: false)
            }.items
        } else {
            items = recent.items
        }
        return FeaturedMediaBarSelection.titles(in: items)
    }

    private func mediaBarTitles(in library: MediaItem, types: [String], source: NativeMediaBarSourceSettings.Source,
                                now: Date, hidesWatched: Bool) async throws -> [MediaItem] {
        let items = try await page(.mediaBar(.titles(libraryID: library.id, types: types, source: source,
                                                    now: now, hidesWatched: hidesWatched))).items
        let eligible = NativeMediaBarSourceSettings.eligibleTitles(in: items, types: types,
                                                                   hidesWatched: hidesWatched && source.isDated)
        switch source {
        case .random: return eligible.shuffled()
        case .recentlyReleased:
            return eligible.filter { item in
                NativeMediaBarSourceSettings.date(item.premiereDate).map { $0 <= now } ?? false
            }
        case .recentlyAdded, .newReleases: return eligible
        }
    }

    private func mediaBarBatches(_ libraries: [MediaItem],
                                 load: @escaping @Sendable (MediaItem) async throws -> [MediaItem]) async throws
        -> (items: [MediaItem], accessible: [MediaItem]) {
        var result: [MediaItem] = []
        var accessible: [MediaItem] = []
        for start in stride(from: 0, to: libraries.count, by: 4) {
            try Task.checkCancellation()
            let end = min(start + 4, libraries.count)
            let batch = await withTaskGroup(of: (Int, [MediaItem]?).self) { group in
                for index in start..<end {
                    let library = libraries[index]
                    group.addTask {
                        do {
                            return (index, try await load(library))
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
                accessible.append(libraries[index])
            }
            if Set(result.map(\.id)).count >= 20 { break }
        }
        try Task.checkCancellation()
        return (result, accessible)
    }
}
