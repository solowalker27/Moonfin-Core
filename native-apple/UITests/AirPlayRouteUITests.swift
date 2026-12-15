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

        let route = UIDevice.current.userInterfaceIdiom == .phone ? app.buttons["AirPlay"].firstMatch
            : app.descendants(matching: .any)["playback.airPlay"].firstMatch
        XCTAssertFalse(route.exists)
        play.tap()
        revealAirPlay(route, in: app)
        XCTAssertTrue(route.isHittable)

        let close = app.playerCloseControl
        XCTAssertTrue(close.exists)
        close.tap()
        XCTAssertTrue(route.waitForNonExistence(timeout: 8))
        XCTAssertTrue(play.waitForExistence(timeout: 8))
        play.tap()
        revealAirPlay(route, in: app)
        XCTAssertTrue(close.exists)
    }

    private func revealAirPlay(_ route: XCUIElement, in app: XCUIApplication) {
        XCTAssertTrue(app.buttons["playback.information.open"].waitForExistence(timeout: 8), app.debugDescription)
        if !route.exists { app.coordinate(withNormalizedOffset: CGVector(dx: 0.27, dy: 0.60)).tap() }
        XCTAssertTrue(route.waitForExistence(timeout: 5), app.debugDescription)
    }
}
#endif
