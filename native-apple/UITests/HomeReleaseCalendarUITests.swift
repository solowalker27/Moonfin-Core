import XCTest

#if os(iOS)
final class HomeReleaseCalendarUITests: XCTestCase {
    @MainActor
    func testUpcomingTVShowsAppearsAfterOptingInAndOpensEpisodeDetails() throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_CALENDAR_COUNTDOWN_FIXTURE_URL"],
              URL(string: address)?.host == "127.0.0.1" else { throw XCTSkip("Run with the loopback calendar fixture.") }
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
        let options = app.buttons["home.options"]
        XCTAssertTrue(options.waitForExistence(timeout: 12), app.debugDescription)
        let episode = app.buttons["home.calendar.release.sonarr:31"]
        XCTAssertFalse(episode.exists)

        options.tap()
        app.buttons["Edit Home"].tap()
        let toggle = app.switches["Upcoming TV Shows"].firstMatch
        for _ in 0..<5 where !toggle.isHittable { app.swipeUp() }
        XCTAssertTrue(toggle.isHittable, app.debugDescription)
        toggle.switches.firstMatch.tap()
        app.buttons["Done"].tap()

        XCTAssertTrue(episode.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertFalse(app.buttons["home.calendar.release.sonarr:33"].exists)
        episode.tap()
        XCTAssertTrue(app.navigationBars["Tomorrow Series"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.staticTexts["The Next Release"].exists)
    }
}
#endif
