import XCTest

#if os(iOS)
final class ScreensaverUITests: XCTestCase {
    // test/ui/screensaver_settings_screen_test.dart
    func testPreviewDismissesBackToTheSameSettings() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--demo"]
        app.launch()

        let settings = app.tabBars.buttons["Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 8), app.debugDescription)
        settings.tap()
        let link = app.descendants(matching: .any)["settings.screensaver"].firstMatch
        for _ in 0..<4 where !link.isHittable { app.swipeUp() }
        XCTAssertTrue(link.isHittable, app.debugDescription)
        link.tap()

        let preview = app.buttons["screensaver.preview"]
        XCTAssertTrue(preview.waitForExistence(timeout: 8), app.debugDescription)
        preview.tap()
        let saver = app.buttons["screensaver.dismiss"]
        XCTAssertTrue(saver.waitForExistence(timeout: 8), app.debugDescription)
        saver.tap()
        XCTAssertTrue(saver.waitForNonExistence(timeout: 8))
        XCTAssertTrue(app.navigationBars["Screensaver"].exists)
        XCTAssertTrue(preview.isHittable)
    }
}
#endif
