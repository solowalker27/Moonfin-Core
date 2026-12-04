import XCTest
@testable import MoonfinNative

final class NativeMediaBarReleaseBadgeTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_793_620_800)
    private let seriesID = "local-series"

    func testThreePresentEpisodesOnOneAirDayDistinguishAFirstSeasonFromALaterSeason() {
        for (season, expected) in [(1, NativeMediaBarReleaseBadge.Kind.newSeries), (3, .newSeason)] {
            let episodes = (1...6).map { episode(season, $0, "2026-10-28T00:00:00.0000000Z") }
            XCTAssertEqual(NativeMediaBarReleaseBadge.seasonToCheck(seriesID: seriesID, recent: episodes, now: now, days: .thirty),
                           "season-\(season)")
            let badge = NativeMediaBarReleaseBadge.classify(seriesID: seriesID, recent: episodes, fullSeason: episodes,
                                                            now: now, days: .thirty)
            XCTAssertEqual(badge?.kind, expected)
            XCTAssertEqual(badge?.season, season)
            XCTAssertNil(badge?.episode)
        }
    }

    func testWeeklySplitAndTwoEpisodePremieresRemainNewEpisodes() {
        let last = (4...6).map { episode(2, $0, "2026-10-28T00:00:00Z") }
        let split = [episode(2, 1, "2026-07-01T00:00:00Z")] + last
        let splitBadge = NativeMediaBarReleaseBadge.classify(seriesID: seriesID, recent: split, fullSeason: split,
                                                            now: now, days: .thirty)
        XCTAssertEqual(splitBadge?.kind, .newEpisodes)
        XCTAssertEqual(splitBadge?.episode, 6)
        let two = Array(last.prefix(2))
        XCTAssertNil(NativeMediaBarReleaseBadge.seasonToCheck(seriesID: seriesID, recent: two, now: now, days: .thirty))
        let weekly = [episode(2, 4, "2026-10-19T00:00:00Z"), episode(2, 5, "2026-10-26T00:00:00Z")]
        let weeklyBadge = NativeMediaBarReleaseBadge.classify(seriesID: seriesID, recent: weekly, fullSeason: nil,
                                                              now: now, days: .thirty)
        XCTAssertEqual(weeklyBadge?.kind, .newEpisodes)
        XCTAssertEqual(weeklyBadge?.season, 2)
        XCTAssertEqual(weeklyBadge?.episode, 5)
    }

    func testVirtualFutureOldAndDifferentSeriesEpisodesCannotCreateABadge() {
        let offScope = [
            episode(4, 1, "2005-06-01T00:00:00Z"),
            episode(4, 2, "2026-12-01T00:00:00Z"),
            episode(4, 3, "2026-10-28T00:00:00Z", location: "Virtual"),
            episode(4, 4, "2026-10-28T00:00:00Z", series: "foreign")
        ]
        XCTAssertNil(NativeMediaBarReleaseBadge.classify(seriesID: seriesID, recent: offScope, fullSeason: nil,
                                                           now: now, days: .thirty))

        let valid = (1...3).map { episode(4, $0, "2026-10-28T00:00:00Z") }
        let fullSeason = valid + [episode(4, 10, "2026-12-01T00:00:00Z", location: "Virtual"),
                                  episode(1, 5, "2026-07-01T00:00:00Z", series: "foreign")]
        XCTAssertEqual(NativeMediaBarReleaseBadge.classify(seriesID: seriesID, recent: valid, fullSeason: fullSeason,
                                                            now: now, days: .thirty)?.kind, .newSeason)
        XCTAssertNil(NativeMediaBarReleaseBadge.seasonToCheck(seriesID: seriesID, recent: Array(repeating: valid[0], count: 3),
                                                               now: now, days: .thirty))
    }

    func testOnlyLocalSeriesAreEligibleEvenWhenAnExternalChartMapsToAnOwnedSeries() throws {
        let series = MediaItem(id: seriesID, name: "Local", type: "Series", backdropImageTags: ["local"])
        let chart = try XCTUnwrap(ExternalChartsClient.decode(Data(#"{"success":true,"items":[{"name":"Outside","type":"Series","providerIds":{"tmdb":12}}]}"#.utf8)).first)
        let mapped = try XCTUnwrap(NativeMediaBarSlide.fromChart(chart, owned: series, fallbackBackdrop: nil))
        XCTAssertNotNil(mapped.chartTitle)
        XCTAssertTrue(NativeMediaBarReleaseBadge.seriesIDs(in: [mapped]).isEmpty)
        let movie = MediaItem(id: "film", name: "Movie", type: "Movie")
        XCTAssertEqual(NativeMediaBarReleaseBadge.seriesIDs(in: [.local(series), .local(movie), .local(series)]), [seriesID])
    }

    func testProfileToggleDefaultsOnAndDoesNotChangeSourcesOrDisplayMode() {
        let old = Data(#"{"profiles":{"viewer":"gallery"},"sourcesByProfile":{"viewer":{"source":"recentlyAdded","releaseDays":14,"collectionIDs":["box"]}}}"#.utf8)
        var preferences = NativeMediaBarPreferences(data: old)
        XCTAssertTrue(preferences.showsReleaseBadges(for: "viewer"))
        preferences.setShowsReleaseBadges(false, for: "viewer")
        let reopened = NativeMediaBarPreferences(data: preferences.data)
        XCTAssertFalse(reopened.showsReleaseBadges(for: "viewer"))
        XCTAssertTrue(reopened.showsReleaseBadges(for: "other"))
        XCTAssertEqual(reopened.mode(for: "viewer"), .gallery)
        XCTAssertEqual(reopened.sourceSettings(for: "viewer")?.source, .recentlyAdded)
        XCTAssertEqual(reopened.sourceSettings(for: "viewer")?.releaseDays, .fourteen)
        XCTAssertEqual(reopened.sourceSettings(for: "viewer")?.collectionIDs, ["box"])
        XCTAssertEqual(NativeMediaBarMode.allCases.filter(\.supportsReleaseBadges), [.moonfin, .makd, .gallery, .banner, .aya])
    }

    func testProviderQueriesKeepSeriesAndSeasonWithinTheActiveAuthorization() throws {
        for kind in [ServerKind.jellyfin, .emby, .plex] {
            let session = ServerSession(baseURL: URL(string: "https://fixture.invalid")!, serverName: "Fixture",
                                        kind: kind, userID: "viewer", userName: "Viewer", token: "fixture", deviceID: "test")
            let server = MediaServer(session: session)
            let recent = try server.request(for: .mediaBar(.releaseEpisodes(.series("12", since: now))))
            let season = try server.request(for: .mediaBar(.releaseEpisodes(.season("34"))))
            if kind == .plex {
                XCTAssertEqual(recent.url?.path, "/library/metadata/12/allLeaves")
                XCTAssertEqual(season.url?.path, "/library/metadata/34/children")
                XCTAssertEqual(season.value(forHTTPHeaderField: "X-Plex-Token"), "fixture")
            } else {
                XCTAssertEqual(recent.url?.path, "/Users/viewer/Items")
                XCTAssertEqual(query(recent)["ParentId"], "12")
                XCTAssertEqual(query(recent)["MinPremiereDate"], now.ISO8601Format())
                XCTAssertEqual(query(recent)["Limit"], "100")
                XCTAssertEqual(query(season)["ParentId"], "34")
                XCTAssertEqual(query(season)["Limit"], "200")
                XCTAssertNil(query(season)["MinPremiereDate"])
                XCTAssertTrue(season.value(forHTTPHeaderField: "Authorization")?.contains("Token=\"fixture\"") == true)
            }
        }
    }

    private func episode(_ season: Int, _ number: Int, _ date: String, location: String? = nil, series: String? = nil) -> MediaItem {
        MediaItem(id: "\(series ?? seriesID)-\(season)-\(number)", name: "Episode \(number)", type: "Episode",
                  indexNumber: number, parentIndexNumber: season, seriesID: series ?? seriesID,
                  seasonID: "season-\(season)", premiereDate: date, locationType: location)
    }

    private func query(_ request: URLRequest) -> [String: String] {
        let values = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
        return Dictionary(uniqueKeysWithValues: values.map { ($0.name, $0.value ?? "") })
    }
}
