import AVKit
import XCTest

#if os(iOS)
final class PictureInPictureUITests: XCTestCase {
    @MainActor
    func testSystemVideoControlsStartAndRestorePictureInPicture() throws {
        guard ProcessInfo.processInfo.environment["MOONFIN_RUN_PICTURE_IN_PICTURE_UI"] == "1" else {
            throw XCTSkip("Set MOONFIN_RUN_PICTURE_IN_PICTURE_UI=1 on a supported Apple device.")
        }
        guard AVPictureInPictureController.isPictureInPictureSupported() else {
            throw XCTSkip("AVKit does not expose Picture in Picture on this test device.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--demo", "-resumePlayback", "NO"]
        app.launch()
        let movie = app.buttons["The Silent Coast"].firstMatch
        XCTAssertTrue(movie.waitForExistence(timeout: 10))
        movie.tap()
        let play = app.buttons["detail.play"]
        XCTAssertTrue(play.waitForExistence(timeout: 8))
        play.tap()
        XCTAssertTrue(app.buttons["playback.information.open"].waitForExistence(timeout: 8))

        let inline = app.buttons.matching(NSPredicate(format: "identifier == %@ OR label ==[cd] %@",
                                                     "PIP Button", "minimize video")).firstMatch
        if !inline.exists {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.4)).tap()
        }
        XCTAssertTrue(inline.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(inline.isHittable)
        inline.tap()

        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let floating = springboard.windows["PIP-SBInteractionPassThroughView"]
        XCTAssertTrue(floating.waitForExistence(timeout: 5), springboard.debugDescription)

        let restore = springboard.buttons["Restore fullscreen"].firstMatch
        if !restore.exists {
            floating.coordinate(withNormalizedOffset: CGVector(dx: 0.65, dy: 0.65)).tap()
            XCTAssertTrue(restore.waitForExistence(timeout: 4), springboard.debugDescription)
        }
        let frame = restore.frame
        XCTAssertFalse(frame.isEmpty)
        // The floating controls auto-hide while XCTest resolves their element hit point.
        let origin = springboard.coordinate(withNormalizedOffset: .zero)
        origin.withOffset(CGVector(dx: frame.midX, dy: frame.midY)).tap()
        XCTAssertTrue(floating.waitForNonExistence(timeout: 8))
        XCTAssertTrue(app.buttons["playback-close"].waitForExistence(timeout: 8))
    }
}
#endif
