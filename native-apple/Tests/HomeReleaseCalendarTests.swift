import Foundation
import XCTest
@testable import MoonfinNative

final class HomeReleaseCalendarTests: XCTestCase {
    // test/ui/screens/home/sonarr_pick_episode_test.dart
    func testOneUpcomingEpisodePerSeriesSkipsPastAndDownloadedReleases() throws {
        let dates = try days()
        let rows = [
            episode("yesterday", series: 100, date: dates.yesterday),
            episode("earlier-today", series: 100, date: dates.today, downloaded: true),
            episode("tomorrow", series: 100, date: dates.tomorrow),
            episode("second-series", series: 200, date: dates.today),
            episode("owned-series", series: 300, date: dates.tomorrow, downloaded: true)
        ]
        var options = HomeReleaseCalendarOptions()
        XCTAssertEqual(HomeReleaseSection.shows.select(from: rows, options: options, day: dates.today).map(\.id),
                       ["second-series", "tomorrow"])
        options.hideDownloadedShows = false
        XCTAssertEqual(Set(HomeReleaseSection.shows.select(from: rows, options: options, day: dates.today).map(\.id)),
                       ["earlier-today", "second-series", "owned-series"])
    }

    func testFilmShowsItsEarliestEnabledReleaseAndNeverIncludesAnOwnedFilmByDefault() throws {
        let dates = try days()
        let rows = [
            ReleaseCalendarEntry(id: "radarr:50:cinema", title: "Film", date: dates.today,
                                 hasTime: false, release: .cinema, tmdbID: 50),
            ReleaseCalendarEntry(id: "radarr:50:digital", title: "Film", date: dates.tomorrow,
                                 hasTime: false, release: .digital, tmdbID: 50),
            ReleaseCalendarEntry(id: "radarr:51:digital", title: "Owned", date: dates.today,
                                 hasTime: false, release: .digital, tmdbID: 51, providerHasFile: true)
        ]
        var options = HomeReleaseCalendarOptions()
        XCTAssertEqual(HomeReleaseSection.movies.select(from: rows, options: options, day: dates.today).map(\.id),
                       ["radarr:50:cinema"])
        options.releases.remove(.cinema)
        XCTAssertEqual(HomeReleaseSection.movies.select(from: rows, options: options, day: dates.today).map(\.id),
                       ["radarr:50:digital"])
    }

    func testCalendarHomeRowsAndMergePreferenceAreOptInAndProfileScoped() {
        var layout = HomeLayout()
        let row = HomeReleaseSection.shows.id
        XCTAssertFalse(layout.isEnabled(row: row, accountID: "a"))
        layout.setEnabled(true, row: row, accountID: "a")
        var options = layout.releaseCalendar(accountID: "a")
        options.merge = true
        layout.setReleaseCalendar(options, accountID: "a")

        let restored = HomeLayout(data: layout.data)
        XCTAssertTrue(restored.isEnabled(row: row, accountID: "a"))
        XCTAssertFalse(restored.isEnabled(row: row, accountID: "b"))
        XCTAssertTrue(restored.releaseCalendar(accountID: "a").merge)
        XCTAssertFalse(restored.releaseCalendar(accountID: "b").merge)
    }

    // test/ui/screens/home/calendar_see_all_test.dart
    func testSeeAllCardDefaultsOnAndPersistsOnlyForTheProfileThatChangedIt() {
        let legacy = Data("""
        {
          "first": {
            "order": [], "hidden": [], "pinned": [],
            "releaseCalendarOptions": {
              "merge": true, "releases": ["cinema"], "hideDownloadedMovies": false,
              "hideDownloadedShows": true, "showMovieDates": false, "showEpisodeDates": true,
              "showEpisodeNumbers": true
            }
          }
        }
        """.utf8)
        var layout = HomeLayout(data: legacy)
        var options = layout.releaseCalendar(accountID: "first")
        XCTAssertTrue(options.showsSeeAllCard)
        XCTAssertTrue(options.merge)
        XCTAssertEqual(options.releases, [.cinema])
        XCTAssertFalse(options.hideDownloadedMovies)
        XCTAssertFalse(options.showMovieDates)
        XCTAssertTrue(layout.releaseCalendar(accountID: "other").showsSeeAllCard)

        options.showsSeeAllCard = false
        layout.setReleaseCalendar(options, accountID: "first")
        var restored = HomeLayout(data: layout.data)
        XCTAssertFalse(restored.releaseCalendar(accountID: "first").showsSeeAllCard)
        XCTAssertTrue(restored.releaseCalendar(accountID: "other").showsSeeAllCard)
        XCTAssertTrue(restored.releaseCalendar(accountID: "first").merge)
        XCTAssertEqual(restored.releaseCalendar(accountID: "first").releases, [.cinema])

        options.showsSeeAllCard = true
        restored.setReleaseCalendar(options, accountID: "first")
        XCTAssertTrue(HomeLayout(data: restored.data).releaseCalendar(accountID: "first").showsSeeAllCard)
    }

    private func days() throws -> (yesterday: Date, today: Date, tomorrow: Date) {
        let calendar = Calendar(identifier: .gregorian)
        let day = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 10, day: 31)))
        return (try XCTUnwrap(calendar.date(byAdding: .day, value: -1, to: day)), day,
                try XCTUnwrap(calendar.date(byAdding: .day, value: 1, to: day)))
    }

    private func episode(_ id: String, series: Int, date: Date, downloaded: Bool = false) -> ReleaseCalendarEntry {
        ReleaseCalendarEntry(id: id, title: id, date: date, hasTime: true, release: .airing,
                             tvdbID: series, providerHasFile: downloaded)
    }
}
