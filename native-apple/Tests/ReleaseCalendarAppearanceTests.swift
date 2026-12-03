import Foundation
import XCTest
@testable import MoonfinNative

final class ReleaseCalendarAppearanceTests: XCTestCase {
    func testExistingProfilesKeepTheirPreferencesAndReceiveFlutterAppearanceDefaults() throws {
        let data = Data("""
            {"account":{"showsNavigation":false,"weekStart":"monday","showsMovies":false,
             "showsEpisodes":true,"showsBadges":false,"showsSpecials":true}}
            """.utf8)
        var store = ReleaseCalendarPreferences(data: data)
        var options = store.options(accountID: "account")
        XCTAssertFalse(options.showsNavigation)
        XCTAssertFalse(options.showsMovies)
        XCTAssertFalse(options.showsBadges)
        XCTAssertTrue(options.showsSpecials)
        XCTAssertEqual(options.weekStart, .monday)
        XCTAssertEqual(options.colorMode, .type)
        XCTAssertEqual(options.countdownArtwork, .poster)

        options.colorMode = .status
        options.countdownArtwork = .thumb
        store.save(options, accountID: "account")
        store = ReleaseCalendarPreferences(data: store.data)
        XCTAssertEqual(store.options(accountID: "account"), options)
        XCTAssertEqual(store.options(accountID: "another").colorMode, .type)
        XCTAssertEqual(store.options(accountID: "another").countdownArtwork, .poster)
    }

    func testColorByTypeAndByAvailabilityUseFlutterSemantics() {
        XCTAssertEqual(ReleaseCalendarColorMode.type.tone(release: .airing, availability: .available), .accent)
        for release in [ReleaseCalendarEntry.Release.cinema, .digital, .physical] {
            XCTAssertEqual(ReleaseCalendarColorMode.type.tone(release: release, availability: .missing), .movie)
        }
        for release in ReleaseCalendarEntry.Release.allCases {
            XCTAssertEqual(ReleaseCalendarColorMode.status.tone(release: release, availability: .available), .ready)
            XCTAssertEqual(ReleaseCalendarColorMode.status.tone(release: release, availability: .upcoming), .accent)
            XCTAssertEqual(ReleaseCalendarColorMode.status.tone(release: release, availability: .missing), .missing)
        }
    }

    func testCountdownChoosesPosterOrThumbnailOnlyForTheWeeklyRowAndNeverLeaksHiddenStills() throws {
        let poster = try XCTUnwrap(URL(string: "https://example.test/poster"))
        let backdrop = try XCTUnwrap(URL(string: "https://example.test/backdrop"))
        let still = try XCTUnwrap(URL(string: "https://example.test/still"))
        var entry = ReleaseCalendarEntry(id: "episode", title: "A Show", date: .now, hasTime: true,
                                         release: .airing, posterURL: poster, backdropURL: backdrop, stillURL: still)

        XCTAssertEqual(entry.countdownArtwork(.poster, slot: .upcoming, hidingSpoilers: false),
                       .init(style: .poster, url: poster))
        XCTAssertEqual(entry.countdownArtwork(.thumb, slot: .upcoming, hidingSpoilers: false),
                       .init(style: .thumb, url: still))
        XCTAssertEqual(entry.countdownArtwork(.thumb, slot: .upcoming, hidingSpoilers: true),
                       .init(style: .thumb, url: backdrop))
        XCTAssertEqual(entry.countdownArtwork(.poster, slot: .ready, hidingSpoilers: false),
                       .init(style: .thumb, url: still))
        XCTAssertEqual(entry.countdownArtwork(.poster, slot: .featured, hidingSpoilers: false),
                       .init(style: .thumb, url: backdrop))
        entry.backdropURL = nil
        XCTAssertEqual(entry.countdownArtwork(.poster, slot: .featured, hidingSpoilers: true),
                       .init(style: .thumb, url: nil))
        XCTAssertEqual(entry.countdownArtwork(.thumb, slot: .ready, hidingSpoilers: true),
                       .init(style: .thumb, url: poster))
        entry.posterURL = nil
        XCTAssertEqual(entry.countdownArtwork(.poster, slot: .upcoming, hidingSpoilers: false),
                       .init(style: .poster, url: nil))
    }

    func testSonarrAndRadarrDecodeSafeFanartAtFlutterResolution() throws {
        let sonarr = Data("""
            [{"id":1,"airDate":"2026-12-09","series":{"title":"Series","images":[
              {"coverType":"fanart","remoteUrl":"https://image.tmdb.org/t/p/original/show.jpg"},
              {"coverType":"fanart","remoteUrl":"file:///private.png"}]}}]
            """.utf8)
        let radarr = Data("""
            [{"id":2,"title":"Film","digitalRelease":"2026-12-10","images":[
              {"coverType":"fanart","url":"https://image.tmdb.org/t/p/original/film.jpg?abc=1"}]}]
            """.utf8)
        let calendar = Calendar(identifier: .gregorian)
        let day = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 1)))
        let window = ReleaseCalendarWindow(monthContaining: day, calendar: calendar)
        XCTAssertEqual(try ReleaseCalendarClient.decode(sonarr, source: .sonarr, window: window).first?.backdropURL?.absoluteString,
                       "https://image.tmdb.org/t/p/w1280/show.jpg")
        XCTAssertEqual(try ReleaseCalendarClient.decode(radarr, source: .radarr, window: window).first?.backdropURL?.absoluteString,
                       "https://image.tmdb.org/t/p/w1280/film.jpg?abc=1")
    }
}
