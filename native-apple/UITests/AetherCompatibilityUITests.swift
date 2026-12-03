import Foundation
import XCTest

#if os(iOS)
final class AetherCompatibilityUITests: XCTestCase {
    @MainActor
    func testUnsupportedMatroskaOffersCompatibilityPlaybackInTheNativePlayer() throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_AETHER_COMPATIBILITY_FIXTURE_URL"],
              let url = URL(string: address), url.host() == "127.0.0.1" else {
            throw XCTSkip("Run with the authenticated loopback Matroska fixture.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-applyEDL", "YES"]
        app.launch()
        for (field, value) in [(app.textFields["login.address"], address), (app.textFields["login.username"], "viewer")] {
            tap(field, in: app)
            field.typeText(value)
        }
        tap(app.buttons["login.signIn"], in: app)
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 10))
        tap(app.tabBars.buttons["Search"], in: app)
        let field = app.searchFields.firstMatch
        tap(field, in: app)
        field.typeText("Fixture Matroska")
        let movie = app.buttons["catalog.item.11111111111111111111111111111111"]
        tap(movie, in: app)
        tap(app.buttons["detail.play"], in: app)
        let alert = app.alerts["Playback Unavailable"]
        XCTAssertTrue(alert.waitForExistence(timeout: 10))
        alert.buttons["Try Compatibility Playback"].tap()

        let toggle = app.buttons["playback.compatibility.toggle"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 12))
        XCTAssertEqual(toggle.label, "Pause")
        toggle.tap()
        let paused = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "Play"), object: toggle)
        XCTAssertEqual(XCTWaiter.wait(for: [paused], timeout: 5), .completed)
        app.buttons["playback-close"].tap()
        XCTAssertTrue(app.buttons["detail.play"].waitForExistence(timeout: 8))
    }

    @MainActor
    private func tap(_ element: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<5 where !element.isHittable { app.swipeUp() }
        XCTAssertTrue(element.waitForExistence(timeout: 10), element.debugDescription)
        element.tap()
    }
}
#endif
