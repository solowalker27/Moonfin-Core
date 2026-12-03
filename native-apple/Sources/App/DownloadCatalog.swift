#if os(iOS)
import Foundation

struct DownloadEpisodeMetadata: Codable {
    let seriesName: String?
    let season: Int?
    let episode: Int?

    init(seriesName: String?, season: Int?, episode: Int?) {
        self.seriesName = seriesName
        self.season = season
        self.episode = episode
    }

    init?(_ item: MediaItem) {
        guard item.type == "Episode" else { return nil }
        self.init(seriesName: item.seriesName, season: item.parentIndexNumber, episode: item.indexNumber)
    }

    var numbering: String? {
        guard let season, let episode else { return nil }
        return "S\(season) E\(episode)"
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

    struct Series: Identifiable {
        let id: String
        let title: String
        let episodes: [DownloadedMedia]
    }

    let items: [DownloadedMedia]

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
