import XCTest

#if os(iOS)
final class SeerrRecentDiscoveryUITests: XCTestCase {
    @MainActor
    func testReviewerCanBrowseRecentlyAddedAndOtherViewersRecentRequests() throws {
        let app = try openDiscover(username: "reviewer")
        choose("Recently Added", in: app)
        let movie = app.buttons["seerr.discovery.item.movie:74"]
        XCTAssertTrue(movie.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(movie.staticTexts["New Library Film"].exists)
        XCTAssertTrue(app.buttons["seerr.discovery.item.tv:81"].staticTexts["Fallback Library Series"].exists)

        choose("Recent Requests", in: app)
        let other = app.buttons["seerr.discovery.item.movie:87"]
        XCTAssertTrue(other.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.buttons["seerr.discovery.item.movie:85"].exists)
        other.tap()
        XCTAssertTrue(app.navigationBars["Another Viewer's Request"].waitForExistence(timeout: 8), app.debugDescription)
    }

    @MainActor
    func testRegularViewerCannotBrowseRecentlyAddedAndOnlySeesOwnRequests() throws {
        let app = try openDiscover(username: "viewer")
        let menu = app.descendants(matching: .any)["seerr.discovery.feed"].firstMatch
        XCTAssertTrue(menu.waitForExistence(timeout: 8), app.debugDescription)
        menu.tap()
        let recent = app.buttons["Recent Requests"]
        XCTAssertTrue(recent.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(app.buttons["Recently Added"].exists)
        recent.tap()

        XCTAssertTrue(app.buttons["seerr.discovery.item.movie:85"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(app.buttons["seerr.discovery.item.movie:87"].exists)
    }

    @MainActor
    private func choose(_ name: String, in app: XCUIApplication) {
        let menu = app.descendants(matching: .any)["seerr.discovery.feed"].firstMatch
        XCTAssertTrue(menu.waitForExistence(timeout: 8), app.debugDescription)
        menu.tap()
        let option = app.buttons[name]
        XCTAssertTrue(option.waitForExistence(timeout: 8), app.debugDescription)
        option.tap()
    }

    @MainActor
    private func openDiscover(username: String) throws -> XCUIApplication {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_SEERR_RECENT_DISCOVER_FIXTURE_URL"],
              URL(string: address)?.host == "127.0.0.1" else {
            throw XCTSkip("Run with the loopback Seerr recent Discover fixture.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-alwaysAuthenticateSavedProfiles", "NO", "-showServerMessagesButton", "NO"]
        app.launch()

        func tap(_ element: XCUIElement) {
            for _ in 0..<7 where !element.isHittable { app.swipeUp() }
            XCTAssertTrue(element.isHittable, app.debugDescription)
            element.tap()
        }

        for (field, value) in [(app.textFields["login.address"], address),
                               (app.textFields["login.username"], username)] {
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
        XCTAssertTrue(app.buttons["seerr.discovery.item.movie:4"].waitForExistence(timeout: 8), app.debugDescription)
        return app
    }
}
#endif
