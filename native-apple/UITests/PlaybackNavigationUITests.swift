import XCTest

#if os(iOS)
final class PlaybackNavigationUITests: XCTestCase {
    func testTimelinePreviewsLocalVideoAndSeeksToAChapter() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--demo", "-resumePlayback", "NO"]
        app.launch()

        let featured = app.buttons["catalog.item.the-silent-coast"].firstMatch
        let title = featured.exists ? featured : app.buttons["The Silent Coast"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 8))
        title.tap()
        let play = app.buttons["detail.play"]
        XCTAssertTrue(play.waitForExistence(timeout: 8))
        play.tap()

        let timeline = app.buttons["playback.timeline.open"]
        XCTAssertTrue(timeline.waitForExistence(timeout: 8))
        timeline.tap()

        let chapter = app.buttons["playback.timeline.chapter.1"]
        XCTAssertTrue(chapter.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(chapter.label.contains("Chapter Two"))
        let preview = app.images["playback.timeline.preview"]
        XCTAssertTrue(preview.waitForExistence(timeout: 8))

        chapter.tap()
        XCTAssertTrue(chapter.waitForNonExistence(timeout: 8))
        XCTAssertTrue(timeline.waitForExistence(timeout: 8))
        timeline.tap()
        let elapsed = app.staticTexts["playback.timeline.elapsed"]
        XCTAssertTrue(elapsed.waitForExistence(timeout: 8))
        let seconds = elapsed.label.split(separator: ":").reduce(0) { $0 * 60 + (Int($1) ?? 0) }
        XCTAssertGreaterThanOrEqual(seconds, 6)
        XCTAssertLessThan(seconds, 18)
    }
}
#endif
