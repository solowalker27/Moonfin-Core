import XCTest

#if os(iOS)
final class HomeVisibilityUITests: XCTestCase {
    // test/ui/widgets/focus/context_action_home_dismissals_test.dart
    func testHideFromContinueWatchingAndRestoreFromHomeOptions() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--demo"]
        app.launch()
        let episode = app.buttons["catalog.item.harbor-lights-pilot"]
        XCTAssertTrue(episode.waitForExistence(timeout: 10))
        episode.press(forDuration: 1)
        app.buttons["Hide from Continue Watching"].tap()
        XCTAssertTrue(episode.waitForNonExistence(timeout: 8))
        app.buttons["home.options"].tap()
        app.buttons["Restore Hidden Titles"].tap()
        XCTAssertTrue(episode.waitForExistence(timeout: 10))
        episode.tap()
        let action = app.buttons["detail.play"]
        XCTAssertTrue(action.waitForExistence(timeout: 8))
        XCTAssertTrue(action.label.contains("Resume"))
    }
}
#endif
