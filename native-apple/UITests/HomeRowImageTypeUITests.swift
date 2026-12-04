import XCTest

#if os(iOS)
final class HomeRowImageTypeUITests: XCTestCase {
    @MainActor
    func testAuthenticatedImageTypeChangesThePickedClassicRowAndOpensItsTitle() throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_HOME_ROW_IMAGE_FIXTURE_URL"],
              let url = URL(string: address), url.host == "127.0.0.1" else {
            throw XCTSkip("Run with the authenticated Home row artwork fixture.")
        }
        let choice = ProcessInfo.processInfo.environment["MOONFIN_HOME_ROW_FIXTURE_IMAGE"] == "thumb" ? "Thumbnail" : "Banner"
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-homeRowsStyle", "v1"]
        app.launch()
        let addressField = app.textFields["login.address"]
        tap(addressField, in: app)
        addressField.typeText(url.appendingPathComponent("scope").absoluteString)
        let username = app.textFields["login.username"]
        tap(username, in: app)
        username.typeText("fixture-viewer")
        tap(app.buttons["login.signIn"], in: app)

        let item = app.buttons["catalog.item.row-art"].firstMatch
        for _ in 0..<5 where !item.isHittable { app.swipeUp() }
        XCTAssertTrue(item.waitForExistence(timeout: 12))
        let posterWidth = item.frame.width
        for _ in 0..<5 { app.swipeDown() }
        tap(app.buttons["home.options"], in: app)
        tap(app.buttons["Edit Home"], in: app)
        tap(app.buttons["home.imageTypes"], in: app)
        let picker = app.descendants(matching: .any)["home.imageTypes.row.builtin:latest"].firstMatch
        tap(picker, in: app)
        tap(app.buttons[choice], in: app)
        let optionsBack = app.navigationBars["Image Type per Row"].buttons["BackButton"]
        tap(optionsBack, in: app)
        tap(app.buttons["Done"], in: app)
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 8))
        XCTAssertTrue(item.waitForExistence(timeout: 8))
        XCTAssertGreaterThan(item.frame.width, posterWidth * 1.3)
        tap(item, in: app)
        XCTAssertTrue(app.navigationBars["Details"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["Row Artwork Film"].waitForExistence(timeout: 8))
    }

    @MainActor
    private func tap(_ item: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<9 where !item.isHittable { app.swipeUp() }
        XCTAssertTrue(item.waitForExistence(timeout: 10), item.debugDescription)
        item.tap()
    }
}
#endif
