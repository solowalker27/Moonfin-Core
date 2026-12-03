import XCTest

#if os(iOS)
final class SiloStartupUITests: XCTestCase {
    @MainActor
    func testLastUsedHouseholdStartupRequiresFreshPasswordAndPINWhenConfigured() throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_SILO_FIXTURE_URL"] else {
            throw XCTSkip("Run this opt-in test with the local Silo fixture server.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        launch(app, behavior: "chooseEveryTime")
        if app.buttons["setup.continue"].exists { tap(app.buttons["setup.continue"]) }
        tap(app.descendants(matching: .any)["login.silo"].firstMatch)
        type(address, into: app.textFields["silo.address"])
        type("viewer", into: app.textFields["silo.username"])
        type("fixture-password", into: app.secureTextFields["silo.password"])
        tap(app.buttons["silo.signIn"])
        tap(app.buttons["silo.profile.fixture-open"])
        XCTAssertTrue(app.buttons["silo.library.1"].waitForExistence(timeout: 10))

        launch(app, behavior: "lastUsed")
        XCTAssertTrue(app.buttons["silo.library.1"].waitForExistence(timeout: 12))
        XCTAssertFalse(app.secureTextFields["silo.password"].exists)
        tap(app.descendants(matching: .any)["silo.accountMenu"].firstMatch)
        tap(app.buttons["Switch Profile"])
        tap(app.buttons["silo.profile.fixture-family"])
        type("1234", into: app.secureTextFields["silo.pin"])
        tap(app.buttons["silo.unlock"])
        XCTAssertTrue(app.buttons["silo.library.1"].waitForExistence(timeout: 10))

        launch(app, behavior: "lastUsed")
        XCTAssertTrue(app.secureTextFields["silo.pin"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.secureTextFields["silo.password"].exists)
        XCTAssertFalse(app.buttons["silo.library.1"].exists)
        type("1234", into: app.secureTextFields["silo.pin"])
        tap(app.buttons["silo.unlock"])
        XCTAssertTrue(app.buttons["silo.library.1"].waitForExistence(timeout: 10))

        launch(app, behavior: "lastUsed", requireFresh: true)
        XCTAssertTrue(app.secureTextFields["silo.password"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.secureTextFields["silo.pin"].exists)
        XCTAssertFalse(app.buttons["silo.library.1"].exists)
        type("fixture-password", into: app.secureTextFields["silo.password"])
        tap(app.buttons["silo.signIn"])
        XCTAssertTrue(app.secureTextFields["silo.pin"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["silo.library.1"].exists)
        type("1234", into: app.secureTextFields["silo.pin"])
        tap(app.buttons["silo.unlock"])
        XCTAssertTrue(app.buttons["silo.library.1"].waitForExistence(timeout: 10))

        launch(app, behavior: "chooseEveryTime")
        XCTAssertTrue(app.descendants(matching: .any)["login.silo"].firstMatch.waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["silo.library.1"].exists)
    }

    @MainActor
    private func launch(_ app: XCUIApplication, behavior: String, requireFresh: Bool = false) {
        app.terminate()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", behavior,
                               "-alwaysAuthenticateSavedProfiles", requireFresh ? "YES" : "NO"]
        app.launch()
    }

    @MainActor
    private func tap(_ element: XCUIElement) {
        XCTAssertTrue(element.waitForExistence(timeout: 10))
        element.tap()
    }

    @MainActor
    private func type(_ text: String, into element: XCUIElement) {
        tap(element)
        element.typeText(text)
    }
}
#endif
