import Foundation
import XCTest
@testable import MoonfinNative

final class SiloCuratedHomeTests: XCTestCase {
    // Translates the Silo server-sections tests for native Home.
    func testCuratedHomeListsOnlyAdditionalRowsAndRetainsLayoutOrder() async throws {
        let client = client { request in
            switch request.url?.path {
            case "/moon/api/v2/auth/login": return Self.login()
            case "/moon/api/v2/home/layout":
                return Self.json("""
                {"sections":[{"id":"watch","section_type":"continue_watching"},
                  {"id":"gems","section_type":"hidden_gems","title":"Hidden Gems"},
                  {"id":"next","section_type":"next_up"},
                  {"id":"trending row","section_type":"trending_on_server","title":"Trending on Server"},
                  {"id":"","section_type":"seasonal"},{"id":"gems","section_type":"legacy"},null,
                  {"id":"seasonal","section_type":"seasonal_picks"}]}
                """)
            case "/moon/api/v2/home/sections/watch/items", "/moon/api/v2/home/sections/next/items":
                return Self.json(#"{"items":[]}"#)
            default: throw Self.unexpected(request)
            }
        }
        try await open(client)
        let home = try await client.homeRows()
        XCTAssertEqual(home.curated.map(\.id), ["gems", "trending row", "seasonal"])
        XCTAssertEqual(home.curated.map(\.title), ["Hidden Gems", "Trending on Server", "Seasonal Picks"])
    }

    func testCuratedItemsUseProfileAndPreserveServerOrderAfterFiltering() async throws {
        let client = client { request in
            if request.url?.path == "/moon/api/v2/auth/login" { return Self.login() }
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Profile-Id"), "family")
            XCTAssertEqual(request.url?.path, "/moon/api/v2/home/sections/trending row/items")
            XCTAssertEqual(request.url?.query, "image_size=medium")
            return Self.json("""
            {"items":[{"content_id":"z","type":"series","title":"Zebra"},
                       {"content_id":"u","type":"unknown","title":"Unsupported"},null,
                       {"content_id":"a","type":"movie","title":"Albatross"},
                       {"content_id":"z","type":"series","title":"Duplicate"}]}
            """)
        }
        try await open(client)
        let items = try await client.curatedHomeItems(sectionID: "trending row")
        XCTAssertEqual(items.map(\.title), ["Zebra", "Albatross"])
    }

    func testCuratedHomePreferencesAreOptInAndScopedToTheActiveProfile() {
        let first = SiloHomeRows.scope(baseURL: URL(string: "https://silo.example/moon")!, accountID: "a", profileID: "family")
        let second = SiloHomeRows.scope(baseURL: URL(string: "https://silo.example/moon")!, accountID: "a", profileID: "kids")
        let other = SiloHomeRows.scope(baseURL: URL(string: "https://silo.example/another")!, accountID: "a", profileID: "family")
        let row = SiloHomeRows.curatedRowID("gems")
        var layout = HomeLayout()
        XCTAssertFalse(layout.isEnabled(row: row, accountID: first))
        layout.setEnabled(true, row: row, accountID: first)
        let restored = HomeLayout(data: layout.data)
        XCTAssertTrue(restored.isEnabled(row: row, accountID: first))
        XCTAssertFalse(restored.isEnabled(row: row, accountID: second))
        XCTAssertFalse(restored.isEnabled(row: row, accountID: other))
    }

    private func open(_ client: SiloClient) async throws {
        _ = try await client.signIn(username: "viewer", password: "temporary")
        try await client.selectProfile(SiloProfile(id: "family", name: "Family", hasPIN: false, isPrimary: true, isChild: false))
    }

    private func client(_ transport: @escaping SiloClient.Transport) -> SiloClient {
        SiloClient(baseURL: URL(string: "https://silo.example/moon")!, deviceID: "fixture-1", transport: transport)
    }

    private static func login() -> (Data, Int) {
        json(#"{"access_token":"first","refresh_token":"refresh-first","expires_in":3600,"user":{"id":"9","username":"viewer"}}"#)
    }

    private static func json(_ value: String, status: Int = 200) -> (Data, Int) { (Data(value.utf8), status) }

    private static func unexpected(_ request: URLRequest) -> Error {
        XCTFail("Unexpected request \(request.httpMethod ?? "") \(request.url?.path ?? "")")
        return URLError(.unsupportedURL)
    }
}
