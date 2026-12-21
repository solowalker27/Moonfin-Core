import Foundation
import XCTest
@testable import MoonfinNative

final class ReleaseCalendarPreferencesTests: XCTestCase {
    // Flutter UserPreferences calendar visibility, week start, source and badge defaults.
    func testSettingsAreStoredPerServerProfileAndHiddenNavigationDoesNotChangeDisplay() {
        let owner = "jellyfin|https://first.example.test|12"
        let guest = "jellyfin|https://first.example.test|13"
        let otherServer = "jellyfin|https://second.example.test|12"
        var prefs = ReleaseCalendarPreferences()
        let defaults = prefs.options(accountID: owner)
        XCTAssertTrue(defaults.showsNavigation)
        XCTAssertTrue(defaults.showsMovies)
        XCTAssertTrue(defaults.showsEpisodes)
        XCTAssertTrue(defaults.showsBadges)
        XCTAssertEqual(defaults.weekStart, .locale)

        var selected = defaults
        selected.showsNavigation = false
        selected.showsBadges = false
        selected.weekStart = .monday
        prefs.save(selected, accountID: owner)

        let restored = ReleaseCalendarPreferences(data: prefs.data)
        XCTAssertEqual(restored.options(accountID: owner), selected)
        XCTAssertEqual(restored.options(accountID: guest), defaults)
        XCTAssertEqual(restored.options(accountID: otherServer), defaults)
        XCTAssertEqual(ReleaseCalendarPreferences(data: Data("broken".utf8)).options(accountID: owner), defaults)
    }

    // test/ui/screens/settings/calendar_settings_screen_test.dart
    func testLibrarySelectionPreservesLegacySettingsAndUsesTheExactProfile() {
        let owner = "jellyfin|https://first.example.test|12"
        let guest = "jellyfin|https://first.example.test|13"
        let otherServer = "jellyfin|https://second.example.test|12"
        let legacy = Data("""
        {"\(owner)": {"weekStart": "monday", "showsMovies": false}}
        """.utf8)
        var preferences = ReleaseCalendarPreferences(data: legacy)
        var selected = preferences.options(accountID: owner)
        XCTAssertTrue(selected.libraryIDs.isEmpty)
        XCTAssertEqual(selected.weekStart, .monday)
        XCTAssertFalse(selected.showsMovies)
        selected.libraryIDs = ["library-with-Exact-ID"]
        preferences.save(selected, accountID: owner)

        var restored = ReleaseCalendarPreferences(data: preferences.data)
        XCTAssertEqual(restored.options(accountID: owner), selected)
        XCTAssertTrue(restored.options(accountID: guest).libraryIDs.isEmpty)
        XCTAssertTrue(restored.options(accountID: otherServer).libraryIDs.isEmpty)
        selected.libraryIDs.removeAll()
        restored.save(selected, accountID: owner)
        XCTAssertEqual(ReleaseCalendarPreferences(data: restored.data).options(accountID: owner), selected)
    }

    func testNavigationNeedsEntitlementKidsModeAccessAndTheProfilePreference() {
        var options = ReleaseCalendarPreferences.Options()
        XCTAssertTrue(options.allowsNavigation(available: true, allowed: true))
        XCTAssertFalse(options.allowsNavigation(available: false, allowed: true))
        XCTAssertFalse(options.allowsNavigation(available: true, allowed: false))
        options.showsNavigation = false
        XCTAssertFalse(options.allowsNavigation(available: true, allowed: true))
    }

    func testExplicitWeekStartRotatesColumnsWhilePreservingTheLocalTimeZone() {
        var local = Calendar(identifier: .gregorian)
        local.locale = Locale(identifier: "fr_FR")
        local.timeZone = TimeZone(secondsFromGMT: -21_600)!
        local.firstWeekday = 6
        XCTAssertEqual(ReleaseCalendarWeekStart.locale.calendar(basedOn: local).firstWeekday, 6)
        let sunday = ReleaseCalendarWeekStart.sunday.calendar(basedOn: local)
        let monday = ReleaseCalendarWeekStart.monday.calendar(basedOn: local)
        XCTAssertEqual(sunday.firstWeekday, 1)
        XCTAssertEqual(monday.firstWeekday, 2)
        XCTAssertEqual(monday.timeZone, local.timeZone)
        XCTAssertEqual(monday.locale, local.locale)
        let date = monday.date(from: DateComponents(year: 2026, month: 12, day: 1))!
        XCTAssertEqual(ReleaseCalendarWeekStart.leadingDays(before: date, in: sunday), 2)
        XCTAssertEqual(ReleaseCalendarWeekStart.leadingDays(before: date, in: monday), 1)
    }

    func testMovieFormatsComeFromHomeAndEpisodeBadgesAndPremiereMarkerHonorPreference() throws {
        var options = ReleaseCalendarPreferences.Options()
        XCTAssertEqual(options.visibleReleases(movieReleases: [.digital]), [.airing, .digital])
        options.showsMovies = false
        XCTAssertEqual(options.visibleReleases(movieReleases: [.cinema, .physical]), [.airing])
        options.showsEpisodes = false
        XCTAssertTrue(options.visibleReleases(movieReleases: [.digital]).isEmpty)

        let payload = Data("""
            [{"id":17,"title":"New Season","seasonNumber":2,"episodeNumber":1,"airDate":"2026-12-09",
               "series":{"title":"Fixture Series","tvdbId":7}},
             {"id":18,"title":"Finale","seasonNumber":2,"episodeNumber":8,"airDate":"2026-12-10",
               "series":{"title":"Fixture Series","tvdbId":7},"finaleType":"season"}]
            """.utf8)
        let calendar = Calendar(identifier: .gregorian)
        let date = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 1)))
        let window = ReleaseCalendarWindow(monthContaining: date, calendar: calendar)
        let entries = try ReleaseCalendarClient.decode(payload, source: .sonarr, window: window)
        XCTAssertEqual(entries.count, 2)
        XCTAssertEqual(options.badge(for: entries[0]), "Season Premiere")
        XCTAssertTrue(options.hasPremiere(in: [entries[0]]))
        XCTAssertFalse(options.hasPremiere(in: [entries[1]]))
        options.showsBadges = false
        XCTAssertNil(options.badge(for: entries[0]))
        XCTAssertFalse(options.hasPremiere(in: entries))
    }
}
