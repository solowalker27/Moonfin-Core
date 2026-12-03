import XCTest

#if os(iOS)
final class StillWatchingPromptUITests: XCTestCase {
    func testStillWatchingHoldsTheThirdEpisodeUntilContinue() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--demo", "-autoplayNextEpisode", "NO"]
        app.launch()
        let settings = app.tabBars.buttons["Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 8), app.debugDescription)
        settings.tap()
        let picker = app.descendants(matching: .any)["settings.stillWatching"].firstMatch
        XCTAssertTrue(picker.waitForExistence(timeout: 8), app.debugDescription)
        picker.tap()
        let afterTwo = app.buttons["After 2 Episodes"].firstMatch
        XCTAssertTrue(afterTwo.waitForExistence(timeout: 6), app.debugDescription)
        afterTwo.tap()
        app.tabBars.buttons["Home"].tap()
        let episode = app.buttons["catalog.item.harbor-lights-pilot"]
        XCTAssertTrue(episode.waitForExistence(timeout: 10))
        episode.tap()
        let play = app.buttons["detail.play"]
        XCTAssertTrue(play.waitForExistence(timeout: 8))
        play.tap()

        let queue = app.buttons["playback.queue"]
        let next = app.buttons["playback.next-up.play"]
        XCTAssertTrue(next.waitForExistence(timeout: 25), app.debugDescription)
        next.tap()
        let second = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "Night Watch"), object: queue)
        XCTAssertEqual(XCTWaiter.wait(for: [second], timeout: 8), .completed)
        XCTAssertTrue(next.waitForExistence(timeout: 25), app.debugDescription)
        next.tap()

        let prompt = app.alerts["Still Watching?"]
        XCTAssertTrue(prompt.waitForExistence(timeout: 8), app.debugDescription)
        prompt.buttons["Continue"].tap()
        let third = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "The Breakwater"), object: queue)
        XCTAssertEqual(XCTWaiter.wait(for: [third], timeout: 8), .completed)
    }
}
#endif
