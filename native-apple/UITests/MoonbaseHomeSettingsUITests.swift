import XCTest

#if os(iOS)
final class MoonbaseHomeSettingsUITests: XCTestCase {
    @MainActor
    func testSignedSyncSkipsStaleRevisionThenImportsAndAppendsExactlyOnce() async throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_HOME_SETTINGS_SYNC_URL"],
              let base = URL(string: address), base.host == "127.0.0.1" else {
            throw XCTSkip("Run with the signed Moonbase Home settings fixture.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-alwaysAuthenticateSavedProfiles", "NO", "-showServerMessagesButton", "NO"]
        app.launch()

        func tap(_ element: XCUIElement, scrolling: Bool = false) {
            if scrolling {
                for _ in 0..<15 where !element.isHittable { app.swipeUp() }
            }
            XCTAssertTrue(element.waitForExistence(timeout: 10), app.debugDescription)
            element.tap()
        }

        func writeCount() async throws -> Int {
            let (data, _) = try await URLSession.shared.data(from: base.appendingPathComponent("fixture/state"))
            return try JSONDecoder().decode([String: Int].self, from: data)["writes"] ?? 0
        }

        for (field, value) in [(app.textFields["login.address"], address),
                               (app.textFields["login.username"], "viewer")] {
            tap(field, scrolling: true)
            field.typeText(value)
        }
        tap(app.buttons["login.signIn"], scrolling: true)
        tap(app.buttons["home.options"])
        tap(app.buttons["Edit Home"])
        tap(app.buttons["home.external-rows.manage"], scrolling: true)
        tap(app.buttons["home.external-rows.add"])
        let name = app.textFields["home.external-rows.title"]
        tap(name)
        name.typeText("Phone Picks")
        let reference = app.textFields["home.external-rows.reference"]
        tap(reference)
        reference.typeText("55")
        tap(app.buttons["home.external-rows.save"])
        let sync = app.buttons["home.external-rows.sync"]
        tap(sync)
        let conflict = app.alerts["Couldn’t Sync External Rows"]
        XCTAssertTrue(conflict.waitForExistence(timeout: 10), app.debugDescription)
        let initialWrites = try await writeCount()
        XCTAssertEqual(initialWrites, 0)
        tap(conflict.buttons["OK"])

        tap(sync)
        let serverRow = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Server Picks")).firstMatch
        XCTAssertTrue(serverRow.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Imported 1 row. Published 1 new row."].waitForExistence(timeout: 8), app.debugDescription)
        let successfulWrites = try await writeCount()
        XCTAssertEqual(successfulWrites, 1)
        tap(sync)
        XCTAssertTrue(app.staticTexts["External rows are up to date."].waitForExistence(timeout: 10), app.debugDescription)
        let idempotentWrites = try await writeCount()
        XCTAssertEqual(idempotentWrites, 1)
    }
}
#endif
