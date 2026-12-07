import XCTest

#if os(iOS)
final class PlaybackVideoFitUITests: XCTestCase {
    @MainActor
    func testVideoFitChoicesStayAvailableAndTheChosenModePersistsWhenReopening() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--demo", "-resumePlayback", "NO"]
        app.launch()
        tap(app.buttons["The Silent Coast"].firstMatch)
        tap(app.buttons["detail.play"])

        let menu = app.buttons["playback.videoFit"]
        let close = app.buttons["playback-close"]
        XCTAssertTrue(menu.waitForExistence(timeout: 8))
        app.typeKey(" ", modifierFlags: [])
        choose("Fit", from: menu, app: app)
        choose("Zoom to Fill", from: menu, app: app)
        choose("Stretch", from: menu, app: app)
        XCTAssertTrue(app.buttons["playback.information.open"].exists)
        tap(close)
        app.terminate()
        app.launch()
        tap(app.buttons["The Silent Coast"].firstMatch)
        tap(app.buttons["detail.play"])

        XCTAssertTrue(menu.waitForExistence(timeout: 8))
        app.typeKey(" ", modifierFlags: [])
        XCTAssertEqual(menu.value as? String, "Stretch")
        choose("Fit", from: menu, app: app)
        tap(close)
    }

    @MainActor
    private func choose(_ mode: String, from menu: XCUIElement, app: XCUIApplication) {
        tap(menu)
        tap(app.buttons[mode].firstMatch)
        XCTAssertEqual(menu.value as? String, mode)
    }

    @MainActor
    private func tap(_ element: XCUIElement) {
        XCTAssertTrue(element.waitForExistence(timeout: 8), element.debugDescription)
        element.tap()
    }
}
#endif
