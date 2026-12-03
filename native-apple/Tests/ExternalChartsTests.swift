import Foundation
import XCTest
@testable import MoonfinNative

final class ExternalChartsTests: XCTestCase {
    private let regular = KidsModePolicy(enabled: false)
    private let kids = KidsModePolicy(enabled: true)

    func testMoonbaseFlagsAndPersonalKeysGateEachChartFamily() throws {
        let legacy = try decodeAvailability(#"{"Installed":true,"settingsSyncEnabled":true,"tmdbAvailable":true}"#)
        XCTAssertTrue(try chart("tmdb_popular_movies").isAvailable(legacy, kidsMode: regular))
        XCTAssertFalse(try chart("tmdb_netflix").isAvailable(legacy, kidsMode: regular))
        XCTAssertFalse(try chart("mdblist_most_watched_week_movies").isAvailable(legacy, kidsMode: regular))
        XCTAssertFalse(try chart("tmdb_popular_movies").isAvailable(legacy, kidsMode: kids))

        let recent = try decodeAvailability(#"{"installed":true,"discoverChartsSupported":true,"tmdbAvailable":true}"#)
        let profile = try JSONDecoder().decode(ExternalChartProfileKeys.self,
                                               from: Data(#"{"mdblistApiKey":"fixture-personal-key","tmdbApiKey":" "}"#.utf8))
        let resolved = recent.addingPersonalKeys(profile)
        XCTAssertTrue(try chart("tmdb_netflix").isAvailable(resolved, kidsMode: regular))
        XCTAssertTrue(try chart("mdblist_most_watched_week_movies").isAvailable(resolved, kidsMode: regular))
        XCTAssertTrue(try chart("justwatch_top_shows").isAvailable(resolved, kidsMode: regular))
        for blocked in [
            #"{"installed":false,"tmdbAvailable":true}"#,
            #"{"installed":true,"settingsSyncEnabled":false,"tmdbAvailable":true}"#
        ] {
            XCTAssertFalse(try chart("tmdb_popular_movies").isAvailable(decodeAvailability(blocked), kidsMode: regular))
        }
    }

    func testAuthenticatedRequestsMatchFlutterAndPlexUsesTheCompanionWithoutServerPaging() throws {
        let jellyfin = ExternalChartsClient(server: MediaServer(session: session(.jellyfin)))
        let popular = try jellyfin.request(chart: chart("tmdb_popular_movies"), region: "CA", language: "fr-CA")
        XCTAssertEqual(popular.url?.path, "/root/Moonfin/CustomRows/Items")
        XCTAssertTrue(popular.value(forHTTPHeaderField: "Authorization")?.contains("Token=\"fixture-jellyfin\"") == true)
        XCTAssertEqual(try query(popular), ["source": "tmdb_chart", "type": "movie/popular", "params": "{}", "language": "fr-CA"])

        let emby = ExternalChartsClient(server: MediaServer(session: session(.emby)))
        let official = try emby.request(chart: chart("mdblist_most_watched_week_shows"), region: "CA", language: "en-US", refresh: true)
        XCTAssertEqual(official.url?.path, "/root/emby/Moonfin/CustomRows/Items")
        XCTAssertTrue(official.value(forHTTPHeaderField: "Authorization")?.hasPrefix("MediaBrowser ") == true)
        let officialQuery = try query(official)
        XCTAssertEqual(officialQuery["source"], "mdblist")
        XCTAssertEqual(officialQuery["type"], "list")
        XCTAssertEqual(officialQuery["refresh"], "true")
        let params = try XCTUnwrap(officialQuery["params"])
        XCTAssertEqual(try JSONDecoder().decode([String: String].self, from: Data(params.utf8)),
                       ["username": "official", "listname": "most-watched-week", "mediatype": "show"])

        let companion = try PlexMoonbaseEndpoint("https://moonbase.example.test")
        let plex = ExternalChartsClient(server: MediaServer(session: session(.plex)), companion: companion)
        let justWatch = try plex.request(chart: chart("justwatch_top_movies"), region: "gb", language: "en-GB")
        XCTAssertEqual(justWatch.url?.host, "moonbase.example.test")
        XCTAssertEqual(justWatch.value(forHTTPHeaderField: "X-Plex-Token"), "fixture-plex")
        XCTAssertNil(justWatch.value(forHTTPHeaderField: "Authorization"))
        let plexQuery = try query(justWatch)
        XCTAssertEqual(plexQuery["source"], "justwatch")
        XCTAssertEqual(plexQuery["type"], "movie")
        XCTAssertEqual(plexQuery["includeLocalItemIds"], "true")
        XCTAssertEqual(plexQuery["params"], #"{"region":"GB"}"#)
        XCTAssertNil(plexQuery["page"])
        XCTAssertThrowsError(try ExternalChartsClient(server: MediaServer(session: session(.plex)))
            .request(chart: chart("justwatch_top_movies"), region: nil, language: nil))
    }

    func testSnapshotKeepsServerOrderAndMovieSeriesIdentityAcrossLocalPages() throws {
        let payload = Data("""
            {"Success":true,"Items":[
             {"Name":"Series 7","Type":"Series","ProviderIds":{"TMDB":7},"localItemId":"91","OfficialRating":"TV-PG"},
             {"name":"Movie 7","type":"Movie","providerIds":{"Tmdb":"7"},"posterUrl":"https://images.example.test/movie.png"},
             {"name":"Duplicate Movie","type":"Movie","providerIds":{"tmdb":"7"}},
             {"name":"Person","type":"Person","providerIds":{"tmdb":"16"}},
             {"name":"No Provider","type":"Series"},
             {"name":"IMDb Only","type":"Movie","providerIds":{"IMDB":"tt1234567"},"posterUrl":"file:///tmp/photo.png"}]}
            """.utf8)
        let titles = try ExternalChartsClient.decode(payload)
        XCTAssertEqual(titles.map(\.title), ["Series 7", "Movie 7", "IMDb Only"])
        XCTAssertEqual(titles.map(\.kind), [.tv, .movie, .movie])
        XCTAssertEqual(titles[0].localItemID, "91")
        XCTAssertEqual(titles[0].rating, "TV-PG")
        XCTAssertNil(titles[2].posterURL)
        var page = ExternalChartPage(entries: titles, pageSize: 2)
        XCTAssertEqual(page.visible.map(\.title), ["Series 7", "Movie 7"])
        XCTAssertTrue(page.canLoadMore)
        page.loadMore()
        XCTAssertEqual(page.visible.map(\.title), ["Series 7", "Movie 7", "IMDb Only"])
        XCTAssertFalse(page.canLoadMore)
        XCTAssertThrowsError(try ExternalChartsClient.decode(Data(#"{"success":false,"error":"Missing key"}"#.utf8)))
    }

    func testHomeChartOptInAndOrderStayOnTheSignedInProfile() throws {
        let movies = try chart("tmdb_popular_movies").homeRowID
        let shows = try chart("mdblist_most_watched_week_shows").homeRowID
        let profiles = ["jellyfin|one|viewer", "jellyfin|one|other", "plex|two|viewer"]
        var layout = HomeLayout()
        XCTAssertFalse(layout.isEnabled(row: movies, accountID: profiles[0]))
        layout.setEnabled(true, row: movies, accountID: profiles[0])
        layout.setEnabled(true, row: shows, accountID: profiles[0])
        layout.move(row: shows, aheadOf: movies, defaults: [movies, shows], accountID: profiles[0])
        let restored = HomeLayout(data: layout.data)
        XCTAssertEqual(restored.enabledRows(defaults: [movies, shows], accountID: profiles[0]), [shows, movies])
        XCTAssertTrue(restored.enabledRows(defaults: [movies, shows], accountID: profiles[1]).isEmpty)
        XCTAssertTrue(restored.enabledRows(defaults: [movies, shows], accountID: profiles[2]).isEmpty)
    }

    private func chart(_ id: String) throws -> ExternalChart {
        try XCTUnwrap(ExternalChart.catalog.first { $0.id == id })
    }

    private func decodeAvailability(_ json: String) throws -> ExternalChartsAvailability {
        try JSONDecoder().decode(ExternalChartsAvailability.self, from: Data(json.utf8))
    }

    private func session(_ kind: ServerKind) -> ServerSession {
        ServerSession(baseURL: URL(string: kind == .emby ? "https://media.example.test/root/emby" : "https://media.example.test/root")!, serverName: "Fixture", kind: kind,
                      userID: "viewer", userName: "Viewer", token: "fixture-\(kind.rawValue)", deviceID: "phone",
                      plexHome: kind == .plex ? PlexHomeCredential(cloudToken: "fixture-cloud", serverIdentifier: "server") : nil)
    }

    private func query(_ request: URLRequest) throws -> [String: String] {
        let url = try XCTUnwrap(request.url)
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        return Dictionary(uniqueKeysWithValues: items.compactMap { pair in pair.value.map { (pair.name, $0) } })
    }
}
