import XCTest

#if os(iOS)
final class ContainerPlaybackUITests: XCTestCase {
    func testSeriesPlayStartsAnEpisodeAndReturnsToSeriesDetails() {
        continueAfterFailure = false
        let app = launchDemo()
        let series = app.buttons["catalog.item.harbor-lights"]
        XCTAssertTrue(series.waitForExistence(timeout: 8))
        series.tap()

        let play = app.buttons["detail.play-container"]
        XCTAssertTrue(play.waitForExistence(timeout: 8))
        play.tap()
        let queue = app.buttons["playback.queue"]
        XCTAssertTrue(queue.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(queue.value as? String, "Landfall")
        app.buttons["playback-close"].tap()
        XCTAssertTrue(play.waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["Harbor Lights"].exists)
    }

    func testAlbumPlayAllQueuesItsTracksInOrder() {
        continueAfterFailure = false
        let app = launchDemo()
        let searchTab = app.tabBars.buttons["Search"].firstMatch
        let searchDestination = searchTab.exists ? searchTab : app.buttons["Search"].firstMatch
        XCTAssertTrue(searchDestination.waitForExistence(timeout: 8))
        searchDestination.tap()
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 8))
        search.tap()
        search.typeText("Soundings")
        let album = app.buttons["catalog.item.soundings"]
        XCTAssertTrue(album.waitForExistence(timeout: 8))
        album.tap()

        let play = app.buttons["detail.play-container"]
        XCTAssertTrue(play.waitForExistence(timeout: 8))
        play.tap()
        let queue = app.buttons["playback.queue"]
        XCTAssertTrue(queue.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(queue.value as? String, "Outgoing Tide")
        queue.tap()
        let next = app.buttons["playback.queue.item.return-current"]
        XCTAssertTrue(next.waitForExistence(timeout: 8), app.debugDescription)
        next.tap()
        let advanced = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "Return Current"), object: queue)
        XCTAssertEqual(XCTWaiter.wait(for: [advanced], timeout: 8), .completed)

        app.buttons["playback-close"].tap()
        XCTAssertTrue(play.waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["Soundings"].exists)
    }

    private func launchDemo() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--demo", "-resumePlayback", "YES"]
        app.launch()
        return app
    }
}
#endif
