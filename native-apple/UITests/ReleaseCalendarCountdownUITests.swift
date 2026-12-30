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

    @MainActor
    func testAgendaKeepsOneAuthorizedWindowForUpcomingAndRecentlyAired() throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_CALENDAR_AGENDA_FIXTURE_URL"],
              URL(string: address)?.host == "127.0.0.1" else { throw XCTSkip("Run with the loopback calendar agenda fixture.") }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-alwaysAuthenticateSavedProfiles", "NO", "-showServerMessagesButton", "NO",
                               "-calendarDisplay", "agenda", "-calendarScope", "everything",
                               "-calendarSpoilerSafe", "NO", "-calendarIncludeUnmonitored", "NO"]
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
        let savePassword = app.sheets["Save Password?"].buttons["Not Now"]
        if savePassword.waitForExistence(timeout: 3) { savePassword.tap() }
        libraries.tap()

        let calendar = app.buttons["Release Calendar"]
        XCTAssertTrue(calendar.waitForExistence(timeout: 12), app.debugDescription)
        calendar.tap()

        let recentlyAired = app.buttons["Recently aired"]
        let upcoming = app.buttons["Upcoming"]
        func release(_ id: String) -> XCUIElement { app.buttons["calendar.release.\(id)"] }
        let today = release("sonarr:71")
        let future = release("radarr:72:digital")
        let recent = release("sonarr:73")
        let older = release("sonarr:74")
        let special = release("sonarr:77")
        XCTAssertTrue(today.waitForExistence(timeout: 14), app.debugDescription)
        XCTAssertTrue(upcoming.isSelected, app.debugDescription)
        XCTAssertTrue(future.exists, "Upcoming crosses the current month using the provider's advertised window.")
        XCTAssertLessThan(today.frame.minY, future.frame.minY)
        XCTAssertFalse(recent.exists)
        XCTAssertFalse(older.exists)
        XCTAssertFalse(release("sonarr:75").exists)
        XCTAssertFalse(special.exists)
        tap(app.buttons["calendar.options"])
        tap(app.buttons["Include Specials"])
        XCTAssertTrue(special.waitForExistence(timeout: 8), app.debugDescription)

        tap(recentlyAired)
        XCTAssertTrue(recent.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(recentlyAired.isSelected, app.debugDescription)
        XCTAssertTrue(older.exists, "Recently Aired crosses the current month.")
        XCTAssertLessThan(recent.frame.minY, older.frame.minY)
        XCTAssertFalse(today.exists)
        XCTAssertFalse(future.exists)
        XCTAssertFalse(release("sonarr:76").exists)

        tap(older)
        let details = app.navigationBars["Earlier Agenda Series"]
        XCTAssertTrue(details.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Earlier Agenda Episode"].exists)
        details.buttons.firstMatch.tap()
        XCTAssertTrue(older.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(recentlyAired.isSelected, app.debugDescription)

        tap(upcoming)
        XCTAssertTrue(future.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(older.exists)
        XCTAssertTrue(special.exists, "The active release filter survives one Details round trip.")
    }
}
#endif
