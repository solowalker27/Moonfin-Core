import Foundation
import XCTest
@testable import MoonfinNative

final class ReleaseCalendarActionsTests: XCTestCase {
    private let regular = KidsModePolicy(enabled: false)
    private let kids = KidsModePolicy(enabled: true)
    private let signedIn = SeerrAccountStatus(enabled: true, authenticated: true, displayName: nil, seerrUserId: 12)

    func testAvailableEpisodePlaysOnlyItsVerifiedRecordAndOpensTheSeriesIfTheEpisodeIsGone() {
        let entry = ReleaseCalendarEntry(id: "episode", title: "Fixture Series", date: .now, hasTime: true,
                                         release: .airing, itemID: "series", playableID: "episode-file")
        let actions = ReleaseCalendarActionPolicy(entry: entry)
        let episode = MediaItem(id: "episode-file", name: "Fixture Episode", type: "Episode")
        let series = MediaItem(id: "series", name: "Fixture Series", type: "Series")
        XCTAssertEqual(actions.libraryIDs, ["episode-file", "series"])
        XCTAssertTrue(actions.canPlay(episode, kidsMode: regular))
        XCTAssertFalse(actions.canPlay(episode, kidsMode: kids))
        XCTAssertFalse(actions.canPlay(series, kidsMode: regular))
        XCTAssertFalse(actions.canPlay(MediaItem(id: "unrelated", name: "Other", type: "Episode"), kidsMode: regular))
        XCTAssertFalse(actions.canPlay(MediaItem(id: "episode-file", name: "Folder", type: "Series"), kidsMode: regular))
        var placeholder = episode
        placeholder.isMissing = true
        XCTAssertFalse(actions.canPlay(placeholder, kidsMode: regular))
        XCTAssertFalse(actions.matchesLibraryItem(placeholder, id: "episode-file"))
        XCTAssertTrue(actions.matchesLibraryItem(series, id: "series"))
        XCTAssertFalse(actions.matchesLibraryItem(episode, id: "series"))
    }

    func testSeerrFallbackUsesPositiveTmdbAndExactTypeAndRequiresSignedInEntitlement() {
        let movie = ReleaseCalendarEntry(id: "movie", title: "Missing Film", date: .now, hasTime: false,
                                         release: .digital, itemID: "old-item", tmdbID: 42)
        let actions = ReleaseCalendarActionPolicy(entry: movie)
        XCTAssertEqual(actions.seerrTarget(hasLibraryItem: false, status: signedIn, kidsMode: regular, offersRequests: true),
                       .init(kind: .movie, tmdbID: 42, action: .details))
        XCTAssertNil(actions.seerrTarget(hasLibraryItem: true, status: signedIn, kidsMode: regular, offersRequests: true))
        XCTAssertNil(actions.seerrTarget(hasLibraryItem: false, status: signedIn, kidsMode: kids, offersRequests: true))
        XCTAssertNil(actions.seerrTarget(hasLibraryItem: false, status: nil, kidsMode: regular, offersRequests: true))
        for status in [
            SeerrAccountStatus(enabled: false, authenticated: true, displayName: nil, seerrUserId: nil),
            SeerrAccountStatus(enabled: true, authenticated: false, displayName: nil, seerrUserId: nil)
        ] {
            XCTAssertNil(actions.seerrTarget(hasLibraryItem: false, status: status, kidsMode: regular, offersRequests: true))
        }

        var hasOnlyTVDB = movie
        hasOnlyTVDB.tmdbID = 0
        hasOnlyTVDB.tvdbID = 32
        XCTAssertNil(ReleaseCalendarActionPolicy(entry: hasOnlyTVDB)
            .seerrTarget(hasLibraryItem: false, status: signedIn, kidsMode: regular, offersRequests: true))
    }

    func testRequestActionOnlyAppearsForUnmonitoredUnplayableEntriesAndHonorsPreference() {
        var entry = ReleaseCalendarEntry(id: "missing-episode", title: "Fixture Series", date: .now, hasTime: true,
                                         release: .airing, itemID: "series", tmdbID: 701, monitored: false)
        let actions = ReleaseCalendarActionPolicy(entry: entry)
        XCTAssertEqual(actions.seerrTarget(hasLibraryItem: true, status: signedIn, kidsMode: regular, offersRequests: true),
                       .init(kind: .tv, tmdbID: 701, action: .request))
        XCTAssertNil(actions.seerrTarget(hasLibraryItem: true, status: signedIn, kidsMode: regular, offersRequests: false))
        XCTAssertEqual(actions.seerrTarget(hasLibraryItem: false, status: signedIn, kidsMode: regular, offersRequests: false),
                       .init(kind: .tv, tmdbID: 701, action: .details))
        entry.playableID = "episode-file"
        XCTAssertNil(ReleaseCalendarActionPolicy(entry: entry)
            .seerrTarget(hasLibraryItem: true, status: signedIn, kidsMode: regular, offersRequests: true))
    }

    func testSonarrInheritsMonitoringAndRadarrDefaultsToMonitored() throws {
        let sonarr = Data("""
            [{"id":1,"airDate":"2026-12-09","monitored":true,"series":{"title":"Series","monitored":false}},
             {"id":2,"airDate":"2026-12-09","monitored":false,"series":{"title":"Series","monitored":true}}]
            """.utf8)
        let radarr = Data("""
            [{"id":2,"title":"Film","digitalRelease":"2026-12-10"},
             {"id":3,"title":"Other Film","digitalRelease":"2026-12-11","monitored":false}]
            """.utf8)
        let calendar = Calendar(identifier: .gregorian)
        let day = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 1)))
        let window = ReleaseCalendarWindow(monthContaining: day, calendar: calendar)
        XCTAssertEqual(try ReleaseCalendarClient.decode(sonarr, source: .sonarr, window: window).map(\.monitored), [false, false])
        XCTAssertEqual(try ReleaseCalendarClient.decode(radarr, source: .radarr, window: window).map(\.monitored), [true, false])
    }

    func testOlderProfilesDefaultToOpenDetailsAndOfferRequestsWithScopedOverrides() {
        let saved = Data("""
            {"account":{"showsNavigation":false,"weekStart":"monday","showsMovies":false,
             "showsEpisodes":true,"showsBadges":false,"showsSpecials":true}}
            """.utf8)
        var store = ReleaseCalendarPreferences(data: saved)
        var profile = store.options(accountID: "account")
        XCTAssertFalse(profile.showsNavigation)
        XCTAssertEqual(profile.selectionAction, .details)
        XCTAssertTrue(profile.offersRequests)
        profile.selectionAction = .play
        profile.offersRequests = false
        store.save(profile, accountID: "account")
        let restored = ReleaseCalendarPreferences(data: store.data)
        XCTAssertEqual(restored.options(accountID: "account"), profile)
        XCTAssertEqual(restored.options(accountID: "other").selectionAction, .details)
        XCTAssertTrue(restored.options(accountID: "other").offersRequests)
    }
}
