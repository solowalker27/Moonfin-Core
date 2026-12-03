import XCTest

#if os(iOS)
final class SeerrCollectionUITests: XCTestCase {
    @MainActor
    func testNavigatesRealCollectionAndSubmitsQualifiedMoviesWithPartialSuccess() throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_SEERR_COLLECTION_FIXTURE_URL"],
              URL(string: address)?.host == "127.0.0.1" else {
            throw XCTSkip("Run with the loopback Seerr collection fixture.")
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
                               (app.textFields["login.username"], "collector")] {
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
        let collection = app.buttons["seerr.title.collection"]
        XCTAssertTrue(collection.waitForExistence(timeout: 8), app.debugDescription)
        tap(collection)
        XCTAssertTrue(app.navigationBars["Harbor Films"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.buttons["seerr.collection.movie.64"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(app.buttons["seerr.collection.movie.72"].exists)
        let request = app.buttons["seerr.collection.request"]
        XCTAssertTrue(request.waitForExistence(timeout: 8), app.debugDescription)
        tap(request)

        let quality = app.buttons["seerr.collection.quality"]
        XCTAssertTrue(quality.waitForExistence(timeout: 8), app.debugDescription)
        quality.tap()
        app.buttons["4K"].tap()
        XCTAssertTrue(app.staticTexts["Remaining Quota, 2 movies"].waitForExistence(timeout: 8), app.debugDescription)

        let send = app.buttons["seerr.collection.send"]
        XCTAssertTrue(send.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(send.isEnabled)
        send.tap()

        let result = app.staticTexts["1 of 2 Requests Accepted"]
        XCTAssertTrue(result.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.staticTexts["This request exceeds the remaining quota."].exists)
        let requested = app.buttons["seerr.collection.movie.66"]
        XCTAssertTrue(requested.staticTexts["4K Requested"].waitForExistence(timeout: 8), app.debugDescription)
    }
}
#endif
