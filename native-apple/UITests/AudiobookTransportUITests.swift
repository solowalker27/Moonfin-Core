import XCTest

#if os(iOS)
final class AudiobookTransportUITests: XCTestCase {
    @MainActor
    func testChangesPlaybackSpeedAndSleepsAtTheChapterBoundary() async throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_AUDIOBOOK_FIXTURE_URL"],
              let url = URL(string: address), url.host == "127.0.0.1" else { throw XCTSkip("Run with the loopback audiobook fixture.") }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-alwaysAuthenticateSavedProfiles", "NO", "-resumePlayback", "NO"]
        app.launch()
        let addressField = app.textFields["login.address"]
        tap(addressField, in: app)
        addressField.typeText(address)
        let user = app.textFields["login.username"]
        tap(user, in: app)
        user.typeText("viewer")
        tap(app.buttons["login.signIn"], in: app)
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 12), app.debugDescription)
        tap(app.buttons["catalog.item.fixture-audiobook"].firstMatch, in: app)
        tap(app.buttons["detail.play"], in: app)

        tap(app.buttons["playback.audio.controls"], in: app)
        tap(app.buttons["playback.audio.speed.2"], in: app)
        tap(app.buttons["playback.audio.sleep.chapter"], in: app)
        tap(app.buttons["playback.audio.controls.done"], in: app)
        XCUIDevice.shared.press(.home)
        try await Task.sleep(for: .seconds(7))
        app.activate()
        let alert = app.alerts["Sleep Timer Finished"]
        XCTAssertTrue(alert.waitForExistence(timeout: 12), app.debugDescription)
        tap(alert.buttons["Resume Playback"], in: app)

        tap(app.buttons["playback-close"], in: app)
        tap(app.buttons["detail.play"], in: app)
        tap(app.buttons["playback.audio.controls"], in: app)
        XCTAssertEqual(app.staticTexts["playback.audio.speed.current"].label, "2×")
    }

    @MainActor
    private func tap(_ element: XCUIElement, in app: XCUIApplication) {
        if !element.isHittable {
            for _ in 0..<5 {
                if element.isHittable { break }
                app.swipeUp()
            }
            XCTAssertTrue(element.exists || element.waitForExistence(timeout: 12), app.debugDescription)
        }
        element.tap()
    }
}
#endif
