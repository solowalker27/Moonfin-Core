import XCTest

#if os(iOS)
final class HomeGameShelvesUITests: XCTestCase {
    @MainActor
    func testEnablesEachGameShelfAndOpensTheProviderGameDetailFromHome() async throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_GAMES_FIXTURE_URL"], let url = URL(string: address),
              url.host == "127.0.0.1" else { throw XCTSkip("Start the local Moonbase Games fixture.") }
        continueAfterFailure = false
        let before = try await requests(at: url)
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-alwaysAuthenticateSavedProfiles", "NO"]
        app.launch()

        let addressField = app.textFields["login.address"]
        tap(addressField, in: app)
        addressField.typeText(address)
        let username = app.textFields["login.username"]
        tap(username, in: app)
        username.typeText("viewer")
        tap(app.buttons["login.signIn"], in: app)
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 12), app.debugDescription)

        let added = app.buttons["home.game.retro.added.fox"].firstMatch
        let released = app.buttons["home.game.retro.released.owl"].firstMatch
        XCTAssertFalse(added.exists)
        XCTAssertFalse(released.exists)
        openEditor(in: app)
        let addedToggle = app.switches["home.row.games:recent:added:retro"].firstMatch
        let releasedToggle = app.switches["home.row.games:recent:released:retro"].firstMatch
        reveal(addedToggle, in: app)
        XCTAssertTrue(addedToggle.waitForExistence(timeout: 12), app.debugDescription)
        let beforeEnabling = try await requests(at: url)
        XCTAssertEqual(beforeEnabling, before)
        tap(addedToggle.switches.firstMatch, in: app)
        tap(app.buttons["Done"].firstMatch, in: app)
        XCTAssertTrue(added.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertFalse(released.exists)
        let afterAdded = try await requests(at: url)
        XCTAssertEqual(afterAdded["retro:added", default: 0], before["retro:added", default: 0] + 1)
        XCTAssertEqual(afterAdded["retro:released", default: 0], before["retro:released", default: 0])

        openEditor(in: app)
        tap(releasedToggle.switches.firstMatch, in: app)
        tap(app.buttons["Done"].firstMatch, in: app)
        reveal(released, in: app)
        XCTAssertTrue(released.waitForExistence(timeout: 12), app.debugDescription)
        let afterReleased = try await requests(at: url)
        XCTAssertEqual(afterReleased["retro:released", default: 0], before["retro:released", default: 0] + 1)
        XCTAssertEqual(afterReleased["retro:added"], afterAdded["retro:added"])

        tap(released, in: app)
        XCTAssertTrue(app.navigationBars["Night Owl"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Explore the treetops after dark."].waitForExistence(timeout: 10))
    }

    @MainActor
    private func openEditor(in app: XCUIApplication) {
        tap(app.buttons["home.options"], in: app)
        tap(app.buttons["Edit Home"], in: app)
        XCTAssertTrue(app.navigationBars["Edit Home"].waitForExistence(timeout: 10))
    }

    @MainActor
    private func tap(_ element: XCUIElement, in app: XCUIApplication) {
        reveal(element, in: app)
        XCTAssertTrue(element.waitForExistence(timeout: 12), app.debugDescription)
        element.tap()
    }

    @MainActor
    private func reveal(_ element: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<5 where !element.isHittable { app.swipeUp() }
    }

    private func requests(at address: URL) async throws -> [String: Int] {
        let (data, _) = try await URLSession.shared.data(from: address.appending(path: "_fixture/recent-requests"))
        return try JSONDecoder().decode([String: Int].self, from: data)
    }
}
#endif
