import Foundation

enum NativeMediaBarSlide: Identifiable, Hashable, Sendable {
    case local(MediaItem)
    case chart(ExternalChartTitle, backdrop: URL?, owned: MediaItem?, showsUserRatings: Bool)

    var localItem: MediaItem? {
        switch self {
        case .local(let item): item
        case .chart(_, _, let item, _): item
        }
    }

    var chartTitle: ExternalChartTitle? {
        if case .chart(let title, _, _, _) = self { return title }
        return nil
    }

    var id: String {
        switch self {
        case .local(let item): item.id
        case .chart(let title, _, let item, _): item?.id ?? "external:" + title.id
        }
    }

    var name: String {
        switch self {
        case .local(let item): item.name
        case .chart(let title, _, let item, _): item?.name ?? title.title
        }
    }

    var metadata: String {
        switch self {
        case .local(let item): item.metadata
        case .chart(let title, _, let item, _):
            item?.metadata ?? [title.year.map(String.init), title.rating].compactMap { $0 }.joined(separator: " · ")
        }
    }

    static func fromChart(_ title: ExternalChartTitle, owned: MediaItem?, fallbackBackdrop: URL?,
                          showsUserRatings: Bool = false) -> NativeMediaBarSlide? {
        if let backdrop = title.backdropURL ?? fallbackBackdrop {
            return .chart(title, backdrop: backdrop, owned: owned, showsUserRatings: showsUserRatings)
        }
        guard let owned, !NativeMediaBarSourceSettings.eligibleTitles(in: [owned], types: [title.libraryType],
                                                                      hidesWatched: false).isEmpty else { return nil }
        return .chart(title, backdrop: nil, owned: owned, showsUserRatings: showsUserRatings)
    }
}

enum NativeMediaBarExternalSources {
    static func selectedCharts(from charts: [ExternalChart], settings: NativeMediaBarSourceSettings,
                               availability: ExternalChartsAvailability, kidsMode: KidsModePolicy) -> [ExternalChart] {
        charts.filter { settings.externalChartIDs.contains($0.id) && $0.isAvailable(availability, kidsMode: kidsMode) }
    }

    static func eligible(_ titles: [ExternalChartTitle], content: NativeMediaBarSourceSettings.Content,
                         excludedGenres: Set<String> = []) -> [ExternalChartTitle] {
        var seen = Set<String>()
        return titles.filter {
            content.itemTypes.contains($0.libraryType)
                && NativeMediaBarSourceSettings.includesGenres($0.genres, excluding: excludedGenres)
                && seen.insert($0.id).inserted
        }
    }

    static func candidates(_ batches: [([ExternalChartTitle], Bool)], content: NativeMediaBarSourceSettings.Content,
                           excludedGenres: Set<String> = []) -> [(title: ExternalChartTitle, showsUserRatings: Bool)] {
        var seen = Set<String>()
        return batches.flatMap { items, showsUserRatings in
            eligible(items, content: content, excludedGenres: excludedGenres).filter { seen.insert($0.id).inserted }
                .map { ($0, showsUserRatings) }
        }
    }

    static func combine(library: [NativeMediaBarSlide], outside: [NativeMediaBarSlide],
                        includesLibrary: Bool, count: NativeMediaBarSourceSettings.ItemCount = .ten) -> [NativeMediaBarSlide] {
        if outside.isEmpty { return Array(library.prefix(count.rawValue)) }
        let pool = includesLibrary ? (library + outside).shuffled() : outside
        var seen = Set<String>()
        return Array(pool.filter { seen.insert($0.id).inserted }.prefix(count.rawValue))
    }

    static func load(settings: NativeMediaBarSourceSettings, charts: [ExternalChart], client: ExternalChartsClient,
                     location: ExternalChartLocation) async throws -> [NativeMediaBarSlide] {
        guard !settings.externalChartIDs.isEmpty else { return [] }
        let availability = try await client.availability()
        let selected = selectedCharts(from: charts, settings: settings, availability: availability,
                                      kidsMode: KidsModePolicy(enabled: false))
        var batches: [([ExternalChartTitle], Bool)] = []
        for chart in selected {
            try Task.checkCancellation()
            let items = (try? await client.load(chart: chart, region: location.region, language: location.language)) ?? []
            batches.append((items, chart.showsUserRatings))
        }
        let excluded = settings.excludedGenres
        let slideLimit = settings.itemCount.rawValue
        let pool = Array(candidates(batches, content: settings.content, excludedGenres: excluded)
            .shuffled().prefix(slideLimit * 2))
        var slides: [NativeMediaBarSlide] = []
        for start in stride(from: 0, to: pool.count, by: 4) {
            try Task.checkCancellation()
            let end = min(start + 4, pool.count)
            let results = await withTaskGroup(of: (Int, NativeMediaBarSlide?).self) { group in
                for position in start..<end {
                    let (title, showsUserRatings) = pool[position]
                    group.addTask {
                        let owned = try? await client.ownedTitle(title)
                        guard NativeMediaBarSourceSettings.includesGenres(owned?.genres, excluding: excluded),
                              !Task.isCancelled else { return (position, nil) }
                        let slide = NativeMediaBarSlide.fromChart(title, owned: owned, fallbackBackdrop: nil,
                                                                   showsUserRatings: showsUserRatings)
                        let needsGenres = !excluded.isEmpty && title.genres.isEmpty
                        guard availability.tmdb, slide == nil || needsGenres else { return (position, slide) }
                        let details = try? await client.mediaBarDetails(for: title, requiresGenres: needsGenres)
                        guard NativeMediaBarSourceSettings.includesGenres(details?.genres, excluding: excluded) else {
                            return (position, nil)
                        }
                        return (position, NativeMediaBarSlide.fromChart(title, owned: owned, fallbackBackdrop: details?.backdrop,
                                                                        showsUserRatings: showsUserRatings))
                    }
                }
                var completed: [(Int, NativeMediaBarSlide)] = []
                for await (position, slide) in group {
                    if let slide { completed.append((position, slide)) }
                }
                return completed.sorted { $0.0 < $1.0 }.map(\.1)
            }
            slides += results
            if slides.count >= slideLimit { break }
        }
        try Task.checkCancellation()
        return combine(library: [], outside: slides, includesLibrary: false, count: settings.itemCount)
    }
}
