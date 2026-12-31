#if os(iOS)
import XCTest

final class JellyfinDetailSectionsUITests: XCTestCase {
    @MainActor
    func testStockJellyfinHidesExactDetailsSectionsAndReviewRequests() async throws {
        let env = ProcessInfo.processInfo.environment
        let prefix = "MOONFIN_JELLYFIN_DETAIL_SECTIONS_"
        guard let address = env[prefix + "URL"], let origin = URL(string: address), origin.host == "127.0.0.1",
              let username = env[prefix + "USER"], let password = env[prefix + "PASSWORD"],
              let peer = env[prefix + "PEER"], let peerPassword = env[prefix + "PEER_PASSWORD"],
              let key = env[prefix + "KEY"], let stockData = env[prefix + "STOCK"]?.data(using: .utf8) else {
            throw XCTSkip("Run the stock Jellyfin Details Sections fixture.")
        }
        struct Stock: Decodable {
            let movies, shows, movie, similar, withoutID, series, actor, director, extra: String
            let movieTmdb, seriesTmdb: Int
        }
        struct Trace: Decodable {
            struct Review: Decodable { let viewer: String; let supported: Bool; let query: String }
            let reviews: [Review]
            let transport, writes: [String]
        }
        let stock = try JSONDecoder().decode(Stock.self, from: stockData)
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-alwaysAuthenticateSavedProfiles", "NO", "-showServerMessagesButton", "NO"]
        app.launch()
        defer { app.terminate() }

        func node(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }
        func card(_ id: String) -> XCUIElement { app.buttons["catalog.item.\(id)"].firstMatch }
        func tap(_ element: XCUIElement) {
            for _ in 0..<8 where !element.isHittable { app.swipeUp() }
            XCTAssertTrue(element.waitForExistence(timeout: 8), app.debugDescription)
            element.tap()
        }
        func tab(_ name: String) {
            let target = app.tabBars.buttons[name].firstMatch
            let collapsed = app.tabBars.buttons.matching(NSPredicate(format: "value CONTAINS %@", "Collapsed")).firstMatch
            for _ in 0..<5 where !target.isHittable {
                if collapsed.exists, collapsed.isHittable { collapsed.tap() }
                else { app.swipeDown() }
            }
            XCTAssertTrue(target.isHittable, app.debugDescription)
            target.tap()
        }
        func signIn(_ user: String, password: String) {
            for (field, value) in [(app.textFields["login.address"], address), (app.textFields["login.username"], user),
                                   (app.secureTextFields["login.password"], password)] {
                tap(field)
                field.typeText(value)
            }
            tap(app.buttons["login.signIn"])
            XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 12), app.debugDescription)
            let prompt = app.sheets["Save Password?"].firstMatch
            let notNow = prompt.buttons["Not Now"].firstMatch
            if notNow.waitForExistence(timeout: 3) {
                notNow.tap()
                if !prompt.waitForNonExistence(timeout: 2), notNow.isHittable {
                    notNow.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
                }
                XCTAssertTrue(prompt.waitForNonExistence(timeout: 5), app.debugDescription)
            }
        }
        func openLibrary(_ id: String, name: String) {
            tab("Libraries")
            if !app.navigationBars[name].exists {
                if !app.navigationBars["Libraries"].exists { tap(app.navigationBars.buttons["BackButton"].firstMatch) }
                tap(node("catalog.library.\(id)"))
            }
            XCTAssertTrue(app.navigationBars[name].waitForExistence(timeout: 8), app.debugDescription)
        }
        func openMovie(_ id: String) { openLibrary(stock.movies, name: "Harbor Films"); tap(card(id)) }
        func back() { tap(app.navigationBars.buttons["BackButton"].firstMatch) }
        func findSetting(_ text: String, _ id: String) {
            tab("Settings")
            let search = app.searchFields.firstMatch
            tap(search)
            search.typeText(text)
            tap(app.buttons["settings.search.result.\(id)"])
        }
        func settings() {
            findSetting("details sections", "detail-sections")
            XCTAssertTrue(app.navigationBars["Details Sections"].waitForExistence(timeout: 8), app.debugDescription)
        }
        func setting(_ key: String) -> XCUIElement { app.switches["settings.details-sections.\(key)"].firstMatch }
        func change(_ key: String, to enabled: Bool) {
            let row = setting(key)
            for _ in 0..<4 where !row.isHittable { app.swipeUp() }
            XCTAssertTrue(row.exists, app.debugDescription)
            XCTAssertEqual(row.value as? String, enabled ? "0" : "1")
            let control = row.switches.firstMatch
            (control.exists ? control.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
                            : row.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5))).tap()
            let wait = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                row.value as? String == (enabled ? "1" : "0")
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [wait], timeout: 5), .completed, app.debugDescription)
        }
        func fixture(_ action: String = "state") async throws -> Trace? {
            var request = URLRequest(url: origin.appending(path: "fixture/detail-sections/" + action))
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            if action != "state" { request.httpMethod = "POST" }
            let (bytes, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, action == "state" ? 200 : 204)
            return action == "state" ? try JSONDecoder().decode(Trace.self, from: bytes) : nil
        }

        func readFixture() async throws -> Trace {
            let trace = try await fixture()
            return try XCTUnwrap(trace)
        }

        signIn(username, password: password)
        openMovie(stock.movie)
        XCTAssertTrue(app.buttons["detail.play"].waitForExistence(timeout: 8))
        let review = app.buttons["detail.review.0"].firstMatch
        XCTAssertTrue(review.waitForExistence(timeout: 10), app.debugDescription)
        for title in [stock.actor,stock.director,stock.extra,stock.similar] { XCTAssertTrue(card(title).exists, app.debugDescription) }
        XCTAssertTrue(app.buttons["Harbor Studio"].firstMatch.exists)
        tap(review)
        XCTAssertTrue(app.staticTexts["Ordinary Review Author"].firstMatch.waitForExistence(timeout: 8))
        tap(app.buttons["Done"].firstMatch)
        let defaultReads = try await readFixture().reviews
        XCTAssertFalse(defaultReads.isEmpty)
        XCTAssertTrue(defaultReads.allSatisfy { $0.viewer == username && $0.supported && $0.query.contains("tmdbId=\(stock.movieTmdb)") && $0.query.contains("type=movie") })
        back()

        settings()
        XCTAssertEqual(setting("crew").value as? String, "1")
        for key in ["cast","studios","extras","moreLikeThis","reviews"] { change(key, to: false) }
        back()
        openMovie(stock.movie)
        XCTAssertTrue(app.buttons["detail.play"].waitForExistence(timeout: 8))
        XCTAssertTrue(card(stock.director).waitForExistence(timeout: 8))
        XCTAssertFalse(card(stock.actor).exists || card(stock.extra).exists || card(stock.similar).exists || review.exists)
        XCTAssertFalse(app.buttons["Harbor Studio"].exists)
        let hiddenReads = try await readFixture().reviews
        XCTAssertEqual(hiddenReads.count, defaultReads.count)
        back()

        settings()
        change("crew", to: false)
        change("reviews", to: true)
        back()
        findSetting("detail style", "detail-style")
        tap(node("settings.detailStyle.style.modern"))
        back()
        _ = try await fixture("unsupported")
        openMovie(stock.movie)
        XCTAssertTrue(node("detail.style.modern").waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["detail.play"].exists)
        for key in ["cast","studios","extras","related","reviews"] { XCTAssertFalse(node("detail.tabs.\(key)").exists) }
        let unsupportedReads = try await readFixture().reviews
        XCTAssertEqual(unsupportedReads.count, hiddenReads.count)
        back()

        _ = try await fixture("supported")
        openMovie(stock.withoutID)
        XCTAssertTrue(app.buttons["detail.play"].waitForExistence(timeout: 8))
        XCTAssertFalse(node("detail.tabs.reviews").exists)
        let noIdentityReads = try await readFixture().reviews
        XCTAssertEqual(noIdentityReads.count, hiddenReads.count)
        back()
        openLibrary(stock.shows, name: "Harbor Shows")
        tap(card(stock.series))
        XCTAssertTrue(node("detail.tabs.seasons").waitForExistence(timeout: 8))
        XCTAssertTrue(node("detail.tabs.reviews").waitForExistence(timeout: 8))
        let seriesReads = try await readFixture().reviews
        XCTAssertTrue(seriesReads.contains { $0.viewer == username && $0.query.contains("tmdbId=\(stock.seriesTmdb)") && $0.query.contains("type=tv") })
        back()

        tab("Settings")
        tap(app.buttons["Switch or Add Account"].firstMatch)
        if app.buttons["Add Account"].firstMatch.waitForExistence(timeout: 2) { app.buttons["Add Account"].firstMatch.tap() }
        signIn(peer, password: peerPassword)
        settings()
        for key in ["cast","crew","studios","extras","moreLikeThis","reviews"] {
            XCTAssertEqual(setting(key).value as? String, "1", key)
        }
        let final = try await readFixture()
        XCTAssertTrue(final.transport.isEmpty && final.writes.isEmpty)
    }
}
#endif
