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
        let next = app.buttons["playback.queue.item.harbor-lights-night-watch"]
        XCTAssertTrue(next.waitForExistence(timeout: 8))
        next.tap()
        let advanced = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "Night Watch"), object: queue)
        XCTAssertEqual(XCTWaiter.wait(for: [advanced], timeout: 8), .completed)
        app.buttons["playback-close"].tap()
        XCTAssertTrue(app.staticTexts["Landfall"].waitForExistence(timeout: 8))
    }

    func testVideoSpeedFitCloseAndQueueHaveSeparateControlsDuringAnEpisode() {
        continueAfterFailure = false
        let app = launchEpisode(autoplay: false)
        let queue = app.buttons["playback.queue"]
        let speed = app.buttons["playback.speed"]
        let fit = app.buttons["playback.videoFit"]
        let close = app.buttons["playback-close"]
        for control in [queue, speed, fit, close] {
            XCTAssertTrue(control.waitForExistence(timeout: 8) && control.isHittable)
        }
        let controls = [queue, speed, fit, close]
        for (index, control) in controls.enumerated() {
            for adjacent in controls.dropFirst(index + 1) {
                XCTAssertFalse(control.frame.intersects(adjacent.frame),
                               "\(control.identifier) overlaps \(adjacent.identifier)")
            }
        }

        speed.tap()
        let faster = app.buttons["1.5×"]
        XCTAssertTrue(faster.waitForExistence(timeout: 6))
        faster.tap()
        queue.tap()
        let next = app.buttons["playback.queue.item.harbor-lights-night-watch"]
        XCTAssertTrue(next.waitForExistence(timeout: 8))
        next.tap()
        let advanced = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "Night Watch"), object: queue)
        XCTAssertEqual(XCTWaiter.wait(for: [advanced], timeout: 8), .completed)
        XCTAssertEqual(speed.value as? String, "1.5×")
        close.tap()
    }

    @MainActor
    func testCustomNextUpTimeoutPersistsInNativeSettingsAfterRelaunch() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--demo"]
        app.launch()
        let picker = openNextUpTimeout(in: app)
        let previous = picker.value as? String
        let choice = previous == "3 seconds" ? "4 seconds" : "3 seconds"
        pickNextUpTimeout(choice, from: picker, in: app)

        app.terminate()
        app.launch()
        let reopened = openNextUpTimeout(in: app)
        XCTAssertEqual(reopened.value as? String, choice)
        pickNextUpTimeout(previous ?? "7 seconds", from: reopened, in: app)
    }

    @MainActor
    func testNextUpDisplayOffersThreeNativeChoicesAndPersistsMinimal() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--demo"]
        app.launch()
        let picker = openNextUpSetting("settings.playback.nextUpDisplay", in: app)
        let previous = picker.value as? String ?? "Extended"
        picker.tap()
        for title in ["Extended", "Minimal", "Disabled"] {
            XCTAssertTrue(app.buttons[title].firstMatch.waitForExistence(timeout: 6), title)
        }
        app.buttons["Minimal"].firstMatch.tap()
        app.terminate()
        app.launch()
        let reopened = openNextUpSetting("settings.playback.nextUpDisplay", in: app)
        XCTAssertEqual(reopened.value as? String, "Minimal")
        pickNextUpTimeout(previous, from: reopened, in: app)
    }

    @MainActor
    private func openNextUpTimeout(in app: XCUIApplication) -> XCUIElement {
        openNextUpSetting("settings.playback.nextUpTimeout", in: app)
    }

    @MainActor
    private func openNextUpSetting(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        let settings = app.tabBars.buttons["Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 8))
        settings.tap()
        let picker = app.descendants(matching: .any)[identifier].firstMatch
        for _ in 0..<8 where !picker.isHittable { app.swipeUp() }
        XCTAssertTrue(picker.waitForExistence(timeout: 8) && picker.isHittable, app.debugDescription)
        return picker
    }

    @MainActor
    private func pickNextUpTimeout(_ title: String, from picker: XCUIElement, in app: XCUIApplication) {
        picker.tap()
        let choice = app.buttons[title].firstMatch
        XCTAssertTrue(choice.waitForExistence(timeout: 8), app.debugDescription)
        choice.tap()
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
