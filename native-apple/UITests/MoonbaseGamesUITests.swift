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
        type(address, into: app.textFields["login.address"], in: app)
        type("viewer", into: app.textFields["login.username"], in: app)
        type("fixture-password", into: app.secureTextFields["login.password"], in: app)
        tap(app.buttons["login.signIn"], scrolling: app)
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 10), app.debugDescription)
        let postponePasswordSave = app.sheets["Save Password?"].buttons["Not Now"]
        if postponePasswordSave.waitForExistence(timeout: 4) { postponePasswordSave.tap() }
        let settings = app.tabBars.buttons["Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 10), app.debugDescription)
        settings.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 10), app.debugDescription)
        tap(app.descendants(matching: .any)["games.settings"].firstMatch, scrolling: app)
        tap(app.buttons["games.library.retro"])
        let system = app.buttons["games.system.nes"]
        XCTAssertTrue(system.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(system.label.contains("2 games") || system.value as? String == "2 games" ||
                      app.staticTexts["2 games"].exists, system.debugDescription)
        tap(system)
        tap(app.buttons["games.game.fox"])
        XCTAssertTrue(app.staticTexts["A short adventure through the woods."].waitForExistence(timeout: 10))
        let year = app.descendants(matching: .any)["games.detail.year"].firstMatch
        reveal(year, in: app)
        XCTAssertTrue(year.exists, app.debugDescription)
        XCTAssertTrue(year.label.contains("1989") || year.value as? String == "1989" ||
                      year.staticTexts["1989"].exists, year.debugDescription)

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
    private func tap(_ element: XCUIElement, scrolling app: XCUIApplication? = nil) {
        if let app { reveal(element, in: app) }
        XCTAssertTrue(element.waitForExistence(timeout: 10), element.debugDescription)
        element.tap()
    }

    @MainActor
    private func type(_ value: String, into element: XCUIElement, in app: XCUIApplication) {
        tap(element, scrolling: app)
        element.typeText(value)
    }

    @MainActor
    private func reveal(_ element: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<5 where !element.isHittable {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.45, dy: 0.54))
                .press(forDuration: 0.02, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.45, dy: 0.23)))
        }
    }
}
#endif
