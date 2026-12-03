import Foundation
import XCTest
@testable import MoonfinNative

final class ReleaseCalendarCountdownTests: XCTestCase {
    // Translated from Flutter's CalendarController next, thisWeek, and readyToWatch.
    func testCountdownPicksNextUnownedReleaseAndKeepsTheOtherWeeklyAndReadyRows() throws {
        let now = date("2026-11-30T10:00:00Z")
        let readyYesterday = release("yesterday", "2026-11-29T16:00:00Z", playable: true)
        let readyToday = release("ready-today", "2026-11-30T08:00:00Z", playable: true)
        let next = release("next", "2026-11-30T15:00:00Z")
        let movieToday = release("movie-today", "2026-11-30T00:00:00Z", timed: false)
        let nextMonth = release("next-month", "2026-12-02T19:00:00Z")
        let beyondWeek = release("later", "2026-12-07T01:00:00Z")
        let airedMissing = release("aired-missing", "2026-11-30T08:30:00Z")
        let prematurelyReady = release("future-file", "2026-12-01T09:00:00Z", playable: true)
        let summary = ReleaseCalendarCountdown(entries: [
            beyondWeek, airedMissing, movieToday, readyYesterday, nextMonth, prematurelyReady, next, readyToday
        ], now: now, calendar: calendar)

        XCTAssertEqual(summary.featured?.id, next.id)
        XCTAssertEqual(summary.target, next.date)
        XCTAssertEqual(summary.thisWeek.map(\.id), [movieToday.id, nextMonth.id])
        XCTAssertEqual(summary.readyToWatch.map(\.id), [readyToday.id, readyYesterday.id])
    }

    func testAllDayReleaseCountsThroughTheLocalDayAndReadyHeroHasNoTimer() {
        let movie = release("movie", "2026-11-30T00:00:00Z", timed: false)
        let available = release("ready", "2026-11-29T16:00:00Z", playable: true)
        let upcoming = ReleaseCalendarCountdown(entries: [movie, available], now: date("2026-11-30T23:45:00Z"), calendar: calendar)
        XCTAssertEqual(upcoming.featured?.id, movie.id)
        XCTAssertEqual(upcoming.target, date("2026-12-01T00:00:00Z"))

        let ready = ReleaseCalendarCountdown(entries: [movie, available], now: date("2026-12-01T00:00:00Z"), calendar: calendar)
        XCTAssertEqual(ready.featured?.id, available.id)
        XCTAssertNil(ready.target)
        XCTAssertTrue(ready.readyToWatch.isEmpty)

        let empty = ReleaseCalendarCountdown(entries: [movie], now: date("2026-12-01T00:00:00Z"), calendar: calendar)
        XCTAssertNil(empty.featured)
    }

    func testCountdownWindowHonorsPluginSettingsAndCrossesMonthBoundaries() throws {
        let configuration = try JSONDecoder().decode(ReleaseCalendarCountdownConfiguration.self,
            from: Data(#"{"calendarDaysBack":2,"calendarDaysAhead":10}"#.utf8))
        let window = ReleaseCalendarWindow.countdown(containing: date("2026-11-30T10:00:00Z"),
                                                    calendar: calendar, configuration: configuration)
        XCTAssertEqual(window.interval.start, date("2026-11-28T00:00:00Z"))
        XCTAssertEqual(window.interval.end, date("2026-12-11T00:00:00Z"))
        XCTAssertTrue(window.includes(date("2026-12-10T23:59:59Z")))
        XCTAssertFalse(window.includes(date("2026-12-11T00:00:00Z")))

        let defaults = try JSONDecoder().decode(ReleaseCalendarCountdownConfiguration.self, from: Data(#"{}"#.utf8))
        XCTAssertEqual(defaults.daysBack, 14)
        XCTAssertEqual(defaults.daysAhead, 90)
        let client = ReleaseCalendarClient(server: MediaServer(session: ServerSession(
            baseURL: URL(string: "https://example.test/proxy")!, serverName: "Test", kind: .jellyfin,
            userID: "viewer", userName: "Viewer", token: "fixture-token", deviceID: "phone"
        )))
        let settings = try client.request(.countdownConfiguration)
        XCTAssertEqual(settings.url?.path, "/proxy/Moonfin/Ping")
        XCTAssertTrue(settings.value(forHTTPHeaderField: "Authorization")?.contains("fixture-token") == true)
        let query = try client.request(.calendar(source: .sonarr, window: window, includeUnmonitored: false))
        XCTAssertEqual(query.url?.query, "start=2026-11-27&end=2026-12-12")
    }

    private func release(_ id: String, _ timestamp: String, timed: Bool = true, playable: Bool = false) -> ReleaseCalendarEntry {
        ReleaseCalendarEntry(id: id, title: id, date: date(timestamp), hasTime: timed,
                             release: timed ? .airing : .digital, playableID: playable ? "file-\(id)" : nil)
    }

    private var calendar: Calendar {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = TimeZone(secondsFromGMT: 0)!
        return value
    }

    private func date(_ value: String) -> Date { ISO8601DateFormatter().date(from: value)! }
}
