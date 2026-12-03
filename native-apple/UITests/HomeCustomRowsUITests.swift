import XCTest

#if os(iOS)
final class HomeCustomRowsUITests: XCTestCase {
    @MainActor
    func testAddsNamedServerPlaylistToHomeAndOpensItsMovie() throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_HOME_CUSTOM_ROWS_FIXTURE_URL"],
              URL(string: address)?.host == "127.0.0.1" else { throw XCTSkip("Run with the local Home fixture server.") }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime"]
        app.launch()

        for (field, value) in [(app.textFields["login.address"], address), (app.textFields["login.username"], "viewer")] {
            tap(field, scrolling: app)
            field.typeText(value)
        }
        tap(app.buttons["login.signIn"], scrolling: app)
        tap(app.buttons["home.options"])
        tap(app.buttons["Edit Home"])
        tap(app.buttons["home.custom.add"], scrolling: app)
        tap(app.buttons["home.custom.Playlist"])
        tap(app.buttons["Evening Picks"])
        tap(app.navigationBars["Playlists"].buttons.firstMatch)
        tap(app.navigationBars["Add a Home Row"].buttons.firstMatch)
        tap(app.buttons["Done"])

        XCTAssertTrue(app.staticTexts["Evening Picks"].waitForExistence(timeout: 10), app.debugDescription)
        tap(app.buttons["catalog.item.fixture-feature"])
        XCTAssertTrue(app.staticTexts["A movie in Evening Picks."].waitForExistence(timeout: 10))
        tap(app.navigationBars.buttons.firstMatch)
        tap(app.buttons["See All in Evening Picks"])
        XCTAssertTrue(app.staticTexts["The full Evening Picks playlist."].waitForExistence(timeout: 10), app.debugDescription)
    }

    @MainActor
    private func tap(_ element: XCUIElement, scrolling app: XCUIApplication? = nil) {
        if let app {
            for _ in 0..<8 where !element.isHittable { app.swipeUp() }
        }
        XCTAssertTrue(element.waitForExistence(timeout: 10), element.debugDescription)
        element.tap()
    }
}
#endif
