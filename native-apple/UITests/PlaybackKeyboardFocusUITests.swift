#if os(iOS)
import XCTest

@MainActor
final class PlaybackKeyboardFocusUITests: XCTestCase {
    func testHardwareSpeedAndCloseAfterDismissingPlaybackInfo() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--demo", "-resumePlayback", "NO"]
        app.launch()
        openKeyboardFixtureMovie(in: app)
        let play = app.buttons["detail.play"].firstMatch
        XCTAssertTrue(play.waitForExistence(timeout: 8))
        play.tap()

        let speed = app.buttons["playback.speed"].firstMatch
        XCTAssertTrue(speed.waitForExistence(timeout: 10))
        let infoButton = app.buttons["playback.information.open"].firstMatch
        XCTAssertTrue(infoButton.waitForExistence(timeout: 8))
        infoButton.tap()
        let info = app.navigationBars["Playback Info"]
        XCTAssertTrue(info.waitForExistence(timeout: 8))
        app.buttons["Done"].tap()
        XCTAssertTrue(info.waitForNonExistence(timeout: 8))

        app.typeKey(".", modifierFlags: [])
        let updated = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "1.25×"), object: speed)
        XCTAssertEqual(XCTWaiter.wait(for: [updated], timeout: 6), .completed)
        app.typeKey("h", modifierFlags: [])
        XCTAssertTrue(app.buttons["playback-close"].waitForNonExistence(timeout: 8))
        XCTAssertTrue(play.waitForExistence(timeout: 8))
    }
}

@MainActor
func openKeyboardFixtureMovie(in app: XCUIApplication) {
    let movie = app.buttons["catalog.item.silent-coast"].firstMatch
    for _ in 0..<6 where !movie.isHittable { app.swipeUp(velocity: .fast) }
    XCTAssertTrue(movie.waitForExistence(timeout: 10) && movie.isHittable, app.debugDescription)
    movie.tap()
}
#endif
