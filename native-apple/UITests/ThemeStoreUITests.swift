#if os(iOS)
import XCTest

final class ThemeStoreUITests: XCTestCase {
    func testLiveCommunityThemeCanBeSavedAppliedRestoredAndRemoved() throws {
        guard ProcessInfo.processInfo.environment["MOONFIN_LIVE_THEME_STORE"] == "1" else {
            throw XCTSkip("Run with the opt-in live Theme Store catalog.")
        }
        let app = XCUIApplication()
        app.launchArguments = ["--demo"]
        app.launch()

        openStore(app)
        var saved = app.buttons["themeStore.saved.dracula"]
        if saved.exists { remove(saved, in: app) }

        let dracula = app.buttons["themeStore.catalog.dracula"]
        XCTAssertTrue(dracula.waitForExistence(timeout: 18))
        if !dracula.isHittable { app.swipeUp() }
        dracula.tap()
        let install = app.buttons["Save and Apply"]
        XCTAssertTrue(install.waitForExistence(timeout: 18))
        install.tap()
        XCTAssertTrue(app.staticTexts["Active Theme"].waitForExistence(timeout: 8))

        app.terminate()
        app.launch()
        openStore(app)
        XCTAssertTrue(app.descendants(matching: .any)["themeStore.selected"].firstMatch.waitForExistence(timeout: 10))
        saved = app.buttons["themeStore.saved.dracula"]
        remove(saved, in: app)
        XCTAssertFalse(app.buttons["themeStore.saved.dracula"].exists)
    }

    private func openStore(_ app: XCUIApplication) {
        let settings = app.tabBars.buttons["Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 10))
        settings.tap()
        let store = app.buttons["settings.themeStore"]
        if !store.isHittable { app.swipeUp() }
        XCTAssertTrue(store.waitForExistence(timeout: 10))
        store.tap()
    }

    private func remove(_ saved: XCUIElement, in app: XCUIApplication) {
        XCTAssertTrue(saved.waitForExistence(timeout: 8))
        saved.tap()
        let button = app.buttons["Remove Theme"]
        XCTAssertTrue(button.waitForExistence(timeout: 8))
        button.tap()
        let confirmation = app.sheets.buttons["Remove Theme"].firstMatch
        XCTAssertTrue(confirmation.waitForExistence(timeout: 8))
        confirmation.tap()
        XCTAssertTrue(app.navigationBars["Theme Store"].waitForExistence(timeout: 8))
    }
}
#endif
