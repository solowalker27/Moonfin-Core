import Foundation
import XCTest

#if os(iOS)
final class TitleMetadataEditorUITests: XCTestCase {
    @MainActor
    func testAdministratorEditsTitleAndRefetchesItsDetailWithoutRevertingAnotherEdit() async throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_METADATA_FIXTURE_URL"],
              let url = URL(string: address), url.host == "127.0.0.1" else {
            throw XCTSkip("Run this opt-in test with the local title metadata fixture.")
        }

        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-alwaysAuthenticateSavedProfiles", "NO"]
        app.launch()
        signIn(to: url, in: app)
        tap(app.tabBars.buttons["Search"])

        let search = app.searchFields.firstMatch
        tap(search)
        search.typeText("Alien")
        tap(app.buttons["Alien"])
        tap(app.buttons["detail.moreActions"])
        tap(app.buttons["Edit Metadata"])

        let title = app.textFields["metadata.field.Name"]
        XCTAssertTrue(title.waitForExistence(timeout: 10))
        XCTAssertEqual(title.value as? String, "Alien")
        title.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        title.typeText(" Restored")
        XCTAssertEqual(title.value as? String, "Alien Restored")
        _ = try await URLSession.shared.data(from: url.appendingPathComponent("concurrent-edit"))
        tap(app.buttons["metadata.save"])

        XCTAssertTrue(app.staticTexts["Alien Restored"].waitForExistence(timeout: 12))
        XCTAssertTrue(app.staticTexts["Another administrator updated this overview."].exists)
        XCTAssertFalse(app.buttons["metadata.save"].exists)
    }

    @MainActor
    private func signIn(to url: URL, in app: XCUIApplication) {
        let address = app.textFields["login.address"]
        let username = app.textFields["login.username"]
        let password = app.secureTextFields["login.password"]
        for (field, value) in [(address, url.absoluteString), (username, "editor"), (password, "fixture-password")] {
            scroll(to: field, in: app)
            tap(field)
            field.typeText(value)
        }
        let signIn = app.buttons["login.signIn"]
        scroll(to: signIn, in: app)
        tap(signIn)
        XCTAssertTrue(address.waitForNonExistence(timeout: 12))
        let postponePasswordSave = app.sheets["Save Password?"].buttons["Not Now"]
        if postponePasswordSave.waitForExistence(timeout: 3) { postponePasswordSave.tap() }
        XCTAssertTrue(app.tabBars.buttons["Home"].waitForExistence(timeout: 12))
    }

    @MainActor
    private func scroll(to element: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<5 where !element.isHittable { app.swipeUp() }
    }

    @MainActor
    private func tap(_ element: XCUIElement) {
        XCTAssertTrue(element.waitForExistence(timeout: 10), "Expected \(element)")
        element.tap()
    }
}
#endif
