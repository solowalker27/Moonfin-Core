import XCTest

#if os(iOS)
final class SeerrRequestCreationUITests: XCTestCase {
    @MainActor
    func testRequestUsesProven4KAndOnlyEligibleSeasonsWithinQuota() throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_SEERR_REQUEST_FIXTURE_URL"],
              URL(string: address)?.host == "127.0.0.1" else { throw XCTSkip("Run with the loopback Seerr request fixture.") }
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
        let movie = app.buttons["seerr.discovery.item.movie:62"]
        XCTAssertTrue(movie.waitForExistence(timeout: 8), app.debugDescription)
        movie.tap()
        XCTAssertTrue(app.buttons["seerr.title.watchlist"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(app.buttons["seerr.request.hd"].exists)
        XCTAssertFalse(app.buttons["seerr.request.4k"].exists)
        app.navigationBars["Fixture Film"].buttons.firstMatch.tap()

        let series = app.buttons["seerr.discovery.item.tv:42"]
        XCTAssertTrue(series.waitForExistence(timeout: 8), app.debugDescription)
        series.tap()
        let ultraHD = app.buttons["seerr.request.4k"]
        XCTAssertTrue(ultraHD.waitForExistence(timeout: 10), app.debugDescription)
        ultraHD.tap()
        let send = app.buttons["seerr.request.send"]
        XCTAssertTrue(send.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Remaining Quota, 1 season"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(send.isEnabled)
        let all = app.switches["seerr.request.all"]
        XCTAssertTrue(all.waitForExistence(timeout: 8), app.debugDescription)
        all.switches.firstMatch.tap()

        XCTAssertFalse(app.switches["seerr.request.season.1"].exists)
        let secondSeason = app.switches["seerr.request.season.2"]
        XCTAssertTrue(secondSeason.waitForExistence(timeout: 8), app.debugDescription)
        secondSeason.switches.firstMatch.tap()
        XCTAssertTrue(send.isEnabled)
        send.tap()
        XCTAssertTrue(app.descendants(matching: .any)["seerr.request.sent"].firstMatch.waitForExistence(timeout: 8), app.debugDescription)
    }
}
#endif
