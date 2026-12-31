import Foundation
import XCTest
@testable import MoonfinNative

final class ReleaseCalendarAppearanceTests: XCTestCase {
    #if os(iOS)
    func testUpcomingHomeRowsFollowOwnedLayoutAndKeepSparseViewerPreferences() throws {
        let radarr = "enableRadarrCalendar"
        let sonarr = "enableSonarrCalendar"
        let raw = try MoonbaseUpcomingHomeRows(json: [radarr: true])
        let local = MoonbaseUpcomingHomeRows(movies: false, shows: false)
        let independent = try local.patch(comparedWith: raw, owning: raw)
        XCTAssertEqual(independent.wire as NSDictionary, [radarr: false] as NSDictionary)
        XCTAssertNil(raw.visible(.shows))
        XCTAssertThrowsError(try MoonbaseUpcomingHomeRows(json: [radarr: 1]))

        let rows: [[String: Any]] = [
            ["type": "genres", "enabled": true, "order": 2],
            ["type": "radarr_calendar", "enabled": false, "order": 7],
            ["type": "unknown_future_row", "enabled": false, "order": 8],
            ["type": "sonarr_calendar", "enabled": true, "order": 13],
        ]
        let combined = try MoonbaseUpcomingHomeRows(json: [radarr: true, sonarr: false, "homeSections": rows])
        XCTAssertEqual(combined.visible(.movies), false)
        XCTAssertEqual(combined.visible(.shows), true)
        let both = MoonbaseUpcomingHomeRows(movies: true, shows: true)
        XCTAssertThrowsError(try both.patch(comparedWith: combined, owning: raw))
        let owned = try both.patch(comparedWith: combined, owning: combined)
        let published = try XCTUnwrap(owned.wire["homeSections"] as? [[String: Any]])
        var expected = rows
        expected[1]["enabled"] = true
        XCTAssertEqual(published as NSArray, expected as NSArray)
        XCTAssertEqual(owned.wire[radarr] as? Bool, true)
        XCTAssertNil(owned.wire[sonarr])

        let missing = try MoonbaseUpcomingHomeRows(json: ["homeSections": Array(rows.dropLast()), sonarr: true])
        XCTAssertNil(missing.visible(.shows))
        let missingPatch = try MoonbaseUpcomingHomeRows(movies: false, shows: true)
            .patch(comparedWith: missing, owning: missing)
        XCTAssertTrue(missingPatch.wire.isEmpty)
        let duplicate = try MoonbaseUpcomingHomeRows(json: ["homeSections": rows + [rows[1]]])
        XCTAssertThrowsError(try both.patch(comparedWith: duplicate, owning: duplicate))
        var extended = rows
        extended[0]["unrecognizedField"] = true
        let unverifiable = try MoonbaseUpcomingHomeRows(json: ["homeSections": extended])
        XCTAssertThrowsError(try both.patch(comparedWith: unverifiable, owning: unverifiable))

        var layout = HomeLayout()
        var merge = HomeReleaseCalendarOptions()
        merge.merge = true
        layout.setReleaseCalendar(merge, accountID: "viewer")
        layout.setEnabled(true, row: HomeReleaseSection.shows.id, accountID: "peer")
        raw.apply(to: &layout, accountID: "viewer")
        missing.apply(to: &layout, accountID: "viewer")
        XCTAssertFalse(layout.isEnabled(row: HomeReleaseSection.movies.id, accountID: "viewer"))
        XCTAssertFalse(layout.isEnabled(row: HomeReleaseSection.shows.id, accountID: "viewer"))
        XCTAssertTrue(layout.isEnabled(row: HomeReleaseSection.shows.id, accountID: "peer"))
        XCTAssertTrue(layout.releaseCalendar(accountID: "viewer").merge)
        XCTAssertFalse(layout.canMergeUpcomingReleases(accountID: "viewer"))

        let track = MoonbaseCalendarFilterSync.Pending(patch: .init(upcomingHomeRows: owned),
                                                       reviewedMobile: .init(upcomingHomeRows: combined),
                                                       reviewedRevision: 30)
        let recovered = try JSONDecoder().decode(MoonbaseCalendarFilterSync.Pending.self, from: JSONEncoder().encode(track))
        let saved = try MoonbaseCalendarFilters(json: [radarr: true, sonarr: false, "homeSections": expected],
                                                group: .homeRows)
        XCTAssertEqual(recovered.patch.group, .homeRows)
        XCTAssertEqual(recovered.verification(revision: 31, mobile: saved, effective: saved), .confirmed)
    }
    #endif

    #if os(iOS)
    func testCalendarViewSettingsKeepLegacyLocalAndMonthGridOffTheWire() throws {
        let legacy = try XCTUnwrap(ReleaseCalendarViewPreferences.legacyValues([
            "calendarDisplay": "countdown", "calendarScope": "myShows",
            "calendarSpoilerSafe": true, "calendarIncludeUnmonitored": true,
        ]))
        XCTAssertNil(ReleaseCalendarViewPreferences.legacyValues(["calendarDisplay": "invalid", "calendarSpoilerSafe": 1]))
        var preferences = ReleaseCalendarPreferences()
        XCTAssertNil(preferences.options(accountID: "viewer").viewPreferences)
        XCTAssertNil(preferences.options(accountID: "peer").viewPreferences)
        XCTAssertTrue(preferences.adoptLegacyViewPreferences(legacy, accountID: "viewer"))
        XCTAssertFalse(preferences.adoptLegacyViewPreferences(.init(), accountID: "viewer"))
        XCTAssertEqual(preferences.options(accountID: "viewer").viewPreferences?.display, .countdown)
        XCTAssertNil(preferences.options(accountID: "peer").viewPreferences)
        XCTAssertEqual(ReleaseCalendarPreferences(data: preferences.data).options(accountID: "viewer").viewPreferences, legacy)

        let parsed = try MoonbaseCalendarFilters(json: [
            "calendarStyle": "agenda", "calendarScope": "myShows", "calendarSpoilerSafe": false,
            "calendarShowMovies": false,
        ], group: .views)
        let patch = try XCTUnwrap(parsed.calendarViews)
        var applied = patch.applying(to: legacy)
        XCTAssertEqual(applied.display, .agenda)
        XCTAssertEqual(applied.scope, .myShows)
        XCTAssertFalse(applied.spoilerSafe)
        XCTAssertTrue(applied.includeUnmonitored)
        applied.display = .month
        applied.spoilerSafe = true
        let changes = MoonbaseCalendarFilters(calendarViews: applied).changes(comparedWith: parsed)
        XCTAssertEqual(changes.wire as NSDictionary, ["calendarSpoilerSafe": true, "calendarIncludeUnmonitored": true] as NSDictionary)
        XCTAssertNil(changes.wire["calendarStyle"])
        XCTAssertThrowsError(try MoonbaseCalendarFilters(json: ["calendarStyle": "month"], group: .views))
        XCTAssertThrowsError(try MoonbaseCalendarFilters(json: ["calendarScope": "followed"], group: .views))
        XCTAssertThrowsError(try MoonbaseCalendarFilters(json: ["calendarIncludeUnmonitored": 1], group: .views))
        let receipt = MoonbaseCalendarFilterSync.Pending(patch: changes, reviewedMobile: parsed, reviewedRevision: 10)
        let restored = try JSONDecoder().decode(MoonbaseCalendarFilterSync.Pending.self, from: JSONEncoder().encode(receipt))
        XCTAssertEqual(restored.patch.group, .views)
        XCTAssertEqual(restored.verification(revision: 11, mobile: changes, effective: changes), .confirmed)
    }
    #endif

    #if os(iOS)
    func testUpcomingMergeRequiresBothOwnerRowsAndKeepsTheExactBoolean() throws {
        let account = "active-viewer"
        let peer = "peer-viewer"
        var layout = HomeLayout()
        layout.setEnabled(true, row: HomeReleaseSection.movies.id, accountID: account)
        layout.setEnabled(true, row: HomeReleaseSection.shows.id, accountID: peer)
        XCTAssertFalse(layout.canMergeUpcomingReleases(accountID: account))
        layout.setEnabled(true, row: HomeReleaseSection.shows.id, accountID: account)
        XCTAssertTrue(layout.canMergeUpcomingReleases(accountID: account))
        XCTAssertFalse(layout.canMergeUpcomingReleases(accountID: peer))

        let remote = try MoonbaseCalendarFilters(json: ["mergeRadarrSonarrCalendars": true, "calendarRowSeeAll": false],
                                                 group: .merge)
        XCTAssertEqual(remote.upcomingMerge?.enabled, true)
        let patch = MoonbaseCalendarFilters(upcomingMergeEnabled: false).changes(comparedWith: remote)
        XCTAssertEqual(patch.wire as NSDictionary, ["mergeRadarrSonarrCalendars": false] as NSDictionary)
        let omitted = try MoonbaseCalendarFilters(json: [:], group: .merge)
        XCTAssertTrue(omitted.isEmpty)
        XCTAssertTrue(MoonbaseCalendarFilters(upcomingMergeEnabled: false).changes(comparedWith: omitted).isEmpty)
        XCTAssertThrowsError(try MoonbaseCalendarFilters(json: ["mergeRadarrSonarrCalendars": 1], group: .merge))
        let pending = MoonbaseCalendarFilterSync.Pending(patch: patch, reviewedMobile: remote, reviewedRevision: 100)
        let bytes = try JSONEncoder().encode(pending)
        let restored = try JSONDecoder().decode(MoonbaseCalendarFilterSync.Pending.self, from: bytes)
        XCTAssertEqual(restored.patch.group, .merge)
        XCTAssertEqual(restored.verification(revision: 101, mobile: patch, effective: patch), .confirmed)
    }
    #endif

    #if os(iOS)
    func testMobileUpcomingReleasesTransferIsSparseAndKeepsOtherOptions() throws {
        let keys: [String: Bool] = [
            "radarrCalendarShowCinema": false, "radarrCalendarShowDigital": true, "radarrCalendarShowPhysical": false,
            "radarrCalendarShowDate": false, "sonarrCalendarShowEpisodeInfo": false,
            "radarrCalendarHideDownloaded": false, "sonarrCalendarHideDownloaded": true, "calendarRowSeeAll": false,
        ]
        let ordinary = try MoonbaseCalendarFilters(json: keys.merging(["calendarShowMovies": true]) { first, _ in first },
                                                   group: .upcoming)
        let inherited = try MoonbaseCalendarFilters(json: ["sonarrCalendarShowDate": true], group: .upcoming)
        var home = HomeReleaseCalendarOptions()
        home.merge = true
        home.showEpisodeDates = false
        let transferred = try XCTUnwrap(ordinary.upcomingReleases).applying(to: home)
        XCTAssertEqual(transferred.releases, [.digital])
        XCTAssertTrue(transferred.merge)
        XCTAssertFalse(transferred.showMovieDates)
        XCTAssertFalse(transferred.showEpisodeDates)
        XCTAssertFalse(transferred.showEpisodeNumbers)
        XCTAssertFalse(transferred.hideDownloadedMovies)
        XCTAssertTrue(transferred.hideDownloadedShows)
        XCTAssertFalse(transferred.showsSeeAllCard)
        let effective = ordinary.inheriting(inherited)
        XCTAssertTrue(try XCTUnwrap(effective.upcomingReleases).applying(to: home).showEpisodeDates)
        XCTAssertEqual(effective.wire.count, 9)

        var selected = transferred
        selected.showEpisodeDates = true
        selected.releases.insert(.cinema)
        let patch = MoonbaseCalendarFilters(upcomingReleases: selected).changes(comparedWith: ordinary)
        XCTAssertEqual(patch.wire as NSDictionary, ["radarrCalendarShowCinema": true] as NSDictionary)
        let pending = MoonbaseCalendarFilterSync.Pending(patch: patch, reviewedMobile: ordinary, reviewedRevision: 100)
        let bytes = try JSONEncoder().encode(pending)
        let restored = try JSONDecoder().decode(MoonbaseCalendarFilterSync.Pending.self, from: bytes)
        XCTAssertEqual(restored.patch.group, .upcoming)
        let provider = try MoonbaseCalendarFilters(json: patch.wire, group: .upcoming)
        XCTAssertEqual(restored.verification(revision: 101, mobile: provider, effective: provider), .confirmed)
        XCTAssertThrowsError(try MoonbaseCalendarFilters(json: ["radarrCalendarShowCinema": 1], group: .upcoming))
        XCTAssertThrowsError(try MoonbaseCalendarFilters(json: ["calendarRowSeeAll": false, "CalendarRowSeeAll": true], group: .upcoming))
    }
    #endif

    #if os(iOS)
    func testMobileCalendarAppearanceAndActionsUseTypedSparseFields() throws {
        let remote = try MoonbaseCalendarFilters(json: [
            "showCalendarButton": false,
            "calendarWeekStart": "monday",
            "calendarShowBadges": false,
            "calendarColorBy": "status",
            "calendarImageType": "thumb",
            "calendarSelectAction": "play",
            "calendarRequestButton": false,
            "calendarShowMovies": false,
            "calendarLibraryIds": ["unrelated-foreign-library"],
        ], group: .presentation)
        var local = ReleaseCalendarPreferences.Options()
        local.offersReminders = false
        local.libraryIDs = ["keep-the-current-library"]
        let actual = try remote.applying(to: local, authorizedLibraries: [])
        XCTAssertFalse(actual.showsNavigation)
        XCTAssertEqual(actual.weekStart, .monday)
        XCTAssertFalse(actual.showsBadges)
        XCTAssertEqual(actual.colorMode, .status)
        XCTAssertEqual(actual.countdownArtwork, .thumb)
        XCTAssertEqual(actual.selectionAction, .play)
        XCTAssertFalse(actual.offersRequests)
        XCTAssertFalse(actual.offersReminders)
        XCTAssertTrue(actual.showsMovies)
        XCTAssertEqual(actual.libraryIDs, local.libraryIDs)
        XCTAssertEqual(remote.wire.count, 7)

        let inherited = try MoonbaseCalendarFilters(json: ["calendarReminders": true], group: .presentation)
        XCTAssertTrue(try remote.inheriting(inherited).applying(to: local, authorizedLibraries: []).offersReminders)
        let choices = ["calendarWeekStart": "sunday", "calendarShowBadges": true, "calendarReminders": false] as [String: Any]
        var changed = actual
        changed.weekStart = .sunday
        changed.showsBadges = true
        let patch = MoonbaseCalendarFilters(changed, group: .presentation).changes(comparedWith: remote)
        XCTAssertEqual(patch.wire as NSDictionary, choices as NSDictionary)
        let pending = MoonbaseCalendarFilterSync.Pending(patch: patch, reviewedMobile: remote, reviewedRevision: 100)
        let serialized = try JSONEncoder().encode(pending)
        let restored = try JSONDecoder().decode(MoonbaseCalendarFilterSync.Pending.self, from: serialized)
        let confirmed = try MoonbaseCalendarFilters(json: choices, group: .presentation)
        XCTAssertEqual(restored.patch.group, .presentation)
        XCTAssertEqual(restored.verification(revision: 100, mobile: remote, effective: remote), .uncertain)
        XCTAssertEqual(restored.verification(revision: 101, mobile: confirmed, effective: confirmed), .confirmed)

        let malformed: [[String: Any]] = [
            ["calendarShowBadges": 1], ["calendarReminders": "false"], ["calendarWeekStart": "Tuesday"],
            ["calendarColorBy": "mixed"], ["calendarImageType": "thumbnail"], ["calendarSelectAction": "request"],
            ["calendarRequestButton": false, "CalendarRequestButton": true],
        ]
        for invalid in malformed {
            XCTAssertThrowsError(try MoonbaseCalendarFilters(json: invalid, group: .presentation))
        }
        let oldReceipt = Data("""
            {"patch":{"showsEpisodes":false},"reviewedMobile":{},"reviewedRevision":123,"explicitlyRefused":false}
            """.utf8)
        let old = try JSONDecoder().decode(MoonbaseCalendarFilterSync.Pending.self, from: oldReceipt)
        XCTAssertEqual(old.patch.group, .filters)
        XCTAssertEqual(old.patch.showsEpisodes, false)
    }
    #endif

    #if os(iOS)
    func testCalendarPublishShipsOnlyReviewedDifferencesAndExplicitAllLibraries() throws {
        let defaults = ReleaseCalendarPreferences.Options()
        let absent = try MoonbaseCalendarFilters()
        XCTAssertTrue(MoonbaseCalendarFilters(defaults).changes(comparedWith: absent).isEmpty)

        let remote = try MoonbaseCalendarFilters(json: [
            "calendarShowMovies": true, "calendarShowEpisodes": false,
            "calendarLibraryIds": ["authorized-shows"], "unknownCalendarSetting": true,
        ])
        let patch = MoonbaseCalendarFilters(defaults).changes(comparedWith: remote)
        XCTAssertEqual(Set(patch.wire.keys), ["calendarShowEpisodes", "calendarLibraryIds"])
        XCTAssertEqual(patch.wire["calendarShowEpisodes"] as? Bool, true)
        XCTAssertEqual(patch.wire["calendarLibraryIds"] as? [String], [])
        XCTAssertNil(patch.showsSpecials)
        XCTAssertNil(patch.showsMovies)

        let verified = try MoonbaseCalendarFilters(json: [
            "calendarShowEpisodes": true, "calendarLibraryIds": [], "calendarShowSpecials": true,
        ])
        XCTAssertTrue(verified.contains(patch))
        XCTAssertFalse(remote.contains(patch))
        let pending = try JSONEncoder().encode(["exact-viewer": patch])
        let restored = try JSONDecoder().decode([String: MoonbaseCalendarFilters].self, from: pending)
        XCTAssertEqual(restored["exact-viewer"], patch)
        XCTAssertNil(restored["another-viewer"])

        let receipt = MoonbaseCalendarFilterSync.Pending(
            patch: patch, reviewedMobile: remote, reviewedRevision: 100)
        XCTAssertEqual(receipt.verification(revision: 100, mobile: remote, effective: remote), .uncertain)
        XCTAssertEqual(receipt.verification(revision: 101, mobile: remote, effective: remote), .uncertain)
        XCTAssertEqual(receipt.verification(revision: 101, mobile: verified, effective: verified), .confirmed)
        let different = try MoonbaseCalendarFilters(json: [
            "calendarShowEpisodes": false, "calendarLibraryIds": ["other-authorized-view"],
        ])
        XCTAssertEqual(receipt.verification(revision: 101, mobile: different, effective: different), .reviewAgain)
        var refused = receipt
        refused.explicitlyRefused = true
        XCTAssertEqual(refused.verification(revision: 100, mobile: remote, effective: remote), .reviewAgain)
        let serializedReceipt = try JSONEncoder().encode(receipt)
        XCTAssertEqual(try JSONDecoder().decode(MoonbaseCalendarFilterSync.Pending.self, from: serializedReceipt), receipt)
    }
    #endif

    #if os(iOS)
    func testMobileCalendarFilterImportPreservesOmissionsAndRejectsForeignLibraries() throws {
        let global = try MoonbaseCalendarFilters(json: [
            "calendarShowMovies": true, "calendarShowSpecials": true, "calendarLibraryIds": ["ordinary-films"],
        ])
        let mobile = try MoonbaseCalendarFilters(json: [
            "CalendarShowMovies": false, "calendarLibraryIds": [],
        ])
        let merged = mobile.inheriting(global)
        XCTAssertNil(merged.showsEpisodes)
        XCTAssertEqual(merged.showsMovies, false)
        XCTAssertEqual(merged.showsSpecials, true)
        XCTAssertEqual(merged.libraryIDs, [])

        var local = ReleaseCalendarPreferences.Options()
        local.showsEpisodes = false
        local.weekStart = .monday
        local.libraryIDs = ["ordinary-films"]
        let imported = try merged.applying(to: local, authorizedLibraries: ["ordinary-films", "ordinary-shows"])
        XCTAssertFalse(imported.showsEpisodes)
        XCTAssertFalse(imported.showsMovies)
        XCTAssertTrue(imported.showsSpecials)
        XCTAssertTrue(imported.libraryIDs.isEmpty)
        XCTAssertEqual(imported.weekStart, .monday)
        XCTAssertEqual(try MoonbaseCalendarFilters(json: [:]).applying(to: local, authorizedLibraries: []), local)

        let foreign = try MoonbaseCalendarFilters(json: ["calendarLibraryIds": ["ordinary-shows", "private-library"]])
        XCTAssertThrowsError(try foreign.applying(to: local, authorizedLibraries: ["ordinary-shows"]))
        XCTAssertThrowsError(try MoonbaseCalendarFilters(json: ["calendarLibraryIds": "ordinary-shows"]))
        XCTAssertThrowsError(try MoonbaseCalendarFilters(json: ["calendarLibraryIds": [" "]]))
        XCTAssertThrowsError(try MoonbaseCalendarFilters(json: ["calendarShowMovies": 1]))
        XCTAssertThrowsError(try MoonbaseCalendarFilters(json: ["calendarShowMovies": false, "CalendarShowMovies": true]))
        XCTAssertNil(try MoonbaseCalendarFilters(json: ["calendarShowMovies": NSNull()]).showsMovies)
    }
    #endif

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
