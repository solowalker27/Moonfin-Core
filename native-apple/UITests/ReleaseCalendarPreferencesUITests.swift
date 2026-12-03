import XCTest

#if os(iOS)
final class ReleaseCalendarPreferencesUITests: XCTestCase {
    @MainActor
    func testSignedProfileCalendarVisibilityWeekStartFormatsAndEpisodeBadges() throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_CALENDAR_PREFERENCES_URL"],
              URL(string: address)?.host == "127.0.0.1" else {
            throw XCTSkip("Run with the loopback Calendar preferences fixture.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-alwaysAuthenticateSavedProfiles", "NO", "-showServerMessagesButton", "NO"]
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
        let libraries = app.tabBars.buttons["Libraries"]
        XCTAssertTrue(libraries.waitForExistence(timeout: 12), app.debugDescription)
        let home = app.tabBars.buttons["Home"]
        let homeLink = app.buttons["home.release-calendar"]
        let settings = app.tabBars.buttons["Settings"]
        let preferences = app.buttons["settings.release-calendar"]
        let screen = app.navigationBars["Release Calendar"]
        let calendarSettings = app.navigationBars["Calendar Settings"]

        selectTab(home, in: app)
        XCTAssertTrue(homeLink.waitForExistence(timeout: 12), app.debugDescription)
        homeLink.tap()
        XCTAssertTrue(screen.waitForExistence(timeout: 8), app.debugDescription)
        chooseLayout("Agenda", in: app)
        let episode = app.buttons["calendar.release.sonarr:303"]
        let cinema = app.buttons["calendar.release.radarr:401:cinema"]
        let digital = app.buttons["calendar.release.radarr:402:digital"]
        XCTAssertTrue(episode.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(episode.staticTexts["Season Premiere"].exists)
        XCTAssertTrue(cinema.exists)
        XCTAssertTrue(digital.exists)

        selectTab(settings, in: app)
        tap(preferences)
        let week = app.descendants(matching: .any)["calendar.preferences.week"].firstMatch
        XCTAssertTrue(week.waitForExistence(timeout: 8), app.debugDescription)
        week.tap()
        app.buttons["Monday"].tap()
        switchControl("calendar.preferences.badges", in: app).tap()
        tap(switchControl("calendar.preferences.release.cinema", in: app))
        calendarSettings.buttons["BackButton"].tap()

        selectTab(home, in: app)
        if !screen.exists { homeLink.tap() }
        XCTAssertTrue(episode.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(episode.staticTexts["Season Premiere"].exists)
        XCTAssertFalse(cinema.exists)
        XCTAssertTrue(digital.exists)
        chooseLayout("Month Grid", in: app)
        let weekday = app.staticTexts["calendar.weekday.0"]
        XCTAssertTrue(weekday.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(weekday.label, "Monday")
        chooseLayout("Agenda", in: app)

        selectTab(settings, in: app)
        tap(preferences)
        switchControl("calendar.preferences.navigation", in: app).tap()
        calendarSettings.buttons["BackButton"].tap()
        selectTab(libraries, in: app)
        XCTAssertFalse(app.buttons["catalog.release-calendar"].exists)
        XCTAssertFalse(app.buttons["catalog.seerr"].exists)
        selectTab(home, in: app)
        if screen.exists { screen.buttons.firstMatch.tap() }
        XCTAssertTrue(homeLink.waitForNonExistence(timeout: 8), app.debugDescription)
    }

    @MainActor
    private func selectTab(_ tab: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<3 where !tab.exists { app.swipeDown() }
        XCTAssertTrue(tab.isHittable, app.debugDescription)
        tab.tap()
    }

    @MainActor
    private func chooseLayout(_ name: String, in app: XCUIApplication) {
        let options = app.buttons["calendar.options"]
        XCTAssertTrue(options.waitForExistence(timeout: 8), app.debugDescription)
        options.tap()
        app.buttons["Calendar Layout"].tap()
        app.buttons[name].tap()
    }

    @MainActor
    private func switchControl(_ id: String, in app: XCUIApplication) -> XCUIElement {
        let control = app.switches[id]
        XCTAssertTrue(control.waitForExistence(timeout: 8), app.debugDescription)
        return control.switches.firstMatch.exists ? control.switches.firstMatch : control
    }
}
#endif
