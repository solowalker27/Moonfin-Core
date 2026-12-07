#if os(iOS)
import XCTest

@MainActor
final class PlaybackChromeUITests: XCTestCase {
    private let actionIDs = ["playback.information.open", "playback.speed", "playback.videoFit", "playback-close"]

    // Flutter hides the playing video controls after idle and toggles them
    // from the picture. Exercise the normal Featured -> Details -> Play path.
    func testVideoActionsHideDuringPlaybackAndReturnWithTransportOnOneTap() {
        continueAfterFailure = false
        let app = openVideo()
        let actions = app.buttons.matching(NSPredicate(format: "identifier IN %@", actionIDs))
        let nativePause = app.buttons["Pause"].firstMatch
        tapVideo(in: app)
        XCTAssertTrue(nativePause.waitForExistence(timeout: 4), app.debugDescription)
        XCTAssertEqual(actions.count, actionIDs.count, app.debugDescription)
        let close = app.buttons["playback-close"].frame
        XCTAssertFalse(close.isEmpty)
        XCTAssertTrue(showsClose(in: app, frame: close))

        let idle = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            !self.showsClose(in: app, frame: close) && !app.buttons["Pause"].firstMatch.exists
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [idle], timeout: 8), .completed,
                       "The video should make both transport and Moonfin actions unavailable after idle. \(app.debugDescription)")

        tapVideo(in: app)
        let revealed = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            self.showsClose(in: app, frame: close) && app.buttons["Pause"].firstMatch.exists
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [revealed], timeout: 3), .completed, app.debugDescription)
        tapClose(in: app, frame: close)
        XCTAssertTrue(app.buttons["detail.play"].waitForExistence(timeout: 5), app.debugDescription)
    }

    func testPausingNativeVideoKeepsTheMoonfinCloseActionAvailable() {
        continueAfterFailure = false
        let app = openVideo()
        app.typeKey(" ", modifierFlags: [])
        let nativePlay = app.buttons.matching(NSPredicate(format: "label == %@ AND identifier != %@", "Play", "detail.play")).firstMatch
        tapVideo(in: app)
        XCTAssertTrue(nativePlay.waitForExistence(timeout: 4), app.debugDescription)
        let close = app.buttons["playback-close"].frame
        XCTAssertFalse(close.isEmpty)
        let hidden = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in !self.showsClose(in: app, frame: close) }, object: nil)
        hidden.isInverted = true
        XCTAssertEqual(XCTWaiter.wait(for: [hidden], timeout: 6), .completed)
        tapClose(in: app, frame: close)
        XCTAssertTrue(app.buttons["detail.play"].waitForExistence(timeout: 5), app.debugDescription)
    }

    private func openVideo() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--demo", "-resumePlayback", "NO"]
        app.launch()
        let featured = app.buttons["The Silent Coast"].firstMatch
        XCTAssertTrue(featured.waitForExistence(timeout: 10), app.debugDescription)
        featured.tap()
        let play = app.buttons["detail.play"]
        XCTAssertTrue(play.waitForExistence(timeout: 10), app.debugDescription)
        play.tap()
        XCTAssertTrue(app.buttons["playback.information.open"].waitForExistence(timeout: 5), app.debugDescription)
        return app
    }

    private func tapVideo(in app: XCUIApplication) {
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.53, dy: 0.41)).tap()
    }

    private func tapClose(in app: XCUIApplication, frame: CGRect) {
        let origin = app.coordinate(withNormalizedOffset: .zero)
        origin.withOffset(CGVector(dx: frame.midX - app.frame.minX, dy: frame.midY - app.frame.minY)).tap()
    }

    private func showsClose(in app: XCUIApplication, frame: CGRect) -> Bool {
        // AVKit and Liquid Glass can leave stale hit points in a snapshot.
        // The portrait demo's black letterbox gives Close a stable pixel region.
        guard let screenshot = app.screenshot().image.cgImage else { return false }
        let bounds = app.frame
        let scaleX = CGFloat(screenshot.width) / bounds.width
        let scaleY = CGFloat(screenshot.height) / bounds.height
        let region = CGRect(x: (frame.minX - bounds.minX) * scaleX, y: (frame.minY - bounds.minY) * scaleY,
                            width: frame.width * scaleX, height: frame.height * scaleY).integral
        guard let crop = screenshot.cropping(to: region) else { return false }
        var pixels = [UInt8](repeating: 0, count: crop.width * crop.height * 4)
        return pixels.withUnsafeMutableBytes { bytes in
            guard let context = CGContext(data: bytes.baseAddress, width: crop.width, height: crop.height, bitsPerComponent: 8,
                                          bytesPerRow: crop.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(crop, in: CGRect(x: 0, y: 0, width: crop.width, height: crop.height))
            return stride(from: 0, to: bytes.count, by: 4).filter { offset in
                bytes[offset] > 160 && bytes[offset + 1] > 160 && bytes[offset + 2] > 160
            }.count >= 8
        }
    }
}
#endif
