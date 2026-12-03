import XCTest

#if os(iOS)
final class SeerrCompanyDiscoveryUITests: XCTestCase {
    @MainActor
    func testStudioAndNetworkDirectoriesPageFromAuthenticatedDiscoverAndOpenTitles() throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_SEERR_COMPANY_DISCOVER_FIXTURE_URL"],
              URL(string: address)?.host == "127.0.0.1" else {
            throw XCTSkip("Run with the loopback Seerr company Discover fixture.")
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

        let studios = app.buttons["seerr.discovery.studios"]
        XCTAssertTrue(studios.waitForExistence(timeout: 8), app.debugDescription)
        studios.tap()
        tap(app.buttons["seerr.company.studio:41077"])
        let firstFilm = app.buttons["seerr.related.item.movie:601"]
        XCTAssertTrue(firstFilm.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(app.buttons["seerr.related.item.tv:801"].exists)
        XCTAssertFalse(app.buttons["seerr.related.item.movie:602"].exists)
        let more = app.buttons["seerr.company.more"]
        XCTAssertTrue(more.waitForExistence(timeout: 8), app.debugDescription)
        more.tap()
        let retry = app.buttons["Try Again"]
        XCTAssertTrue(retry.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(firstFilm.exists)
        retry.tap()
        let secondFilm = app.buttons["seerr.related.item.movie:603"]
        XCTAssertTrue(secondFilm.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(more.exists)
        XCTAssertEqual(app.buttons.matching(identifier: "seerr.related.item.movie:601").count, 1)
        secondFilm.tap()
        XCTAssertTrue(app.navigationBars["Closing Reel"].waitForExistence(timeout: 8), app.debugDescription)
        app.navigationBars["Closing Reel"].buttons.firstMatch.tap()
        app.navigationBars["A24"].buttons.firstMatch.tap()
        app.navigationBars["Studios"].buttons.firstMatch.tap()

        let networks = app.buttons["seerr.discovery.networks"]
        XCTAssertTrue(networks.waitForExistence(timeout: 8), app.debugDescription)
        networks.tap()
        let netflix = app.buttons["seerr.company.network:213"]
        XCTAssertTrue(netflix.waitForExistence(timeout: 8), app.debugDescription)
        netflix.tap()
        XCTAssertTrue(app.buttons["seerr.related.item.tv:801"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(more.waitForExistence(timeout: 8), app.debugDescription)
        more.tap()
        let nextSeries = app.buttons["seerr.related.item.tv:803"]
        XCTAssertTrue(nextSeries.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(more.exists)
        nextSeries.tap()
        XCTAssertTrue(app.navigationBars["Network Finale"].waitForExistence(timeout: 8), app.debugDescription)
    }
}
#endif
