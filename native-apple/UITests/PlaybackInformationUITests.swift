import XCTest

#if os(iOS)
final class PlaybackInformationUITests: XCTestCase {
    func testLocalPlaybackShowsNativeStreamInformation() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--demo"]
        app.launch()
        let featured = app.buttons["The Silent Coast"].firstMatch
        XCTAssertTrue(featured.waitForExistence(timeout: 10), app.debugDescription)
        featured.tap()
        let play = app.buttons["detail.play"]
        XCTAssertTrue(play.waitForExistence(timeout: 8))
        play.tap()

        let info = app.buttons["playback.information.open"]
        XCTAssertTrue(info.waitForExistence(timeout: 8))
        info.tap()
        XCTAssertTrue(app.navigationBars["Playback Info"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["Direct Play"].exists)
        XCTAssertTrue(app.staticTexts["H.264"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.staticTexts["960 × 540"].exists)
        app.buttons["Done"].tap()
        XCTAssertTrue(app.buttons["playback-close"].exists)
    }
}
#endif
