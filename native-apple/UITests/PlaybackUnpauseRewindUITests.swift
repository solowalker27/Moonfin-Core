import XCTest

#if os(iOS)
final class PlaybackUnpauseRewindUITests: XCTestCase {
    @MainActor
    func testConfiguredRewindAppliesToTheSystemVideoPlayAndPauseButtons() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--demo", "-resumePlayback", "NO"]
        app.launch()
        tap(app.tabBars.buttons["Settings"])
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 8))
        let picker = app.descendants(matching: .any)["settings.playback.unpauseRewind"].firstMatch
        for _ in 0..<7 where !picker.isHittable { app.swipeUp() }
        tap(picker)
        for interval in ["Disabled", "5 seconds", "10 seconds", "15 seconds", "30 seconds"] {
            XCTAssertTrue(app.buttons[interval].firstMatch.exists, interval)
        }
        tap(app.buttons["5 seconds"].firstMatch)

        app.terminate()
        app.launch()
        tap(app.buttons["The Silent Coast"].firstMatch)
        tap(app.buttons["detail.play"])
        let timeline = app.buttons["playback.timeline.open"]
        tap(timeline)
        let slider = app.sliders.firstMatch
        XCTAssertTrue(slider.waitForExistence(timeout: 6))
        slider.adjust(toNormalizedSliderPosition: 0.5)
        tap(app.buttons["Jump to Position"])

        revealTransport("Pause", in: app)
        tap(app.buttons["Pause"].firstMatch)
        let pausedTime = try snapshot(timeline: timeline, in: app)
        XCTAssertGreaterThan(pausedTime, 8)
        tap(app.buttons["Done"])

        revealTransport("Play", in: app)
        tap(app.buttons["Play"].firstMatch)
        let resumedTime = try snapshot(timeline: timeline, in: app)
        XCTAssertTrue((2...6).contains(pausedTime - resumedTime),
                      "The pause at \(pausedTime)s resumed at \(resumedTime)s.")
    }

    @MainActor
    private func snapshot(timeline: XCUIElement, in app: XCUIApplication) throws -> Int {
        tap(timeline)
        let elapsed = app.staticTexts["playback.timeline.elapsed"]
        XCTAssertTrue(elapsed.waitForExistence(timeout: 5))
        return try XCTUnwrap(elapsed.label.split(separator: ":").last.flatMap { Int($0) }, elapsed.label)
    }

    @MainActor
    private func revealTransport(_ title: String, in app: XCUIApplication) {
        let action = app.buttons[title].firstMatch
        if !action.exists {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.55)).tap()
        }
    }

    @MainActor
    private func tap(_ element: XCUIElement) {
        XCTAssertTrue(element.waitForExistence(timeout: 8), element.debugDescription)
        element.tap()
    }
}
#endif
