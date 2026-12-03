import XCTest

#if os(iOS)
final class PlaybackQueueUITests: XCTestCase {
    // test/playback/appletv_prompt_controller_test.dart uses a short deterministic
    // timeout. The native demo exercises the countdown with its real video.
    func testAnEpisodeAutoAdvancesAndCloseReturnsToTheOriginalTitle() {
        continueAfterFailure = false
        let app = launchEpisode(autoplay: true)
        let queue = app.buttons["playback.queue"]
        XCTAssertTrue(queue.waitForExistence(timeout: 8), app.debugDescription)
        let nextUp = app.buttons["playback.next-up.play"]
        XCTAssertTrue(nextUp.waitForExistence(timeout: 25))
        let advanced = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "Night Watch"), object: queue)
        XCTAssertEqual(XCTWaiter.wait(for: [advanced], timeout: 12), .completed)

        let close = app.buttons["playback-close"]
        close.tap()
        XCTAssertTrue(app.staticTexts["Landfall"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["detail.play"].exists)
    }

    func testUpNextLetsTheViewerSelectAnEpisodeWithoutAnAutoplayCountdown() {
        continueAfterFailure = false
        let app = launchEpisode(autoplay: false)
        let queue = app.buttons["playback.queue"]
        XCTAssertTrue(queue.waitForExistence(timeout: 8), app.debugDescription)
        queue.tap()
        let next = app.buttons["playback.queue.episode.harbor-lights-night-watch"]
        XCTAssertTrue(next.waitForExistence(timeout: 8))
        next.tap()
        let advanced = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "Night Watch"), object: queue)
        XCTAssertEqual(XCTWaiter.wait(for: [advanced], timeout: 8), .completed)
        app.buttons["playback-close"].tap()
        XCTAssertTrue(app.staticTexts["Landfall"].waitForExistence(timeout: 8))
    }

    private func launchEpisode(autoplay: Bool) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--demo", "-autoplayNextEpisode", autoplay ? "YES" : "NO"]
        app.launch()
        let episode = app.buttons["catalog.item.harbor-lights-pilot"]
        XCTAssertTrue(episode.waitForExistence(timeout: 8))
        episode.tap()
        let play = app.buttons["detail.play"]
        XCTAssertTrue(play.waitForExistence(timeout: 8))
        play.tap()
        return app
    }
}
#endif
