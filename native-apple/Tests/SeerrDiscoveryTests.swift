import Foundation
import XCTest
@testable import MoonfinNative

final class SeerrDiscoveryTests: XCTestCase {
    // Flutter's seerr_http_client.dart sends the TMDb ID and media type through the Moonbase proxy.
    func testWatchlistRoutesUseAuthenticatedProxyAndDistinguishMoviesFromSeries() throws {
        let client = client()
        let page = try client.request(.watchlist(page: 3))
        XCTAssertEqual(page.url?.path, "/proxy/Moonfin/Seerr/Api/discover/watchlist")
        XCTAssertEqual(query(page)["page"], "3")
        XCTAssertTrue(page.value(forHTTPHeaderField: "Authorization")?.contains("fixture-token") == true)
        XCTAssertNil(query(page)["api_key"])

        let add = try client.request(.addWatchlist(kind: .tv, id: 42, title: "Harbor"))
        XCTAssertEqual(add.url?.path, "/proxy/Moonfin/Seerr/Api/watchlist")
        XCTAssertEqual(add.httpMethod, "POST")
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(add.httpBody)) as? [String: Any])
        XCTAssertEqual(body["tmdbId"] as? Int, 42)
        XCTAssertEqual(body["mediaType"] as? String, "tv")
        XCTAssertEqual(body["title"] as? String, "Harbor")

        let remove = try client.request(.removeWatchlist(kind: .movie, id: 42))
        XCTAssertEqual(remove.url?.path, "/proxy/Moonfin/Seerr/Api/watchlist/42")
        XCTAssertEqual(remove.httpMethod, "DELETE")
        XCTAssertEqual(query(remove)["mediaType"], "movie")
        XCTAssertNil(remove.httpBody)
        XCTAssertThrowsError(try client.request(.removeWatchlist(kind: .movie, id: 0)))
    }

    // Flutter normalizes watchlist row IDs and the nested media shape before presenting requests.
    func testWatchlistNormalizesDatabaseIdentityAndMediaInsideAProxyEnvelope() throws {
        let raw = Data(#"{"page":2,"totalPages":4,"results":[{"id":7,"tmdbId":42,"mediaType":"movie","title":"Harbor","media":{"id":82,"status":5}},{"id":8,"tmdbId":42,"mediaType":"tv","title":"Elsewhere"},{"id":9,"tmdbId":null,"mediaType":"tv"},{"id":12,"tmdbId":0,"mediaType":"person"}]}"#.utf8)
        let wrapped = try JSONSerialization.data(withJSONObject: ["FileContents": raw.base64EncodedString()])
        let page = try client().decode(SeerrWatchlistPage.self, data: wrapped)
        XCTAssertEqual(page.totalPages, 4)
        XCTAssertEqual(page.items.map(\.id), ["movie:42", "tv:42"])
        XCTAssertEqual(page.items.first?.issueMediaID, 82)
        XCTAssertEqual(page.items.first?.onUserWatchlist, true)
        XCTAssertEqual(page.items.last?.name, "Elsewhere")
    }

    func testPlexWatchlistRowsRetainTheTypedTMDbID() throws {
        let raw = Data(#"{"results":[{"id":90,"mediaType":"movie","title":"Fixture"}]}"#.utf8)
        XCTAssertEqual(try client().decode(SeerrWatchlistPage.self, data: raw).items.map(\.id), ["movie:90"])
    }

    func testMovieAndSeriesDetailDecodeMembershipIndependentlyOfAvailability() throws {
        let movie = Data(#"{"id":12,"title":"Fixture","onUserWatchlist":true,"mediaInfo":{"status":1}}"#.utf8)
        let series = Data(#"{"id":13,"name":"Another","onUserWatchlist":false,"mediaInfo":{"status":5}}"#.utf8)
        let saved = try client().decode(SeerrTitle.self, data: movie)
        let available = try client().decode(SeerrTitle.self, data: series)
        XCTAssertEqual(saved.onUserWatchlist, true)
        XCTAssertEqual(available.onUserWatchlist, false)
        XCTAssertTrue(saved.canRequest)
        XCTAssertFalse(available.canRequest)
    }

    // SeerrBrowseViewModel maps its shared sort options to media-specific filter fields.
    func testBrowseEncodesGenreRatingRuntimeAndProperDateFields() throws {
        var options = SeerrBrowseOptions()
        options.sort = .releaseDate
        options.genreIDs = [18, 12]
        options.releaseWindow = .nineties
        options.runtime = .oneToTwoHours
        options.minimumRating = 7
        options.minimumVotes = 250
        options.tvStatuses = [.ended, .returning]
        options.language = "fr"

        let movies = try client().request(.browse(kind: .movie, options: options, page: 2))
        XCTAssertEqual(movies.url?.path, "/proxy/Moonfin/Seerr/Api/discover/movies")
        XCTAssertEqual(query(movies), [
            "page": "2", "sortBy": "primary_release_date.desc", "genre": "12,18",
            "primaryReleaseDateGte": "1990-01-01", "primaryReleaseDateLte": "1999-12-31",
            "withRuntimeGte": "60", "withRuntimeLte": "120", "voteAverageGte": "7",
            "voteCountGte": "250", "language": "fr"
        ])
        let series = try client().request(.browse(kind: .tv, options: options, page: 0))
        XCTAssertEqual(series.url?.path, "/proxy/Moonfin/Seerr/Api/discover/tv")
        XCTAssertEqual(query(series)["sortBy"], "first_air_date.desc")
        XCTAssertEqual(query(series)["firstAirDateLte"], "1999-12-31")
        XCTAssertEqual(query(series)["status"], "0|3")
        XCTAssertEqual(query(series)["page"], "1")
        XCTAssertNil(query(series)["primaryReleaseDateGte"])
    }

    func testUpcomingAndFilterDefinitionsUseTheirOwnProviderRoutes() throws {
        XCTAssertEqual(try client().request(.upcoming(kind: .movie, page: 1)).url?.path,
                       "/proxy/Moonfin/Seerr/Api/discover/movies/upcoming")
        XCTAssertEqual(try client().request(.upcoming(kind: .tv, page: 1)).url?.path,
                       "/proxy/Moonfin/Seerr/Api/discover/tv/upcoming")
        XCTAssertEqual(try client().request(.discoveryGenres(kind: .movie)).url?.path,
                       "/proxy/Moonfin/Seerr/Api/genres/movie")
        XCTAssertEqual(try client().request(.discoveryGenres(kind: .tv)).url?.path,
                       "/proxy/Moonfin/Seerr/Api/genres/tv")
        XCTAssertEqual(try client().request(.discoveryLanguages).url?.path,
                       "/proxy/Moonfin/Seerr/Api/languages")
    }

    @MainActor
    func testFailedWatchlistUpdateRollsBackAndOtherMediaKeepsItsState() async throws {
        let client = client()
        let movie = try client.decode(SeerrTitle.self, data: Data(#"{"id":42,"title":"Movie"}"#.utf8))
        let series = try client.decode(SeerrTitle.self, data: Data(#"{"id":42,"name":"Series","onUserWatchlist":true}"#.utf8))
        let state = SeerrWatchlistState()
        try await state.set(true, for: movie) { _ in }
        XCTAssertTrue(state.contains(movie, fallback: false))
        do {
            try await state.set(false, for: movie) { _ in throw URLError(.timedOut) }
            XCTFail("Expected the proxy error")
        } catch {
            XCTAssertEqual((error as? URLError)?.code, .timedOut)
        }
        XCTAssertTrue(state.contains(movie, fallback: false))
        XCTAssertTrue(state.contains(series, fallback: true))
        XCTAssertFalse(state.isChanging(movie))
        XCTAssertEqual(state.revision, 1)
    }

    private func client() -> SeerrClient {
        SeerrClient(server: MediaServer(session: ServerSession(
            baseURL: URL(string: "https://example.test/proxy")!, serverName: "Test", kind: .jellyfin,
            userID: "viewer", userName: "Viewer", token: "fixture-token", deviceID: "phone"
        )))
    }

    private func query(_ request: URLRequest) -> [String: String] {
        let values = request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems } ?? []
        return Dictionary(uniqueKeysWithValues: values.map { ($0.name, $0.value ?? "") })
    }
}
