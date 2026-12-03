import XCTest

#if os(iOS)
final class ReleaseCalendarCountdownUITests: XCTestCase {
    @MainActor
    func testCountdownShowsTheNextReleaseThisWeekAndReadyToWatch() throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_CALENDAR_COUNTDOWN_FIXTURE_URL"],
              URL(string: address)?.host == "127.0.0.1" else { throw XCTSkip("Run with the loopback calendar countdown fixture.") }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-alwaysAuthenticateSavedProfiles", "NO", "-showServerMessagesButton", "NO",
                               "-calendarScope", "everything", "-calendarSpoilerSafe", "NO"]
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

        let calendar = app.buttons["Release Calendar"]
        XCTAssertTrue(calendar.waitForExistence(timeout: 12), app.debugDescription)
        calendar.tap()

        let options = app.buttons["calendar.options"]
        XCTAssertTrue(options.waitForExistence(timeout: 8), app.debugDescription)
        options.tap()
        app.buttons["Calendar Layout"].tap()
        app.buttons["Countdown"].tap()

        let hero = app.buttons["calendar.release.sonarr:31"]
        XCTAssertTrue(hero.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertTrue(app.staticTexts["calendar.countdown.timer"].exists)
        XCTAssertTrue(app.staticTexts["Coming Up This Week"].exists)
        XCTAssertTrue(app.buttons["calendar.release.sonarr:32"].exists)
        XCTAssertTrue(app.staticTexts["Ready to Watch"].exists)
        XCTAssertTrue(app.buttons["calendar.release.sonarr:33"].exists)
        hero.tap()
        XCTAssertTrue(app.navigationBars["Tomorrow Series"].waitForExistence(timeout: 8), app.debugDescription)
        app.navigationBars["Tomorrow Series"].buttons.firstMatch.tap()

        options.tap()
        app.buttons["Calendar Layout"].tap()
        app.buttons["Agenda"].tap()
        XCTAssertTrue(app.staticTexts["calendar.countdown.timer"].waitForNonExistence(timeout: 8))
    }
}
#endif
