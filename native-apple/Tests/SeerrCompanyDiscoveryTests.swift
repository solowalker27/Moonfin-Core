import Foundation
import XCTest
@testable import MoonfinNative

final class SeerrCompanyDiscoveryTests: XCTestCase {
    // Flutter SeerrDiscoverViewModel.popularStudios / popularNetworks.
    func testStudioAndNetworkDirectoriesKeepFluttersProviderIdentitiesAndRanking() {
        let studios = SeerrCompanyKind.studio.companies
        let networks = SeerrCompanyKind.network.companies
        XCTAssertEqual(studios.map(\.providerID), [2, 127928, 34, 174, 33, 4, 3, 521, 420, 9993, 41077])
        XCTAssertEqual(networks.map(\.providerID),
                       [213, 2739, 1024, 2552, 453, 49, 4353, 2, 19, 359, 174, 67, 318, 71, 6, 16, 4330, 4, 56, 80, 13, 3353])
        XCTAssertEqual(studios.first?.name, "Disney")
        XCTAssertEqual(networks.first?.name, "Netflix")
        XCTAssertEqual(networks.first?.logoURL?.host, "image.tmdb.org")
        XCTAssertNotEqual(studios.first?.id, networks.first { $0.providerID == 2 }?.id)
    }

    func testUsesAuthenticatedPagedStudioAndNetworkRoutes() throws {
        let studio = try client.request(.companyBrowse(kind: .studio, providerID: 41077, page: 2))
        let network = try client.request(.companyBrowse(kind: .network, providerID: 213, page: 3))
        XCTAssertEqual(studio.url?.path, "/moonbox/Moonfin/Seerr/Api/discover/movies/studio/41077")
        XCTAssertEqual(studio.url?.query, "page=2")
        XCTAssertEqual(network.url?.path, "/moonbox/Moonfin/Seerr/Api/discover/tv/network/213")
        XCTAssertEqual(network.url?.query, "page=3")
        XCTAssertTrue(network.value(forHTTPHeaderField: "Authorization")?.contains("server-token") == true)
        XCTAssertEqual(network.httpMethod, "GET")
        XCTAssertThrowsError(try client.request(.companyBrowse(kind: .studio, providerID: 0, page: 1)))
        XCTAssertEqual(try client.request(.companyBrowse(kind: .network, providerID: 213, page: 0)).url?.query, "page=1")
    }

    func testPagedResultsPreserveMatchingOrderAndSkipDuplicatesAndBlocklistedTitles() throws {
        let first = try page("""
            {"page":1,"totalPages":2,"studio":{"id":41077,"name":"A24"},"results":[
             {"id":6,"mediaType":"movie","title":"First"},
             {"id":12,"mediaType":"tv","name":"Wrong kind"},
             {"id":24,"mediaType":"movie","title":"Blocked","mediaInfo":{"status":6}}]}
            """)
        let second = try page("""
            {"page":2,"totalPages":2,"results":[
             {"id":6,"mediaType":"movie","title":"Duplicate"},{"id":8,"mediaType":"movie","title":"Second"}]}
            """)
        var results = SeerrPagedTitleResults()
        results.append(first, requestedPage: 1, kind: .movie)
        XCTAssertEqual(results.items.map(\.tmdbID), [6])
        XCTAssertEqual(results.nextPage, 2)
        results.append(second, requestedPage: 2, kind: .movie)
        XCTAssertEqual(results.items.map(\.tmdbID), [6, 8])
        XCTAssertNil(results.nextPage)
    }

    private var client: SeerrClient {
        SeerrClient(server: MediaServer(session: ServerSession(baseURL: URL(string: "https://example.test/moonbox")!,
                                                              serverName: "Test", kind: .jellyfin, userID: "viewer",
                                                              userName: "Viewer", token: "server-token", deviceID: "phone")))
    }

    private func page(_ json: String) throws -> SeerrPage {
        try JSONDecoder().decode(SeerrPage.self, from: Data(json.utf8))
    }
}
