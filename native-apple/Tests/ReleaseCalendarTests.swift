import Foundation
import XCTest
@testable import MoonfinNative

final class ReleaseCalendarTests: XCTestCase {
    private var pacific: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        return calendar
    }

    // test/data/calendar_entry_test.dart
    func testEpisodeAiringUsesItsLocalDayAndPhysicalReleaseKeepsItsDate() throws {
        let window = try month()
        let episodes = try ReleaseCalendarClient.decode(
            Data(#"[{"id":11,"title":"TBA","seasonNumber":2,"episodeNumber":1,"airDateUtc":"2026-11-06T02:00:00Z","series":{"title":"Series","tvdbId":100},"moonfinItemId":"500","moonfinEpisodeId":"501","moonfinLibraryIds":["tv"]}]"#.utf8),
            source: .sonarr, window: window
        )
        let episode = try XCTUnwrap(episodes.first)
        XCTAssertEqual(pacific.component(.day, from: episode.date), 5)
        XCTAssertNil(episode.subtitle)
        XCTAssertEqual(episode.badge, "Season Premiere")
        XCTAssertEqual(episode.playableID, "501")
        XCTAssertEqual(episode.reminderKey, "episode:100:2:1")
        XCTAssertEqual(episode.libraryIDs, ["tv"])

        let movies = try ReleaseCalendarClient.decode(
            Data(#"[{"id":7,"title":"Movie","tmdbId":12,"inCinemas":"2026-11-21T00:00:00Z","digitalRelease":"2026-11-29","physicalRelease":"2026-12-03T00:00:00Z","moonfinItemId":"900","hasFile":true}]"#.utf8),
            source: .radarr, window: window
        )
        XCTAssertEqual(movies.map(\.release), [.cinema, .digital])
        XCTAssertEqual(movies.map { pacific.component(.day, from: $0.date) }, [21, 29])
        XCTAssertEqual(movies.first?.playableID, "900")
        XCTAssertEqual(movies.first?.reminderKey, "movie:12")
    }

    func testFiltersSkipSpecialsAndUnavailableLibraryMatches() throws {
        let rows = try ReleaseCalendarClient.decode(
            Data(#"[{"id":1,"seasonNumber":0,"airDate":"2026-11-06","series":{"title":"Special"},"moonfinLibraryIds":["tv"]},{"id":2,"seasonNumber":2,"airDate":"2026-11-06","series":{"title":"Episode"}},{"id":3,"seasonNumber":3,"airDate":"2026-11-06","series":{"title":"Included"},"moonfinLibraryIds":["tv"]}]"#.utf8),
            source: .sonarr, window: try month()
        )
        var filter = ReleaseCalendarFilter()
        XCTAssertEqual(rows.filter(filter.allows).map(\.title), ["Episode", "Included"])
        filter.libraryIDs = ["tv"]
        XCTAssertEqual(rows.filter(filter.allows).map(\.title), ["Included"])
        filter.showSpecials = true
        XCTAssertEqual(rows.filter(filter.allows).map(\.title), ["Special", "Included"])
    }

    func testCalendarAndReminderRequestsCarryTheAccountAndPaddedLocalDays() throws {
        let session = ServerSession(baseURL: URL(string: "https://example.test/media")!, serverName: "Test",
            kind: .jellyfin, userID: "user", userName: "User", token: "token", deviceID: "device")
        let client = ReleaseCalendarClient(server: MediaServer(session: session))
        let browse = try client.request(.calendar(source: .radarr, window: month(), includeUnmonitored: true))
        XCTAssertEqual(browse.url?.path, "/media/Moonfin/Seerr/Radarr/Calendar")
        XCTAssertTrue(browse.value(forHTTPHeaderField: "Authorization")?.contains("token") == true)
        let url = try XCTUnwrap(browse.url)
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        XCTAssertEqual(query.first { $0.name == "start" }?.value, "2026-10-31")
        XCTAssertEqual(query.first { $0.name == "end" }?.value, "2026-12-02")
        let remove = try client.request(.removeReminder(key: "movie:imdb:tt123"))
        XCTAssertEqual(remove.httpMethod, "DELETE")
        XCTAssertTrue(remove.url?.absoluteString.hasSuffix("movie%3Aimdb%3Att123") == true)
    }

    private func month() throws -> ReleaseCalendarWindow {
        ReleaseCalendarWindow(monthContaining: try XCTUnwrap(pacific.date(from: DateComponents(year: 2026, month: 11, day: 15))),
                              calendar: pacific)
    }
}
