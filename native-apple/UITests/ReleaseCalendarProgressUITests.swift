import XCTest

#if os(iOS)
final class ReleaseCalendarProgressUITests: XCTestCase {
    @MainActor
    func testProfileProgressFiltersShowsAndHidesSpoilersInEpisodeDetails() throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_RELEASE_CALENDAR_FIXTURE_URL"],
              URL(string: address)?.host == "127.0.0.1" else { throw XCTSkip("Run with the loopback release calendar fixture.") }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-alwaysAuthenticateSavedProfiles", "NO", "-showServerMessagesButton", "NO",
                               "-calendarDisplay", "agenda"]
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
        XCTAssertFalse(app.buttons["catalog.seerr"].exists)
        calendar.tap()

        let followed = app.buttons["calendar.release.sonarr:11"]
        let unrelated = app.buttons["calendar.release.sonarr:12"]
        let movie = app.buttons["calendar.release.radarr:42:digital"]
        let options = app.buttons["calendar.options"]
        XCTAssertTrue(followed.waitForExistence(timeout: 12), app.debugDescription)
        if !unrelated.exists {
            options.tap()
            app.buttons["My Shows Only"].tap()
        }
        if !app.staticTexts["The Hidden Twist"].exists {
            options.tap()
            app.buttons["Spoiler Safe"].tap()
        }
        XCTAssertTrue(unrelated.exists, app.debugDescription)
        XCTAssertTrue(movie.exists, app.debugDescription)
        XCTAssertTrue(app.staticTexts["The Hidden Twist"].exists, app.debugDescription)

        options.tap()
        app.buttons["My Shows Only"].tap()
        XCTAssertTrue(unrelated.waitForNonExistence(timeout: 12), app.debugDescription)
        XCTAssertTrue(followed.exists)
        XCTAssertTrue(movie.exists)

        options.tap()
        app.buttons["Spoiler Safe"].tap()
        XCTAssertTrue(app.staticTexts["The Hidden Twist"].waitForNonExistence(timeout: 12), app.debugDescription)
        followed.tap()
        XCTAssertTrue(app.navigationBars["Fixture Series"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(app.staticTexts["A fixture plot spoiler."].exists)
        XCTAssertFalse(app.staticTexts["The Hidden Twist"].exists)

        app.navigationBars["Fixture Series"].buttons.firstMatch.tap()
        options.tap()
        app.buttons["Spoiler Safe"].tap()
        options.tap()
        app.buttons["My Shows Only"].tap()
        XCTAssertTrue(unrelated.waitForExistence(timeout: 8), app.debugDescription)
    }
}
#endif
