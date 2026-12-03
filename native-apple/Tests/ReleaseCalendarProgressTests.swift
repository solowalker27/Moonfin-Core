import Foundation
import XCTest
@testable import MoonfinNative

final class ReleaseCalendarProgressTests: XCTestCase {
    // Translated from test/data/calendar_entry_test.dart and CalendarRepository.seriesProgress.
    func testProgressDecodingDistinguishesFollowedCaughtUpAndBehind() throws {
        let json = """
        {"Items":[
          {"Id":"favorite","RecursiveItemCount":8,"UserData":{"IsFavorite":true,"UnplayedItemCount":8}},
          {"Id":"behind","RecursiveItemCount":8,"UserData":{"UnplayedItemCount":3}},
          {"Id":"finished","UserData":{"Played":true,"UnplayedItemCount":0}},
          {"Id":"started","UserData":{"LastPlayedDate":"2026-11-05T12:00:00Z","UnplayedItemCount":2}},
          {"Id":"unstarted","RecursiveItemCount":4,"UserData":{"UnplayedItemCount":4}},
          {"Id":"missing","RecursiveItemCount":7},
          {"Id":"","UserData":{"IsFavorite":true}}
        ]}
        """
        let progress = try ReleaseCalendarClient.decodeSeriesProgress(Data(json.utf8))
        XCTAssertEqual(Set(progress.keys), ["favorite", "behind", "finished", "started", "unstarted"])
        XCTAssertEqual(progress["favorite"]?.followed, true)
        XCTAssertEqual(progress["favorite"]?.behind, false)
        XCTAssertEqual(progress["behind"]?.followed, true)
        XCTAssertEqual(progress["behind"]?.behind, true)
        XCTAssertEqual(progress["finished"]?.followed, true)
        XCTAssertEqual(progress["finished"]?.behind, false)
        XCTAssertEqual(progress["started"]?.behind, true)
        XCTAssertEqual(progress["unstarted"]?.followed, false)
    }

    func testProgressRequestsUseTheAuthenticatedProfileAndCorrelateOnlyUniqueSeries() throws {
        let request = try client().request(.seriesProgress(ids: ["series-a", "series-b"]))
        XCTAssertEqual(request.url?.path, "/proxy/Users/viewer/Items")
        let components = try XCTUnwrap(request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) })
        let query = Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        XCTAssertEqual(query, ["Ids": "series-a,series-b", "Fields": "RecursiveItemCount", "EnableTotalRecordCount": "false"])
        XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.contains("fixture-token") == true)

        let entries = (0..<64).map { episode(id: "series-\($0)") } + [
            episode(id: "series-0"), episode(id: ""), episode(id: nil), film(id: "film-id")
        ]
        let batches = ReleaseCalendarClient.seriesProgressBatches(for: entries)
        XCTAssertEqual(batches.map(\.count), [50, 14])
        XCTAssertEqual(Set(batches.flatMap { $0 }), Set((0..<64).map { "series-\($0)" }))
        XCTAssertThrowsError(try client().request(.seriesProgress(ids: [])))
    }

    func testMyShowsKeepsFollowedEpisodesAndLeavesMovieAndOtherFiltersIntact() {
        let progress = [
            "favorite": ReleaseCalendarSeriesProgress(favorite: true),
            "behind": ReleaseCalendarSeriesProgress(started: true, unplayed: 3),
            "unstarted": ReleaseCalendarSeriesProgress(unplayed: 3)
        ]
        let filter = ReleaseCalendarFilter(scope: .myShows)
        XCTAssertTrue(filter.allows(episode(id: "favorite"), progress: progress))
        XCTAssertTrue(filter.allows(episode(id: "behind"), progress: progress))
        XCTAssertFalse(filter.allows(episode(id: "unstarted"), progress: progress))
        XCTAssertFalse(filter.allows(episode(id: nil), progress: progress))
        XCTAssertFalse(filter.allows(episode(id: "favorite", season: 0), progress: progress))
        XCTAssertTrue(filter.allows(film(id: nil), progress: progress))
        XCTAssertTrue(ReleaseCalendarFilter().allows(episode(id: "unstarted"), progress: progress))
        var otherLibrary = filter
        otherLibrary.libraryIDs = ["unmatched"]
        XCTAssertFalse(otherLibrary.allows(episode(id: "favorite"), progress: progress))
        XCTAssertFalse(otherLibrary.allows(film(id: nil), progress: progress))
    }

    func testSpoilerSafeConcealsPlotTitleAndEpisodeArtOnlyWhenTheViewerIsBehind() throws {
        let json = """
        [{"id":11,"seasonNumber":1,"episodeNumber":2,"title":"An Episode Spoiler","overview":"A Plot Spoiler",
          "airDateUtc":"2026-11-06T02:00:00Z","moonfinItemId":"series-a",
          "series":{"title":"Fixture Series","images":[{"coverType":"poster","url":"/MediaCover/local.jpg"},
           {"coverType":"poster","remoteUrl":"https://image.tmdb.org/t/p/original/series.jpg"}]},
          "images":[{"coverType":"screenshot","remoteUrl":"https://image.tmdb.org/t/p/original/still.jpg"}]}]
        """
        let item = try XCTUnwrap(ReleaseCalendarClient.decode(Data(json.utf8), source: .sonarr, window: window()).first)
        let filter = ReleaseCalendarFilter(spoilerSafe: true)
        let progress = ["series-a": ReleaseCalendarSeriesProgress(started: true, unplayed: 1)]
        let hidden = item.presentation(hidingSpoilers: filter.hidesSpoilers(item, progress: progress))
        XCTAssertNil(hidden.subtitle)
        XCTAssertNil(hidden.overview)
        XCTAssertEqual(hidden.imageURL?.absoluteString, "https://image.tmdb.org/t/p/w500/series.jpg")

        let shown = item.presentation(hidingSpoilers: filter.hidesSpoilers(item, progress: [:]))
        XCTAssertEqual(shown.subtitle, "An Episode Spoiler")
        XCTAssertEqual(shown.overview, "A Plot Spoiler")
        XCTAssertEqual(shown.imageURL?.absoluteString, "https://image.tmdb.org/t/p/w780/still.jpg")
        XCTAssertFalse(filter.hidesSpoilers(film(id: "series-a"), progress: progress))
    }

    func testReleaseAvailabilityUsesTheAiringTimeOrTheEndOfAnAllDayRelease() {
        let now = instant("2026-11-06T12:00:00Z")
        var ready = episode(id: "ready", date: instant("2026-11-05T08:00:00Z"))
        ready.playableID = "episode-file"
        XCTAssertEqual(ready.availability(at: now, calendar: window().calendar), .available)
        let aired = episode(id: "aired", date: instant("2026-11-06T08:00:00Z"))
        let upcoming = episode(id: "upcoming", date: instant("2026-11-06T20:00:00Z"))
        XCTAssertEqual(aired.availability(at: now, calendar: window().calendar), .missing)
        XCTAssertEqual(upcoming.availability(at: now, calendar: window().calendar), .upcoming)

        let movie = film(id: nil, date: instant("2026-11-06T00:00:00Z"))
        XCTAssertEqual(movie.availability(at: now, calendar: window().calendar), .upcoming)
        XCTAssertEqual(movie.availability(at: instant("2026-11-07T00:00:00Z"), calendar: window().calendar), .missing)
    }

    private func episode(id: String?, season: Int = 1, date: Date = Date(timeIntervalSince1970: 0)) -> ReleaseCalendarEntry {
        ReleaseCalendarEntry(id: id ?? "unknown", title: "Series", date: date, hasTime: true, release: .airing,
                             season: season, libraryIDs: ["television"], itemID: id)
    }

    private func film(id: String?, date: Date = Date(timeIntervalSince1970: 0)) -> ReleaseCalendarEntry {
        ReleaseCalendarEntry(id: id ?? "unknown", title: "Film", date: date, hasTime: false, release: .digital,
                             libraryIDs: ["movies"], itemID: id)
    }

    private func client() -> ReleaseCalendarClient {
        ReleaseCalendarClient(server: MediaServer(session: ServerSession(
            baseURL: URL(string: "https://example.test/proxy")!, serverName: "Test", kind: .jellyfin,
            userID: "viewer", userName: "Viewer", token: "fixture-token", deviceID: "phone"
        )))
    }

    private func window() -> ReleaseCalendarWindow {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return ReleaseCalendarWindow(monthContaining: instant("2026-11-06T12:00:00Z"), calendar: calendar)
    }

    private func instant(_ text: String) -> Date { ISO8601DateFormatter().date(from: text)! }
}
