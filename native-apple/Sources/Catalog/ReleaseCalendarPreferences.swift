import Foundation

enum ReleaseCalendarWeekStart: String, Codable, CaseIterable, Identifiable {
    case locale, sunday, monday

    var id: Self { self }

    var title: String {
        switch self {
        case .locale: "Automatic"
        case .sunday: "Sunday"
        case .monday: "Monday"
        }
    }

    func calendar(basedOn local: Calendar) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = local.locale
        calendar.timeZone = local.timeZone
        calendar.minimumDaysInFirstWeek = local.minimumDaysInFirstWeek
        calendar.firstWeekday = switch self {
        case .locale: local.firstWeekday
        case .sunday: 1
        case .monday: 2
        }
        return calendar
    }

    static func leadingDays(before firstDay: Date, in calendar: Calendar) -> Int {
        let weekday = calendar.component(.weekday, from: firstDay)
        return (weekday - calendar.firstWeekday + 7) % 7
    }
}

struct ReleaseCalendarPreferences {
    static let storageKey = "releaseCalendarPreferencesByAccount"

    struct Options: Codable, Equatable {
        var showsNavigation = true
        var weekStart = ReleaseCalendarWeekStart.locale
        var showsMovies = true
        var showsEpisodes = true
        var libraryIDs: Set<String> = []
        var showsBadges = true
        var showsSpecials = false
        var colorMode = ReleaseCalendarColorMode.type
        var countdownArtwork = ReleaseCalendarArtworkStyle.poster
        var selectionAction = ReleaseCalendarSelectionAction.details
        var offersRequests = true
        var offersReminders = true

        init() {}

        init(from decoder: any Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            showsNavigation = try values.decodeIfPresent(Bool.self, forKey: .showsNavigation) ?? showsNavigation
            weekStart = try values.decodeIfPresent(ReleaseCalendarWeekStart.self, forKey: .weekStart) ?? weekStart
            showsMovies = try values.decodeIfPresent(Bool.self, forKey: .showsMovies) ?? showsMovies
            showsEpisodes = try values.decodeIfPresent(Bool.self, forKey: .showsEpisodes) ?? showsEpisodes
            libraryIDs = try values.decodeIfPresent(Set<String>.self, forKey: .libraryIDs) ?? libraryIDs
            showsBadges = try values.decodeIfPresent(Bool.self, forKey: .showsBadges) ?? showsBadges
            showsSpecials = try values.decodeIfPresent(Bool.self, forKey: .showsSpecials) ?? showsSpecials
            colorMode = (try? values.decode(ReleaseCalendarColorMode.self, forKey: .colorMode)) ?? colorMode
            countdownArtwork = (try? values.decode(ReleaseCalendarArtworkStyle.self, forKey: .countdownArtwork)) ?? countdownArtwork
            selectionAction = (try? values.decode(ReleaseCalendarSelectionAction.self, forKey: .selectionAction)) ?? selectionAction
            offersRequests = try values.decodeIfPresent(Bool.self, forKey: .offersRequests) ?? offersRequests
            offersReminders = try values.decodeIfPresent(Bool.self, forKey: .offersReminders) ?? offersReminders
        }

        func allowsNavigation(available: Bool, allowed: Bool) -> Bool {
            available && allowed && showsNavigation
        }

        func visibleReleases(movieReleases: Set<ReleaseCalendarEntry.Release>) -> Set<ReleaseCalendarEntry.Release> {
            var visible = showsMovies ? movieReleases.intersection([.cinema, .digital, .physical]) : []
            if showsEpisodes { visible.insert(.airing) }
            return visible
        }

        func badge(for entry: ReleaseCalendarEntry) -> String? {
            showsBadges ? entry.badge : nil
        }

        func hasPremiere(in entries: [ReleaseCalendarEntry]) -> Bool {
            showsBadges && entries.contains { $0.episodeBadge?.isPremiere == true }
        }
    }

    private var saved: [String: Options]

    init(data: Data = Data()) {
        saved = (try? JSONDecoder().decode([String: Options].self, from: data)) ?? [:]
    }

    var data: Data { (try? JSONEncoder().encode(saved)) ?? Data() }

    func options(accountID: String) -> Options { saved[accountID] ?? Options() }

    mutating func save(_ options: Options, accountID: String) {
        saved[accountID] = options
    }
}

enum ReleaseCalendarEpisodeBadge: Equatable, Sendable {
    case seriesPremiere, seasonPremiere, midseasonFinale, seasonFinale, seriesFinale

    var title: String {
        switch self {
        case .seriesPremiere: "Series Premiere"
        case .seasonPremiere: "Season Premiere"
        case .midseasonFinale: "Midseason Finale"
        case .seasonFinale: "Season Finale"
        case .seriesFinale: "Series Finale"
        }
    }

    var isPremiere: Bool { self == .seriesPremiere || self == .seasonPremiere }
}
