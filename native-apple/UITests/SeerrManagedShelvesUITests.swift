import XCTest

#if os(iOS)
final class SeerrManagedShelvesUITests: XCTestCase {
    @MainActor
    func testServerShelfOpensAndPinsToTheCurrentProfilesHome() throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_SEERR_SHELVES_FIXTURE_URL"],
              URL(string: address)?.host == "127.0.0.1" else { throw XCTSkip("Run with the loopback Seerr shelves fixture.") }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-alwaysAuthenticateSavedProfiles", "NO", "-showServerMessagesButton", "NO"]
        app.launch()

        func tap(_ element: XCUIElement) {
            for _ in 0..<5 where !element.isHittable { app.swipeUp() }
            XCTAssertTrue(element.isHittable, app.debugDescription)
            element.tap()
        }

        for (field, value) in [(app.textFields["login.address"], address),
                               (app.textFields["login.username"], "viewer")] {
            tap(field)
            field.typeText(value)
        }
        tap(app.buttons["login.signIn"])
        let libraries = app.tabBars.buttons["Libraries"]
        XCTAssertTrue(libraries.waitForExistence(timeout: 12), app.debugDescription)
        libraries.tap()

        let discover = app.buttons["catalog.seerr"]
        XCTAssertTrue(discover.waitForExistence(timeout: 12), app.debugDescription)
        discover.tap()
        let shelves = app.buttons["seerr.shelves"]
        XCTAssertTrue(shelves.waitForExistence(timeout: 8), app.debugDescription)
        shelves.tap()
        XCTAssertTrue(app.navigationBars["Server Shelves"].waitForExistence(timeout: 8), app.debugDescription)

        let shelf = app.buttons["seerr.shelf.14"]
        for _ in 0..<5 where !shelf.isHittable { app.swipeUp() }
        XCTAssertTrue(shelf.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(app.buttons["seerr.shelf.20"].exists)
        shelf.tap()
        XCTAssertTrue(app.navigationBars["Winter Movies"].waitForExistence(timeout: 12), app.debugDescription)

        let first = app.buttons["seerr.related.item.movie:83"].firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 8), app.debugDescription)
        let more = app.buttons["seerr.shelf.more"]
        XCTAssertTrue(more.waitForExistence(timeout: 8), app.debugDescription)
        more.tap()
        XCTAssertTrue(app.buttons["seerr.related.item.tv:84"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(app.staticTexts["Blocklisted title"].exists)
        app.navigationBars["Winter Movies"].buttons.firstMatch.tap()

        XCTAssertTrue(shelf.waitForExistence(timeout: 8), app.debugDescription)
        shelf.press(forDuration: 1)
        let pin = app.buttons["Add to Home"]
        XCTAssertTrue(pin.waitForExistence(timeout: 8), app.debugDescription)
        pin.tap()
        app.tabBars.buttons["Home"].tap()

        let homeRow = app.buttons["home.seerr:shelf:14:13"]
        XCTAssertTrue(homeRow.waitForExistence(timeout: 12), app.debugDescription)
        homeRow.tap()
        XCTAssertTrue(app.navigationBars["Winter Movies"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(first.waitForExistence(timeout: 8), app.debugDescription)
    }
}
#endif
