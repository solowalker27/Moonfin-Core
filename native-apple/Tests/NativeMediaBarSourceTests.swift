import XCTest
@testable import MoonfinNative

final class NativeMediaBarSourceTests: XCTestCase {
    func testLegacyProfilesKeepExistingSourceAndExplicitChoiceBelongsToOneAccount() {
        let old = Data(#"{"profiles":{"viewer":"gallery","other":"bookshelf"}}"#.utf8)
        var preferences = NativeMediaBarPreferences(data: old)
        XCTAssertNil(preferences.sourceSettings(for: "viewer"))
        XCTAssertEqual(NativeMediaBarSourceSettings().source, .random)
        preferences.setSourceSettings(.init(source: .newReleases, content: .tvShows,
            libraryIDs: ["shows"], releaseDays: .sixty), for: "viewer")
        let reopened = NativeMediaBarPreferences(data: preferences.data)
        XCTAssertEqual(reopened.mode(for: "viewer"), .gallery)
        XCTAssertEqual(reopened.mode(for: "other"), .bookshelf)
        XCTAssertEqual(reopened.sourceSettings(for: "viewer"),
                       .init(source: .newReleases, content: .tvShows, libraryIDs: ["shows"], releaseDays: .sixty))
        XCTAssertNil(reopened.sourceSettings(for: "other"))
        XCTAssertNil(reopened.sourceSettings(for: "different-server-same-user"))
        XCTAssertEqual(NativeMediaBarSourceSettings.ReleaseDays.allCases.map(\.rawValue), [7, 14, 30, 60, 90])
    }

    func testUnknownFutureSourceValuesPreserveTheProfileAndOtherSettings() {
        let old = Data(#"{"profiles":{"viewer":"aya"},"sourcesByProfile":{"viewer":{"source":"futureSource","content":"movies","libraryIDs":["movies"],"releaseDays":999}}}"#.utf8)
        let preferences = NativeMediaBarPreferences(data: old)
        XCTAssertEqual(preferences.mode(for: "viewer"), .aya)
        XCTAssertEqual(preferences.sourceSettings(for: "viewer"),
                       .init(source: .random, content: .movies, libraryIDs: ["movies"], releaseDays: .thirty))
    }

    func testOnlyAuthorizedEligibleLibrariesCanBecomeSources() {
        let movies = library("movies", type: "Movies")
        let shows = library("shows", type: "tvshows")
        let mixed = library("mixed", type: nil)
        let fixtures = [movies, shows, mixed, library("music", type: "music"),
            library("folders", name: " Folders ", type: nil), library("recordings", name: "Recordings", type: "unknown")]
        XCTAssertEqual(NativeMediaBarSourceSettings.eligibleLibraries(in: fixtures).map(\.id), ["movies", "shows", "mixed"])
        let scoped = NativeMediaBarSourceSettings(source: .recentlyAdded, content: .both,
                                                  libraryIDs: ["foreign", "shows", "music"])
        XCTAssertEqual(scoped.libraries(in: fixtures), [shows])
        XCTAssertEqual(scoped.itemTypes(in: shows), ["Series"])
        let onlyMovies = NativeMediaBarSourceSettings(content: .movies, libraryIDs: ["foreign", "shows"])
        XCTAssertEqual(onlyMovies.libraries(in: fixtures), [movies, mixed])
        XCTAssertEqual(onlyMovies.itemTypes(in: mixed), ["Movie"])
    }

    func testEligibleTitlesRequireOwnBackdropAndMatchScopeAndWatchFilter() {
        let movie = title("movie", type: "Movie", backdrops: ["own"])
        let noBackdrop = title("poster-only", type: "Movie", backdrops: [])
        let series = title("series", type: "Series", backdrops: ["own"])
        let watched = MediaItem(id: "watched", name: "Watched", type: "Movie", backdropImageTags: ["own"],
                                userData: .init(played: true))
        let entries = [title("collection", type: "BoxSet", backdrops: ["own"]),
            title("episode", type: "Episode", backdrops: ["own"]), noBackdrop, movie, movie, series, watched]
        XCTAssertEqual(NativeMediaBarSourceSettings.eligibleTitles(in: entries, types: ["Movie", "Series"],
                                                                   hidesWatched: true), [movie, series])
        XCTAssertEqual(NativeMediaBarSourceSettings.eligibleTitles(in: entries, types: ["Series"],
                                                                   hidesWatched: false), [series])
    }

    func testOnlyRecentlyAiredPresentEpisodesResolveToUniqueSeriesInAirDateOrder() {
        let now = Date(timeIntervalSince1970: 1_798_070_400)
        func episode(_ id: String, series: String, daysAgo: Int, location: String? = nil) -> MediaItem {
            MediaItem(id: id, name: id, type: "Episode", seriesID: series,
                      premiereDate: now.addingTimeInterval(-86_400 * Double(daysAgo)).ISO8601Format(), locationType: location)
        }
        let episodes = [episode("old", series: "old", daysAgo: 31),
            episode("duplicate", series: "recent", daysAgo: 10),
            episode("future", series: "future", daysAgo: -2),
            episode("virtual", series: "virtual", daysAgo: 1, location: "Virtual"),
            episode("recent", series: "recent", daysAgo: 1),
            episode("second", series: "second", daysAgo: 3),
            episode("bound", series: "bound", daysAgo: 30)]
        XCTAssertNotNil(NativeMediaBarSourceSettings.date("2026-12-01"))
        XCTAssertNotNil(NativeMediaBarSourceSettings.date("2026-12-01T00:00:00.123Z"))
        XCTAssertEqual(NativeMediaBarSourceSettings.recentSeriesIDs(in: episodes, now: now, days: .thirty),
                       ["recent", "second", "bound"])
    }

    func testJellyfinAndEmbyRequestSelectedLibraryUsingAuthorizedDatedAndRandomRoutes() throws {
        let now = Date(timeIntervalSince1970: 1_798_070_400)
        for kind in [ServerKind.jellyfin, .emby] {
            let server = MediaServer(session: session(kind))
            let added = try server.request(for: .mediaBar(.titles(parent: .library("permitted"), types: ["Movie"],
                source: .recentlyAdded, now: now, hidesWatched: false)))
            XCTAssertEqual(added.url?.path, "/Users/viewer/Items/Latest")
            XCTAssertTrue(added.value(forHTTPHeaderField: "Authorization")?.contains("Token=\"fixture\"") == true)
            XCTAssertEqual(query(added)["ParentId"], "permitted")
            XCTAssertEqual(query(added)["IncludeItemTypes"], "Movie")
            let released = try server.request(for: .mediaBar(.titles(parent: .library("permitted"), types: ["Movie", "Series"],
                source: .recentlyReleased, now: now, hidesWatched: true)))
            XCTAssertEqual(released.url?.path, "/Users/viewer/Items")
            XCTAssertEqual(query(released)["MaxPremiereDate"], now.ISO8601Format())
            XCTAssertEqual(query(released)["SortBy"], "PremiereDate")
            XCTAssertEqual(query(released)["Recursive"], "true")
            XCTAssertEqual(query(released)["Filters"], "IsUnplayed")
            let random = try server.request(for: .mediaBar(.titles(parent: .library("permitted"), types: ["Series"],
                source: .random, now: now, hidesWatched: true)))
            XCTAssertEqual(query(random)["SortBy"], "Random")
            XCTAssertNil(query(random)["Filters"])
            XCTAssertEqual(query(random)["EnableImageTypes"], "Primary,Backdrop,Logo,Banner")
        }
    }

    func testPlexEpisodeQueryKeepsAuthorizedSectionAndSeriesHydrationUsesExactIDs() throws {
        let now = Date(timeIntervalSince1970: 1_798_070_400)
        let server = MediaServer(session: session(.plex))
        let episodes = try server.request(for: .mediaBar(.episodes(parent: .library("plex-section:12"), since: now)))
        XCTAssertEqual(episodes.url?.path, "/library/sections/12/all")
        XCTAssertEqual(episodes.value(forHTTPHeaderField: "X-Plex-Token"), "fixture")
        XCTAssertEqual(query(episodes)["type"], "4")
        XCTAssertEqual(query(episodes)["sort"], "originallyAvailableAt:desc")
        let series = try server.request(for: .mediaBar(.series(ids: ["12", "45"])))
        XCTAssertEqual(series.url?.path, "/library/metadata/12,45")
        XCTAssertThrowsError(try server.request(for: .mediaBar(.series(ids: ["12", "45/children"]))))
        XCTAssertThrowsError(try server.request(for: .mediaBar(.episodes(parent: .library("foreign"), since: now))))
    }

    private func library(_ id: String, name: String? = nil, type: String?) -> MediaItem {
        MediaItem(id: id, name: name ?? id, type: "CollectionFolder", collectionType: type)
    }

    private func title(_ id: String, type: String, backdrops: [String]) -> MediaItem {
        MediaItem(id: id, name: id, type: type, backdropImageTags: backdrops)
    }

    private func session(_ kind: ServerKind) -> ServerSession {
        ServerSession(baseURL: URL(string: "https://fixture.invalid")!, serverName: "Fixture", kind: kind,
                      userID: "viewer", userName: "Viewer", token: "fixture", deviceID: "test")
    }

    private func query(_ request: URLRequest) -> [String: String] {
        let items = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
        return Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
    }
}
