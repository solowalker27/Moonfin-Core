import XCTest

#if os(iOS)
final class SeerrDiscoveryPreferencesUITests: XCTestCase {
    @MainActor
    func testAdultVisibilityDefaultsOnAndOptOutIsConfinedToTheSignedInProfile() throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_SEERR_DISCOVERY_PREFERENCES_URL"],
              URL(string: address)?.host == "127.0.0.1" else {
            throw XCTSkip("Run with the loopback Seerr Discover preferences fixture.")
        }
        continueAfterFailure = false
        let first = openDiscover(address: address, username: "alpha")
        assertHidden(on: first)

        let shelves = first.buttons["seerr.shelves"]
        XCTAssertTrue(shelves.waitForExistence(timeout: 8), first.debugDescription)
        shelves.tap()
        let picks = first.buttons["seerr.shelf.8"]
        XCTAssertTrue(picks.waitForExistence(timeout: 8), first.debugDescription)
        picks.tap()
        XCTAssertTrue(first.buttons["seerr.related.item.movie:41"].waitForExistence(timeout: 8), first.debugDescription)
        XCTAssertFalse(first.buttons["seerr.related.item.movie:42"].exists)
        XCTAssertFalse(first.buttons["seerr.related.item.movie:43"].exists)
        first.navigationBars["Fixture Picks"].buttons.firstMatch.tap()
        first.navigationBars["Server Shelves"].buttons.firstMatch.tap()

        let filter = preferenceToggle(in: first)
        XCTAssertEqual(filter.value as? String, "1")
        filter.tap()
        XCTAssertEqual(filter.value as? String, "0")
        first.navigationBars["Discover Settings"].buttons.firstMatch.tap()
        XCTAssertTrue(first.buttons["seerr.discovery.item.movie:42"].waitForExistence(timeout: 8), first.debugDescription)
        XCTAssertTrue(first.buttons["seerr.discovery.item.movie:43"].exists)
        XCTAssertFalse(first.buttons["seerr.discovery.item.movie:44"].exists)
        first.terminate()

        let second = openDiscover(address: address, username: "beta")
        assertHidden(on: second)
        XCTAssertEqual(preferenceToggle(in: second).value as? String, "1")
    }

    @MainActor
    private func assertHidden(on app: XCUIApplication) {
        XCTAssertTrue(app.buttons["seerr.discovery.item.movie:41"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(app.buttons["seerr.discovery.item.movie:42"].exists)
        XCTAssertFalse(app.buttons["seerr.discovery.item.movie:43"].exists)
        XCTAssertFalse(app.buttons["seerr.discovery.item.movie:44"].exists)
    }

    @MainActor
    private func preferenceToggle(in app: XCUIApplication) -> XCUIElement {
        let settings = app.buttons["seerr.discovery.settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 8), app.debugDescription)
        settings.tap()
        let toggle = app.switches["seerr.discovery.hideAdult"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 8), app.debugDescription)
        return toggle.switches.firstMatch.exists ? toggle.switches.firstMatch : toggle
    }

    @MainActor
    private func openDiscover(address: String, username: String) -> XCUIApplication {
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
        return app
    }
}
#endif
