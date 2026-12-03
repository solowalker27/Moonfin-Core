import XCTest

#if os(iOS)
final class KidsModeUITests: XCTestCase {
    // Translates Flutter's narrow Home, Settings, and detail affordances to the native paths.
    func testKidsModeRestrictsNativeNavigationAndRequiresTheExitPIN() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--demo"]
        app.launch()

        let settings = app.tabBars.buttons["Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 12))
        settings.tap()
        let enable = app.buttons["settings.kids.enable"]
        XCTAssertTrue(enable.waitForExistence(timeout: 8))
        enable.tap()
        type("4821", in: app.secureTextFields["kids.pin"])
        type("4821", in: app.secureTextFields["kids.confirmation"])
        app.buttons["kids.submit"].tap()

        let myMedia = app.staticTexts["My Media"]
        if !myMedia.waitForExistence(timeout: 8), app.staticTexts.containing(NSPredicate(format: "label CONTAINS '-34018'")).firstMatch.exists {
            throw XCTSkip("Run the simulator tests with ad hoc signing to enable Keychain access.")
        }
        XCTAssertTrue(myMedia.exists)
        XCTAssertFalse(app.tabBars.buttons["Libraries"].exists)
        XCTAssertFalse(app.tabBars.buttons["Downloads"].exists)
        XCTAssertFalse(app.buttons["home.options"].exists)

        let movies = app.buttons["catalog.item.movies"]
        XCTAssertTrue(movies.waitForExistence(timeout: 8))
        movies.tap()
        let movie = app.buttons["catalog.item.silent-coast"]
        XCTAssertTrue(movie.waitForExistence(timeout: 8))
        movie.tap()
        XCTAssertTrue(app.buttons["detail.play"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["detail.favorite"].exists)
        XCTAssertFalse(app.buttons["detail.download"].exists)

        settings.tap()
        let exit = app.buttons["settings.kids.exit"]
        XCTAssertTrue(exit.waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["settings.quickConnect"].exists)
        exit.tap()
        type("1234", in: app.secureTextFields["kids.pin"])
        app.buttons["kids.submit"].tap()
        XCTAssertTrue(app.staticTexts["That PIN is incorrect."].waitForExistence(timeout: 8))
        XCTAssertFalse(app.tabBars.buttons["Libraries"].exists)

        type("4821", in: app.secureTextFields["kids.pin"])
        app.buttons["kids.submit"].tap()
        XCTAssertTrue(app.tabBars.buttons["Libraries"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.tabBars.buttons["Downloads"].exists)
    }

    private func type(_ value: String, in field: XCUIElement) {
        XCTAssertTrue(field.waitForExistence(timeout: 8))
        field.tap()
        field.typeText(value)
    }
}
#endif
