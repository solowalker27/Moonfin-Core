import Foundation
import XCTest
@testable import MoonfinNative

final class SeerrManagedShelvesTests: XCTestCase {
    // Translated from test/data/services/seerr_discover_sliders_test.dart.
    func testDiscoverSettingsKeepSupportedShelvesInServerOrderAndSkipMalformedEntries() throws {
        let json = """
        [
          {"id":14,"type":13,"order":3,"enabled":true,"title":" Christmas ","data":207317},
          false,
          {"id":1,"type":4,"isBuiltIn":true,"title":null,"data":null},
          {"id":20,"type":20,"enabled":false,"title":"Disabled","data":"US,8"},
          {"id":21,"type":21,"title":"Missing providers","data":"GB,"},
          {"id":2,"type":16,"title":" Series ","data":" 16 "},
          {"type":13,"title":"Missing ID","data":"1"},
          {"id":45,"type":13,"data":"1"},
          {"id":22,"type":22,"title":"Unknown","data":"1"}
        ]
        """
        let shelves = try decode(SeerrManagedShelves.self, json: json, wrapped: true).shelves
        XCTAssertEqual(shelves.map(\.id), [14, 2])
        XCTAssertEqual(shelves.map(\.title), ["Christmas", "Series"])
        XCTAssertEqual(shelves.map(\.data), ["207317", "16"])
        let settings = try client().request(.managedShelves)
        XCTAssertEqual(settings.url?.path, "/proxy/Moonfin/Seerr/Api/settings/discover")
        XCTAssertTrue(settings.value(forHTTPHeaderField: "Authorization")?.contains("fixture-token") == true)
    }

    func testKeywordGenreAndStreamingShelvesUseTheMatchingMovieOrTVRoutes() throws {
        try assertRoute(13, "1,2", "/discover/movies", ["keywords": "1,2"])
        try assertRoute(14, "28", "/discover/movies", ["genre": "28"])
        try assertRoute(15, "3", "/discover/tv", ["keywords": "3"])
        try assertRoute(16, "16", "/discover/tv", ["genre": "16"])
        try assertRoute(20, "US,8|337", "/discover/movies", ["watchRegion": "US", "watchProviders": "8|337"])
        try assertRoute(21, "GB,8", "/discover/tv", ["watchRegion": "GB", "watchProviders": "8"])
    }

    func testStudioNetworkAndFreeTextShelvesPreserveTheirRouteAndPagination() throws {
        try assertRoute(18, "420", "/discover/movies/studio/420", [:])
        try assertRoute(19, "213", "/discover/tv/network/213", [:])
        let term = "Ocean's + Space"
        let route = try assertRoute(17, term, "/search", ["query": term])
        XCTAssertTrue(route.url?.absoluteString.contains("Ocean%27s%20%2B%20Space") == true)
    }

    func testHomeShelfIdentityIncludesSliderTypeAndOptInIsProfileScoped() throws {
        let movie = try shelf(type: 13, data: "1", id: 42)
        let replacement = try shelf(type: 17, data: "Sky", id: 42)
        XCTAssertNotEqual(movie.homeRowID, replacement.homeRowID)

        var layout = HomeLayout()
        XCTAssertFalse(layout.isEnabled(row: movie.homeRowID, accountID: "viewer"))
        layout.setEnabled(true, row: movie.homeRowID, accountID: "viewer")
        let restored = HomeLayout(data: layout.data)
        XCTAssertTrue(restored.isEnabled(row: movie.homeRowID, accountID: "viewer"))
        XCTAssertFalse(restored.isEnabled(row: replacement.homeRowID, accountID: "viewer"))
        XCTAssertFalse(restored.isEnabled(row: movie.homeRowID, accountID: "different-viewer"))
    }

    func testResultsExcludeOtherMediaAndBlocklistedTitlesWithoutMergingMoviesAndTV() throws {
        let page = try decode(SeerrPage.self, json: """
        {"results":[{"id":8,"title":"Movie"},{"id":8,"name":"Series"},
          {"id":9,"mediaType":"person","name":"A Person"},{"id":10,"title":"Blocked","mediaInfo":{"status":6}},
          {"id":8,"title":"Movie duplicate"}]}
        """)
        XCTAssertEqual(SeerrManagedShelf.displayTitles(page.media).map(\.id), ["movie:8", "tv:8"])
    }

    func testInlinePreviewFiltersAvailableAdultAndBlockedBeforeItsLimitAndDeduplicates() throws {
        let page = try decode(SeerrPage.self, json: """
            {"results":[
              {"id":8,"title":"Unrequested Movie"},
              {"id":8,"title":"Duplicate Unrequested Movie"},
              {"id":8,"name":"Unrequested Series"},
              {"id":9,"mediaType":"person","name":"A Person"},
              {"id":10,"title":"Blocked","mediaInfo":{"status":6}},
              {"id":11,"title":"Partial","mediaInfo":{"status":4}},
              {"id":12,"name":"Available","mediaInfo":{"status":5}},
              {"id":13,"title":"Adult Movie","adult":true}
            ]}
            """)
        XCTAssertEqual(SeerrManagedShelf.inlinePreview(page, policy: .init(hidesAdultContent: true)).map(\.id),
                       ["movie:8", "tv:8"])
        XCTAssertEqual(SeerrManagedShelf.inlinePreview(page, policy: .init(hidesAdultContent: false)).map(\.id),
                       ["movie:8", "tv:8", "movie:13"])
        XCTAssertEqual(SeerrManagedShelf.displayTitles(page.media).map(\.id),
                       ["movie:8", "tv:8", "movie:11", "tv:12", "movie:13"])
        let titles = (1...30).map { "{\"id\":\($0),\"title\":\"Fixture Movie \($0)\"}" }
        let longPage = try decode(SeerrPage.self, json: "{\"results\":[\(titles.joined(separator: ","))]}")
        XCTAssertEqual(SeerrManagedShelf.inlinePreview(longPage, policy: .init(hidesAdultContent: true)).map(\.tmdbID),
                       Array(1...10))
    }

    // Flutter's SeerrDiscoverViewModel applies the same availability policy to each slider page.
    func testDiscoverShelfContinuationAdvancesPastAvailableTitlesBeforeDeduplication() throws {
        let first = try decode(SeerrPage.self, json: """
            {"page":1,"totalPages":3,"results":[
              {"id":8,"title":"Requestable Film"},
              {"id":9,"title":"Already Available Film","mediaInfo":{"status":5}}
            ]}
            """)
        let second = try decode(SeerrPage.self, json: """
            {"page":2,"totalPages":3,"results":[
              {"id":10,"title":"Partially Available Film","mediaInfo":{"status":4}}
            ]}
            """)
        let third = try decode(SeerrPage.self, json: """
            {"page":3,"totalPages":3,"results":[
              {"id":8,"name":"Same Number Series"},
              {"id":10,"title":"Later Requestable Film","mediaInfo":{"status":2}}
            ]}
            """)
        var discover = SeerrPagedTitleResults()
        discover.append(first, requestedPage: 1, excludesAvailable: true)
        XCTAssertEqual(discover.items.map(\.id), ["movie:8"])
        discover.append(second, requestedPage: 2, excludesAvailable: true)
        XCTAssertEqual(discover.items.map(\.id), ["movie:8"])
        XCTAssertEqual(discover.nextPage, 3)
        discover.append(third, requestedPage: 3, excludesAvailable: true)
        XCTAssertEqual(discover.items.map(\.id), ["movie:8", "tv:8", "movie:10"])
        XCTAssertEqual(discover.items.last?.name, "Later Requestable Film")
        XCTAssertNil(discover.nextPage)

        var directory = SeerrPagedTitleResults()
        directory.append(first, requestedPage: 1)
        directory.append(second, requestedPage: 2)
        XCTAssertEqual(directory.items.map(\.id), ["movie:8", "movie:9", "movie:10"])
    }

    func testManagedReadsKeepTheExactAuthorizedPlexCompanionAndToken() throws {
        let session = ServerSession(baseURL: URL(string: "https://server.example.test/media")!, serverName: "Fixture",
                                    kind: .plex, userID: "viewer", userName: "Fixture",
                                    token: "profile-token", deviceID: "phone",
                                    plexHome: PlexHomeCredential(cloudToken: "cloud-token", serverIdentifier: "fixture"))
        let oldEndpoint = try PlexMoonbaseEndpoint("https://old.example.test/old")
        let newEndpoint = try PlexMoonbaseEndpoint("https://new.example.test/new")
        let old = SeerrClient(server: MediaServer(session: session), companion: oldEndpoint)
        let current = SeerrClient(server: MediaServer(session: session), companion: newEndpoint)
        let oldRequest = try old.request(.managedShelves)
        let settings = try current.request(.managedShelves)
        let slider = try current.request(.managedShelf(shelf(type: 13, data: "91"), page: 2))
        XCTAssertNotEqual(old.accountScope, current.accountScope)
        XCTAssertEqual(oldRequest.url?.host, "old.example.test")
        XCTAssertEqual(settings.url?.absoluteString, "https://new.example.test/new/Moonfin/Seerr/Api/settings/discover")
        XCTAssertEqual(slider.url?.absoluteString, "https://new.example.test/new/Moonfin/Seerr/Api/discover/movies?keywords=91&page=2")
        for request in [settings, slider] {
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Plex-Token"), "profile-token")
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
        }
        XCTAssertThrowsError(try SeerrClient(server: MediaServer(session: session), companion: nil).request(.managedShelves))
    }


    @discardableResult
    private func assertRoute(_ type: Int, _ data: String, _ path: String, _ expected: [String: String]) throws -> URLRequest {
        let request = try client().request(.managedShelf(shelf(type: type, data: data), page: 3))
        XCTAssertEqual(request.url?.path, "/proxy/Moonfin/Seerr/Api" + path)
        let components = try XCTUnwrap(request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) })
        let query = Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        XCTAssertEqual(query, expected.merging(["page": "3"]) { lhs, _ in lhs })
        return request
    }

    private func shelf(type: Int, data: String, id: Int = 7) throws -> SeerrManagedShelf {
        let fixture = try JSONSerialization.data(withJSONObject: [
            "type": type, "data": data, "id": id, "title": "Fixture Shelf"
        ])
        return try client().decode(SeerrManagedShelf.self, data: fixture)
    }

    private func decode<T: Decodable>(_ type: T.Type, json: String, wrapped: Bool = false) throws -> T {
        let raw = Data(json.utf8)
        let data = wrapped ? try JSONSerialization.data(withJSONObject: ["FileContents": raw.base64EncodedString()]) : raw
        return try client().decode(type, data: data)
    }

    private func client() -> SeerrClient {
        SeerrClient(server: MediaServer(session: ServerSession(
            baseURL: URL(string: "https://example.test/proxy")!, serverName: "Test", kind: .jellyfin,
            userID: "viewer", userName: "Viewer", token: "fixture-token", deviceID: "phone"
        )))
    }
}
