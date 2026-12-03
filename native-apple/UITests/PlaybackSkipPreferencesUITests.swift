import XCTest

#if os(iOS)
final class PlaybackSkipPreferencesUITests: XCTestCase {
    @MainActor
    func testCustomSettingsPersistAndMoveTheNativeTimelineByIndependentAmounts() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--demo", "-resumePlayback", "NO"]
        app.launch()
        tap(app.tabBars.buttons["Settings"])
        choose("1 second", in: "settings.playback.skipBack", app: app)
        choose("3 seconds", in: "settings.playback.skipForward", app: app)

        app.terminate()
        app.launch()
        tap(app.tabBars.buttons["Home"])
        tap(app.buttons["The Silent Coast"].firstMatch)
        tap(app.buttons["detail.play"])
        tap(app.buttons["playback.timeline.open"])
        XCTAssertTrue(app.navigationBars["Playback Timeline"].waitForExistence(timeout: 8))

        let elapsed = app.staticTexts["playback.timeline.elapsed"]
        XCTAssertTrue(elapsed.waitForExistence(timeout: 8))
        let initial = seconds(in: elapsed)
        let forward = app.buttons["playback.timeline.skipForward"]
        let back = app.buttons["playback.timeline.skipBack"]
        XCTAssertTrue(forward.label.contains("3 seconds"))
        XCTAssertTrue(back.label.contains("1 second"))
        tap(forward)
        XCTAssertEqual(seconds(in: elapsed), initial + 3)
        tap(back)
        XCTAssertEqual(seconds(in: elapsed), initial + 2)
        tap(app.buttons["Jump to Position"])
        XCTAssertTrue(app.buttons["playback-close"].waitForExistence(timeout: 8))
    }

    @MainActor
    private func choose(_ label: String, in identifier: String, app: XCUIApplication) {
        let picker = app.descendants(matching: .any)[identifier].firstMatch
        for _ in 0..<8 where !picker.isHittable { app.swipeUp() }
        tap(picker)
        tap(app.buttons[label].firstMatch)
    }

    @MainActor
    private func tap(_ element: XCUIElement) {
        XCTAssertTrue(element.waitForExistence(timeout: 8), element.debugDescription)
        element.tap()
    }

    @MainActor
    private func seconds(in element: XCUIElement) -> Int {
        element.label.split(separator: ":").compactMap { Int($0) }.reduce(0) { $0 * 60 + $1 }
    }
}
#endif
