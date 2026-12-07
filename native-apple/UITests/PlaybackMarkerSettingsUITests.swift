#if os(iOS)
import XCTest

@MainActor
final class PlaybackMarkerSettingsUITests: XCTestCase {
    func testIntroAndCreditsModesPersistIndependentlyInNativeSettings() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--demo"]
        app.launch()
        openSettings(in: app)
        let intro = app.descendants(matching: .any)["playback.marker-settings.intro"].firstMatch
        let credits = app.descendants(matching: .any)["playback.marker-settings.credits"].firstMatch
        let previousIntro = intro.value as? String
        let previousCredits = credits.value as? String
        choose("Skip Automatically", in: intro, app: app)
        choose("Do Nothing", in: credits, app: app)

        app.terminate()
        app.launch()
        openSettings(in: app)
        XCTAssertEqual(intro.value as? String, "Skip Automatically")
        XCTAssertEqual(credits.value as? String, "Do Nothing")
        choose(previousIntro ?? "Ask to Skip", in: intro, app: app)
        choose(previousCredits ?? "Ask to Skip", in: credits, app: app)
    }

    private func openSettings(in app: XCUIApplication) {
        tap(app.tabBars.buttons["Settings"])
        let row = app.descendants(matching: .any)["settings.playback.skipSegments"].firstMatch
        for _ in 0..<8 where !row.isHittable { app.swipeUp() }
        tap(row)
    }

    private func choose(_ title: String, in picker: XCUIElement, app: XCUIApplication) {
        tap(picker)
        tap(app.buttons[title].firstMatch)
    }

    private func tap(_ element: XCUIElement) {
        XCTAssertTrue(element.waitForExistence(timeout: 8), element.debugDescription)
        element.tap()
    }
}
#endif
