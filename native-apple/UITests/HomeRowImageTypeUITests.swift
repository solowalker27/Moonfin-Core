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
    func testMoonbaseRefreshesAndPersistsArtworkForTheSignedInProfile() throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_HOME_ROW_SYNC_FIXTURE_URL"],
              let url = URL(string: address), url.host == "127.0.0.1" else {
            throw XCTSkip("Run with the authenticated Moonbase Home artwork settings fixture.")
        }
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
        XCTAssertTrue(item.waitForExistence(timeout: 15))
        let posterWidth = item.frame.width
        openImageTypes(in: app)

        let sync = app.switches["home.imageTypes.sync"]
        XCTAssertTrue(sync.waitForExistence(timeout: 10))
        XCTAssertEqual(sync.value as? String, "0")
        sync.coordinate(withNormalizedOffset: CGVector(dx: 0.91, dy: 0.5)).tap()
        XCTAssertEqual(sync.value as? String, "1")
        let picker = app.descendants(matching: .any)["home.imageTypes.row.builtin:latest"].firstMatch
        waitForValue("Thumbnail", of: picker)
        tap(app.navigationBars["Image Type per Row"].buttons["BackButton"], in: app)
        tap(app.buttons["Done"], in: app)
        XCTAssertTrue(item.waitForExistence(timeout: 8))
        XCTAssertGreaterThan(item.frame.width, posterWidth * 1.3)

        openImageTypes(in: app)
        tap(picker, in: app)
        tap(app.buttons["Banner"], in: app)
        waitForValue("Banner", of: picker)
        tap(app.navigationBars["Image Type per Row"].buttons["BackButton"], in: app)
        tap(app.buttons["Done"], in: app)
        XCTAssertTrue(item.waitForExistence(timeout: 8))
        XCTAssertGreaterThan(item.frame.width, posterWidth * 1.3)
        tap(item, in: app)
        XCTAssertTrue(app.staticTexts["Row Artwork Film"].waitForExistence(timeout: 8))
    }

    @MainActor
    private func openImageTypes(in app: XCUIApplication) {
        for _ in 0..<5 { app.swipeDown() }
        tap(app.buttons["home.options"], in: app)
        tap(app.buttons["Edit Home"], in: app)
        tap(app.buttons["home.imageTypes"], in: app)
    }

    @MainActor
    private func waitForValue(_ value: String, of picker: XCUIElement) {
        let expectation = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == true AND label ENDSWITH %@", value), object: picker
        )
        XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: 12), .completed, picker.debugDescription)
    }

    @MainActor
    private func tap(_ item: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<9 where !item.isHittable { app.swipeUp() }
        XCTAssertTrue(item.waitForExistence(timeout: 10), item.debugDescription)
        item.tap()
    }
}
#endif
