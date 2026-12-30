import Foundation
import XCTest

#if os(iOS)
final class PlaybackResumeRewindUITests: XCTestCase {
    // test/playback/video_player_osd_hide_test.dart
    @MainActor
    func testStockJellyfinVideoDoubleTapsUseSavedSourceSkipsAndLeaveControlsAlone() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_DOUBLE_TAP_URL"],
              let url = URL(string: address), url.host() == "127.0.0.1",
              let user = environment["MOONFIN_DOUBLE_TAP_USER"],
              let userID = environment["MOONFIN_DOUBLE_TAP_USER_ID"],
              let password = environment["MOONFIN_DOUBLE_TAP_PASSWORD"],
              let authorization = environment["MOONFIN_DOUBLE_TAP_AUTHORIZATION"],
              let sourceID = environment["MOONFIN_DOUBLE_TAP_SOURCE"],
              let itemID = environment["MOONFIN_DOUBLE_TAP_ITEM"] else {
            throw XCTSkip("Run the disposable Jellyfin video double-tap integration.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-alwaysAuthenticateSavedProfiles", "NO",
                               "-resumePlayback", "YES", "-applyEDL", "NO", "-maximumBitrate", "0",
                               "-playback.skipBackSeconds", "15", "-playback.skipForwardSeconds", "30",
                               "-startupAccountBehavior", "chooseEveryTime"]
        app.launch()
        for (field, value) in [(app.textFields["login.address"], address), (app.textFields["login.username"], user),
                               (app.secureTextFields["login.password"], password)] {
            reveal(field, in: app)
            tap(field)
            field.typeText(value)
        }
        let signIn = app.buttons["login.signIn"]
        reveal(signIn, in: app)
        tap(signIn)
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 12))
        let skipPasswordSave = app.buttons["Not Now"]
        if skipPasswordSave.waitForExistence(timeout: 2) { skipPasswordSave.tap() }

        let title = "Moonfin Plain Fixture"
        selectTab("Search", in: app, destination: app.searchFields.firstMatch)
        let search = app.searchFields.firstMatch
        tap(search)
        search.typeText(title)
        tap(app.buttons["catalog.item." + itemID])
        tap(app.buttons["detail.play"])

        let left = app.coordinate(withNormalizedOffset: CGVector(dx: 0.16, dy: 0.42))
        let right = app.coordinate(withNormalizedOffset: CGVector(dx: 0.84, dy: 0.42))
        let info = app.buttons["playback.information.open"]
        let pause = app.buttons["Pause"].firstMatch
        if !pause.isHittable { left.tap() }
        tap(pause)
        let anchor = try await reportedPosition(at: url, authorization: authorization, titleName: title, sourceID: sourceID, userID: userID, paused: true)
        XCTAssertGreaterThan(anchor, 150_000_000)
        left.tap()
        XCTAssertTrue(info.waitForExistence(timeout: 3))
        let single = try await reportedPosition(at: url, authorization: authorization, titleName: title, sourceID: sourceID, userID: userID, paused: true)
        XCTAssertLessThanOrEqual(abs(single - anchor), 1_000_000, "A single picture tap must not seek.")

        left.doubleTap()
        let rewound = try await reportedPosition(at: url, authorization: authorization, titleName: title, sourceID: sourceID, userID: userID,
                                                 paused: true, expected: (anchor - 150_000_000), timeout: .seconds(5))
        XCTAssertTrue(info.exists)
        right.doubleTap()
        let advanced = try await reportedPosition(at: url, authorization: authorization, titleName: title, sourceID: sourceID, userID: userID,
                                                  paused: true, expected: (rewound + 300_000_000), timeout: .seconds(5))
        XCTAssertTrue(info.exists)
        XCTAssertGreaterThan(advanced, rewound)

        let play = app.buttons.matching(NSPredicate(format: "identifier == %@ AND label == %@", "Play/Pause", "Play")).firstMatch
        if !play.isHittable { right.tap() }
        tap(play)
        _ = try await reportedPosition(at: url, authorization: authorization,
                                        titleName: title, sourceID: sourceID, userID: userID, paused: false)
        let hidden = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            !info.isHittable && !pause.exists
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [hidden], timeout: 9), .completed, app.debugDescription)
        let playing = try await reportedPosition(at: url, authorization: authorization,
                                                 titleName: title, sourceID: sourceID, userID: userID, paused: false)
        left.doubleTap()
        let playingRewind = try await reportedPosition(at: url, authorization: authorization, titleName: title, sourceID: sourceID, userID: userID,
                                                       paused: false, endsBefore: playing - 50_000_000, timeout: .seconds(7))
        XCTAssertLessThan(playingRewind, playing)
        XCTAssertFalse(info.isHittable, "The seek must leave hidden player actions hidden.")
        XCTAssertFalse(pause.isHittable, "The seek must leave native transport hidden.")
        right.tap()
        let revealed = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in info.isHittable && pause.exists }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [revealed], timeout: 3), .completed, "A single tap still reveals player actions and transport.")
        tap(app.revealPlayerCloseControl())
        XCTAssertTrue(app.buttons["detail.play"].waitForExistence(timeout: 8))

        selectTab("Settings", in: app, destination: app.navigationBars["Settings"])
        let controlsLock = app.switches["settings.playback.controlsLock"]
        reveal(controlsLock, in: app)
        XCTAssertTrue(controlsLock.waitForExistence(timeout: 8))
        let lowerTab = app.tabBars.firstMatch.frame.minY
        for _ in 0..<3 where controlsLock.isHittable && controlsLock.frame.maxY >= lowerTab - 16 {
            app.swipeUp(velocity: .slow)
        }
        XCTAssertTrue(controlsLock.isHittable)
        let nestedSwitch = controlsLock.switches.firstMatch
        if nestedSwitch.exists {
            tap(nestedSwitch)
        } else {
            controlsLock.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.5)).tap()
        }
        XCTAssertEqual(controlsLock.value as? String, "1")

        selectTab("Search", in: app, destination: app.searchFields.firstMatch)
        if !app.buttons["catalog.item." + itemID].exists {
            tap(search)
            search.typeText(title)
        }
        tap(app.buttons["catalog.item." + itemID])
        tap(app.buttons["detail.play"])
        let idleLock = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in !info.isHittable && !pause.exists }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [idleLock], timeout: 9), .completed, "The normal idle delay hides the controls.")
        let beforeLock = try await reportedPosition(at: url, authorization: authorization,
                                                    titleName: title, sourceID: sourceID, userID: userID, paused: false)
        left.doubleTap()
        let unlock = app.buttons["playback.controlsLock.unlock"]
        XCTAssertTrue(unlock.waitForExistence(timeout: 4))
        try await Task.sleep(for: .milliseconds(900))
        let locked = try await reportedPosition(at: url, authorization: authorization,
                                                titleName: title, sourceID: sourceID, userID: userID, paused: false)
        XCTAssertGreaterThanOrEqual(locked, beforeLock - 1_000_000, "The locked picture must not rewind.")
        XCTAssertFalse(info.isHittable)
        unlock.press(forDuration: 0.9)
        XCTAssertTrue(app.buttons["playback.controlsLock.transport"].waitForExistence(timeout: 4))
        let unlocked = try await reportedPosition(at: url, authorization: authorization,
                                                  titleName: title, sourceID: sourceID, userID: userID, paused: false)
        right.doubleTap()
        let unlockedSkip = try await reportedPosition(at: url, authorization: authorization,
                                                      titleName: title, sourceID: sourceID, userID: userID, paused: false,
                                                      startsAfter: unlocked + 250_000_000, timeout: .seconds(7))
        XCTAssertLessThan(unlockedSkip - unlocked, 380_000_000, "Unlock restores the same configured skip.")

        tap(app.revealPlayerCloseControl())
        XCTAssertTrue(app.buttons["detail.play"].waitForExistence(timeout: 8))
    }

    // Pinned video_player_screen.dart temporary speed, surface tap and double-tap handling.
    @MainActor
    func testStockJellyfinIPhonePictureHoldTemporarilyDoublesSpeed() async throws {
        let fixture = ProcessInfo.processInfo.environment
        guard let address = fixture["MOONFIN_HOLD_SPEED_URL"].flatMap(URL.init(string:)), address.host == "127.0.0.1",
              let user = fixture["MOONFIN_HOLD_SPEED_USER"], let viewerID = fixture["MOONFIN_HOLD_SPEED_VIEWER"],
              let password = fixture["MOONFIN_HOLD_SPEED_PASSWORD"], let key = fixture["MOONFIN_HOLD_SPEED_KEY"],
              let authorization = fixture["MOONFIN_HOLD_SPEED_AUTHORIZATION"],
              let item = fixture["MOONFIN_HOLD_SPEED_ITEM"] else {
            throw XCTSkip("Run the disposable Jellyfin hold-speed integration.")
        }
        continueAfterFailure = false
        func record(_ phase: String) async throws {
            var request = URLRequest(url: address.appending(path: "fixture/sample/" + phase))
            request.httpMethod = "POST"
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (_, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 202)
        }

        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-alwaysAuthenticateSavedProfiles", "NO",
                               "-resumePlayback", "YES", "-applyEDL", "YES", "-maximumBitrate", "0",
                               "-playback.skipBackSeconds", "15", "-startupAccountBehavior", "chooseEveryTime"]
        app.launch()
        for (field, value) in [(app.textFields["login.address"], address.absoluteString),
                               (app.textFields["login.username"], user), (app.secureTextFields["login.password"], password)] {
            reveal(field, in: app)
            tap(field)
            field.typeText(value)
        }
        let signIn = app.buttons["login.signIn"]
        reveal(signIn, in: app)
        tap(signIn)
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 12))
        let skipPasswordSave = app.buttons["Not Now"]
        if skipPasswordSave.waitForExistence(timeout: 2) { skipPasswordSave.tap() }

        let title = "Moonfin Hold Speed Fixture"
        selectTab("Search", in: app, destination: app.searchFields.firstMatch)
        let search = app.searchFields.firstMatch
        tap(search)
        search.typeText(title)
        tap(app.buttons["catalog.item." + item])
        tap(app.buttons["detail.play"])

        let picture = app.coordinate(withNormalizedOffset: CGVector(dx: 0.17, dy: 0.42))
        let info = app.buttons["playback.information.open"]
        let pause = app.buttons["Pause"].firstMatch
        let speed = app.buttons["playback.speed"]
        if !speed.waitForExistence(timeout: 3) { picture.tap() }
        tap(speed)
        tap(app.buttons["1.25×"].firstMatch)
        XCTAssertEqual(speed.value as? String, "1.25×")

        // The independent frame clock verifies that a hold while the controls are up does not alter playback.
        try await record("visible")
        picture.press(forDuration: 3.0)
        XCTAssertTrue(info.isHittable)
        let hidden = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            !info.isHittable && !pause.exists
        }, object: nil)
        await fulfillment(of: [hidden], timeout: 10)
        XCTAssertFalse(info.isHittable, "The picture should be eligible only after its controls are hidden.")

        try await record("held")
        picture.press(forDuration: 7.0)
        XCTAssertFalse(app.staticTexts["playback.pictureSpeed"].exists, "Release must remove the 2× indicator.")
        XCTAssertFalse(info.isHittable, "A hold and release leave the player controls hidden.")

        try await record("released")
        try await Task.sleep(for: .seconds(5))
        picture.tap()
        XCTAssertTrue(info.waitForExistence(timeout: 4), "A single picture tap still reveals the controls.")
        XCTAssertEqual(speed.value as? String, "1.25×", "The selected speed must never become the temporary speed.")
        if !pause.isHittable { picture.tap() }
        tap(pause)
        let anchor = try await reportedPosition(at: address, authorization: authorization, titleName: title,
                                                 sourceID: item, userID: viewerID, paused: true)
        XCTAssertGreaterThan(anchor, 190_000_000)
        try await record("paused")
        picture.press(forDuration: 3.0)
        let stillPaused = try await reportedPosition(at: address, authorization: authorization, titleName: title,
                                                      sourceID: item, userID: viewerID, paused: true)
        XCTAssertLessThanOrEqual(abs(stillPaused - anchor), 500_000, "A paused hold must not start playback or seek.")
        picture.doubleTap()
        let rewound = try await reportedPosition(at: address, authorization: authorization, titleName: title,
                                                  sourceID: item, userID: viewerID, paused: true,
                                                  expected: anchor - 150_000_000)
        XCTAssertEqual(Double(rewound - anchor) / 10_000_000, -15, accuracy: 0.2)
        let evidence = XCTAttachment(string: "Jellyfin original clock held at \(anchor) and rewound to \(rewound). Selected speed 1.25×.")
        evidence.name = "Source-clock reporting before and after the signed hold"
        evidence.lifetime = .keepAlways
        add(evidence)
        tap(app.revealPlayerCloseControl())
        XCTAssertTrue(app.buttons["detail.play"].waitForExistence(timeout: 8))
    }

    // Pinned player_swipe_gestures_test.dart and video_player_screen.dart left-side vertical drag.
    @MainActor
    func testStockJellyfinIPhoneBrightnessSwipePreservesNativePlayerGestures() async throws {
        let fixture = ProcessInfo.processInfo.environment
        guard let address = fixture["MOONFIN_BRIGHTNESS_SWIPE_URL"].flatMap(URL.init(string:)), address.host == "127.0.0.1",
              let user = fixture["MOONFIN_BRIGHTNESS_SWIPE_USER"], let viewer = fixture["MOONFIN_BRIGHTNESS_SWIPE_VIEWER"],
              let password = fixture["MOONFIN_BRIGHTNESS_SWIPE_PASSWORD"], let key = fixture["MOONFIN_BRIGHTNESS_SWIPE_KEY"],
              let authorization = fixture["MOONFIN_BRIGHTNESS_SWIPE_AUTHORIZATION"],
              let item = fixture["MOONFIN_BRIGHTNESS_SWIPE_ITEM"] else {
            throw XCTSkip("Run the stock iPhone brightness swipe integration.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-alwaysAuthenticateSavedProfiles", "NO",
                               "-resumePlayback", "NO", "-applyEDL", "YES", "-maximumBitrate", "0",
                               "-playback.skipForwardSeconds", "30", "-startupAccountBehavior", "chooseEveryTime"]
        app.launch()
        for (field, value) in [(app.textFields["login.address"], address.absoluteString),
                               (app.textFields["login.username"], user), (app.secureTextFields["login.password"], password)] {
            reveal(field, in: app)
            tap(field)
            field.typeText(value)
        }
        let signIn = app.buttons["login.signIn"]
        reveal(signIn, in: app)
        tap(signIn)
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 12))
        let skipPasswordSave = app.buttons["Not Now"]
        if skipPasswordSave.waitForExistence(timeout: 2) { skipPasswordSave.tap() }

        let title = "Moonfin Hold Speed Fixture"
        let search = app.searchFields.firstMatch
        let detail = app.buttons["detail.play"]
        let info = app.buttons["playback.information.open"]
        let pause = app.buttons["Pause"].firstMatch
        let play = app.buttons.matching(NSPredicate(format: "identifier == %@ AND label == %@", "Play/Pause", "Play")).firstMatch
        let indicator = app.descendants(matching: .any)["playback.brightnessIndicator"].firstMatch
        let brightness = app.switches["settings.playback.brightnessSwipe"]
        let lockSetting = app.switches["settings.playback.controlsLock"]
        let left = app.coordinate(withNormalizedOffset: CGVector(dx: 0.16, dy: 0.43))
        let right = app.coordinate(withNormalizedOffset: CGVector(dx: 0.84, dy: 0.43))
        let unlock = app.buttons["playback.controlsLock.unlock"]

        func openTitle() {
            selectTab("Search", in: app, destination: search)
            let row = app.buttons["catalog.item." + item]
            if !row.exists {
                tap(search)
                search.typeText(title)
            }
            tap(row)
            tap(detail)
        }
        func closeTitle() {
            tap(app.revealPlayerCloseControl())
            XCTAssertTrue(detail.waitForExistence(timeout: 8))
        }
        func pausedTicks(expected: Int64? = nil) async throws -> Int64 {
            try await reportedPosition(at: address, authorization: authorization, titleName: title,
                                        sourceID: item, userID: viewer, paused: true, expected: expected)
        }
        func swipe(fromX startX: CGFloat, toX endX: CGFloat, fromY startY: CGFloat, toY endY: CGFloat) {
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: startX, dy: startY))
            let end = app.coordinate(withNormalizedOffset: CGVector(dx: endX, dy: endY))
            start.press(forDuration: 0.04, thenDragTo: end)
        }
        func leftSwipe() { swipe(fromX: 0.17, toX: 0.17, fromY: 0.57, toY: 0.31) }
        func checkReadback(onRight: Bool) throws {
            XCTAssertTrue(indicator.exists, "A bare-picture brightness swipe must show the effective readback.")
            let reading = try XCTUnwrap(indicator.value as? String)
            let percent = try XCTUnwrap(Int(reading.trimmingCharacters(in: CharacterSet(charactersIn: "%"))))
            XCTAssertTrue((0...100).contains(percent))
            if let expected = fixture["MOONFIN_BRIGHTNESS_SWIPE_READBACK"].flatMap(Int.init) {
                XCTAssertEqual(percent, expected, "Report the real public display readback even if the simulator ignores a setter.")
            }
            XCTAssertEqual(indicator.frame.midX > app.frame.midX, onRight)
            let attachment = XCTAttachment(screenshot: app.screenshot())
            attachment.name = onRight ? "Brightness readback on opposite side" : "Brightness readback on swipe side"
            attachment.lifetime = .keepAlways
            add(attachment)
            XCTAssertTrue(indicator.waitForNonExistence(timeout: 4))
        }
        func switchValue(_ setting: XCUIElement, to enabled: Bool) {
            reveal(setting, in: app)
            XCTAssertTrue(setting.isHittable)
            let nested = setting.switches.firstMatch
            if nested.exists { nested.tap() }
            else { setting.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap() }
            XCTAssertEqual(setting.value as? String, enabled ? "1" : "0")
        }

        selectTab("Settings", in: app, destination: app.navigationBars["Settings"])
        reveal(brightness, in: app)
        XCTAssertEqual(brightness.value as? String, "1", "New viewers inherit the pinned enabled default.")
        openTitle()
        if !pause.waitForExistence(timeout: 4) { left.tap() }
        tap(pause)
        let anchor = try await pausedTicks()
        XCTAssertGreaterThanOrEqual(anchor, 39_500_000)

        leftSwipe()
        try checkReadback(onRight: false)
        swipe(fromX: 0.84, toX: 0.84, fromY: 0.6, toY: 0.30)
        XCTAssertFalse(indicator.exists, "The right edge remains an ordinary native player gesture.")
        swipe(fromX: 0.18, toX: 0.57, fromY: 0.46, toY: 0.46)
        XCTAssertFalse(indicator.exists, "A horizontal drag must not change brightness.")
        let unchanged = try await pausedTicks()
        XCTAssertLessThanOrEqual(abs(unchanged - anchor), 500_000)
        right.doubleTap()
        let advanced = try await pausedTicks(expected: anchor + 300_000_000)
        XCTAssertEqual(Double(advanced - anchor) / 10_000_000, 30, accuracy: 0.2)

        if !play.isHittable { right.tap() }
        tap(play)
        let hidden = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            !info.isHittable && !pause.exists
        }, object: nil)
        await fulfillment(of: [hidden], timeout: 10)
        var sample = URLRequest(url: address.appending(path: "fixture/sample/held"))
        sample.httpMethod = "POST"
        sample.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
        let (_, response) = try await URLSession.shared.data(for: sample)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 202)
        right.press(forDuration: 7)
        XCTAssertFalse(indicator.exists)
        XCTAssertFalse(info.isHittable)
        right.tap()
        XCTAssertTrue(info.waitForExistence(timeout: 4), "A picture tap still reveals ordinary controls.")
        if !pause.isHittable { right.tap() }
        tap(pause)
        _ = try await pausedTicks()
        closeTitle()

        selectTab("Settings", in: app, destination: app.navigationBars["Settings"])
        linkBrightnessIndicatorToOppositeSide(in: app)
        switchValue(lockSetting, to: true)
        openTitle()
        _ = try await reportedPosition(at: address, authorization: authorization, titleName: title,
                                       sourceID: item, userID: viewer, paused: false)
        let idleLock = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in !info.isHittable && !pause.exists }, object: nil)
        await fulfillment(of: [idleLock], timeout: 10)
        left.doubleTap()
        XCTAssertTrue(unlock.waitForExistence(timeout: 4), "The enabled lock takes ownership when the controls hide.")
        leftSwipe()
        XCTAssertFalse(indicator.exists, "Controls Lock blocks brightness even when the viewer enabled it.")
        unlock.press(forDuration: 0.9)
        let supplementalPause = app.buttons["playback.controlsLock.transport"]
        XCTAssertTrue(supplementalPause.waitForExistence(timeout: 4))
        XCTAssertEqual(supplementalPause.label, "Pause")
        tap(supplementalPause)
        let lockedAnchor = try await pausedTicks()
        leftSwipe()
        try checkReadback(onRight: true)
        let afterUnlock = try await pausedTicks()
        XCTAssertLessThanOrEqual(abs(afterUnlock - lockedAnchor), 500_000)
        closeTitle()

        selectTab("Settings", in: app, destination: app.navigationBars["Settings"])
        switchValue(lockSetting, to: false)
        switchValue(brightness, to: false)
        openTitle()
        let disabledAnchor = try await reportedPosition(at: address, authorization: authorization, titleName: title,
                                                        sourceID: item, userID: viewer, paused: false)
        leftSwipe()
        XCTAssertFalse(indicator.exists, "The viewer can disable brightness swipes during playback.")
        XCTAssertTrue(info.waitForExistence(timeout: 4), "This swipe reaches the unlocked native player.")
        let afterDisabledSwipe = try await reportedPosition(at: address, authorization: authorization, titleName: title,
                                                            sourceID: item, userID: viewer, paused: false,
                                                            startsAfter: disabledAnchor + 5_000_000, timeout: .seconds(16))
        XCTAssertLessThan(afterDisabledSwipe - disabledAnchor, 180_000_000, "A disabled swipe must leave continuous playback.")
        closeTitle()

        let trace = XCTAttachment(string: "First paused source \(anchor), unchanged \(unchanged), double tap \(advanced). Locked \(lockedAnchor); disabled playback \(disabledAnchor) → \(afterDisabledSwipe).")
        trace.name = "Brightness swipes and authorized source clock"
        trace.lifetime = .keepAlways
        add(trace)
    }

    @MainActor
    private func linkBrightnessIndicatorToOppositeSide(in app: XCUIApplication) {
        let picker = app.descendants(matching: .any)["settings.playback.brightnessIndicator"].firstMatch
        reveal(picker, in: app)
        tap(picker)
        tap(app.buttons["Opposite Side"].firstMatch)
    }

    @MainActor
    func testStockJellyfinSwitchesExactPGSOnTheEDLSourceClock() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["MOONFIN_LIVE_JELLYFIN_PGS_SUBTITLE"] == "1",
              let address = environment["MOONFIN_LIVE_JELLYFIN_URL"],
              let url = URL(string: address), url.host() == "127.0.0.1",
              let user = environment["MOONFIN_LIVE_JELLYFIN_USER"],
              let password = environment["MOONFIN_LIVE_JELLYFIN_PASSWORD"],
              let authorization = environment["MOONFIN_LIVE_JELLYFIN_REPORT_AUTHORIZATION"],
              let sourceID = environment["MOONFIN_LIVE_JELLYFIN_PGS_SOURCE"],
              let itemID = environment["MOONFIN_LIVE_JELLYFIN_PGS_ITEM"],
              let rawTrack = environment["MOONFIN_LIVE_JELLYFIN_PGS_TRACK"], let track = Int(rawTrack) else {
            throw XCTSkip("Run the disposable Jellyfin integration with --pgs-subtitle.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-alwaysAuthenticateSavedProfiles", "NO",
                               "-resumePlayback", "YES", "-applyEDL", "YES", "-maximumBitrate", "0",
                               "-startupAccountBehavior", "chooseEveryTime"]
        app.launch()
        for (field, value) in [(app.textFields["login.address"], address), (app.textFields["login.username"], user),
                               (app.secureTextFields["login.password"], password)] {
            reveal(field, in: app)
            tap(field)
            field.typeText(value)
        }
        let signIn = app.buttons["login.signIn"]
        reveal(signIn, in: app)
        tap(signIn)
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 10))
        let title = "Moonfin PGS Fixture"
        selectTab("Search", in: app, destination: app.searchFields.firstMatch)
        let search = app.searchFields.firstMatch
        tap(search)
        search.typeText(title)
        tap(app.buttons["catalog.item.\(itemID)"])
        tap(app.buttons["detail.play"])

        let initial = try await reportedPosition(at: url, authorization: authorization, titleName: title, sourceID: sourceID)
        XCTAssertTrue((39_500_000..<120_000_000).contains(initial), "Expected the reported source position after the opening EDL cut.")
        let plain = try await waitsForJellyfinBitmap(burned: false)
        XCTAssertTrue(plain)
        let picture = app.coordinate(withNormalizedOffset: CGVector(dx: 0.23, dy: 0.48))
        let nativePause = app.buttons["Pause"].firstMatch
        if !nativePause.isHittable { picture.tap() }
        tap(nativePause)
        let paused = try await reportedPosition(at: url, authorization: authorization, titleName: title, sourceID: sourceID, paused: true)

        let menu = app.buttons["playback.externalSubtitles"]
        if !menu.isHittable { picture.tap() }
        tap(menu)
        let bitmap = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Exact PGS bitmap")).firstMatch
        tap(bitmap)
        let burned = try await reportedPosition(at: url, authorization: authorization, titleName: title,
                                                sourceID: sourceID, paused: true, selectedSubtitle: track, timeout: .seconds(25))
        XCTAssertLessThanOrEqual(abs(burned - paused), 2_000_000)
        let rendered = try await waitsForJellyfinBitmap(burned: true)
        XCTAssertTrue(rendered, "Yellow PGS glyphs must be rendered in the actual Jellyfin video.")
        recordPauseState("Jellyfin renders selected embedded PGS", app: app)

        if !menu.isHittable { picture.tap() }
        tap(menu)
        tap(app.buttons["Off"])
        let off = try await reportedPosition(at: url, authorization: authorization, titleName: title,
                                             sourceID: sourceID, paused: true, selectedSubtitle: -1, timeout: .seconds(25))
        XCTAssertLessThanOrEqual(abs(off - burned), 2_000_000)
        let cleared = try await waitsForJellyfinBitmap(burned: false)
        XCTAssertTrue(cleared, "The next video must show the same source without PGS pixels.")
        recordPauseState("Jellyfin restores the same paused source with PGS Off", app: app)
        tap(app.revealPlayerCloseControl())
        XCTAssertTrue(app.buttons["detail.play"].waitForExistence(timeout: 8))
    }

    @MainActor
    private func waitsForJellyfinBitmap(burned: Bool) async throws -> Bool {
        let width = 160
        let height = 320
        for _ in 0..<28 {
            let screenshot = try XCTUnwrap(XCUIScreen.main.screenshot().image.cgImage)
            var pixels = [UInt8](repeating: 0, count: width * height * 4)
            let drawn = pixels.withUnsafeMutableBytes { bytes -> Bool in
                guard let context = CGContext(
                    data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                    space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
                ) else { return false }
                context.interpolationQuality = .none
                context.draw(screenshot, in: CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height)))
                return true
            }
            XCTAssertTrue(drawn)
            var yellow = 0
            var navy = 0
            for y in 97..<223 {
                for x in 32..<128 {
                    let offset = (y * width + x) * 4
                    let red = Int(pixels[offset]), green = Int(pixels[offset + 1]), blue = Int(pixels[offset + 2])
                    if red > 100, green > 100, min(red, green) > blue + 60, abs(red - green) < 45 { yellow += 1 }
                    if blue > red + 50, blue > green + 45 { navy += 1 }
                }
            }
            if navy > 400, burned ? yellow > 60 : yellow < 10 { return true }
            try await Task.sleep(for: .milliseconds(300))
        }
        return false
    }

    @MainActor
    func testStockJellyfinControlsLockRestoresTrailingTransportOnLongPress() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["MOONFIN_LIVE_JELLYFIN_CONTROLS_LOCK"] == "1",
              let address = environment["MOONFIN_LIVE_JELLYFIN_URL"],
              let url = URL(string: address), url.host() == "127.0.0.1",
              let user = environment["MOONFIN_LIVE_JELLYFIN_USER"],
              let password = environment["MOONFIN_LIVE_JELLYFIN_PASSWORD"],
              let authorization = environment["MOONFIN_LIVE_JELLYFIN_REPORT_AUTHORIZATION"] else {
            throw XCTSkip("Run the disposable Jellyfin integration with --controls-lock.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-alwaysAuthenticateSavedProfiles", "NO",
                               "-resumePlayback", "YES", "-applyEDL", "YES", "-maximumBitrate", "0",
                               "-startupAccountBehavior", "chooseEveryTime"]
        app.launch()
        for (field, value) in [(app.textFields["login.address"], address), (app.textFields["login.username"], user),
                               (app.secureTextFields["login.password"], password)] {
            reveal(field, in: app)
            tap(field)
            field.typeText(value)
        }
        let signIn = app.buttons["login.signIn"]
        reveal(signIn, in: app)
        tap(signIn)
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 10))
        selectTab("Settings", in: app, destination: app.navigationBars["Settings"])
        for identifier in ["settings.playback.controlsLock", "settings.playback.pauseDescription"] {
            let choice = app.switches[identifier]
            reveal(choice, in: app)
            XCTAssertTrue(choice.waitForExistence(timeout: 8))
            let bottomBar = app.tabBars.firstMatch.frame.minY
            for _ in 0..<3 where choice.isHittable && choice.frame.maxY >= bottomBar - 16 {
                app.swipeUp(velocity: .slow)
            }
            XCTAssertTrue(choice.isHittable)
            XCTAssertLessThan(choice.frame.maxY, bottomBar)
            XCTAssertEqual(choice.value as? String, "0")
            let switchControl = choice.switches.firstMatch
            if switchControl.exists {
                tap(switchControl)
            } else {
                choice.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.5)).tap()
            }
            XCTAssertEqual(choice.value as? String, "1")
        }
        app.terminate()
        app.launchArguments = ["-finishedWelcome", "YES", "-alwaysAuthenticateSavedProfiles", "NO",
                               "-resumePlayback", "YES", "-applyEDL", "YES", "-maximumBitrate", "0",
                               "-startupAccountBehavior", "lastUsed"]
        app.launch()
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 10))
        tap(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Moonfin EDL Fixture")).firstMatch)
        tap(app.buttons["detail.play"])
        let original = try await reportedPosition(at: url, authorization: authorization)
        XCTAssertTrue((39_500_000..<120_000_000).contains(original))

        let picture = app.coordinate(withNormalizedOffset: CGVector(dx: 0.24, dy: 0.48))
        let lockedHint = app.buttons["playback.controlsLock.unlock"]
        let lock = app.buttons["playback.controlsLock.lock"]
        let transport = app.buttons["playback.controlsLock.transport"]
        let pausedDescription = app.staticTexts["playback.pauseDescription.text"]
        let timeline = app.sliders["playback.videoTimeline.slider"]
        try await Task.sleep(for: .seconds(6))
        XCTAssertFalse(app.playerCloseControl.exists)
        XCTAssertFalse(lockedHint.exists)
        picture.tap()
        XCTAssertTrue(lockedHint.waitForExistence(timeout: 4))
        XCTAssertEqual(lockedHint.label, "Unlock playback controls")
        XCTAssertGreaterThan(lockedHint.frame.midX, app.frame.midX, "The unlock hint sits at the trailing edge.")
        XCTAssertLessThan(lockedHint.frame.minY, app.frame.minY + app.frame.height / 4)
        XCTAssertFalse(app.playerCloseControl.exists)
        XCTAssertFalse(transport.exists)
        tap(lockedHint)
        XCTAssertTrue(lockedHint.exists, "A short tap must not unlock playback.")
        recordPauseState("Locked while playing, with trailing hint", app: app)
        lockedHint.press(forDuration: 0.9)
        XCTAssertTrue(transport.waitForExistence(timeout: 4))
        XCTAssertEqual(transport.label, "Pause")
        XCTAssertTrue(transport.isHittable)
        XCTAssertTrue(app.playerCloseControl.exists)
        XCTAssertTrue(timeline.exists)
        XCTAssertFalse(app.buttons["Play/Pause"].exists, "SwiftUI and AVKit must not both own transport.")
        recordPauseState("Unlocked source-clock transport", app: app)

        tap(transport)
        XCTAssertTrue(lock.waitForExistence(timeout: 4))
        tap(lock)
        XCTAssertTrue(pausedDescription.waitForExistence(timeout: 4))
        picture.tap()
        XCTAssertTrue(lockedHint.waitForExistence(timeout: 4))
        XCTAssertTrue(pausedDescription.exists)
        XCTAssertFalse(transport.exists)
        XCTAssertFalse(app.playerCloseControl.exists)
        lockedHint.press(forDuration: 0.9)
        XCTAssertTrue(transport.waitForExistence(timeout: 4))
        XCTAssertEqual(transport.label, "Play")
        XCTAssertFalse(pausedDescription.exists)
        tap(transport)
        tap(app.playerCloseControl)
        XCTAssertTrue(app.buttons["detail.play"].waitForExistence(timeout: 8))
    }

    @MainActor
    func testStockJellyfinPauseDescriptionPreviewAndSourceClock() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["MOONFIN_LIVE_JELLYFIN_PAUSE_DESCRIPTION"] == "1",
              let address = environment["MOONFIN_LIVE_JELLYFIN_URL"],
              let url = URL(string: address), url.host() == "127.0.0.1",
              let user = environment["MOONFIN_LIVE_JELLYFIN_USER"],
              let password = environment["MOONFIN_LIVE_JELLYFIN_PASSWORD"],
              let authorization = environment["MOONFIN_LIVE_JELLYFIN_REPORT_AUTHORIZATION"] else {
            throw XCTSkip("Run the disposable Jellyfin integration with --pause-description.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        let defaults = ["-finishedWelcome", "YES", "-alwaysAuthenticateSavedProfiles", "NO",
                        "-resumePlayback", "YES", "-applyEDL", "YES", "-maximumBitrate", "0"]
        app.launchArguments = defaults + ["-startupAccountBehavior", "chooseEveryTime"]
        app.launch()
        for (field, value) in [(app.textFields["login.address"], address), (app.textFields["login.username"], user),
                               (app.secureTextFields["login.password"], password)] {
            reveal(field, in: app)
            tap(field)
            field.typeText(value)
        }
        let signIn = app.buttons["login.signIn"]
        reveal(signIn, in: app)
        tap(signIn)
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 10))
        selectTab("Settings", in: app, destination: app.navigationBars["Settings"])
        let toggle = app.switches["settings.playback.pauseDescription"]
        reveal(toggle, in: app)
        XCTAssertTrue(toggle.waitForExistence(timeout: 10))
        XCTAssertEqual(toggle.value as? String, "0")
        let previewControls = app.descendants(matching: .any)["settings.playback.pauseDescription.previewControls"].firstMatch
        let previewDescription = app.staticTexts["settings.playback.pauseDescription.previewDescription"]
        XCTAssertTrue(previewControls.exists)
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.5)).tap()
        XCTAssertEqual(toggle.value as? String, "1")
        XCTAssertTrue(previewDescription.waitForExistence(timeout: 3))
        XCTAssertFalse(previewControls.exists)
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.5)).tap()
        XCTAssertTrue(previewControls.waitForExistence(timeout: 3))
        XCTAssertFalse(previewDescription.exists)
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.5)).tap()
        app.terminate()
        app.launchArguments = defaults + ["-startupAccountBehavior", "lastUsed"]
        app.launch()
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 10))

        let fixtureTitle = "Moonfin EDL Fixture"
        let movie = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", fixtureTitle)).firstMatch
        tap(movie)
        tap(app.buttons["detail.play"])
        let pause = app.buttons["Pause"].firstMatch
        let play = app.buttons["Play"].firstMatch
        let picture = app.coordinate(withNormalizedOffset: CGVector(dx: 0.26, dy: 0.47))
        if !pause.waitForExistence(timeout: 5) { picture.tap() }
        let original = try await reportedPosition(at: url, authorization: authorization)
        XCTAssertTrue((39_500_000..<120_000_000).contains(original), "Jellyfin received original source ticks after the opening EDL cut.")
        let description = app.staticTexts["playback.pauseDescription.text"]
        let pausedPlay = app.buttons["playback.pauseDescription.play"]
        XCTAssertFalse(pausedPlay.exists, "The SwiftUI transport must stay out of ordinary playback.")
        XCTAssertFalse(description.exists)
        if !pause.isHittable { picture.tap() }
        tap(pause)
        XCTAssertFalse(description.exists, "The description waits until the controls hide.")
        XCTAssertFalse(pausedPlay.exists, "The original AVKit controls still own the initial pause.")
        XCTAssertTrue(description.waitForExistence(timeout: 10))
        XCTAssertEqual(description.label, "A quiet story from the authorized Jellyfin title.")
        XCTAssertEqual(app.staticTexts["playback.pauseDescription.title"].label, fixtureTitle)
        XCTAssertTrue(app.playerCloseControl.waitForNonExistence(timeout: 3))
        XCTAssertTrue(play.waitForNonExistence(timeout: 3))
        recordPauseState("Paused description without transport", app: app)

        picture.tap()
        XCTAssertTrue(description.waitForNonExistence(timeout: 3))
        XCTAssertTrue(pausedPlay.waitForExistence(timeout: 4))
        XCTAssertEqual(pausedPlay.label, "Play")
        XCTAssertTrue(pausedPlay.isHittable)
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "label == %@", "Play")).count, 1)
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "identifier IN %@", ["playback-close", "Close Button"])).count, 1)
        recordPauseState("Restored SwiftUI paused transport", app: app)
        tap(pausedPlay)
        XCTAssertTrue(description.waitForNonExistence(timeout: 3))
        XCTAssertTrue(pausedPlay.waitForNonExistence(timeout: 3))
        if !app.playerCloseControl.exists { picture.tap() }
        tap(app.playerCloseControl)
        XCTAssertTrue(app.buttons["detail.play"].waitForExistence(timeout: 8))
    }

    @MainActor
    func testSavedPositionRewindsIntoTheJellyfinEditOnTheOriginalClock() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_LIVE_JELLYFIN_URL"],
              let url = URL(string: address), url.host() == "127.0.0.1",
              let user = environment["MOONFIN_LIVE_JELLYFIN_USER"],
              let password = environment["MOONFIN_LIVE_JELLYFIN_PASSWORD"],
              let authorization = environment["MOONFIN_LIVE_JELLYFIN_REPORT_AUTHORIZATION"] else {
            throw XCTSkip("Run the disposable Jellyfin integration with --resume-rewind.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        let playbackDefaults = ["-finishedWelcome", "YES", "-alwaysAuthenticateSavedProfiles", "NO",
                                "-resumePlayback", "YES", "-applyEDL", "YES", "-maximumBitrate", "0"]
        app.launchArguments = playbackDefaults + ["-startupAccountBehavior", "chooseEveryTime"]
        app.launch()
        for (field, value) in [(app.textFields["login.address"], address), (app.textFields["login.username"], user),
                               (app.secureTextFields["login.password"], password)] {
            reveal(field, in: app)
            tap(field)
            field.typeText(value)
        }
        let signIn = app.buttons["login.signIn"]
        reveal(signIn, in: app)
        tap(signIn)
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 10))
        app.terminate()
        app.launchArguments = playbackDefaults + ["-startupAccountBehavior", "lastUsed"]
        app.launch()
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 10))

        selectTab("Settings", in: app, destination: app.navigationBars["Settings"])
        let picker = app.descendants(matching: .any)["settings.playback.resumeRewind"].firstMatch
        reveal(picker, in: app)
        tap(picker)
        for interval in ["Disabled", "5 seconds", "10 seconds", "15 seconds", "30 seconds"] {
            XCTAssertTrue(app.buttons[interval].firstMatch.waitForExistence(timeout: 4), interval)
        }
        tap(app.buttons["5 seconds"].firstMatch)

        app.terminate()
        app.launch()
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 10))
        let movie = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Moonfin EDL Fixture")).firstMatch
        tap(movie)
        let resume = app.buttons["detail.play"]
        XCTAssertTrue(resume.waitForExistence(timeout: 10))
        XCTAssertEqual(resume.label, "Resume")
        tap(resume)
        XCTAssertTrue(app.playerCloseControl.waitForExistence(timeout: 10))
        let ticks = try await reportedPosition(at: url, authorization: authorization)
        XCTContext.runActivity(named: "Jellyfin received an initial position of \(ticks) ticks") { _ in
            XCTAssertTrue((139_500_000..<170_000_000).contains(ticks),
                          "Expected the original clock at the 14s edit boundary, got \(ticks) ticks")
        }
    }

    @MainActor
    private func recordPauseState(_ name: String, app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func reportedPosition(at url: URL, authorization: String, titleName: String = "Moonfin EDL Fixture",
                                  sourceID: String? = nil, userID: String? = nil,
                                  paused: Bool? = nil, selectedSubtitle: Int? = nil,
                                  expected: Int64? = nil, startsAfter: Int64? = nil, endsBefore: Int64? = nil,
                                  timeout: Duration = .seconds(8)) async throws -> Int64 {
        var request = URLRequest(url: url.appending(path: "Sessions"))
        request.setValue(authorization, forHTTPHeaderField: "Authorization")
        let deadline = ContinuousClock.now + timeout
        var latestTicks: Int64?
        repeat {
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            let sessions = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
            for session in sessions where session["Client"] as? String == "Moonfin" {
                guard userID == nil || session["UserId"] as? String == userID,
                      let title = session["NowPlayingItem"] as? [String: Any],
                      title["Name"] as? String == titleName,
                      let state = session["PlayState"] as? [String: Any],
                      sourceID == nil || state["MediaSourceId"] as? String == sourceID,
                      paused == nil || state["IsPaused"] as? Bool == paused,
                      selectedSubtitle == nil || state["SubtitleStreamIndex"] as? Int == selectedSubtitle,
                      let ticks = state["PositionTicks"] as? Int64 else { continue }
                latestTicks = ticks
                if expected.map({ abs(ticks - $0) <= 2_000_000 }) ?? true,
                   startsAfter.map({ ticks > $0 }) ?? true,
                   endsBefore.map({ ticks < $0 }) ?? true {
                    return ticks
                }
            }
            try await Task.sleep(for: .milliseconds(100))
        } while ContinuousClock.now < deadline
        return try XCTUnwrap(nil as Int64?, "Jellyfin did not receive the expected signed-player source position. "
                             + "Last observed ticks: " + (latestTicks.map(String.init) ?? "none"))
    }

    @MainActor
    private func selectTab(_ title: String, in app: XCUIApplication, destination: XCUIElement) {
        let tab = app.tabBars.buttons[title]
        XCTAssertTrue(tab.waitForExistence(timeout: 8))
        for _ in 0..<3 {
            tab.tap()
            if destination.waitForExistence(timeout: 2) { return }
            let point = CGVector(dx: tab.frame.midX - app.frame.minX, dy: tab.frame.midY - app.frame.minY)
            app.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0)).withOffset(point).tap()
            if destination.waitForExistence(timeout: 2) { return }
        }
        XCTFail("The \(title) tab did not open.")
    }

    @MainActor
    private func reveal(_ element: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<12 where !element.isHittable { app.swipeUp() }
    }

    @MainActor
    private func tap(_ element: XCUIElement) {
        XCTAssertTrue(element.waitForExistence(timeout: 10), element.debugDescription)
        element.tap()
    }
}
#endif
