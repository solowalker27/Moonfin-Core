import XCTest

#if os(iOS)
final class SiloCuratedHomeUITests: XCTestCase {
    @MainActor
    func testEnablingCuratedRowOpensItsServerTitle() throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_SILO_FIXTURE_URL"],
              URL(string: address)?.host == "127.0.0.1" else {
            throw XCTSkip("Run this opt-in test with the local Silo fixture server.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime"]
        app.launch()
        tap(app.descendants(matching: .any)["login.silo"].firstMatch)
        type(address, into: app.textFields["silo.address"])
        type("viewer", into: app.textFields["silo.username"])
        type("fixture-password", into: app.secureTextFields["silo.password"])
        tap(app.buttons["silo.signIn"])
        let postponePasswordSave = app.sheets["Save Password?"].buttons["Not Now"]
        if postponePasswordSave.waitForExistence(timeout: 4) { postponePasswordSave.tap() }
        tap(app.buttons["silo.profile.fixture-open"])
        let editHome = app.buttons["silo.editHome"]
        XCTAssertTrue(editHome.waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["Fixture Movie"].exists)
        editHome.tap()
        let hiddenGems = app.switches["Hidden Gems"]
        XCTAssertTrue(hiddenGems.waitForExistence(timeout: 10), app.debugDescription)
        let control = hiddenGems.switches.firstMatch
        if control.exists { control.tap() }
        else { hiddenGems.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap() }
        XCTAssertEqual((control.exists ? control : hiddenGems).value as? String, "1", app.debugDescription)
        tap(app.buttons["Done"])
        tap(app.buttons["Fixture Movie"])
        XCTAssertTrue(app.staticTexts["A short native playback fixture."].waitForExistence(timeout: 10))
    }

    @MainActor
    private func tap(_ element: XCUIElement) {
        XCTAssertTrue(element.waitForExistence(timeout: 10), element.debugDescription)
        element.tap()
    }

    @MainActor
    private func type(_ value: String, into field: XCUIElement) {
        tap(field)
        field.typeText(value)
    }
}
#endif
