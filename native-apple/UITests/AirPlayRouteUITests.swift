import XCTest

#if os(iOS)
final class AirPlayRouteUITests: XCTestCase {
    // test/playback/apple_player_ui_test.dart keeps native playback when the system owns AirPlay.
    func testAirPlayRouteControlLivesWithTheNativePlayer() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--demo"]
        app.launch()

        let movie = app.buttons["The Silent Coast"].firstMatch
        XCTAssertTrue(movie.waitForExistence(timeout: 10), app.debugDescription)
        movie.tap()
        let play = app.buttons["detail.play"]
        XCTAssertTrue(play.waitForExistence(timeout: 8))

        let route = app.descendants(matching: .any)["playback.airPlay"].firstMatch
        XCTAssertFalse(route.exists)
        play.tap()
        XCTAssertTrue(route.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(route.isHittable)

        let close = app.buttons["playback-close"]
        XCTAssertTrue(close.exists)
        close.tap()
        XCTAssertTrue(route.waitForNonExistence(timeout: 8))
        XCTAssertTrue(play.waitForExistence(timeout: 8))
        play.tap()
        XCTAssertTrue(route.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(close.exists)
    }
}
#endif
