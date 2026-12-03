import XCTest

#if os(iOS)
final class ClientCertificateUITests: XCTestCase {
    @MainActor
    func testCertificateImportIsAvailableForHTTPSOnly() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-alwaysAuthenticateSavedProfiles", "NO"]
        app.launch()
        let address = app.textFields["login.address"]
        if !address.waitForExistence(timeout: 5) {
            for _ in 0..<16 {
                if address.exists { break }
                app.swipeUp()
            }
        }
        XCTAssertTrue(address.waitForExistence(timeout: 8))
        address.tap()
        address.typeText("http://127.0.0.1:8443")
        XCTAssertFalse(app.buttons["login.clientCertificate"].exists)
        address.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: "http://127.0.0.1:8443".count))
        address.typeText("https://127.0.0.1:8443")
        let row = app.buttons["login.clientCertificate"]
        XCTAssertTrue(row.waitForExistence(timeout: 8))
        row.tap()
        XCTAssertTrue(app.buttons["clientCertificate.chooseFile"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["clientCertificate.origin"].exists)
        XCTAssertFalse(app.buttons["clientCertificate.save"].isEnabled)
    }
}
#endif
