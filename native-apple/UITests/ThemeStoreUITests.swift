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

    func testSavedTypefacePreviewsAppliesAndSurvivesRelaunch() throws {
        guard ProcessInfo.processInfo.environment["MOONFIN_THEME_TYPE_FIXTURE"] == "1" else {
            throw XCTSkip("Run with the simulator’s saved community typography fixture.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--demo", "-homeRowsStyle", "v1",
                               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL"]
        app.launch()
        let systemHeading = try liveHeading(in: app)

        openStore(app)
        let saved = app.buttons["themeStore.saved.type_sample"]
        XCTAssertTrue(saved.waitForExistence(timeout: 10))
        saved.tap()
        let sample = app.staticTexts["themeStore.typography.title"]
        XCTAssertTrue(sample.waitForExistence(timeout: 8))
        XCTAssertTrue(sample.isHittable)
        let apply = app.buttons["Apply Theme"]
        if !apply.isHittable { app.swipeUp() }
        XCTAssertTrue(apply.isHittable)
        apply.tap()
        XCTAssertTrue(app.staticTexts["Active Theme"].waitForExistence(timeout: 8))
        app.tabBars.buttons["Home"].tap()
        let themedHeading = try liveHeading(in: app)
        XCTAssertGreaterThan(themedHeading, systemHeading * 1.15)

        app.terminate()
        app.launch()
        XCTAssertEqual(try liveHeading(in: app), themedHeading, accuracy: 2)
    }

    private func liveHeading(in app: XCUIApplication) throws -> CGFloat {
        let heading = app.staticTexts["catalog.shelf.heading.builtin:latest"]
        for _ in 0..<6 where !heading.isHittable { app.swipeUp() }
        XCTAssertTrue(heading.waitForExistence(timeout: 10))
        XCTAssertGreaterThan(heading.frame.width, 0)
        return heading.frame.width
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
