import XCTest

#if os(iOS)
final class ReleaseCalendarActionsUITests: XCTestCase {
    @MainActor
    func testSignedCalendarPlaysTheAuthenticatedAssetAndOpensBothSeerrKinds() async throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_CALENDAR_ACTIONS_URL"],
              let base = URL(string: address), base.host == "127.0.0.1" else {
            throw XCTSkip("Run with the Calendar action loopback fixture.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-alwaysAuthenticateSavedProfiles", "NO", "-showServerMessagesButton", "NO",
                               "-calendarScope", "everything", "-calendarSpoilerSafe", "YES",
                               "-calendarIncludeUnmonitored", "YES"]
        app.launch()

        func tap(_ element: XCUIElement) {
            for _ in 0..<8 where !element.isHittable { app.swipeUp() }
            XCTAssertTrue(element.isHittable, app.debugDescription)
            element.tap()
        }

        func back(from title: String) {
            app.navigationBars[title].buttons["BackButton"].tap()
        }

        func receipt() async throws -> [String: Int] {
            let (data, _) = try await URLSession.shared.data(from: base.appendingPathComponent("fixture/state"))
            return try JSONDecoder().decode([String: Int].self, from: data)
        }

        func waitForStream(after count: Int) async throws -> Int {
            for _ in 0..<16 {
                if let current = try await receipt()["mediaRequests"], current > count { return current }
                try await Task.sleep(for: .milliseconds(250))
            }
            XCTFail("Calendar Play failed to stream the authenticated fixture video.")
            return count
        }

        for (field, value) in [(app.textFields["login.address"], address),
                               (app.textFields["login.username"], "viewer")] {
            tap(field)
            field.typeText(value)
        }
        tap(app.buttons["login.signIn"])
        XCTAssertTrue(app.tabBars.buttons["Home"].waitForExistence(timeout: 12), app.debugDescription)
        let calendar = app.buttons["home.release-calendar"]
        XCTAssertTrue(calendar.waitForExistence(timeout: 12), app.debugDescription)
        calendar.tap()
        let options = app.buttons["calendar.options"]
        XCTAssertTrue(options.waitForExistence(timeout: 8), app.debugDescription)
        options.tap()
        app.buttons["Calendar Layout"].tap()
        app.buttons["Agenda"].tap()
        if UIDevice.current.userInterfaceIdiom == .phone {
            options.tap()
            tap(app.buttons["Spoiler Safe"])
            options.tap()
            tap(app.buttons["Include Unmonitored"])
        }

        let ready = app.buttons["calendar.release.radarr:101:digital"]
        XCTAssertTrue(ready.waitForExistence(timeout: 8), app.debugDescription)
        ready.tap()
        let play = app.buttons["calendar.action.play"]
        XCTAssertTrue(play.waitForExistence(timeout: 8), app.debugDescription)
        let open = app.buttons["calendar.action.details"]
        open.tap()
        XCTAssertTrue(app.navigationBars["Details"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Calendar Library Film"].exists)
        back(from: "Details")
        let baseline = try await receipt()["mediaRequests"] ?? 0
        play.tap()
        let manualStream = try await waitForStream(after: baseline)
        let close = app.revealPlayerCloseControl()
        XCTAssertTrue(close.waitForExistence(timeout: 8), app.debugDescription)
        close.tap()
        back(from: "Ready Film")

        tap(app.buttons["calendar.release.radarr:42:digital"])
        let seerrDetails = app.buttons["calendar.action.seerr-details"]
        XCTAssertTrue(seerrDetails.waitForExistence(timeout: 8), app.debugDescription)
        seerrDetails.tap()
        XCTAssertTrue(app.staticTexts["Authenticated film details."].waitForExistence(timeout: 8), app.debugDescription)
        app.navigationBars.buttons["BackButton"].firstMatch.tap()
        back(from: "Missing Film")

        tap(app.buttons["calendar.release.sonarr:105"])
        XCTAssertFalse(app.staticTexts["Keep the Episode Plot Hidden"].exists)
        let request = app.buttons["calendar.action.seerr-request"]
        XCTAssertTrue(request.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.buttons["calendar.action.details"].exists)
        request.tap()
        XCTAssertTrue(app.staticTexts["Authenticated series details."].waitForExistence(timeout: 8), app.debugDescription)
        app.navigationBars.buttons["BackButton"].firstMatch.tap()
        back(from: "Unmonitored Series")

        options.tap()
        app.buttons["Calendar Settings"].tap()
        let selection = app.buttons["calendar.preferences.selection"]
        tap(selection)
        app.buttons["Play"].tap()
        app.navigationBars["Calendar Settings"].buttons["Done"].tap()
        tap(ready)
        _ = try await waitForStream(after: manualStream)
        XCTAssertTrue(app.revealPlayerCloseControl().waitForExistence(timeout: 8), app.debugDescription)
        let final = try await receipt()
        XCTAssertGreaterThanOrEqual(final["verifiedItem"] ?? 0, 2)
        XCTAssertEqual(final["seerrMovie"], 1)
        XCTAssertEqual(final["seerrTV"], 1)
        close.tap()
        XCTAssertTrue(open.waitForExistence(timeout: 8), app.debugDescription)
    }
}
#endif
