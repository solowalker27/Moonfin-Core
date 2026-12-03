import XCTest

#if os(iOS)
final class MoonbaseGamesUITests: XCTestCase {
    @MainActor
    func testBrowsesGamesAndLinksAndUnlinksRommFromSettings() throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_GAMES_FIXTURE_URL"] else {
            throw XCTSkip("Run this opt-in test with the local Moonbase Games fixture.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime"]
        app.launch()
        type(address, into: app.textFields["login.address"])
        type("viewer", into: app.textFields["login.username"])
        type("fixture-password", into: app.secureTextFields["login.password"])
        tap(app.buttons["login.signIn"])
        tap(app.tabBars.buttons["Settings"])
        tap(app.buttons["games.settings"])
        tap(app.buttons["games.library.retro"])
        XCTAssertTrue(app.staticTexts["2 games"].waitForExistence(timeout: 10))
        tap(app.buttons["games.system.nes"])
        tap(app.buttons["games.game.fox"])
        XCTAssertTrue(app.staticTexts["A short adventure through the woods."].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["1989"].exists)

        tap(app.navigationBars.buttons.firstMatch)
        tap(app.navigationBars.buttons.firstMatch)
        tap(app.buttons["romm.account"])
        tap(app.buttons["romm.link"])
        XCTAssertTrue(app.staticTexts["ABCD1234"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Linked as fixture-viewer"].waitForExistence(timeout: 15))
        tap(app.buttons["romm.unlink"])
        tap(app.alerts.buttons["Unlink"])
        XCTAssertTrue(app.buttons["romm.link"].waitForExistence(timeout: 10))
    }

    @MainActor
    private func tap(_ element: XCUIElement) {
        XCTAssertTrue(element.waitForExistence(timeout: 10))
        element.tap()
    }

    @MainActor
    private func type(_ value: String, into element: XCUIElement) {
        tap(element)
        element.typeText(value)
    }
}
#endif
