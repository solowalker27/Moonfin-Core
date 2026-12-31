import CoreFoundation
import Foundation
#if os(iOS)
import UIKit
#endif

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

struct ReleaseCalendarViewPreferences: Codable, Equatable {
    var display = ReleaseCalendarDisplay.agenda
    var scope = ReleaseCalendarScope.everything
    var spoilerSafe = false
    var includeUnmonitored = false

    @MainActor
    static func applies(to session: ServerSession) -> Bool {
        #if os(iOS)
        UIDevice.current.userInterfaceIdiom == .phone && session.kind == .jellyfin
        #else
        false
        #endif
    }

    static func legacyValues(_ values: [String: Any]) -> Self? {
        func boolean(_ key: String) -> Bool? {
            guard let value = values[key] as? NSNumber, CFGetTypeID(value) == CFBooleanGetTypeID() else { return nil }
            return value.boolValue
        }
        let display = (values["calendarDisplay"] as? String).flatMap(ReleaseCalendarDisplay.init(rawValue:))
        let scope = (values["calendarScope"] as? String).flatMap(ReleaseCalendarScope.init(rawValue:))
        let spoilers = boolean("calendarSpoilerSafe")
        let unmonitored = boolean("calendarIncludeUnmonitored")
        guard display != nil || scope != nil || spoilers != nil || unmonitored != nil else { return nil }
        return .init(display: display ?? .agenda, scope: scope ?? .everything,
                     spoilerSafe: spoilers ?? false, includeUnmonitored: unmonitored ?? false)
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
        var viewPreferences: ReleaseCalendarViewPreferences?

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
            viewPreferences = try? values.decode(ReleaseCalendarViewPreferences.self, forKey: .viewPreferences)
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

    mutating func adoptLegacyViewPreferences(_ previous: ReleaseCalendarViewPreferences, accountID: String) -> Bool {
        var current = options(accountID: accountID)
        guard current.viewPreferences == nil else { return false }
        current.viewPreferences = previous
        save(current, accountID: accountID)
        return true
    }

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
