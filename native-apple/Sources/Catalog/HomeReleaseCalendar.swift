import Foundation

enum HomeReleaseSection: String, CaseIterable, Identifiable {
    case movies = "calendar:movies"
    case shows = "calendar:shows"

    var id: String { rawValue }
    var title: String {
        switch self {
        case .movies: "Upcoming Movies"
        case .shows: "Upcoming TV Shows"
        }
    }
    var source: ReleaseCalendarClient.Source { self == .movies ? .radarr : .sonarr }

    func select(from entries: [ReleaseCalendarEntry], options: HomeReleaseCalendarOptions,
                day: Date, calendar: Calendar = .current) -> [ReleaseCalendarEntry] {
        let hidesDownloaded = self == .movies ? options.hideDownloadedMovies : options.hideDownloadedShows
        var seen = Set<String>()
        return entries.filter { entry in
            entry.isEpisode == (self == .shows) && entry.date >= day &&
                (self == .shows || options.releases.contains(entry.release)) &&
                (!hidesDownloaded || !(entry.providerHasFile || entry.playableID != nil))
        }.sorted { $0.precedes($1, calendar: calendar) }.filter { entry in
            let group = if entry.isEpisode {
                entry.tvdbID.map(String.init) ?? entry.itemID ?? entry.title
            } else if let format = entry.id.lastIndex(of: ":") {
                String(entry.id[..<format])
            } else {
                entry.id
            }
            return seen.insert(group).inserted
        }
    }
}

struct HomeReleaseCalendarOptions: Codable, Equatable {
    var merge = false
    var releases: Set<ReleaseCalendarEntry.Release> = [.cinema, .digital, .physical]
    var hideDownloadedMovies = true
    var hideDownloadedShows = true
    var showMovieDates = true
    var showEpisodeDates = true
    var showEpisodeNumbers = true
    private var seeAllCard: Bool?

    var showsSeeAllCard: Bool {
        get { seeAllCard != false }
        set { seeAllCard = newValue ? nil : false }
    }
}
