import Foundation
import XCTest
@testable import MoonfinNative

final class SeerrRecentDiscoveryTests: XCTestCase {
    // Flutter SeerrDiscoverViewModel gates the Recently Added media endpoint on RECENT_VIEW.
    func testRecentlyAddedRequiresEntitlementAndUsesMediaAddedOrder() throws {
        let requester = try user(id: 31, permissions: 32)
        let reader = try user(id: 31, permissions: 67_108_864)
        let administrator = try user(id: 31, permissions: 2)
        XCTAssertFalse(requester.canViewRecentlyAdded)
        XCTAssertTrue(reader.canViewRecentlyAdded)
        XCTAssertTrue(administrator.canViewRecentlyAdded)
        XCTAssertThrowsError(try client.request(.recentDiscovery(.recentlyAdded, user: requester)))
        let request = try client.request(.recentDiscovery(.recentlyAdded, user: reader))
        XCTAssertEqual(request.url?.path, "/moonbox/Moonfin/Seerr/Api/media")
        XCTAssertEqual(query(request), ["filter": "allavailable", "sort": "mediaAdded", "take": "15"])
        XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.contains("server-token") == true)
    }

    func testRecentRequestsFollowTheAuthenticatedUsersRequestVisibility() throws {
        let requester = try user(id: 31, permissions: 32)
        let reader = try user(id: 32, permissions: 16_384)
        let manager = try user(id: 33, permissions: 16)
        let owned = try client.request(.recentDiscovery(.recentRequests, user: requester))
        XCTAssertEqual(owned.url?.path, "/moonbox/Moonfin/Seerr/Api/request")
        XCTAssertEqual(query(owned), ["skip": "0", "take": "15", "requestedBy": "31"])
        for user in [reader, manager] {
            let unscoped = try client.request(.recentDiscovery(.recentRequests, user: user))
            XCTAssertEqual(query(unscoped), ["skip": "0", "take": "15"])
        }
        let invalid = try user(id: 0, permissions: 32)
        XCTAssertThrowsError(try client.request(.recentDiscovery(.recentRequests, user: invalid)))
    }

    func testMediaRowsUseTMDbIdentityWithoutPretendingToBeWatchlistRecords() throws {
        let page = try decode(SeerrRecentMediaPage.self, """
            {"results":[
              {"id":91,"tmdbId":4,"mediaType":"tv","name":"One","status":4,"status4k":2,"posterPath":"/one.jpg"},
              {"id":92,"mediaType":"movie","title":"No TMDb","status":5},
              {"id":93,"tmdbId":987,"mediaType":"movie","title":"Blocked","status":6},
              {"id":94,"tmdbId":4,"mediaType":"tv","name":"Duplicate","status":4},
              {"id":95,"tmdbId":4,"mediaType":"movie","title":"Two","status":5},
              {"id":96,"tmdbId":41,"mediaType":"person","name":"Unknown kind","status":5}
            ]}
            """)
        XCTAssertEqual(page.titles.map(\.id), ["tv:4", "movie:4"])
        XCTAssertEqual(page.titles.map(\.name), ["One", "Two"])
        XCTAssertEqual(page.titles[0].mediaInfo?.id, 91)
        XCTAssertEqual(page.titles[0].mediaInfo?.status4k, 2)
        XCTAssertEqual(page.titles[0].libraryLabel, "Partially Available")
        XCTAssertNil(page.titles[0].onUserWatchlist)
        XCTAssertEqual(page.titles[0].posterURL?.lastPathComponent, "one.jpg")
    }

    func testRequestRowsUseRequestKindAndRejectExplicitCrossOwnerResults() throws {
        let page = try decode(SeerrRecentRequestPage.self, """
            {"results":[
              {"type":"tv","requestedBy":{"id":31},"media":{"id":51,"tmdbId":8,"name":"Own Series","status":2}},
              {"type":"movie","requestedBy":{"id":99},"media":{"id":52,"tmdbId":8,"title":"Other Movie","status":3}},
              {"type":"movie","requestedBy":{"id":31},"media":null},
              {"type":"tv","requestedBy":{"id":31},"media":{"id":51,"tmdbId":8,"name":"4K Duplicate","status":2}},
              {"type":"movie","media":{"id":53,"tmdbId":9,"title":"Older Ownerless Record","status":5}}
            ]}
            """)
        XCTAssertEqual(page.titles(ownedBy: 31).map(\.id), ["tv:8", "movie:9"])
        XCTAssertEqual(page.titles(ownedBy: nil).map(\.id), ["tv:8", "movie:8", "movie:9"])
        XCTAssertEqual(page.titles(ownedBy: 31).first?.libraryLabel, "Requested")
    }

    private var client: SeerrClient {
        SeerrClient(server: MediaServer(session: ServerSession(baseURL: URL(string: "https://example.test/moonbox")!,
                                                              serverName: "Test", kind: .jellyfin, userID: "viewer",
                                                              userName: "Viewer", token: "server-token", deviceID: "phone")))
    }

    private func user(id: Int, permissions: Int) throws -> SeerrIssueUser {
        try decode(SeerrIssueUser.self, #"{"id":\#(id),"permissions":\#(permissions)}"#)
    }

    private func query(_ request: URLRequest) -> [String: String] {
        guard let url = request.url else { return [:] }
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        return Dictionary(uniqueKeysWithValues: items.compactMap { item in item.value.map { (item.name, $0) } })
    }

    private func decode<Value: Decodable>(_ type: Value.Type, _ json: String) throws -> Value {
        try JSONDecoder().decode(type, from: Data(json.utf8))
    }
}
