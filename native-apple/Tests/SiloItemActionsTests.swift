import Foundation
import XCTest
@testable import MoonfinNative

final class SiloItemActionsTests: XCTestCase {
    // Translates the Flutter user-library writes, captured metadata and favorites feed.
    func testTitleActionsUseProfileRoutesAndRealRatingStars() async throws {
        let history = SiloActionRequests()
        let client = makeClient { request in
            if request.url?.path == "/api/v2/auth/login" { return Self.login }
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer token")
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Profile-Id"), "profile")
            let path = try XCTUnwrap(request.url?.path)
            if path == "/api/v2/ratings/movie-fixture", request.httpMethod == "PUT" {
                let body = try XCTUnwrap(request.httpBody)
                XCTAssertEqual(try JSONSerialization.jsonObject(with: body) as? [String: Int], ["rating": 4])
            } else {
                XCTAssertNil(request.httpBody)
            }
            await history.append("\(request.httpMethod ?? "") \(path)")
            return (Data(), 204)
        }
        try await open(client)
        let item = try fixture()
        XCTAssertTrue(item.isFavorite)
        XCTAssertFalse(item.isPlayed)
        XCTAssertEqual(item.viewerRating, 3)
        XCTAssertEqual(item.positionSeconds, 105.25)
        try await client.setFavorite(item, enabled: false)
        try await client.setFavorite(item, enabled: true)
        try await client.setPlayed(item, enabled: true)
        try await client.setPlayed(item, enabled: false)
        try await client.setRating(item, stars: 4)
        try await client.setRating(item, stars: nil)
        let paths = await history.paths
        XCTAssertEqual(paths, [
            "DELETE /api/v2/favorites/movie-fixture",
            "PUT /api/v2/favorites/movie-fixture",
            "POST /api/v2/watched/movie-fixture",
            "DELETE /api/v2/watched/movie-fixture",
            "PUT /api/v2/ratings/movie-fixture",
            "DELETE /api/v2/ratings/movie-fixture"
        ])
    }

    func testFavoritesFeedUsesAdvancedRulesAndSeparateTitleKinds() async throws {
        let client = makeClient { request in
            if request.url?.path == "/api/v2/auth/login" { return Self.login }
            XCTAssertEqual(request.url?.path, "/api/v2/catalog")
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Profile-Id"), "profile")
            let url = try XCTUnwrap(request.url)
            let query = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
            let fields = Dictionary(uniqueKeysWithValues: query.map { ($0.name, $0.value ?? "") })
            XCTAssertEqual(fields["type"], "episode")
            XCTAssertEqual(fields["sort"], "title")
            XCTAssertEqual(fields["cursor"], "cursor-debug")
            XCTAssertNil(fields["source"])
            let groups = try XCTUnwrap(fields["groups"]).data(using: .utf8)!
            let rules = try XCTUnwrap(JSONSerialization.jsonObject(with: groups) as? [[String: Any]])
            XCTAssertEqual(rules.first?["match"] as? String, "any")
            let conditions = try XCTUnwrap(rules.first?["rules"] as? [[String: Any]])
            XCTAssertEqual(conditions.first?["field"] as? String, "favorited")
            XCTAssertEqual(conditions.first?["op"] as? String, "is")
            XCTAssertEqual(conditions.first?["value"] as? Bool, true)
            return Self.json("""
            {"items":[{"content_id":"episode-1","type":"episode","title":"Favorite Pilot",
                       "user_state":{"is_favorite":true,"played":true}}], "page":{"has_more":false}}
            """)
        }
        try await open(client)
        let page = try await client.favorites(kind: .episode, cursor: "cursor-debug")
        XCTAssertEqual(page.items.map(\.title), ["Favorite Pilot"])
        XCTAssertTrue(page.items.first?.isFavorite == true)
        XCTAssertTrue(page.items.first?.isPlayed == true)
    }

    func testWatchedFailureIsNotRetriedAndInvalidRatingNeverLeavesTheClient() async throws {
        let history = SiloActionRequests()
        let client = makeClient { request in
            if request.url?.path == "/api/v2/auth/login" { return Self.login }
            let path = try XCTUnwrap(request.url?.path)
            await history.append(path)
            return (Data(), 503)
        }
        try await open(client)
        let item = try fixture()
        do {
            try await client.setRating(item, stars: 6)
            XCTFail("Silo accepts one to five stars.")
        } catch SiloClientError.invalidRating {}
        do {
            try await client.setPlayed(item, enabled: true)
            XCTFail("A watched failure must reach the caller.")
        } catch SiloClientError.http(503) {}
        let requests = await history.paths
        XCTAssertEqual(requests, ["/api/v2/watched/movie-fixture"])
    }

    private func fixture() throws -> SiloTitle {
        try JSONDecoder().decode(SiloTitle.self, from: Data("""
        {"content_id":"movie-fixture","title":"A Film","type":"movie","user_state":{"is_favorite":true,"played":false},
         "user_data":{"position_seconds":105.25},"user_rating":3}
        """.utf8))
    }

    private func makeClient(_ transport: @escaping SiloClient.Transport) -> SiloClient {
        SiloClient(baseURL: URL(string: "https://silo.example")!, deviceID: "fixture-1", transport: transport)
    }

    private func open(_ client: SiloClient) async throws {
        _ = try await client.signIn(username: "viewer", password: "password")
        try await client.selectProfile(SiloProfile(id: "profile", name: "Viewer", hasPIN: false, isPrimary: true, isChild: false))
    }

    private static let login = json("""
    {"access_token":"token","refresh_token":"refresh","expires_in":3600,"user":{"id":"1","username":"viewer"}}
    """)

    private static func json(_ value: String) -> (Data, Int) { (Data(value.utf8), 200) }
}

private actor SiloActionRequests {
    private(set) var paths: [String] = []
    func append(_ path: String) { paths.append(path) }
}
