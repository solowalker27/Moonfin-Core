import XCTest

#if os(iOS)
final class SeerrDetailsUITests: XCTestCase {
    @MainActor
    func testRegionalProvidersRelatedPagesAndPersonCredits() throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_SEERR_DETAILS_FIXTURE_URL"],
              URL(string: address)?.host == "127.0.0.1" else { throw XCTSkip("Run with the loopback Seerr details fixture.") }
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

        let title = app.buttons["seerr.discovery.item.movie:42"]
        XCTAssertTrue(title.waitForExistence(timeout: 8), app.debugDescription)
        title.tap()

        func scrollTo(_ element: XCUIElement) {
            for _ in 0..<4 where !element.isHittable { app.swipeUp() }
            XCTAssertTrue(element.waitForExistence(timeout: 8), app.debugDescription)
        }

        let provider = app.descendants(matching: .any)["seerr.provider.101"].firstMatch
        scrollTo(provider)
        XCTAssertTrue(app.staticTexts["Canadian Service"].exists)
        XCTAssertTrue(app.descendants(matching: .any)["seerr.provider.source"].firstMatch.exists)
        XCTAssertFalse(app.staticTexts["UK Service"].exists)

        let person = app.buttons["seerr.credit.91"].firstMatch
        scrollTo(person)
        person.tap()
        XCTAssertTrue(app.staticTexts["A fixture biography."].waitForExistence(timeout: 8), app.debugDescription)
        let credit = app.buttons["seerr.related.item.movie:84"]
        scrollTo(credit)
        XCTAssertTrue(app.staticTexts["An Acting Credit"].exists)
        app.navigationBars["Fixture Actor"].buttons.firstMatch.tap()

        let more = app.buttons["All Recommendations"]
        scrollTo(more)
        more.tap()
        let firstTitle = app.buttons["seerr.related.item.movie:70"]
        XCTAssertTrue(firstTitle.waitForExistence(timeout: 8), app.debugDescription)
        let next = app.buttons["seerr.related.more"]
        scrollTo(next)
        next.tap()
        let secondTitle = app.buttons["seerr.related.item.movie:71"]
        XCTAssertTrue(secondTitle.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(app.staticTexts["Hidden Result"].exists)
        secondTitle.tap()
        XCTAssertTrue(app.navigationBars["Second Recommendation"].waitForExistence(timeout: 8), app.debugDescription)
    }
}
#endif
