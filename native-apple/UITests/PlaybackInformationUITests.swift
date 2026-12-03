import XCTest

#if os(iOS)
final class PlaybackInformationUITests: XCTestCase {
    func testHardwareKeyboardOpensPlaybackInformationAndReturnsToTheTitle() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--demo", "-resumePlayback", "NO"]
        app.launch()
        let featured = app.buttons["The Silent Coast"].firstMatch
        XCTAssertTrue(featured.waitForExistence(timeout: 10))
        featured.tap()
        let play = app.buttons["detail.play"]
        XCTAssertTrue(play.waitForExistence(timeout: 8))
        play.tap()
        XCTAssertTrue(app.buttons["playback.information.open"].waitForExistence(timeout: 8))

        app.typeKey("i", modifierFlags: [])
        let info = app.navigationBars["Playback Info"]
        XCTAssertTrue(info.waitForExistence(timeout: 8))
        app.buttons["Done"].tap()
        XCTAssertTrue(info.waitForNonExistence(timeout: 8))

        app.typeKey("h", modifierFlags: [])
        XCTAssertTrue(play.waitForExistence(timeout: 8))
    }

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
        let rows = app.descendants(matching: .any)
        let method = rows["playback.information.method"].firstMatch
        let codec = rows["playback.information.videoCodec"].firstMatch
        let resolution = rows["playback.information.videoResolution"].firstMatch
        XCTAssertTrue(method.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(method.value as? String, "Direct Play")
        XCTAssertTrue(codec.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(codec.value as? String, "H.264")
        XCTAssertEqual(resolution.value as? String, "960 × 540")
        app.buttons["Done"].tap()
        XCTAssertTrue(app.buttons["playback-close"].exists)
    }
}
#endif
