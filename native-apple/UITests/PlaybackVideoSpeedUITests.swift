#if os(iOS)
import XCTest

@MainActor
final class PlaybackVideoSpeedUITests: XCTestCase {
    func testVideoSpeedPickerPersistsAtTheNextStandalonePlayInTheSameLaunch() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--demo"]
        app.launch()
        openKeyboardFixtureMovie(in: app)
        let play = app.descendants(matching: .any)["detail.play"].firstMatch
        let close = app.descendants(matching: .any)["playback-close"].firstMatch

        XCTAssertTrue(play.waitForExistence(timeout: 10))
        play.tap()
        XCTAssertTrue(close.waitForExistence(timeout: 10))
        let speed = app.buttons["playback.speed"].firstMatch
        XCTAssertTrue(speed.waitForExistence(timeout: 10), "Standalone video should expose a playback-speed picker.")
        XCTAssertEqual(speed.value as? String, "1×")
        app.typeKey(".", modifierFlags: [])
        XCTAssertEqual(speed.value as? String, "1.25×")
        speed.tap()
        let faster = app.buttons["1.5×"].firstMatch
        XCTAssertTrue(faster.waitForExistence(timeout: 8))
        faster.tap()
        XCTAssertEqual(speed.value as? String, "1.5×")

        close.tap()
        XCTAssertTrue(play.waitForExistence(timeout: 10))
        play.tap()
        XCTAssertTrue(speed.waitForExistence(timeout: 10))
        XCTAssertEqual(speed.value as? String, "1.5×")
        close.tap()
        XCTAssertTrue(play.waitForExistence(timeout: 10))

        app.terminate()
        app.launch()
        openKeyboardFixtureMovie(in: app)
        XCTAssertTrue(play.waitForExistence(timeout: 10))
        play.tap()
        XCTAssertTrue(speed.waitForExistence(timeout: 10))
        XCTAssertEqual(speed.value as? String, "1×")
        close.tap()
    }
}
#elseif os(tvOS)
import XCTest

@MainActor
final class PlaybackVideoSpeedUITests: XCTestCase {
    func testAppleTVRemoteSelectsAPreferredPlaybackSpeed() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--demo"]
        app.launch()
        let remote = XCUIRemote.shared
        let featured = app.buttons["catalog.featured"].firstMatch
        XCTAssertTrue(featured.waitForExistence(timeout: 10))
        if !featured.hasFocus { remote.press(.down) }
        XCTAssertTrue(featured.hasFocus)
        remote.press(.playPause)

        openSpeedMenu(in: app, remote: remote)
        let faster = app.cells["1.5×"].firstMatch
        XCTAssertTrue(faster.waitForExistence(timeout: 8), app.debugDescription)
        for _ in 0..<5 where !faster.hasFocus { remote.press(.down) }
        XCTAssertTrue(faster.hasFocus, app.debugDescription)
        remote.press(.select)
        if !faster.waitForNonExistence(timeout: 3) {
            remote.press(.menu)
            XCTAssertTrue(faster.waitForNonExistence(timeout: 8), app.debugDescription)
        }
        remote.press(.menu)

        let close = app.buttons["playback-close"].firstMatch
        XCTAssertTrue(close.waitForNonExistence(timeout: 10), app.debugDescription)
        let detailPlay = app.buttons["detail.play"].firstMatch
        XCTAssertTrue(detailPlay.waitForExistence(timeout: 10), app.debugDescription)
        if !detailPlay.hasFocus { remote.press(.down) }
        for _ in 0..<3 where !detailPlay.hasFocus { remote.press(.left) }
        XCTAssertTrue(detailPlay.hasFocus, app.debugDescription)
        remote.press(.select)
        openSpeedMenu(in: app, remote: remote)
        let selectedSpeed = app.cells.matching(NSPredicate(format: "label CONTAINS %@", "1.5×"))
            .containing(.image, identifier: "checkmark").firstMatch
        XCTAssertTrue(selectedSpeed.waitForExistence(timeout: 8), app.debugDescription)
    }

    private func openSpeedMenu(in app: XCUIApplication, remote: XCUIRemote) {
        let speed = app.cells["Playback Speed"].firstMatch
        if !speed.waitForExistence(timeout: 4) {
            // AVKit can enter with its transient transport toolbar collapsed.
            remote.press(.up)
            XCTAssertTrue(speed.waitForExistence(timeout: 8), app.debugDescription)
        }
        if !speed.hasFocus { remote.press(.up) }
        for _ in 0..<6 where !speed.hasFocus { remote.press(.right) }
        XCTAssertTrue(speed.hasFocus, app.debugDescription)
        remote.press(.select)
    }
}
#endif
