#if os(iOS)
import XCTest

final class PlexSmartSearchUITests: XCTestCase {
    // test/viewmodels/search_view_model_smart_test.dart
    @MainActor
    func testSmartSearchSupplementArrivesAfterTheRegularPlexResultsAndOpensTheExactTitle() async throws {
        let fixture = try Fixture()
        let app = openSearch()
        let field = app.searchFields.firstMatch
        field.tap()
        field.typeText("Quiet Harbor")

        let ordinary = app.buttons["Ordinary Plex Movie"].firstMatch
        XCTAssertTrue(ordinary.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(app.staticTexts["Smart Search"].exists)
        try await fixture.waitForCompanion("quiet harbor")
        try await fixture.release("quiet harbor")

        let movie = app.buttons["catalog.item.512"].firstMatch
        XCTAssertTrue(movie.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(movie.label, "Cast Away")
        XCTAssertTrue(app.buttons["catalog.item.plex-person:12345"].exists)
        XCTAssertTrue(app.buttons["catalog.item.plex-person:678"].exists)
        XCTAssertFalse(app.buttons["Invalid Person"].exists)
        XCTAssertFalse(app.buttons["Unauthorized Request Result"].exists)
        XCTAssertFalse(app.staticTexts["Smart Search on Seerr"].exists)
        XCTAssertEqual(app.buttons.matching(identifier: "catalog.item.11").count, 1)
        movie.tap()
        XCTAssertTrue(app.staticTexts["Authenticated Plex Movie Details"].waitForExistence(timeout: 10), app.debugDescription)

        let discovery = try await fixture.companionReceipt()
        let catalog = try await fixture.mediaReceipt()
        XCTAssertEqual(discovery.search.filter { $0 == "quiet harbor" }.count, 1)
        XCTAssertTrue(discovery.paths.contains("/gateway/Moonfin/Ping"))
        XCTAssertTrue(catalog.search.contains("quiet harbor"))
        XCTAssertTrue(catalog.paths.contains("/library/metadata/512"))
        XCTAssertFalse(catalog.paths.contains { $0.contains("Moonfin") })
        XCTAssertTrue(discovery.rejected.isEmpty)
        XCTAssertTrue(catalog.rejected.isEmpty)
    }

    @MainActor
    func testPlexDenialAndShortOrLibraryScopedSearchKeepOrdinaryResults() async throws {
        let fixture = try Fixture()
        let previousDenials = try await fixture.companionReceipt().search.filter { $0 == "blocked harbor" }.count
        let app = openSearch()
        let field = app.searchFields.firstMatch
        field.tap()
        field.typeText("Blocked Harbor")
        XCTAssertTrue(app.buttons["Ordinary Movie During Denial"].waitForExistence(timeout: 10), app.debugDescription)
        try await fixture.waitForSearch("blocked harbor", after: previousDenials)
        XCTAssertFalse(app.staticTexts["Smart Search"].exists)
        XCTAssertFalse(app.staticTexts["Search Unavailable"].exists)

        replace("Blocked Harbor", with: "Harbor", in: field)
        XCTAssertTrue(app.buttons["Single Word PMS Movie"].waitForExistence(timeout: 10), app.debugDescription)
        let scope = app.buttons["catalog.search.library-scope"].firstMatch
        XCTAssertTrue(scope.waitForExistence(timeout: 10), app.debugDescription)
        scope.tap()
        app.buttons["Fixture Plex Movies"].firstMatch.tap()
        replace("Harbor", with: "Scoped Harbor", in: field)
        XCTAssertTrue(app.buttons["Scoped PMS Movie"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(app.staticTexts["Smart Search"].exists)

        let discovery = try await fixture.companionReceipt()
        let catalog = try await fixture.mediaReceipt()
        XCTAssertFalse(discovery.search.contains("harbor"))
        XCTAssertFalse(discovery.search.contains("scoped harbor"))
        XCTAssertTrue(catalog.search.contains("harbor"))
        XCTAssertTrue(catalog.search.contains("scoped harbor"))
        XCTAssertTrue(discovery.rejected.isEmpty)
    }

    @MainActor
    func testLatePlexCompanionAnswerDoesNotReplaceTheNewQuery() async throws {
        let fixture = try Fixture()
        let app = openSearch()
        let searchField = app.searchFields.firstMatch
        searchField.tap()
        searchField.typeText("Old Harbor")
        XCTAssertTrue(app.buttons["Old Ordinary Movie"].waitForExistence(timeout: 10), app.debugDescription)
        try await fixture.waitForCompanion("old harbor")

        replace("Old Harbor", with: "New Harbor", in: searchField)
        XCTAssertTrue(app.buttons["New Ordinary Movie"].waitForExistence(timeout: 10), app.debugDescription)
        let fresh = app.buttons["Fresh Smart Movie"].firstMatch
        XCTAssertTrue(fresh.waitForExistence(timeout: 10), app.debugDescription)
        try await fixture.release("old harbor")
        XCTAssertFalse(app.buttons["Stale Plex Movie"].waitForExistence(timeout: 2))
        XCTAssertTrue(fresh.exists)
        let discovery = try await fixture.companionReceipt()
        XCTAssertTrue(discovery.search.contains("old harbor"))
        XCTAssertTrue(discovery.search.contains("new harbor"))
        XCTAssertTrue(discovery.rejected.isEmpty)
    }

    @MainActor
    private func openSearch() -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "useThisProfile",
                               "-alwaysAuthenticateSavedProfiles", "NO"]
        app.launch()
        let search = app.tabBars.buttons["Search"].firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertTrue(search.isHittable, app.debugDescription)
        search.tap()
        XCTAssertTrue(app.searchFields.firstMatch.waitForExistence(timeout: 10), app.debugDescription)
        return app
    }

    @MainActor
    private func replace(_ old: String, with new: String, in field: XCUIElement) {
        field.tap()
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: old.count) + new)
    }

    private struct Fixture {
        struct Receipt: Decodable {
            let search: [String]
            let paths: [String]
            let rejected: [String]
        }

        let media: URL
        let companion: URL

        init() throws {
            let env = ProcessInfo.processInfo.environment
            guard let media = env["MOONFIN_PLEX_SMART_PMS"].flatMap(URL.init(string:)),
                  let companion = env["MOONFIN_PLEX_SMART_COMPANION"].flatMap(URL.init(string:)),
                  media.host == "127.0.0.1", companion.host == "127.0.0.1" else {
                throw XCTSkip("Run with the signed Plex Smart Search loopback fixture and its seeded profile.")
            }
            self.media = media
            self.companion = companion
        }

        func companionReceipt() async throws -> Receipt {
            try await request("/fixture/receipt", from: companion)
        }

        func mediaReceipt() async throws -> Receipt {
            try await request("/fixture/receipt", from: media)
        }

        func waitForSearch(_ term: String, after count: Int) async throws {
            let clock = ContinuousClock()
            let deadline = clock.now + .seconds(8)
            while clock.now < deadline {
                if try await companionReceipt().search.filter({ $0 == term }).count > count { return }
                try await Task.sleep(for: .milliseconds(100))
            }
            XCTFail("The authorized companion did not receive the Smart Search query.")
        }

        func waitForCompanion(_ term: String) async throws {
            let clock = ContinuousClock()
            let deadline = clock.now + .seconds(6)
            while clock.now < deadline {
                let pending: Bool = try await request("/fixture/pending/\(term)", from: companion)
                if pending { return }
                try await Task.sleep(for: .milliseconds(100))
            }
            XCTFail("The authorized companion did not start the Smart Search query.")
        }

        func release(_ term: String) async throws {
            let _: [String: String] = try await request("/fixture/release/\(term)", from: companion)
        }

        private func request<T: Decodable>(_ path: String, from origin: URL) async throws -> T {
            var parts = try XCTUnwrap(URLComponents(url: origin, resolvingAgainstBaseURL: false))
            parts.path = path
            let (data, response) = try await URLSession.shared.data(from: XCTUnwrap(parts.url))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(T.self, from: data)
        }
    }
}
#endif
