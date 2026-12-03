import XCTest

#if os(iOS)
final class ReleaseCalendarAppearanceUITests: XCTestCase {
    @MainActor
    func testSignedCountdownChangesWeeklyArtworkWhenOnlySonarrResponds() throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_CALENDAR_APPEARANCE_URL"],
              URL(string: address)?.host == "127.0.0.1" else {
            throw XCTSkip("Run the Calendar preferences fixture in appearance mode.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-alwaysAuthenticateSavedProfiles", "NO", "-showServerMessagesButton", "NO",
                               "-calendarScope", "everything", "-calendarSpoilerSafe", "NO"]
        app.launch()

        func tap(_ element: XCUIElement) {
            for _ in 0..<8 where !element.isHittable { app.swipeUp() }
            XCTAssertTrue(element.isHittable, app.debugDescription)
            element.tap()
        }
        for (field, value) in [(app.textFields["login.address"], address),
                               (app.textFields["login.username"], "viewer")] {
            tap(field)
            field.typeText(value)
        }
        tap(app.buttons["login.signIn"])
        let home = app.tabBars.buttons["Home"]
        XCTAssertTrue(home.waitForExistence(timeout: 12), app.debugDescription)
        home.tap()
        let calendar = app.buttons["home.release-calendar"]
        XCTAssertTrue(calendar.waitForExistence(timeout: 12), app.debugDescription)
        calendar.tap()
        let options = app.buttons["calendar.options"]
        XCTAssertTrue(options.waitForExistence(timeout: 8), app.debugDescription)
        options.tap()
        app.buttons["Calendar Layout"].tap()
        app.buttons["Countdown"].tap()

        let weekly = app.buttons["calendar.release.sonarr:902"]
        XCTAssertTrue(app.buttons["calendar.release.sonarr:901"].waitForExistence(timeout: 8), app.debugDescription)
        scrollTo(weekly, in: app)
        let posterWidth = weekly.frame.width
        XCTAssertGreaterThan(posterWidth, 0)
        XCTAssertFalse(app.staticTexts["Calendar Unavailable"].exists)

        options.tap()
        app.buttons["Calendar Settings"].tap()
        let color = app.buttons["calendar.preferences.color"]
        XCTAssertTrue(color.waitForExistence(timeout: 8), app.debugDescription)
        color.tap()
        app.buttons["Status"].tap()
        XCTAssertTrue(color.label.contains("Status") || color.value as? String == "Status", app.debugDescription)
        let artwork = app.buttons["calendar.preferences.artwork"]
        tap(artwork)
        app.buttons["Thumbnail"].tap()
        app.navigationBars["Calendar Settings"].buttons["Done"].tap()

        scrollTo(weekly, in: app)
        XCTAssertGreaterThan(weekly.frame.width, posterWidth * 1.5, app.debugDescription)
        scrollTo(app.buttons["calendar.release.sonarr:903"], in: app)
    }

    @MainActor
    private func scrollTo(_ element: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<4 where !element.isHittable { app.swipeUp() }
        XCTAssertTrue(element.isHittable, app.debugDescription)
    }
}
#endif
