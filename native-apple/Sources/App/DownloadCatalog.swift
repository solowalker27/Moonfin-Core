#if os(iOS)
import Foundation

struct DownloadEpisodeMetadata: Codable {
    let seriesName: String?
    let season: Int?
    let episode: Int?
    let seasonID: String?

    init(seriesName: String?, season: Int?, episode: Int?, seasonID: String? = nil) {
        self.seriesName = seriesName
        self.season = season
        self.episode = episode
        self.seasonID = seasonID.flatMap { $0.isEmpty ? nil : $0 }
    }

    init?(_ item: MediaItem) {
        guard item.type == "Episode" else { return nil }
        self.init(seriesName: item.seriesName, season: item.parentIndexNumber, episode: item.indexNumber, seasonID: item.seasonID)
    }

    var numbering: String? {
        switch (season, episode) {
        case (let season?, let episode?): "S\(season) E\(episode)"
        case (let season?, nil): "S\(season)"
        case (nil, let episode?): "E\(episode)"
        case (nil, nil): nil
        }
    }
}

struct DownloadPresentationMetadata: Codable, Equatable {
    let productionYear: Int?
    let officialRating: String?
    let overview: String?

    init?(productionYear: Int?, officialRating: String?, overview: String? = nil) {
        let rating = officialRating?.trimmingCharacters(in: .whitespacesAndNewlines)
        let summary = overview?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.productionYear = productionYear
        self.officialRating = rating.flatMap { $0.isEmpty ? nil : $0 }
        self.overview = summary.flatMap { $0.isEmpty ? nil : $0 }
        if productionYear == nil && self.officialRating == nil && self.overview == nil { return nil }
    }
}

extension DownloadedMedia {
    func savedSubtitle(showSeriesName: Bool) -> String {
        if mediaType == "Episode" || episodeMetadata != nil {
            let series = episodeMetadata?.seriesName
            let prefix = showSeriesName && series?.isEmpty == false ? series : nil
            let suffix = showSeriesName ? nil : (quality ?? .original).title
            return [prefix, episodeMetadata?.numbering, suffix].compactMap { $0 }.joined(separator: " • ")
        }
        return [presentationMetadata?.productionYear.map(String.init), presentationMetadata?.officialRating, savedTypeTitle]
            .compactMap { $0 }.joined(separator: " • ")
    }

    private var savedTypeTitle: String? {
        switch mediaType {
        case "Movie": String(localized: "Movie")
        case "MusicVideo": String(localized: "Music Video")
        case "Video": String(localized: "Video")
        case "Audio": String(localized: "Audio")
        case "AudioBook", "Audiobook": String(localized: "Audiobook")
        case "Book": String(localized: "Book")
        default: mediaType.flatMap { $0.isEmpty ? nil : $0 }
        }
    }
}

struct DownloadCatalog {
    enum Filter: String, CaseIterable, Identifiable {
        case all = "All"
        case movies = "Movies"
        case shows = "Shows"
        case episodes = "Episodes"
        case books = "Books"
        case music = "Music"

        var id: Self { self }
    }

    enum Sort: CaseIterable, Identifiable {
        case size, name, dateAdded

        var id: Self { self }
        var title: String {
            switch self {
            case .size: String(localized: "Size")
            case .name: String(localized: "Name")
            case .dateAdded: String(localized: "Date Added")
            }
        }
    }

    struct Series: Identifiable {
        let id: String
        let title: String
        let episodes: [DownloadedMedia]

        var nextUnwatchedEpisode: DownloadedMedia? {
            episodes.first { ($0.positionTicks ?? 0) == 0 } ?? episodes.first
        }

        var episodeCountLabel: String { Self.episodeCountLabel(episodes.count) }

        static func episodeCountLabel(_ count: Int) -> String {
            count == 1 ? String(localized: "1 episode") : String(localized: "\(count) episodes")
        }

        var savedSubtitle: String {
            let year = episodes.first?.presentationMetadata?.productionYear
            return [year.map(String.init), episodeCountLabel].compactMap { $0 }.joined(separator: " • ")
        }
    }

    enum Row: Identifiable {
        enum ID: Hashable {
            case item(String)
            case series(String)
        }

        case item(DownloadedMedia)
        case series(Series)

        var id: ID {
            switch self {
            case .item(let item): .item(item.id)
            case .series(let series): .series(series.id)
            }
        }

        var title: String {
            switch self {
            case .item(let item): item.title
            case .series(let series): series.title
            }
        }

        var files: [DownloadedMedia] {
            switch self {
            case .item(let item): [item]
            case .series(let series): series.episodes
            }
        }

        func totalBytes(sizesByID: [String: Int64]) -> Int64 {
            files.reduce(0) { $0 + sizesByID[$1.id, default: 0] }
        }

        func matches(_ query: String) -> Bool {
            query.isEmpty || title.localizedStandardContains(query) || files.contains { item in
                item.title.localizedStandardContains(query) ||
                    item.episodeMetadata?.seriesName?.localizedStandardContains(query) == true
            }
        }
    }

    struct Selection {
        private var ids = Set<String>()

        func contains(_ row: Row) -> Bool {
            row.files.allSatisfy { ids.contains($0.id) }
        }

        mutating func toggle(_ row: Row) {
            let fileIDs = row.files.map(\.id)
            if contains(row) {
                ids.subtract(fileIDs)
            } else {
                ids.formUnion(fileIDs)
            }
        }

        mutating func retainVisible(in rows: [Row]) {
            ids.formIntersection(rows.flatMap(\.files).map(\.id))
        }

        func files(in rows: [Row]) -> [DownloadedMedia] {
            var included = Set<String>()
            return rows.flatMap(\.files).filter { ids.contains($0.id) && included.insert($0.id).inserted }
        }
    }

    let items: [DownloadedMedia]

    func rows(in filter: Filter, search: String = "", sort: Sort = .size,
              sizesByID: [String: Int64] = [:]) -> [Row] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let emptyDate = Date(timeIntervalSince1970: 0)
        let grouped = filter == .all || filter == .shows
        let matching = unsortedRows(in: filter).filter { $0.matches(query) }.map { row in
            (row: row, name: row.title.lowercased(),
             latest: row.files.compactMap(\.downloadedAt).max() ?? emptyDate,
             size: row.totalBytes(sizesByID: sizesByID))
        }
        return matching.sorted { lhs, rhs in
            switch sort {
            case .size: return lhs.size > rhs.size
            case .name:
                if lhs.name != rhs.name { return lhs.name < rhs.name }
            case .dateAdded:
                if lhs.latest != rhs.latest { return lhs.latest > rhs.latest }
            }
            return grouped && lhs.size > rhs.size
        }.map(\.row)
    }

    private func unsortedRows(in filter: Filter) -> [Row] {
        switch filter {
        case .all:
            var groups = Dictionary(uniqueKeysWithValues: series.map { ($0.id, $0) })
            return items.compactMap { item in
                guard item.mediaType == "Episode", let id = item.seriesID, !id.isEmpty else { return .item(item) }
                return groups.removeValue(forKey: id).map(Row.series)
            }
        case .shows: return series.map(Row.series)
        default: return standalone(in: filter).map(Row.item)
        }
    }

    var filters: [Filter] {
        Filter.allCases.filter { filter in
            switch filter {
            case .all: true
            case .shows: !series.isEmpty
            default: !standalone(in: filter).isEmpty
            }
        }
    }

    var series: [Series] {
        var orderedIDs: [String] = []
        var grouped: [String: [DownloadedMedia]] = [:]
        for item in items {
            guard item.mediaType == "Episode", let id = item.seriesID, !id.isEmpty else { continue }
            if grouped[id] == nil { orderedIDs.append(id) }
            grouped[id, default: []].append(item)
        }
        return orderedIDs.compactMap { id in
            guard let episodes = grouped[id] else { return nil }
            let name = episodes.lazy.compactMap(\.episodeMetadata?.seriesName).first { !$0.isEmpty } ?? "Downloaded Series"
            let ordered = episodes.sorted { lhs, rhs in
                let firstSeason = lhs.episodeMetadata?.season ?? Int.max
                let secondSeason = rhs.episodeMetadata?.season ?? Int.max
                if firstSeason != secondSeason { return firstSeason < secondSeason }
                let firstEpisode = lhs.episodeMetadata?.episode ?? Int.max
                let secondEpisode = rhs.episodeMetadata?.episode ?? Int.max
                if firstEpisode != secondEpisode { return firstEpisode < secondEpisode }
                return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
            }
            return Series(id: id, title: name, episodes: ordered)
        }
    }

    func savedPlaybackSeason(containing selected: DownloadedMedia) -> [DownloadedMedia] {
        guard let accountID = selected.accountID, let metadata = selected.episodeMetadata,
              let show = series.first(where: { $0.id == selected.seriesID }) else { return [selected] }
        let episodes = show.episodes.filter { $0.accountID == accountID }
        let namedSeasons = Set(episodes.compactMap { episode in
            episode.episodeMetadata?.season == metadata.season ? episode.episodeMetadata?.seasonID : nil
        })
        let exactSeason = metadata.seasonID ?? (namedSeasons.count == 1 ? namedSeasons.first : nil)
        let members = episodes.filter { episode in
            guard let candidate = episode.episodeMetadata else { return false }
            if let exactSeason, let candidateSeason = candidate.seasonID { return candidateSeason == exactSeason }
            return metadata.season != nil && candidate.season == metadata.season && namedSeasons.count <= 1
        }
        return members.contains { $0.id == selected.id && $0.fileName == selected.fileName } ? members : [selected]
    }

    func standalone(in filter: Filter) -> [DownloadedMedia] {
        switch filter {
        case .all:
            items.filter { $0.mediaType != "Episode" || $0.seriesID?.isEmpty != false }
        case .movies:
            items.filter { $0.mediaType == "Movie" }
        case .shows:
            []
        case .episodes:
            items.filter { $0.mediaType == "Episode" }
        case .books:
            items.filter(\.isBook)
        case .music:
            items.filter { ["Audio", "AudioBook", "Audiobook", "MusicVideo"].contains($0.mediaType ?? "") }
        }
    }
}
#endif
