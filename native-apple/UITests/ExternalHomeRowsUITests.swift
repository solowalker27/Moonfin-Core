import XCTest

#if os(iOS)
final class ExternalHomeRowsUITests: XCTestCase {
    @MainActor
    func testSignedExternalRowRejectsEmptyPreviewThenAddsEditsAndRemovesTheShelf() throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_CUSTOM_EXTERNAL_ROWS_URL"],
              URL(string: address)?.host == "127.0.0.1" else {
            throw XCTSkip("Run with the signed custom external rows fixture.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-alwaysAuthenticateSavedProfiles", "NO", "-showServerMessagesButton", "NO"]
        app.launch()

        func tap(_ button: XCUIElement, scroll: Bool = false) {
            if scroll {
                for _ in 0..<14 where !button.isHittable { app.swipeUp() }
            }
            XCTAssertTrue(button.waitForExistence(timeout: 8), app.debugDescription)
            button.tap()
        }

        func replace(_ field: XCUIElement, with text: String) {
            tap(field)
            if let old = field.value as? String, !old.isEmpty {
                field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: old.count))
            }
            field.typeText(text)
        }

        func manageExternalRows() {
            tap(app.buttons["home.options"])
            tap(app.buttons["Edit Home"])
            tap(app.buttons["home.external-rows.manage"], scroll: true)
        }

        func goHome() {
            app.navigationBars["External Rows"].buttons["BackButton"].tap()
            tap(app.navigationBars["Edit Home"].buttons["Done"])
        }

        func savedRow(_ title: String) -> XCUIElement {
            app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", title)).firstMatch
        }

        for (field, value) in [(app.textFields["login.address"], address),
                               (app.textFields["login.username"], "viewer")] {
            tap(field, scroll: true)
            field.typeText(value)
        }
        tap(app.buttons["login.signIn"], scroll: true)
        manageExternalRows()
        tap(app.buttons["home.external-rows.add"])
        let name = app.textFields["home.external-rows.title"]
        let reference = app.textFields["home.external-rows.reference"]
        let save = app.buttons["home.external-rows.save"]
        replace(name, with: "My Server List")
        replace(reference, with: "999")
        tap(save)
        let invalid = app.alerts["Couldn’t Validate Row"]
        XCTAssertTrue(invalid.waitForExistence(timeout: 8), app.debugDescription)
        tap(invalid.buttons["OK"])
        replace(reference, with: "55")
        tap(save)
        XCTAssertTrue(savedRow("My Server List").waitForExistence(timeout: 8), app.debugDescription)
        goHome()
        XCTAssertTrue(app.staticTexts["Original External Film"].waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertTrue(app.staticTexts["My Server List"].exists)

        manageExternalRows()
        tap(savedRow("My Server List"))
        replace(name, with: "Updated Server List")
        replace(reference, with: "56")
        tap(save)
        XCTAssertTrue(savedRow("Updated Server List").waitForExistence(timeout: 8), app.debugDescription)
        goHome()
        XCTAssertTrue(app.staticTexts["Updated External Film"].waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertFalse(app.staticTexts["My Server List"].exists)
        XCTAssertFalse(app.staticTexts["Original External Film"].exists)

        manageExternalRows()
        tap(savedRow("Updated Server List"))
        tap(app.buttons["home.external-rows.remove"], scroll: true)
        tap(app.alerts["Remove External Row"].buttons["Remove"])
        XCTAssertTrue(savedRow("Updated Server List").waitForNonExistence(timeout: 8), app.debugDescription)
        goHome()
        XCTAssertTrue(app.staticTexts["Updated Server List"].waitForNonExistence(timeout: 8), app.debugDescription)
    }
}
#endif
