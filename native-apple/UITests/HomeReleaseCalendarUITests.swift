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

    @MainActor
    func testUpcomingSeeAllOpensCurrentMonthAndPreservesHomeAndCountdown() throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_CALENDAR_COUNTDOWN_FIXTURE_URL"],
              URL(string: address)?.host == "127.0.0.1" else { throw XCTSkip("Run with the loopback calendar fixture.") }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-alwaysAuthenticateSavedProfiles", "NO", "-showServerMessagesButton", "NO",
                               "-calendarScope", "everything", "-calendarSpoilerSafe", "NO"]
        app.launch()

        func tap(_ element: XCUIElement) {
            for _ in 0..<6 where !element.isHittable { app.swipeUp() }
            XCTAssertTrue(element.isHittable)
            element.tap()
        }

        for (field, value) in [(app.textFields["login.address"], address),
                               (app.textFields["login.username"], "viewer")] {
            tap(field)
            field.typeText(value)
        }
        tap(app.buttons["login.signIn"])
        let home = app.tabBars.buttons["Home"]
        XCTAssertTrue(home.waitForExistence(timeout: 12))
        home.tap()
        let calendarShortcut = app.buttons["home.release-calendar"]
        XCTAssertTrue(calendarShortcut.waitForExistence(timeout: 12))
        tap(calendarShortcut)
        let calendar = app.navigationBars["Release Calendar"]
        let calendarOptions = app.buttons["calendar.options"]
        XCTAssertTrue(calendarOptions.waitForExistence(timeout: 8))
        tap(calendarOptions)
        tap(app.buttons["Calendar Layout"])
        tap(app.buttons["Countdown"])
        let countdown = app.staticTexts["calendar.countdown.timer"]
        XCTAssertTrue(countdown.waitForExistence(timeout: 8), "The regular calendar starts in the viewer’s Countdown layout.")
        tap(calendar.buttons["BackButton"])

        let homeOptions = app.buttons["home.options"]
        XCTAssertTrue(homeOptions.waitForExistence(timeout: 8))
        tap(homeOptions)
        tap(app.buttons["Edit Home"])
        let upcomingToggle = app.switches["Upcoming TV Shows"].firstMatch
        tap(upcomingToggle.switches.firstMatch)
        tap(app.buttons["Done"])

        let episode = app.buttons["home.calendar.release.sonarr:31"]
        let seeAll = app.buttons["home.calendar.all.calendar:shows"]
        XCTAssertTrue(episode.waitForExistence(timeout: 12))
        tap(seeAll)
        let weekday = app.staticTexts["calendar.weekday.0"]
        XCTAssertTrue(weekday.waitForExistence(timeout: 8), "Upcoming See All opens the full month grid.")
        XCTAssertFalse(countdown.exists)

        let now = Date.now
        let dateLabel = Date.FormatStyle.dateTime.weekday().month().day()
        let today = app.buttons[now.formatted(dateLabel)].firstMatch
        XCTAssertTrue(today.waitForExistence(timeout: 8))
        XCTAssertTrue(today.isSelected, "The full calendar opens with today selected.")
        let tomorrow = now.addingTimeInterval(24 * 60 * 60)
        if !Calendar.current.isDate(tomorrow, equalTo: now, toGranularity: .month) {
            tap(app.buttons["Next Month"])
        }
        tap(app.buttons[tomorrow.formatted(dateLabel)].firstMatch)
        let chosenRelease = app.buttons["calendar.release.sonarr:31"]
        XCTAssertTrue(chosenRelease.waitForExistence(timeout: 8))
        tap(chosenRelease)
        let detail = app.navigationBars["Tomorrow Series"]
        XCTAssertTrue(detail.waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["The Next Release"].exists)
        tap(detail.buttons["BackButton"])
        tap(calendar.buttons["BackButton"])
        XCTAssertTrue(seeAll.waitForExistence(timeout: 8), "One Back from the full calendar returns to the Home shelf.")
        XCTAssertTrue(seeAll.isHittable, "Home returns to the same shelf position.")
        XCTAssertTrue(episode.exists)

        tap(calendarShortcut)
        XCTAssertTrue(countdown.waitForExistence(timeout: 8), "The general Calendar shortcut keeps the viewer’s Countdown layout.")
        XCTAssertFalse(weekday.exists)
    }

}
#endif
