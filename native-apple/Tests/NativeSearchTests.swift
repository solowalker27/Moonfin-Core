import Foundation
import XCTest
@testable import MoonfinNative

final class NativeSearchTests: XCTestCase {
    // lib/data/services/recent_searches_store.dart
    func testRecentSearchesTrimDeduplicateAndStayScopedToTheProfile() {
        var history = NativeSearchHistory()
        history.add("  The Mask  ", accountID: "parent")
        history.add("Alien", accountID: "parent")
        history.add("THE MASK", accountID: "parent")
        history.add("Ponyo", accountID: "child")
        history.add("  ", accountID: "child")
        let restored = NativeSearchHistory(data: history.data)
        XCTAssertEqual(restored.recent(for: "parent"), ["THE MASK", "Alien"])
        XCTAssertEqual(restored.recent(for: "child"), ["Ponyo"])
        history.clear(accountID: "parent")
        XCTAssertTrue(history.recent(for: "parent").isEmpty)
        XCTAssertEqual(history.recent(for: "child"), ["Ponyo"])
        for index in 0..<20 { history.add("Title \(index)", accountID: "parent") }
        XCTAssertEqual(history.recent(for: "parent").count, 12)
        XCTAssertEqual(history.recent(for: "parent").first, "Title 19")
    }

    // test/viewmodels/search_view_model_smart_test.dart
    func testSmartSearchDecodesLibraryAndSeerrResultsAndIgnoresUnreadyIndex() throws {
        let data = Data(#"{"Ready":true,"Items":[{"Name":"The Mask","Type":"Movie","Id":"m1","ProductionYear":1994},{"Name":"Jim Carrey","Type":"Person","Id":"p1"}],"Seerr":[{"id":8844,"mediaType":"movie","title":"Jumanji"}]}"#.utf8)
        let response = try JSONDecoder().decode(NativeSmartSearchResult.self, from: data)
        XCTAssertEqual(response.items.map(\.name), ["The Mask", "Jim Carrey"])
        XCTAssertEqual(response.seerr.map(\.name), ["Jumanji"])
        let pending = try JSONDecoder().decode(NativeSmartSearchResult.self, from: Data(#"{"Ready":false,"Items":[{"Name":"Stale","Type":"Movie","Id":"m1"}]}"#.utf8))
        XCTAssertTrue(pending.items.isEmpty)
    }

    func testNaturalLanguageRequestsUseTheConfiguredServerAndRegularTermsKeepStandardSearch() throws {
        XCTAssertFalse(NativeSmartSearch.shouldSearch("Alien"))
        XCTAssertFalse(NativeSmartSearch.shouldSearch("  studio: A24  "))
        XCTAssertTrue(NativeSmartSearch.shouldSearch(" a mystery on a ship "))
        let server = MediaServer(session: ServerSession(baseURL: URL(string: "https://example.test/prefix")!,
            serverName: "Test", kind: .emby, userID: "user", userName: "User", token: "token", deviceID: "phone"))
        let request = try NativeSmartSearch(server: server).request("a mystery + drama")
        let url = try XCTUnwrap(request.url)
        XCTAssertEqual(url.path, "/prefix/Moonfin/SmartSearch")
        XCTAssertTrue(url.absoluteString.contains("%2B"))
        XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.hasPrefix("MediaBrowser ") == true)
    }
}
