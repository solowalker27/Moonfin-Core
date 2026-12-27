#if os(iOS)
import XCTest

@MainActor
final class PlaybackChromeUITests: XCTestCase {
    private let actionIDs = ["playback.information.open", "playback.speed", "playback.videoFit"]

    // Flutter hides the playing video controls after idle and toggles them
    // from the picture. Exercise the normal Featured -> Details -> Play path.
    func testVideoActionsHideDuringPlaybackAndReturnWithTransportOnOneTap() {
        continueAfterFailure = false
        let app = openVideo()
        let actions = app.buttons.matching(NSPredicate(format: "identifier IN %@", actionIDs))
        let nativePause = app.buttons["Pause"].firstMatch
        if !nativePause.exists { tapVideo(in: app) }
        XCTAssertTrue(nativePause.waitForExistence(timeout: 4), app.debugDescription)
        XCTAssertEqual(actions.count, actionIDs.count, app.debugDescription)
        let close = app.playerCloseControl
        let initialCloseFrame = close.frame
        XCTAssertFalse(initialCloseFrame.isEmpty)
        XCTAssertTrue(app.showsPlaybackControl(in: initialCloseFrame))

        var observedCloseFrames = [initialCloseFrame]
        let idle = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            // AVKit can hide its status bar while the Moonfin actions are still visible.
            if close.exists {
                let frame = close.frame
                if !frame.isEmpty, !observedCloseFrames.contains(frame) {
                    observedCloseFrames.append(frame)
                }
            }
            guard !close.isHittable, !nativePause.exists, let pixels = app.screenshot().image.cgImage else {
                return false
            }
            let bounds = app.frame
            return observedCloseFrames.allSatisfy {
                !app.showsPlaybackControl(in: $0, screenshot: pixels, appBounds: bounds)
            }
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [idle], timeout: 8), .completed,
                       "The video should make both transport and Moonfin actions unavailable after idle. \(app.debugDescription)")

        tapVideo(in: app)
        let revealed = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            guard nativePause.exists, close.exists else { return false }
            let frame = close.frame
            return app.showsPlaybackControl(in: frame) && close.frame == frame
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [revealed], timeout: 3), .completed, app.debugDescription)
        close.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(app.buttons["detail.play"].waitForExistence(timeout: 5), app.debugDescription)
    }

    func testPausingNativeVideoKeepsTheCloseActionAvailable() async throws {
        continueAfterFailure = false
        let app = openVideo()
        XCTAssertFalse(app.sliders["playback.videoTimeline.slider"].exists)
        let transport = app.buttons.matching(NSPredicate(format: "identifier == %@", "Play/Pause"))
        let pause = transport.matching(NSPredicate(format: "label == %@", "Pause")).firstMatch
        let play = transport.matching(NSPredicate(format: "label == %@", "Play")).firstMatch
        if !pause.exists { tapVideo(in: app) }
        Self.tapNativeTransport(pause, until: play, in: app)
        XCTAssertTrue(play.isHittable, app.debugDescription)
        try await Task.sleep(for: .seconds(6))
        XCTAssertTrue(play.isHittable, app.debugDescription)
        let close = app.playerCloseControl
        XCTAssertTrue(close.isHittable, app.debugDescription)
        let frame = close.frame
        XCTAssertTrue(app.showsPlaybackControl(in: frame))
        tapClose(in: app, frame: frame)
        XCTAssertTrue(app.buttons["detail.play"].waitForExistence(timeout: 5), app.debugDescription)
    }

    func testSupplementalVideoTimelineSeeksAndSharesNativeChromeAcrossOrientations() throws {
        continueAfterFailure = false
        let device = XCUIDevice.shared
        device.orientation = .portrait
        defer { device.orientation = .portrait }
        let app = XCUIApplication()
        app.launchArguments = ["--demo", "-resumePlayback", "NO"]
        app.launch()
        let bottomTab = app.tabBars.buttons["Settings"].firstMatch
        let settings = bottomTab.exists ? bottomTab : app.buttons["Settings"].firstMatch
        XCTAssertTrue(settings.waitForExistence(timeout: 8), app.debugDescription)
        settings.tap()
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 8))
        search.tap()
        search.typeText("video timeline")
        let result = app.buttons["settings.search.result.video-timeline"]
        XCTAssertTrue(result.waitForExistence(timeout: 8), app.debugDescription)
        result.tap()
        XCTAssertTrue(app.navigationBars["Video Timeline"].waitForExistence(timeout: 8))

        let enable = app.switches["settings.videoTimeline.enabled"]
        XCTAssertTrue(enable.waitForExistence(timeout: 8), app.debugDescription)
        let switchControl = enable.switches.firstMatch
        if enable.value as? String != "1" { (switchControl.exists ? switchControl : enable).tap() }
        let center = app.buttons["settings.videoTimeline.aboveCenter"]
        XCTAssertTrue(center.waitForExistence(timeout: 8), app.debugDescription)
        center.tap()
        app.buttons["Time"].firstMatch.tap()
        let right = app.buttons["settings.videoTimeline.belowRight"]
        for _ in 0..<5 where !right.isHittable { app.swipeUp() }
        XCTAssertTrue(right.isHittable, app.debugDescription)
        right.tap()
        app.buttons["Time remaining"].firstMatch.tap()
        app.terminate()

        openVideo(in: app)
        let slider = app.sliders["playback.videoTimeline.slider"]
        let nativeTransport = app.buttons.matching(NSPredicate(format: "identifier == %@", "Play/Pause"))
        let nativePause = nativeTransport.matching(NSPredicate(format: "label == %@", "Pause")).firstMatch
        let nativePlay = nativeTransport.matching(NSPredicate(format: "label == %@", "Play")).firstMatch
        let nativeSlider = app.sliders.matching(
            NSPredicate(format: "identifier != %@", "playback.videoTimeline.slider")
        ).firstMatch
        let elapsed = app.staticTexts["playback.videoTimeline.belowLeft"]
        let clock = app.staticTexts["playback.videoTimeline.aboveCenter"]
        let endsAt = app.staticTexts["playback.videoTimeline.aboveRight"]
        let remaining = app.staticTexts["playback.videoTimeline.belowRight"]
        Self.tapNativeTransport(nativePause, until: nativePlay, in: app)

        func verifyLayout(_ orientation: String) {
            XCTAssertTrue(slider.waitForExistence(timeout: 4), app.debugDescription)
            for label in [clock, endsAt, elapsed, remaining] {
                XCTAssertTrue(label.exists, app.debugDescription)
            }
            XCTAssertTrue(slider.isHittable)
            XCTAssertTrue(nativePlay.isHittable)
            XCTAssertTrue(nativeSlider.isHittable, app.debugDescription)
            let card = [clock, endsAt, elapsed, remaining].reduce(slider.frame) { $0.union($1.frame) }
                .insetBy(dx: -16, dy: -10)
            let nativeTransport = nativePlay.frame.insetBy(dx: -130, dy: 0)
            XCTAssertFalse(card.intersects(nativeTransport), "Timeline overlaps the native transport.")
            XCTAssertFalse(card.intersects(nativeSlider.frame), "Timeline overlaps the native scrubber.")
            XCTAssertLessThan(clock.frame.maxY, slider.frame.midY)
            XCTAssertLessThan(endsAt.frame.maxY, slider.frame.midY)
            XCTAssertGreaterThan(elapsed.frame.minY, slider.frame.midY)
            XCTAssertGreaterThan(remaining.frame.minY, slider.frame.midY)
            XCTAssertLessThan(elapsed.frame.midX, clock.frame.midX)
            XCTAssertLessThan(clock.frame.midX, remaining.frame.midX)
            let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            screenshot.name = "Video Timeline \(orientation)"
            screenshot.lifetime = .keepAlways
            add(screenshot)
        }

        verifyLayout("portrait")
        if let initial = Int(elapsed.label.split(separator: ":").last ?? ""), initial >= 5 {
            nativeSlider.adjust(toNormalizedSliderPosition: 0.1)
            let rewound = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                guard let seconds = Int(elapsed.label.split(separator: ":").last ?? "") else { return false }
                return seconds < 5
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [rewound], timeout: 5), .completed, app.debugDescription)
        }
        let original = try XCTUnwrap(Int(elapsed.label.split(separator: ":").last ?? ""))
        slider.adjust(toNormalizedSliderPosition: 0.65)
        let seek = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            guard let seconds = Int(elapsed.label.split(separator: ":").last ?? "") else { return false }
            return seconds > original + 4 && seconds >= 9 && seconds <= 14
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [seek], timeout: 5), .completed, app.debugDescription)
        XCTAssertTrue(remaining.label.hasPrefix("-0:"), remaining.label)

        device.orientation = .landscapeLeft
        let landscape = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            app.frame.width > app.frame.height
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [landscape], timeout: 5), .completed)
        verifyLayout("landscape")
        device.orientation = .portrait
        let portrait = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            app.frame.width < app.frame.height
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [portrait], timeout: 5), .completed)
        XCTAssertTrue(nativePlay.isHittable, app.debugDescription)
        // Seek back while paused so the 18-second demo remains in flight through the idle window.
        nativeSlider.adjust(toNormalizedSliderPosition: 0.15)
        let stockSeek = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            guard let seconds = Int(elapsed.label.split(separator: ":").last ?? "") else { return false }
            return seconds < 6
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [stockSeek], timeout: 5), .completed, app.debugDescription)
        Self.tapNativeTransport(nativePlay, until: nativePause, in: app)

        let idle = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            !slider.exists && !nativePause.exists
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [idle], timeout: 8), .completed, app.debugDescription)
        tapVideo(in: app)
        let close = app.buttons["playback-close"]
        // Observe both sets of controls together. Successive waits can consume the
        // AVKit reveal window and its status-bar change moves the Close button.
        let revealed = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            guard slider.exists, nativePause.exists, close.exists else { return false }
            let closeFrame = close.frame
            return app.showsPlaybackControl(in: closeFrame) && close.frame == closeFrame
        }, object: nil)
        guard XCTWaiter.wait(for: [revealed], timeout: 3) == .completed else {
            XCTFail("One picture tap should render the timeline, native transport and Close action. " + app.debugDescription)
            return
        }
        close.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(app.buttons["detail.play"].waitForExistence(timeout: 5), app.debugDescription)
    }

    private func openVideo() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--demo", "-resumePlayback", "NO", "-videoPlaybackTimeLayoutByProfile", "{}"]
        openVideo(in: app)
        return app
    }

    private func openVideo(in app: XCUIApplication) {
        app.launch()
        let featured = app.buttons["The Silent Coast"].firstMatch
        XCTAssertTrue(featured.waitForExistence(timeout: 10), app.debugDescription)
        featured.tap()
        let play = app.buttons["detail.play"]
        XCTAssertTrue(play.waitForExistence(timeout: 10), app.debugDescription)
        play.tap()
        XCTAssertTrue(app.buttons["playback.information.open"].waitForExistence(timeout: 5), app.debugDescription)
    }

    static func tapNativeTransport(_ control: XCUIElement, until changed: XCUIElement, in app: XCUIApplication) {
        let viewport = app.frame
        let origin = app.coordinate(withNormalizedOffset: .zero)
        for _ in 0..<3 {
            if changed.exists && changed.isHittable { return }
            if !control.exists {
                app.coordinate(withNormalizedOffset: CGVector(dx: 0.53, dy: 0.41)).tap()
                if changed.exists && changed.isHittable { return }
            }
            guard control.exists else { continue }
            // AVKit’s accessibility lookup can try to scroll transport whose hit point has already faded.
            let frame = control.frame
            let center = CGPoint(x: frame.midX, y: frame.midY)
            guard !frame.isEmpty, viewport.contains(center) else { continue }
            origin.withOffset(CGVector(dx: center.x - viewport.minX, dy: center.y - viewport.minY)).tap()
            let visible = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                changed.exists && changed.isHittable
            }, object: nil)
            if XCTWaiter.wait(for: [visible], timeout: 2) == .completed { return }
        }
        XCTFail("Could not activate \(control) and reveal \(changed). " + app.debugDescription)
    }

    private func tapVideo(in app: XCUIApplication) {
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.53, dy: 0.41)).tap()
    }

    private func tapClose(in app: XCUIApplication, frame: CGRect) {
        let origin = app.coordinate(withNormalizedOffset: .zero)
        origin.withOffset(CGVector(dx: frame.midX - app.frame.minX, dy: frame.midY - app.frame.minY)).tap()
    }

}

extension XCUIApplication {
    var playerCloseControl: XCUIElement {
        if UIDevice.current.userInterfaceIdiom == .pad { return buttons["playback-close"] }
        return buttons.matching(NSPredicate(format: "identifier IN %@", ["playback-close", "Close Button"])).firstMatch
    }

    func revealPlayerCloseControl() -> XCUIElement {
        let close = playerCloseControl
        if !close.exists {
            coordinate(withNormalizedOffset: CGVector(dx: 0.27, dy: 0.60)).tap()
        }
        return close
    }

    func showsPlaybackControl(in frame: CGRect) -> Bool {
        guard let pixels = screenshot().image.cgImage else { return false }
        return showsPlaybackControl(in: frame, screenshot: pixels)
    }

    func showsPlaybackControl(in frame: CGRect, screenshot: CGImage, appBounds: CGRect? = nil) -> Bool {
        // AVKit and Liquid Glass can leave stale hit points in a snapshot.
        // Portrait fixtures keep the playback controls over a black letterbox.
        let bounds = appBounds ?? self.frame
        guard !frame.isEmpty, !bounds.isEmpty else { return false }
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
#elseif os(tvOS)
import XCTest

extension XCUIApplication {
    var playerCloseControl: XCUIElement { buttons["playback-close"] }

    func openTVExternalSubtitles(with remote: XCUIRemote) {
        let primary = descendants(matching: .any).matching(identifier: "playback.captions.primary").firstMatch
        let tabs = descendants(matching: .any).matching(NSPredicate(format: "label == %@", "External Subtitles"))
        let speed = cells["Playback Speed"].firstMatch
        if !speed.exists { remote.press(.up) }
        XCTAssertTrue(speed.waitForExistence(timeout: 8), debugDescription)
        for direction in [XCUIRemote.Button.down, .down, .down] where !primary.exists {
            remote.press(direction)
        }
        func tabFocused() -> Bool { tabs.allElementsBoundByIndex.contains(where: { $0.hasFocus }) }
        for direction in [XCUIRemote.Button.left, .left, .left, .right, .right, .right]
            where !primary.exists && !tabFocused() {
            remote.press(direction)
        }
        if !primary.exists, tabFocused() { remote.press(.select) }
        XCTAssertTrue(primary.waitForExistence(timeout: 8), "External Subtitles should open from the native AVKit content tabs.\n" + debugDescription)
        XCTAssertTrue(tabs.firstMatch.exists, "The native content tab should be labeled External Subtitles.")
    }
}
#endif
