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

    // Pinned in-player Leave Group removes only this viewer and restores local transport.
    func testStockJellyfinLeavesSyncPlayInTheSameLocalPlayer() async throws {
        struct Receipt: Decodable {
            struct StockGroup: Decodable {
                let id: String
                let participants: [String]
                let state: String

                enum CodingKeys: String, CodingKey {
                    case id = "GroupId", participants = "Participants", state = "State"
                }
            }

            struct Event: Decodable {
                let path: String
                let status: Int
                let authorized: Bool
                let item: String?
                let session: String?
                let ticks: Int64?
                let paused: Bool?
                let occurrence: String?
            }

            let id: String
            let name: String
            let item: String
            let title: String
            let owner: String
            let guest: String
            let events: [Event]
            let ownerSeeks: [Int64]
            let stock: StockGroup

            var leaves: [Event] { events.filter { $0.path == "/SyncPlay/Leave" } }
            var starts: [Event] { events.filter { $0.path == "/Sessions/Playing" } }
            var stops: [Event] { events.filter { $0.path == "/Sessions/Playing/Stopped" } }
            var groupTransport: [Event] {
                events.filter { ["/SyncPlay/Stop", "/SyncPlay/Pause", "/SyncPlay/Unpause", "/SyncPlay/Seek",
                                 "/SyncPlay/SetNewQueue"].contains($0.path) }
            }
        }

        let env = ProcessInfo.processInfo.environment
        guard let address = env["MOONFIN_SYNCPLAY_LEAVE_URL"], let url = URL(string: address), url.host() == "127.0.0.1",
              let password = env["MOONFIN_SYNCPLAY_LEAVE_PASSWORD"], let key = env["MOONFIN_SYNCPLAY_LEAVE_KEY"] else {
            throw XCTSkip("Run with the disposable stock Jellyfin SyncPlay owner and join-only viewer.")
        }
        continueAfterFailure = false

        func state(_ action: String = "state") async throws -> Receipt {
            var request = URLRequest(url: url.appending(path: "fixture/" + action))
            request.httpMethod = action == "state" ? "GET" : "POST"
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }

        func observed(_ description: String, _ predicate: (Receipt) -> Bool) async throws -> Receipt {
            let deadline = ContinuousClock.now + .seconds(14)
            var current = try await state()
            while !predicate(current), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(200))
                current = try await state()
            }
            XCTAssertTrue(predicate(current), description)
            return current
        }

        let initial = try await state()
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime"]
        app.launch()
        defer { app.terminate() }
        for (field, text) in [(app.textFields["login.address"], address), (app.textFields["login.username"], initial.guest),
                              (app.secureTextFields["login.password"], password)] {
            XCTAssertTrue(field.waitForExistence(timeout: 8), app.debugDescription)
            field.tap()
            field.typeText(text)
        }
        app.buttons["login.signIn"].tap()
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 15), app.debugDescription)
        let skipSave = app.buttons["Not Now"]
        if skipSave.waitForExistence(timeout: 3) { skipSave.tap() }
        let homeGroup = app.buttons["syncPlay.home"]
        XCTAssertTrue(homeGroup.waitForExistence(timeout: 8), app.debugDescription)
        homeGroup.tap()
        let join = app.buttons["syncPlay.join." + initial.id]
        XCTAssertTrue(join.waitForExistence(timeout: 8), app.debugDescription)
        join.tap()
        _ = try await observed("Stock group has the separate owner and exact join-only iPhone viewer.") {
            $0.stock.id == initial.id && Set($0.stock.participants) == Set([initial.owner, initial.guest])
        }
        _ = try await state("start")

        let group = app.buttons["syncPlay.player.group"]
        let queue = app.buttons["syncPlay.transport.queue"]
        let position = app.sliders["syncPlay.transport.position"]
        let sheet = app.navigationBars["SyncPlay Group"]
        let leave = app.buttons["syncPlay.player.leave"]
        let done = sheet.buttons["Done"]
        XCTAssertTrue(group.waitForExistence(timeout: 20) && queue.exists, app.debugDescription)
        _ = try await observed("The authorized guest opened exactly the stock occurrence and reported Ready.") {
            $0.starts.contains { $0.authorized && $0.item == initial.item && $0.session != nil }
                && $0.events.contains { $0.path == "/SyncPlay/Ready" && $0.authorized && $0.occurrence != nil && (200..<300).contains($0.status) }
        }
        _ = try await state("pause")
        let ready = try await observed("The exact guest player is paused at eight source seconds in the same stock group.") {
            $0.stock.id == initial.id && Set($0.stock.participants) == Set([initial.owner, initial.guest])
                && $0.events.contains {
                    $0.path == "/Sessions/Playing/Progress" && $0.authorized && $0.item == initial.item
                        && $0.paused == true && abs(($0.ticks ?? 0) - 80_000_000) < 10_000_000
                }
        }
        let start = try XCTUnwrap(ready.starts.last)
        XCTAssertEqual(ready.starts.count, 1)
        let session = try XCTUnwrap(start.session)
        XCTAssertTrue(position.exists, app.debugDescription)

        func openGroup() {
            group.tap()
            XCTAssertTrue(sheet.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(app.staticTexts["Group, " + initial.name].exists && leave.exists, app.debugDescription)
            let viewers = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", initial.owner)).firstMatch
            XCTAssertTrue(viewers.exists && viewers.label.contains(initial.guest), app.debugDescription)
            XCTAssertTrue(app.switches["syncPlay.player.ignoreWait"].exists, app.debugDescription)
        }

        openGroup()
        done.tap()
        XCTAssertTrue(sheet.waitForNonExistence(timeout: 8) && position.exists, app.debugDescription)
        let passive = try await state()
        XCTAssertTrue(passive.leaves.isEmpty && passive.stops.isEmpty && passive.groupTransport.isEmpty)
        XCTAssertEqual(Set(passive.stock.participants), Set([initial.owner, initial.guest]))

        openGroup()
        _ = try await state("deny")
        leave.tap()
        XCTAssertTrue(app.staticTexts["syncPlay.player.leaveError"].waitForExistence(timeout: 8), app.debugDescription)
        let refused = try await state()
        XCTAssertTrue(sheet.exists && leave.isEnabled, app.debugDescription)
        XCTAssertEqual(refused.leaves.map(\.status), [403])
        XCTAssertEqual(Set(refused.stock.participants), Set([initial.owner, initial.guest]))
        XCTAssertTrue(refused.stops.isEmpty && refused.groupTransport.isEmpty)
        _ = try await state("allow")

        leave.tap()
        XCTAssertTrue(sheet.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(group.waitForNonExistence(timeout: 8) && !queue.exists && !position.exists, app.debugDescription)
        let detached = try await observed("Stock kept the owner and acknowledged exactly one guest Leave.") {
            $0.stock.id == initial.id && $0.stock.participants == [initial.owner]
                && $0.leaves.contains { $0.authorized && (200..<300).contains($0.status) }
        }
        XCTAssertEqual(detached.leaves.count, 2)
        XCTAssertTrue(detached.leaves.allSatisfy(\.authorized))
        XCTAssertEqual(detached.starts.count, 1)
        XCTAssertTrue(detached.stops.isEmpty && detached.groupTransport.isEmpty)
        _ = try await state("owner-seek")

        let close = app.revealPlayerCloseControl()
        XCTAssertTrue(close.waitForExistence(timeout: 8), app.debugDescription)
        close.tap()
        let stopped = try await observed("Local Close stopped only the exact original native playback session.") {
            $0.stops.count == 1 && $0.stops[0].session == session && $0.stops[0].item == initial.item
        }
        XCTAssertEqual(stopped.starts.count, 1)
        XCTAssertEqual(stopped.leaves.count, 2)
        XCTAssertEqual(stopped.ownerSeeks, [80_000_000, 160_000_000])
        XCTAssertEqual(stopped.stock.participants, [initial.owner])
        let final = try XCTUnwrap(stopped.stops.first)
        XCTAssertTrue(final.authorized && (200..<300).contains(final.status))
        XCTAssertEqual(Double(try XCTUnwrap(final.ticks)) / 10_000_000, 8, accuracy: 1.5)
        XCTAssertTrue(stopped.groupTransport.isEmpty)
        XCTAssertTrue(app.navigationBars["SyncPlay"].waitForExistence(timeout: 8), app.debugDescription)
    }

    // The pinned player switch retains the confirmed per-member preference across sheet reopen.
    func testStockJellyfinConfirmsIgnoreWaitForOnlyTheCurrentSyncPlayMember() async throws {
        struct Receipt: Decodable {
            struct StockGroup: Decodable {
                let id: String
                let participants: [String]
                let state: String

                enum CodingKeys: String, CodingKey {
                    case id = "GroupId", participants = "Participants", state = "State"
                }
            }

            struct Event: Decodable {
                let path: String
                let status: Int
                let authorized: Bool
                let item: String?
                let session: String?
                let ticks: Int64?
                let paused: Bool?
                let occurrence: String?
                let ignoreWait: Bool?
            }

            let id: String
            let name: String
            let item: String
            let owner: String
            let guest: String
            let events: [Event]
            let stock: StockGroup
            let otherWrites: [String]

            var changes: [Event] { events.filter { $0.path == "/SyncPlay/SetIgnoreWait" } }
            var starts: [Event] { events.filter { $0.path == "/Sessions/Playing" } }
            var progress: [Event] { events.filter { $0.path == "/Sessions/Playing/Progress" } }
        }

        let env = ProcessInfo.processInfo.environment
        guard let address = env["MOONFIN_SYNCPLAY_IGNORE_WAIT_URL"], let url = URL(string: address), url.host() == "127.0.0.1",
              let password = env["MOONFIN_SYNCPLAY_IGNORE_WAIT_PASSWORD"], let key = env["MOONFIN_SYNCPLAY_IGNORE_WAIT_KEY"] else {
            throw XCTSkip("Run with the disposable stock Jellyfin Ignore Wait owner and JoinGroups viewer.")
        }
        continueAfterFailure = false

        func state(_ action: String = "state") async throws -> Receipt {
            var request = URLRequest(url: url.appending(path: "fixture/" + action))
            request.httpMethod = action == "state" ? "GET" : "POST"
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }

        func observed(_ description: String, _ predicate: (Receipt) -> Bool) async throws -> Receipt {
            let deadline = ContinuousClock.now + .seconds(12)
            var current = try await state()
            while !predicate(current), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(150))
                current = try await state()
            }
            XCTAssertTrue(predicate(current), description)
            return current
        }

        let initial = try await state()
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime"]
        app.launch()
        defer { app.terminate() }
        for (field, text) in [(app.textFields["login.address"], address), (app.textFields["login.username"], initial.guest),
                              (app.secureTextFields["login.password"], password)] {
            XCTAssertTrue(field.waitForExistence(timeout: 8), app.debugDescription)
            field.tap()
            field.typeText(text)
        }
        app.buttons["login.signIn"].tap()
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 15), app.debugDescription)
        let skipSave = app.buttons["Not Now"]
        if skipSave.waitForExistence(timeout: 3) { skipSave.tap() }
        let homeGroup = app.navigationBars["Home"].buttons["syncPlay.home"]
        XCTAssertTrue(homeGroup.waitForExistence(timeout: 8), app.debugDescription)
        let groups = app.navigationBars["SyncPlay"]
        for _ in 0..<3 where !groups.exists {
            let frame = homeGroup.frame
            XCTAssertTrue(app.frame.contains(frame) && !frame.isEmpty, app.debugDescription)
            app.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: frame.midX - app.frame.minX, dy: frame.midY - app.frame.minY)).tap()
            if groups.waitForExistence(timeout: 2) { break }
        }
        XCTAssertTrue(groups.exists, app.debugDescription)
        let join = app.buttons["syncPlay.join." + initial.id]
        XCTAssertTrue(join.waitForExistence(timeout: 8), app.debugDescription)
        join.tap()
        _ = try await observed("The separate stock owner and exact JoinGroups viewer belong to the same group.") {
            $0.stock.id == initial.id && Set($0.stock.participants) == Set([initial.owner, initial.guest])
        }
        _ = try await state("start")

        let group = app.buttons["syncPlay.player.group"]
        let sheet = app.navigationBars["SyncPlay Group"]
        let toggle = app.switches["syncPlay.player.ignoreWait"]
        let error = app.staticTexts["syncPlay.player.ignoreWaitError"]
        let position = app.sliders["syncPlay.transport.position"]
        let done = sheet.buttons["Done"]
        XCTAssertTrue(group.waitForExistence(timeout: 20), app.debugDescription)
        let initialPlayback = try await observed("The authorized iPhone player is paused at eight seconds for the exact occurrence.") {
            $0.starts.count == 1 && $0.progress.contains {
                $0.authorized && $0.item == initial.item && $0.paused == true && $0.ticks == 80_000_000
            } && $0.events.contains { $0.path == "/SyncPlay/Ready" && $0.authorized && $0.occurrence != nil }
        }
        let session = try XCTUnwrap(initialPlayback.starts.first?.session)
        _ = try await state("prepare-paused")
        let playing = try await observed("The stock owner paused the exact fixture before the guest changes its policy.") {
            $0.stock.state == "Paused" && $0.progress.last?.authorized == true && $0.progress.last?.paused == true
        }
        let pausedTicks = try XCTUnwrap(playing.progress.last?.ticks)
        XCTAssertLessThan(abs(pausedTicks - 80_000_000), 20_000_000)
        let expectedUsers = Set([initial.owner, initial.guest])

        func expectToggle(_ value: String) {
            let expectation = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                toggle.exists && toggle.isEnabled && toggle.value as? String == value
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: 6), .completed, app.debugDescription)
        }

        func openGroup(confirmedValue: String) {
            group.tap()
            XCTAssertTrue(sheet.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(app.staticTexts["Group, " + initial.name].exists, app.debugDescription)
            expectToggle(confirmedValue)
        }

        func closeGroup() {
            done.tap()
            XCTAssertTrue(sheet.waitForNonExistence(timeout: 8) && position.exists, app.debugDescription)
        }

        func expectSamePlayback(_ receipt: Receipt) {
            XCTAssertEqual(receipt.stock.id, initial.id)
            XCTAssertEqual(Set(receipt.stock.participants), expectedUsers)
            XCTAssertEqual(receipt.stock.state, playing.stock.state)
            XCTAssertTrue(receipt.otherWrites.isEmpty)
            XCTAssertEqual(receipt.starts.count, 1)
            XCTAssertFalse(receipt.progress.isEmpty)
            let settledReports = receipt.progress.dropFirst(playing.progress.count - 1)
            XCTAssertTrue(settledReports.allSatisfy {
                $0.item == initial.item && $0.session == session && $0.paused == true
                    && abs(($0.ticks ?? 0) - pausedTicks) < 2_500_000
            })
        }

        func tapSwitchThumb() {
            toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.89, dy: 0.5)).tap()
        }

        openGroup(confirmedValue: "0")
        let baseline = try await state("hold-enable")
        XCTAssertTrue(baseline.changes.isEmpty)
        expectSamePlayback(baseline)

        tapSwitchThumb()
        let held = try await observed("Stock accepted one authenticated ON request before its acknowledgement reached the app.") {
            $0.changes.contains { $0.authorized && $0.ignoreWait == true && $0.status == 204 }
        }
        XCTAssertEqual(held.changes.count, 1)
        XCTAssertTrue(toggle.exists && !toggle.isEnabled && toggle.value as? String == "0", app.debugDescription)
        tapSwitchThumb()
        let afterDuplicateTap = try await state("release-enable")
        XCTAssertEqual(afterDuplicateTap.changes.count, 1)
        expectToggle("1")
        closeGroup()
        openGroup(confirmedValue: "1")
        expectSamePlayback(try await state())

        _ = try await state("deny-disable")
        tapSwitchThumb()
        XCTAssertTrue(error.waitForExistence(timeout: 8), app.debugDescription)
        expectToggle("1")
        let refused = try await state()
        XCTAssertEqual(refused.changes.map(\.status), [204, 403])
        XCTAssertEqual(refused.changes.compactMap(\.ignoreWait), [true, false])
        expectSamePlayback(refused)

        _ = try await state("allow-disable")
        tapSwitchThumb()
        expectToggle("0")
        XCTAssertFalse(error.exists, app.debugDescription)
        closeGroup()
        openGroup(confirmedValue: "0")
        closeGroup()
        let final = try await state("finish")
        XCTAssertEqual(final.changes.map(\.status), [204, 403, 204])
        XCTAssertEqual(final.changes.compactMap(\.ignoreWait), [true, false, false])
        XCTAssertTrue(final.changes.allSatisfy(\.authorized))
        expectSamePlayback(final)
    }

    // The pinned queue names each upcoming position and edits by playlist occurrence, including duplicate titles.
    func testStockJellyfinConfirmsGroupQueueModesWithoutChangingPlayback() async throws {
        struct Receipt: Decodable {
            struct Group: Decodable {
                let id: String
                let participants: [String]
                let state: String

                enum CodingKeys: String, CodingKey {
                    case id = "GroupId", participants = "Participants", state = "State"
                }
            }

            struct Queue: Decodable {
                let group: String
                let ids: [String]
                let index: Int
                let repeatMode: String
                let shuffleMode: String

                enum CodingKeys: String, CodingKey {
                    case group, ids, index
                    case repeatMode = "repeat", shuffleMode = "shuffle"
                }
            }

            struct Event: Decodable {
                let path: String
                let status: Int
                let authorized: Bool
                let item: String?
                let session: String?
                let ticks: Int64?
                let paused: Bool?
                let occurrence: String?
                let requestedMode: String?
            }

            let id: String
            let item: String
            let title: String
            let owner: String
            let guest: String
            let events: [Event]
            let stock: Group
            let otherWrites: [String]
            let ownerQueue: Queue?
            let heldModes: [String: Queue]

            var modeChanges: [Event] { events.filter { ["/SyncPlay/SetRepeatMode", "/SyncPlay/SetShuffleMode"].contains($0.path) } }
            var starts: [Event] { events.filter { $0.path == "/Sessions/Playing" } }
            var progress: [Event] { events.filter { $0.path == "/Sessions/Playing/Progress" } }
        }

        let env = ProcessInfo.processInfo.environment
        guard env["MOONFIN_SYNCPLAY_QUEUE_FEATURE"] == "modes",
              let address = env["MOONFIN_SYNCPLAY_QUEUE_URL"], let url = URL(string: address), url.host() == "127.0.0.1",
              let password = env["MOONFIN_SYNCPLAY_QUEUE_PASSWORD"], let key = env["MOONFIN_SYNCPLAY_QUEUE_KEY"] else {
            throw XCTSkip("Run with the disposable stock Jellyfin queue owner and JoinGroups viewer.")
        }
        continueAfterFailure = false

        func state(_ action: String = "state") async throws -> Receipt {
            var request = URLRequest(url: url.appending(path: "fixture/" + action))
            request.httpMethod = action == "state" ? "GET" : "POST"
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }

        func observed(_ description: String, _ predicate: (Receipt) -> Bool) async throws -> Receipt {
            let deadline = ContinuousClock.now + .seconds(12)
            var receipt = try await state()
            while !predicate(receipt), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(150))
                receipt = try await state()
            }
            XCTAssertTrue(predicate(receipt), description)
            return receipt
        }

        let initial = try await state()
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime"]
        app.launch()
        defer { app.terminate() }
        for (field, text) in [(app.textFields["login.address"], address), (app.textFields["login.username"], initial.guest),
                              (app.secureTextFields["login.password"], password)] {
            XCTAssertTrue(field.waitForExistence(timeout: 8), app.debugDescription)
            field.tap()
            field.typeText(text)
        }
        app.buttons["login.signIn"].tap()
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 15), app.debugDescription)
        let skipSave = app.buttons["Not Now"]
        if skipSave.waitForExistence(timeout: 3) { skipSave.tap() }
        let homeGroup = app.navigationBars["Home"].buttons["syncPlay.home"]
        XCTAssertTrue(homeGroup.waitForExistence(timeout: 8), app.debugDescription)
        let groups = app.navigationBars["SyncPlay"]
        for _ in 0..<3 where !groups.exists {
            let frame = homeGroup.frame
            XCTAssertTrue(app.frame.contains(frame) && !frame.isEmpty, app.debugDescription)
            app.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: frame.midX - app.frame.minX, dy: frame.midY - app.frame.minY)).tap()
            if groups.waitForExistence(timeout: 2) { break }
        }
        XCTAssertTrue(groups.exists, app.debugDescription)
        let join = app.buttons["syncPlay.join." + initial.id]
        XCTAssertTrue(join.waitForExistence(timeout: 8), app.debugDescription)
        join.tap()
        let viewers = Set([initial.owner, initial.guest])
        _ = try await observed("The stock group contains the exact owner and real JoinGroups guest.") {
            $0.stock.id == initial.id && Set($0.stock.participants) == viewers
        }

        let started = try await state("start")
        let original = try XCTUnwrap(started.ownerQueue?.ids)
        XCTAssertEqual(original.count, 3)
        XCTAssertEqual(Set(original).count, 3)
        let currentIndex = try XCTUnwrap(started.ownerQueue?.index)
        XCTAssertEqual(currentIndex, 1)
        let current = original[currentIndex]

        let initialPlayback = try await observed("The exact guest playback started paused at eight seconds.") {
            $0.starts.count == 1 && $0.progress.contains {
                $0.authorized && $0.item == initial.item && $0.paused == true && $0.ticks == 80_000_000
            } && $0.events.contains { $0.path == "/SyncPlay/Ready" && $0.authorized && $0.occurrence == current }
        }
        let session = try XCTUnwrap(initialPlayback.starts.first?.session)
        _ = try await state("prepare-paused")
        let playing = try await observed("The owner paused the exact original item before the guest queue edits.") {
            $0.stock.state == "Paused" && $0.progress.last?.authorized == true && $0.progress.last?.paused == true
        }
        let pausedTicks = try XCTUnwrap(playing.progress.last?.ticks)
        XCTAssertLessThan(abs(pausedTicks - 80_000_000), 20_000_000)

        let queue = app.buttons["syncPlay.transport.queue"]
        let sheet = app.navigationBars["Group Queue"]
        let repeatPicker = app.buttons["syncPlay.queue.repeat"].firstMatch
        let shuffleSwitch = app.switches["syncPlay.queue.shuffle"].firstMatch
        let pending = app.descendants(matching: .any)["syncPlay.queue.modeUpdating"].firstMatch
        let refusal = app.staticTexts["syncPlay.queue.modeError"]

        func openQueue() {
            XCTAssertTrue(queue.waitForExistence(timeout: 8), app.debugDescription)
            queue.tap()
            XCTAssertTrue(sheet.waitForExistence(timeout: 8), app.debugDescription)
        }

        func chooseRepeat(_ title: String) {
            XCTAssertTrue(repeatPicker.waitForExistence(timeout: 6) && repeatPicker.isEnabled, app.debugDescription)
            repeatPicker.tap()
            let choice = app.buttons[title].firstMatch
            XCTAssertTrue(choice.waitForExistence(timeout: 6), app.debugDescription)
            choice.tap()
        }

        func toggleShuffle() {
            let enabled = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                shuffleSwitch.exists && shuffleSwitch.isEnabled && shuffleSwitch.isHittable
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [enabled], timeout: 6), .completed, app.debugDescription)
            shuffleSwitch.coordinate(withNormalizedOffset: CGVector(dx: 0.89, dy: 0.5)).tap()
        }

        func expectModes(repeat repeatValue: String, shuffle shuffleValue: String) {
            let expectation = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                repeatPicker.staticTexts[repeatValue].exists && shuffleSwitch.value as? String == shuffleValue
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: 6), .completed, app.debugDescription)
        }

        func expectSamePlayback(_ receipt: Receipt, index: Int) {
            XCTAssertEqual(receipt.stock.id, initial.id)
            XCTAssertEqual(Set(receipt.stock.participants), viewers)
            XCTAssertEqual(receipt.stock.state, "Paused")
            XCTAssertEqual(receipt.ownerQueue?.group, initial.id)
            XCTAssertEqual(receipt.ownerQueue?.index, index)
            if let ownerQueue = receipt.ownerQueue {
                XCTAssertTrue(ownerQueue.ids.indices.contains(index))
                XCTAssertEqual(ownerQueue.ids[index], current)
                XCTAssertEqual(Set(ownerQueue.ids), Set(original))
            }
            XCTAssertEqual(receipt.starts.count, 1)
            XCTAssertTrue(receipt.otherWrites.isEmpty)
            XCTAssertFalse(receipt.events.contains {
                ["/SyncPlay/Leave", "/SyncPlay/Stop", "/SyncPlay/Pause", "/SyncPlay/Unpause", "/SyncPlay/Seek",
                 "/SyncPlay/MovePlaylistItem", "/SyncPlay/RemoveFromPlaylist", "/Sessions/Playing/Stopped"].contains($0.path)
            })
            XCTAssertTrue(receipt.progress.dropFirst(playing.progress.count - 1).allSatisfy {
                $0.authorized && $0.item == initial.item && $0.session == session && $0.paused == true
                    && abs(($0.ticks ?? 0) - pausedTicks) < 2_500_000
            })
        }

        func expectMode(_ action: String, count: Int, status: Int, value: String,
                        repeatMode: String, shuffleMode: String, index: Int) async throws -> Receipt {
            let receipt = try await observed("The exact authorized queue mode change, with independent stock readback.") {
                $0.modeChanges.count == count && $0.modeChanges.last?.status == status
                    && $0.ownerQueue?.repeatMode == repeatMode && $0.ownerQueue?.shuffleMode == shuffleMode
                    && (!action.hasPrefix("hold-") || $0.heldModes[action]?.index == index)
            }
            XCTAssertTrue(receipt.modeChanges.allSatisfy(\.authorized))
            XCTAssertEqual(receipt.modeChanges.last?.requestedMode, value)
            expectSamePlayback(receipt, index: index)
            return receipt
        }

        openQueue()
        expectModes(repeat: "Off", shuffle: "0")
        chooseRepeat("Off")
        let unchanged = try await state()
        XCTAssertTrue(unchanged.modeChanges.isEmpty)
        _ = try await state("hold-repeat")
        chooseRepeat("One")
        _ = try await expectMode("hold-repeat", count: 1, status: 204, value: "RepeatOne",
                                 repeatMode: "RepeatOne", shuffleMode: "Sorted", index: 1)
        XCTAssertTrue(pending.exists && !repeatPicker.isEnabled && !shuffleSwitch.isEnabled, app.debugDescription)
        XCTAssertTrue(repeatPicker.staticTexts["Off"].exists, app.debugDescription)
        XCTAssertEqual(shuffleSwitch.value as? String, "0")
        _ = try await state("release-mode")
        XCTAssertTrue(pending.waitForNonExistence(timeout: 8), app.debugDescription)
        expectModes(repeat: "One", shuffle: "0")

        _ = try await state("deny-all")
        chooseRepeat("All")
        XCTAssertTrue(refusal.waitForExistence(timeout: 8), app.debugDescription)
        _ = try await expectMode("deny-all", count: 2, status: 403, value: "RepeatAll",
                                 repeatMode: "RepeatOne", shuffleMode: "Sorted", index: 1)
        expectModes(repeat: "One", shuffle: "0")

        _ = try await state("allow-all")
        chooseRepeat("All")
        _ = try await expectMode("allow-all", count: 3, status: 204, value: "RepeatAll",
                                 repeatMode: "RepeatAll", shuffleMode: "Sorted", index: 1)
        expectModes(repeat: "All", shuffle: "0")
        XCTAssertFalse(refusal.exists, app.debugDescription)

        _ = try await state("allow-off")
        chooseRepeat("Off")
        _ = try await expectMode("allow-off", count: 4, status: 204, value: "RepeatNone",
                                 repeatMode: "RepeatNone", shuffleMode: "Sorted", index: 1)
        expectModes(repeat: "Off", shuffle: "0")

        _ = try await state("hold-shuffle")
        toggleShuffle()
        _ = try await expectMode("hold-shuffle", count: 5, status: 204, value: "Shuffle",
                                 repeatMode: "RepeatNone", shuffleMode: "Shuffle", index: 0)
        XCTAssertTrue(pending.exists && !repeatPicker.isEnabled && !shuffleSwitch.isEnabled, app.debugDescription)
        XCTAssertEqual(shuffleSwitch.value as? String, "0")
        _ = try await state("release-mode")
        XCTAssertTrue(pending.waitForNonExistence(timeout: 8), app.debugDescription)
        expectModes(repeat: "Off", shuffle: "1")

        _ = try await state("deny-sorted")
        toggleShuffle()
        XCTAssertTrue(refusal.waitForExistence(timeout: 8), app.debugDescription)
        _ = try await expectMode("deny-sorted", count: 6, status: 403, value: "Sorted",
                                 repeatMode: "RepeatNone", shuffleMode: "Shuffle", index: 0)
        expectModes(repeat: "Off", shuffle: "1")

        _ = try await state("allow-sorted")
        toggleShuffle()
        let sorted = try await expectMode("allow-sorted", count: 7, status: 204, value: "Sorted",
                                          repeatMode: "RepeatNone", shuffleMode: "Sorted", index: 1)
        XCTAssertEqual(sorted.ownerQueue?.ids, original)
        expectModes(repeat: "Off", shuffle: "0")
        XCTAssertFalse(refusal.exists, app.debugDescription)

        sheet.buttons["Done"].tap()
        XCTAssertTrue(sheet.waitForNonExistence(timeout: 8) && queue.exists, app.debugDescription)
        openQueue()
        expectModes(repeat: "Off", shuffle: "0")
        let finished = try await state("finish")
        XCTAssertEqual(finished.modeChanges.map(\.status), [204, 403, 204, 204, 204, 403, 204])
        XCTAssertEqual(finished.modeChanges.map(\.path), Array(repeating: "/SyncPlay/SetRepeatMode", count: 4)
                       + Array(repeating: "/SyncPlay/SetShuffleMode", count: 3))
        expectSamePlayback(finished, index: 1)
    }

    func testStockJellyfinEditsOnlyTheExactUpcomingSyncPlayDuplicate() async throws {
        struct Receipt: Decodable {
            struct Group: Decodable {
                let id: String
                let participants: [String]
                let state: String

                enum CodingKeys: String, CodingKey {
                    case id = "GroupId", participants = "Participants", state = "State"
                }
            }

            struct Queue: Decodable {
                let group: String
                let ids: [String]
                let index: Int
            }

            struct Event: Decodable {
                let path: String
                let status: Int
                let authorized: Bool
                let item: String?
                let session: String?
                let ticks: Int64?
                let paused: Bool?
                let occurrence: String?
                let index: Int?
                let removals: [String]?
                let clear: Bool?
                let clearPlaying: Bool?
            }

            let id: String
            let item: String
            let title: String
            let owner: String
            let guest: String
            let events: [Event]
            let stock: Group
            let otherWrites: [String]
            let ownerQueue: Queue?
            let heldQueue: Queue?
            let target: String?

            var edits: [Event] { events.filter { ["/SyncPlay/MovePlaylistItem", "/SyncPlay/RemoveFromPlaylist"].contains($0.path) } }
            var starts: [Event] { events.filter { $0.path == "/Sessions/Playing" } }
            var progress: [Event] { events.filter { $0.path == "/Sessions/Playing/Progress" } }
        }

        let env = ProcessInfo.processInfo.environment
        guard let address = env["MOONFIN_SYNCPLAY_QUEUE_URL"], let url = URL(string: address), url.host() == "127.0.0.1",
              let password = env["MOONFIN_SYNCPLAY_QUEUE_PASSWORD"], let key = env["MOONFIN_SYNCPLAY_QUEUE_KEY"] else {
            throw XCTSkip("Run with the disposable stock Jellyfin queue owner and JoinGroups viewer.")
        }
        continueAfterFailure = false

        func state(_ action: String = "state") async throws -> Receipt {
            var request = URLRequest(url: url.appending(path: "fixture/" + action))
            request.httpMethod = action == "state" ? "GET" : "POST"
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }

        func observed(_ description: String, _ predicate: (Receipt) -> Bool) async throws -> Receipt {
            let deadline = ContinuousClock.now + .seconds(12)
            var receipt = try await state()
            while !predicate(receipt), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(150))
                receipt = try await state()
            }
            XCTAssertTrue(predicate(receipt), description)
            return receipt
        }

        let initial = try await state()
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime"]
        app.launch()
        defer { app.terminate() }
        for (field, text) in [(app.textFields["login.address"], address), (app.textFields["login.username"], initial.guest),
                              (app.secureTextFields["login.password"], password)] {
            XCTAssertTrue(field.waitForExistence(timeout: 8), app.debugDescription)
            field.tap()
            field.typeText(text)
        }
        app.buttons["login.signIn"].tap()
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 15), app.debugDescription)
        let skipSave = app.buttons["Not Now"]
        if skipSave.waitForExistence(timeout: 3) { skipSave.tap() }
        let homeGroup = app.navigationBars["Home"].buttons["syncPlay.home"]
        XCTAssertTrue(homeGroup.waitForExistence(timeout: 8), app.debugDescription)
        let groups = app.navigationBars["SyncPlay"]
        for _ in 0..<3 where !groups.exists {
            let frame = homeGroup.frame
            XCTAssertTrue(app.frame.contains(frame) && !frame.isEmpty, app.debugDescription)
            app.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: frame.midX - app.frame.minX, dy: frame.midY - app.frame.minY)).tap()
            if groups.waitForExistence(timeout: 2) { break }
        }
        XCTAssertTrue(groups.exists, app.debugDescription)
        let join = app.buttons["syncPlay.join." + initial.id]
        XCTAssertTrue(join.waitForExistence(timeout: 8), app.debugDescription)
        join.tap()
        let viewers = Set([initial.owner, initial.guest])
        _ = try await observed("The stock group contains the exact owner and real JoinGroups guest.") {
            $0.stock.id == initial.id && Set($0.stock.participants) == viewers
        }

        let started = try await state("start")
        let original = try XCTUnwrap(started.ownerQueue?.ids)
        XCTAssertEqual(original.count, 3)
        XCTAssertEqual(Set(original).count, 3)
        let current = original[0]
        let other = original[1]
        let target = original[2]
        let moved = [current, target, other]
        let remaining = [current, other]

        let initialPlayback = try await observed("The exact guest playback started paused at eight seconds.") {
            $0.starts.count == 1 && $0.progress.contains {
                $0.authorized && $0.item == initial.item && $0.paused == true && $0.ticks == 80_000_000
            } && $0.events.contains { $0.path == "/SyncPlay/Ready" && $0.authorized && $0.occurrence == current }
        }
        let session = try XCTUnwrap(initialPlayback.starts.first?.session)
        _ = try await state("prepare-paused")
        let playing = try await observed("The owner paused the exact original item before the guest queue edits.") {
            $0.stock.state == "Paused" && $0.progress.last?.authorized == true && $0.progress.last?.paused == true
        }
        let pausedTicks = try XCTUnwrap(playing.progress.last?.ticks)
        XCTAssertLessThan(abs(pausedTicks - 80_000_000), 20_000_000)

        let queue = app.buttons["syncPlay.transport.queue"]
        let sheet = app.navigationBars["Group Queue"]
        let pending = app.descendants(matching: .any)["syncPlay.queue.updating"].firstMatch
        let refusal = app.staticTexts["syncPlay.queue.editError"]
        let options = app.buttons["syncPlay.queue.options." + target].firstMatch

        func row(_ id: String) -> XCUIElement { app.buttons["syncPlay.queue.item." + id].firstMatch }

        func expectOrder(_ ids: [String]) {
            for (index, id) in ids.enumerated() {
                let value = index == 0 ? "Now Playing" : String(index + 1)
                let expectation = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                    let occurrence = row(id)
                    return occurrence.exists && occurrence.label.contains(initial.title) && occurrence.value as? String == value
                }, object: nil)
                XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: 6), .completed, app.debugDescription)
            }
        }

        func openQueue() {
            XCTAssertTrue(queue.waitForExistence(timeout: 8), app.debugDescription)
            queue.tap()
            XCTAssertTrue(sheet.waitForExistence(timeout: 8), app.debugDescription)
        }

        func openOptions() {
            XCTAssertTrue(options.waitForExistence(timeout: 8), app.debugDescription)
            for _ in 0..<3 where !options.isHittable { app.swipeUp() }
            XCTAssertTrue(options.isHittable, app.debugDescription)
            options.tap()
        }

        func choose(_ name: String) {
            openOptions()
            let action = app.buttons[name].firstMatch
            XCTAssertTrue(action.waitForExistence(timeout: 8), app.debugDescription)
            action.tap()
        }

        func expectSamePlayback(_ receipt: Receipt, order: [String]) {
            XCTAssertEqual(receipt.stock.id, initial.id)
            XCTAssertEqual(Set(receipt.stock.participants), viewers)
            XCTAssertEqual(receipt.stock.state, "Paused")
            XCTAssertEqual(receipt.ownerQueue?.group, initial.id)
            XCTAssertEqual(receipt.ownerQueue?.ids, order)
            XCTAssertEqual(receipt.ownerQueue?.index, 0)
            XCTAssertEqual(receipt.starts.count, 1)
            XCTAssertTrue(receipt.otherWrites.isEmpty)
            let samples = receipt.progress.dropFirst(playing.progress.count - 1)
            XCTAssertTrue(samples.allSatisfy {
                $0.authorized && $0.item == initial.item && $0.session == session && $0.paused == true
                    && abs(($0.ticks ?? 0) - pausedTicks) < 2_500_000
            })
        }

        openQueue()
        expectOrder(original)
        openOptions()
        XCTAssertTrue(app.buttons["Move Up"].firstMatch.waitForExistence(timeout: 6), app.debugDescription)
        sheet.coordinate(withNormalizedOffset: CGVector(dx: 0.65, dy: 0.3)).tap()
        XCTAssertTrue(app.buttons["Move Up"].firstMatch.waitForNonExistence(timeout: 6), app.debugDescription)
        let beforeMove = try await state("hold-move")
        XCTAssertTrue(beforeMove.edits.isEmpty)
        XCTAssertEqual(beforeMove.target, target)

        choose("Move Up")
        let held = try await observed("Stock owner confirmed the exact move while the guest broadcast remains held.") {
            $0.edits.count == 1 && $0.edits.first?.status == 204 && $0.ownerQueue?.ids == moved && $0.heldQueue?.ids == moved
        }
        XCTAssertEqual(held.edits.first?.path, "/SyncPlay/MovePlaylistItem")
        XCTAssertEqual(held.edits.first?.occurrence, target)
        XCTAssertEqual(held.edits.first?.index, 1)
        XCTAssertTrue(held.edits.first?.authorized == true)
        XCTAssertTrue(pending.exists && !options.isEnabled, app.debugDescription)
        expectOrder(original)
        expectSamePlayback(held, order: moved)

        _ = try await state("release-move")
        XCTAssertTrue(pending.waitForNonExistence(timeout: 8), app.debugDescription)
        expectOrder(moved)

        _ = try await state("allow-move")
        choose("Move Down")
        let down = try await observed("The same duplicate returned to its exact former position.") {
            $0.edits.count == 2 && $0.edits.last?.status == 204 && $0.ownerQueue?.ids == original
        }
        XCTAssertEqual(down.edits.last?.occurrence, target)
        XCTAssertEqual(down.edits.last?.index, 2)
        XCTAssertTrue(pending.waitForNonExistence(timeout: 8), app.debugDescription)
        expectOrder(original)
        expectSamePlayback(down, order: original)

        _ = try await state("deny-remove")
        choose("Remove from Queue")
        XCTAssertTrue(refusal.waitForExistence(timeout: 8), app.debugDescription)
        let refused = try await state()
        XCTAssertEqual(refused.edits.map(\.status), [204, 204, 403])
        XCTAssertEqual(refused.edits.last?.removals, [target])
        XCTAssertTrue(pending.waitForNonExistence(timeout: 8), app.debugDescription)
        expectOrder(original)
        expectSamePlayback(refused, order: original)

        _ = try await state("allow-remove")
        choose("Remove from Queue")
        let removed = try await observed("The stock owner now sees only the current occurrence and the untouched duplicate.") {
            $0.edits.count == 4 && $0.edits.last?.status == 204 && $0.ownerQueue?.ids == remaining
        }
        XCTAssertEqual(removed.edits.last?.removals, [target])
        XCTAssertEqual(removed.edits.last?.clear, false)
        XCTAssertEqual(removed.edits.last?.clearPlaying, false)
        XCTAssertTrue(removed.edits.allSatisfy(\.authorized))
        XCTAssertTrue(row(target).waitForNonExistence(timeout: 8) && !pending.exists && !refusal.exists, app.debugDescription)
        expectOrder(remaining)
        expectSamePlayback(removed, order: remaining)

        sheet.buttons["Done"].tap()
        XCTAssertTrue(sheet.waitForNonExistence(timeout: 8) && queue.exists, app.debugDescription)
        openQueue()
        expectOrder(remaining)
        expectSamePlayback(try await state("finish"), order: remaining)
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

@MainActor
final class SyncPlayDiscoveryUITests: XCTestCase {
    func testStockJellyfinDiscoversSameNameSyncPlayGroupsByExactRoster() async throws {
        struct Receipt: Decodable {
            struct Group: Decodable {
                let id: String
                let name: String
                let state: String
                let participants: [String]

                enum CodingKeys: String, CodingKey {
                    case id = "GroupId", name = "GroupName", state = "State", participants = "Participants"
                }
            }

            struct ListRead: Decodable {
                let status: Int
                let authorized: Bool
                let groups: [String: Group]?
            }

            struct Membership: Decodable {
                let path: String
                let status: Int
                let authorized: Bool
                let group: String?
            }

            let selected: String
            let other: String
            let name: String
            let guest: String
            let owner: String
            let neighbor: String
            let friend: String
            let lists: [ListRead]
            let heldList: ListRead?
            let refusedLists: [ListRead]
            let membership: [Membership]
            let playback: [String]
            let otherWrites: [String]
            let stock: [String: Group]
        }

        let env = ProcessInfo.processInfo.environment
        guard let address = env["MOONFIN_SYNCPLAY_DISCOVERY_URL"], let url = URL(string: address), url.host() == "127.0.0.1",
              let password = env["MOONFIN_SYNCPLAY_DISCOVERY_PASSWORD"], let key = env["MOONFIN_SYNCPLAY_DISCOVERY_KEY"] else {
            throw XCTSkip("Run with the two disposable stock Jellyfin groups and authorized JoinGroups viewer.")
        }
        continueAfterFailure = false

        func state(_ action: String = "state") async throws -> Receipt {
            var request = URLRequest(url: url.appending(path: "fixture/" + action))
            request.httpMethod = action == "state" ? "GET" : "POST"
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }

        func observed(_ message: String, _ predicate: (Receipt) -> Bool) async throws -> Receipt {
            let deadline = ContinuousClock.now + .seconds(10)
            var current = try await state()
            while !predicate(current) && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(150))
                current = try await state()
            }
            XCTAssertTrue(predicate(current), message)
            return current
        }

        let initial = try await state()
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime"]
        app.launch()
        defer { app.terminate() }
        for (field, value) in [(app.textFields["login.address"], address), (app.textFields["login.username"], initial.guest),
                               (app.secureTextFields["login.password"], password)] {
            XCTAssertTrue(field.waitForExistence(timeout: 8), app.debugDescription)
            field.tap()
            field.typeText(value)
        }
        app.buttons["login.signIn"].tap()
        let home = app.navigationBars["Home"]
        XCTAssertTrue(home.waitForExistence(timeout: 15), app.debugDescription)
        let skipSave = app.buttons["Not Now"]
        if skipSave.waitForExistence(timeout: 3) { skipSave.tap() }

        let groupLink = home.buttons["syncPlay.home"]
        let discovery = app.navigationBars["SyncPlay"]
        let refresh = discovery.buttons["syncPlay.refresh"]
        let selected = app.buttons["syncPlay.join." + initial.selected]
        let other = app.buttons["syncPlay.join." + initial.other]

        func openDiscovery() {
            XCTAssertTrue(groupLink.waitForExistence(timeout: 8), app.debugDescription)
            for _ in 0..<3 where !discovery.exists {
                let frame = groupLink.frame
                XCTAssertTrue(app.frame.contains(frame) && !frame.isEmpty, app.debugDescription)
                app.coordinate(withNormalizedOffset: .zero)
                    .withOffset(CGVector(dx: frame.midX - app.frame.minX, dy: frame.midY - app.frame.minY)).tap()
                if discovery.waitForExistence(timeout: 2) { break }
            }
            XCTAssertTrue(discovery.exists, app.debugDescription)
        }

        func goBack() {
            let button = discovery.buttons.matching(NSPredicate(format: "label IN %@", ["Back", "Home"])).firstMatch
            XCTAssertTrue(button.waitForExistence(timeout: 6), app.debugDescription)
            button.tap()
            XCTAssertTrue(home.waitForExistence(timeout: 8), app.debugDescription)
        }

        func contains(_ name: String, in row: XCUIElement) -> Bool {
            row.label.contains(name) || row.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", name)).firstMatch.exists
        }

        func expectRows(friendPresent: Bool, enabled: Bool) {
            let match = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                selected.exists && other.exists && contains(initial.name, in: selected) && contains(initial.name, in: other)
                    && contains(initial.owner, in: selected) && contains(initial.neighbor, in: other)
                    && !contains(initial.neighbor, in: selected) && !contains(initial.owner, in: other)
                    && contains(initial.friend, in: selected) == friendPresent && !contains(initial.friend, in: other)
                    && !contains(initial.guest, in: selected) && !contains(initial.guest, in: other)
                    && selected.isEnabled == enabled && other.isEnabled == enabled
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [match], timeout: 7), .completed, app.debugDescription)
        }

        func tapCachedRow() {
            let frame = selected.frame
            XCTAssertTrue(app.frame.contains(frame) && !frame.isEmpty && !selected.isEnabled, app.debugDescription)
            app.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: frame.midX - app.frame.minX, dy: frame.midY - app.frame.minY)).tap()
        }

        func expectIdleWithoutPlayback(_ receipt: Receipt) {
            XCTAssertEqual(receipt.stock.count, 2)
            XCTAssertEqual(receipt.stock[initial.selected]?.state, "Idle")
            XCTAssertEqual(receipt.stock[initial.other]?.state, "Idle")
            XCTAssertEqual(receipt.stock[initial.other]?.participants, [initial.neighbor])
            XCTAssertTrue(receipt.playback.isEmpty)
            XCTAssertTrue(receipt.otherWrites.isEmpty)
        }

        openDiscovery()
        expectRows(friendPresent: false, enabled: true)
        goBack()
        let passive = try await state()
        XCTAssertTrue(passive.membership.isEmpty)
        XCTAssertTrue(passive.lists.contains { read in
            read.authorized && read.groups?[initial.selected]?.participants == [initial.owner]
                && read.groups?[initial.other]?.participants == [initial.neighbor]
        })

        openDiscovery()
        expectRows(friendPresent: false, enabled: true)
        _ = try await state("hold-refresh")
        refresh.tap()
        let held = try await observed("Stock listed the exact changed roster before the response reached the app.") {
            $0.heldList?.authorized == true
        }
        XCTAssertEqual(Set(held.heldList?.groups?[initial.selected]?.participants ?? []), Set([initial.owner, initial.friend]))
        XCTAssertEqual(held.heldList?.groups?[initial.other]?.participants, [initial.neighbor])
        expectRows(friendPresent: false, enabled: false)
        tapCachedRow()
        let whileHeld = try await state()
        XCTAssertTrue(whileHeld.membership.isEmpty)
        _ = try await state("release-refresh")
        expectRows(friendPresent: true, enabled: true)

        _ = try await state("deny-refresh")
        refresh.tap()
        let denied = try await observed("Stock discovery was refused for this authorized viewer.") {
            $0.refusedLists.count == 1
        }
        XCTAssertEqual(denied.refusedLists.first?.status, 403)
        XCTAssertEqual(denied.refusedLists.first?.authorized, true)
        let failure = app.alerts.firstMatch
        XCTAssertTrue(failure.waitForExistence(timeout: 7), app.debugDescription)
        failure.buttons["OK"].tap()
        expectRows(friendPresent: true, enabled: false)
        tapCachedRow()
        let afterRefusal = try await state()
        XCTAssertTrue(afterRefusal.membership.isEmpty)

        _ = try await state("allow-refresh")
        refresh.tap()
        expectRows(friendPresent: true, enabled: true)
        selected.tap()
        let leave = app.buttons["syncPlay.leave"]
        XCTAssertTrue(leave.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@ AND label CONTAINS %@",
            initial.owner, initial.friend, initial.guest)).firstMatch.exists, app.debugDescription)
        let joined = try await observed("The exact idle group accepted the only authorized join.") {
            $0.membership.count == 1 && Set($0.stock[initial.selected]?.participants ?? []) == Set([initial.owner, initial.friend, initial.guest])
        }
        XCTAssertEqual(joined.membership.first?.group, initial.selected)
        XCTAssertEqual(joined.membership.first?.status, 204)
        XCTAssertEqual(joined.membership.first?.authorized, true)
        expectIdleWithoutPlayback(joined)

        leave.tap()
        expectRows(friendPresent: true, enabled: true)
        goBack()
        let final = try await state("finish")
        XCTAssertEqual(final.membership.map(\.path), ["/SyncPlay/Join", "/SyncPlay/Leave"])
        XCTAssertEqual(final.membership.map(\.status), [204, 204])
        XCTAssertTrue(final.membership.allSatisfy(\.authorized))
        XCTAssertEqual(Set(final.stock[initial.selected]?.participants ?? []), Set([initial.owner, initial.friend]))
        expectIdleWithoutPlayback(final)
    }
}


@MainActor
final class JellyfinAlbumAccessoryUITests: XCTestCase {
    func testStockIPhoneJellyfinLyricsStayOpenAcrossTheExactAlbumTrackChange() async throws {
        struct Receipt: Decodable {
            struct Track: Decodable {
                let id: String
                let title: String
                let lines: [String]
            }

            struct Lookup: Decodable {
                let item: String
                let status: Int
                let authorized: Bool
            }

            struct Event: Decodable {
                let path: String
                let status: Int
                let authorized: Bool
                let item: String?
                let session: String?
                let ticks: Int64?
                let paused: Bool?
            }

            let viewer: String
            let album: String
            let albumTitle: String
            let tracks: [Track]
            let lookups: [Lookup]
            let awaitingSuccessorLyrics: Bool
            let events: [Event]
            let unexpectedWrites: [String]

            var starts: [Event] { events.filter { $0.path == "/Sessions/Playing" } }
            var stops: [Event] { events.filter { $0.path == "/Sessions/Playing/Stopped" } }
            var progress: [Event] { events.filter { $0.path == "/Sessions/Playing/Progress" } }
        }

        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_IPHONE_LYRICS_URL"], let url = URL(string: address), url.host == "127.0.0.1",
              let password = environment["MOONFIN_IPHONE_LYRICS_PASSWORD"],
              let key = environment["MOONFIN_IPHONE_LYRICS_KEY"] else {
            throw XCTSkip("Run with the disposable stock Jellyfin iPhone Lyrics fixture.")
        }
        continueAfterFailure = false

        func state(releaseSuccessor: Bool = false) async throws -> Receipt {
            var request = URLRequest(url: url.appending(path: releaseSuccessor ? "fixture/release-lyrics" : "fixture/state"))
            if releaseSuccessor { request.httpMethod = "POST" }
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }

        func observe(_ description: String, until predicate: (Receipt) -> Bool) async throws -> Receipt {
            let deadline = ContinuousClock.now + .seconds(25)
            var receipt = try await state()
            while !predicate(receipt), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(200))
                receipt = try await state()
            }
            XCTAssertTrue(predicate(receipt), description)
            return receipt
        }

        let fixture = try await state()
        XCTAssertEqual(fixture.tracks.count, 2)
        let first = fixture.tracks[0]
        let second = fixture.tracks[1]
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime", "-resumePlayback", "NO"]
        app.launch()
        defer { app.terminate() }

        func tapCenter(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertTrue(element.waitForExistence(timeout: 8), app.debugDescription, file: file, line: line)
            let frame = element.frame
            XCTAssertTrue(frame.intersects(app.frame) && !frame.isEmpty, app.debugDescription, file: file, line: line)
            app.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: frame.midX - app.frame.minX, dy: frame.midY - app.frame.minY)).tap()
        }

        func selectSearch() {
            let tab = app.tabBars.buttons["Search"].firstMatch
            XCTAssertTrue(tab.waitForExistence(timeout: 8), app.debugDescription)
            for _ in 0..<3 {
                if tab.isSelected { return }
                tab.tap()
                let selected = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in tab.isSelected }, object: nil)
                if XCTWaiter.wait(for: [selected], timeout: 2) == .completed { return }
            }
            XCTAssertTrue(tab.isSelected, app.debugDescription)
        }

        for (field, value) in [(app.textFields["login.address"], address), (app.textFields["login.username"], fixture.viewer),
                               (app.secureTextFields["login.password"], password)] {
            XCTAssertTrue(field.waitForExistence(timeout: 8), app.debugDescription)
            field.tap()
            field.typeText(value)
        }
        app.buttons["login.signIn"].tap()
        let passwordSheet = app.sheets["Save Password?"]
        let postponePassword = passwordSheet.buttons["Not Now"]
        if postponePassword.waitForExistence(timeout: 3) {
            postponePassword.tap()
            if !passwordSheet.waitForNonExistence(timeout: 2), postponePassword.exists { tapCenter(postponePassword) }
            XCTAssertTrue(passwordSheet.waitForNonExistence(timeout: 5), app.debugDescription)
        }

        XCTAssertTrue(app.navigationBars["Home"].firstMatch.waitForExistence(timeout: 15), app.debugDescription)
        selectSearch()
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 10), app.debugDescription)
        search.tap()
        search.typeText(fixture.albumTitle)
        let album = app.buttons["catalog.item." + fixture.album].firstMatch
        tapCenter(album.staticTexts[fixture.albumTitle].firstMatch)
        let details = app.navigationBars["Details"].firstMatch
        XCTAssertTrue(details.waitForExistence(timeout: 8), app.debugDescription)
        tapCenter(app.buttons["detail.play-container"].firstMatch)
        let started = try await observe("The exact first album track starts.") { $0.starts.count == 1 }
        let firstSession = try XCTUnwrap(started.starts.first?.session)
        XCTAssertEqual(started.starts.first?.item, first.id)

        let lyricsControl = app.buttons["playback.lyrics"].firstMatch
        let queueControl = app.buttons["playback.queue"].firstMatch
        XCTAssertTrue(lyricsControl.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(queueControl.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(lyricsControl.frame.intersects(queueControl.frame), app.debugDescription)
        tapCenter(lyricsControl)
        let lyrics = app.navigationBars["Lyrics"].firstMatch
        XCTAssertTrue(lyrics.waitForExistence(timeout: 8), app.debugDescription)
        let firstLine = app.buttons[first.lines[0]].firstMatch
        let seekLine = app.buttons[first.lines[1]].firstMatch
        XCTAssertTrue(firstLine.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(seekLine.exists, app.debugDescription)
        XCTAssertTrue(firstLine.isSelected, app.debugDescription)
        tapCenter(seekLine)
        _ = try await observe("The timed line seeks the first track’s exact session.") {
            $0.progress.contains { $0.item == first.id && $0.session == firstSession && ($0.ticks ?? 0) >= 785_000_000 }
        }
        XCTAssertTrue(seekLine.wait(for: \.isSelected, toEqual: true, timeout: 4), app.debugDescription)

        let transitioning = try await observe("The next album song starts and requests its own lyrics while the sheet remains open.") {
            $0.awaitingSuccessorLyrics && $0.starts.count == 2
        }
        XCTAssertEqual(transitioning.starts.map(\.item), [first.id, second.id])
        let secondSession = try XCTUnwrap(transitioning.starts.last?.session)
        XCTAssertNotEqual(secondSession, firstSession)
        XCTAssertTrue(lyrics.exists, app.debugDescription)
        XCTAssertFalse(firstLine.exists || seekLine.exists, app.debugDescription)
        XCTAssertFalse(app.staticTexts[second.lines[0]].exists, app.debugDescription)
        _ = try await state(releaseSuccessor: true)

        for line in second.lines {
            XCTAssertTrue(app.staticTexts[line].firstMatch.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertFalse(app.buttons[line].exists, app.debugDescription)
        }
        XCTAssertTrue(lyrics.exists, app.debugDescription)
        XCTAssertFalse(firstLine.exists || seekLine.exists, app.debugDescription)
        let visible = try await observe("The exact second track’s clock keeps advancing under untimed lyrics.") {
            $0.progress.contains { $0.item == second.id && $0.session == secondSession && $0.paused == false && ($0.ticks ?? 0) > 0 }
        }
        XCTAssertEqual(visible.lookups.map(\.item), [first.id, second.id])
        XCTAssertTrue(visible.lookups.allSatisfy { $0.authorized && $0.status == 200 })
        XCTAssertEqual(visible.stops.map(\.session), [firstSession])
        app.buttons["Done"].firstMatch.tap()
        XCTAssertTrue(lyrics.waitForNonExistence(timeout: 8), app.debugDescription)
        tapCenter(app.buttons["playback-close"].firstMatch)
        let finished = try await observe("The original successor session accepts exactly one explicit Stop.") {
            $0.stops.count == 2 && $0.stops.last?.status == 204
        }
        XCTAssertEqual(finished.stops.map(\.item), [first.id, second.id])
        XCTAssertEqual(finished.stops.map(\.session), [firstSession, secondSession])
        XCTAssertEqual(finished.starts.count, 2)
        XCTAssertTrue(finished.events.allSatisfy { $0.authorized && (200...299).contains($0.status) })
        XCTAssertTrue(finished.unexpectedWrites.isEmpty)
        XCTAssertTrue(details.waitForExistence(timeout: 8), app.debugDescription)
    }

    func testStockStandaloneSongDetailsRetainsOnlyTheExactMusicTrack() async throws {
        struct Receipt: Decodable {
            struct Read: Decodable {
                let status: Int
                let authorized: Bool
            }

            struct Ancestors: Decodable {
                let status: Int
                let authorized: Bool
                let exactViewer: Bool
                let musicLibraries: [String]
            }

            struct Event: Decodable {
                let path: String
                let status: Int
                let authorized: Bool
                let item: String?
                let session: String?
                let ticks: Int64?
                let paused: Bool?
            }

            let viewer: String
            let song: String
            let title: String
            let musicLibrary: String
            let leafReads: [Read]
            let ancestorReads: [Ancestors]
            let events: [Event]
            let unexpectedWrites: [String]

            var starts: [Event] { events.filter { $0.path == "/Sessions/Playing" } }
            var stops: [Event] { events.filter { $0.path == "/Sessions/Playing/Stopped" } }
            var progress: [Event] { events.filter { $0.path == "/Sessions/Playing/Progress" } }
        }

        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_SINGLE_SONG_URL"], let url = URL(string: address), url.host == "127.0.0.1",
              let password = environment["MOONFIN_SINGLE_SONG_PASSWORD"],
              let key = environment["MOONFIN_SINGLE_SONG_KEY"] else {
            throw XCTSkip("Run with the disposable stock Jellyfin standalone Music fixture.")
        }
        continueAfterFailure = false

        func state(denyNextLeaf: Bool = false) async throws -> Receipt {
            var request = URLRequest(url: url.appending(path: denyNextLeaf ? "fixture/deny-leaf" : "fixture/state"))
            if denyNextLeaf { request.httpMethod = "POST" }
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }

        func observe(_ description: String, until predicate: (Receipt) -> Bool) async throws -> Receipt {
            let deadline = ContinuousClock.now + .seconds(20)
            var receipt = try await state()
            while !predicate(receipt), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(200))
                receipt = try await state()
            }
            XCTAssertTrue(predicate(receipt), description)
            return receipt
        }

        let fixture = try await state()
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime", "-resumePlayback", "NO"]
        app.launch()
        defer { app.terminate() }

        func tapCenter(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertTrue(element.waitForExistence(timeout: 8), app.debugDescription, file: file, line: line)
            let frame = element.frame
            XCTAssertTrue(frame.intersects(app.frame) && !frame.isEmpty, app.debugDescription, file: file, line: line)
            app.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: frame.midX - app.frame.minX, dy: frame.midY - app.frame.minY)).tap()
        }

        func selectTab(_ title: String) {
            let tab = app.tabBars.buttons[title].firstMatch
            XCTAssertTrue(tab.waitForExistence(timeout: 8), app.debugDescription)
            for _ in 0..<3 {
                if tab.isSelected { return }
                tab.tap()
                let selected = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in tab.isSelected }, object: nil)
                if XCTWaiter.wait(for: [selected], timeout: 2) == .completed { return }
            }
            XCTAssertTrue(tab.isSelected, app.debugDescription)
        }

        for (field, value) in [(app.textFields["login.address"], address), (app.textFields["login.username"], fixture.viewer),
                               (app.secureTextFields["login.password"], password)] {
            XCTAssertTrue(field.waitForExistence(timeout: 8), app.debugDescription)
            field.tap()
            field.typeText(value)
        }
        app.buttons["login.signIn"].tap()
        let passwordSheet = app.sheets["Save Password?"]
        let postponePassword = passwordSheet.buttons["Not Now"]
        if postponePassword.waitForExistence(timeout: 3) {
            postponePassword.tap()
            if !passwordSheet.waitForNonExistence(timeout: 2), postponePassword.exists { tapCenter(postponePassword) }
            XCTAssertTrue(passwordSheet.waitForNonExistence(timeout: 5), app.debugDescription)
        }

        let home = app.navigationBars["Home"].firstMatch
        let details = app.navigationBars["Details"].firstMatch
        XCTAssertTrue(home.waitForExistence(timeout: 15), app.debugDescription)
        selectTab("Search")
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 10), app.debugDescription)
        search.tap()
        search.typeText(fixture.title)
        let song = app.buttons["catalog.item." + fixture.song].firstMatch
        tapCenter(song.staticTexts[fixture.title].firstMatch)
        XCTAssertTrue(details.waitForExistence(timeout: 8), app.debugDescription)
        let play = app.buttons["detail.play"].firstMatch
        XCTAssertTrue(play.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(play.label, "Play")
        _ = try await observe("Ordinary exact Song Details reads the authorized leaf.") {
            $0.leafReads.contains { $0.status == 200 && $0.authorized }
        }

        let armed = try await state(denyNextLeaf: true)
        XCTAssertTrue(armed.ancestorReads.isEmpty && armed.events.isEmpty)
        tapCenter(play)
        let refusal = app.alerts["Media Details"].firstMatch
        XCTAssertTrue(refusal.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(refusal.staticTexts["This account doesn’t have permission for that action."].exists, app.debugDescription)
        let denied = try await state()
        XCTAssertEqual(denied.leafReads.dropFirst(armed.leafReads.count).map(\.status), [403])
        XCTAssertTrue(denied.ancestorReads.isEmpty && denied.events.isEmpty)
        refusal.buttons["OK"].tap()

        tapCenter(play)
        let started = try await observe("The exact newly authorized Music leaf starts once.") { $0.starts.count == 1 }
        let start = try XCTUnwrap(started.starts.first)
        let session = try XCTUnwrap(start.session)
        XCTAssertEqual(start.item, fixture.song)
        XCTAssertEqual(started.leafReads.dropFirst(armed.leafReads.count).map(\.status), [403, 200])
        XCTAssertTrue(started.leafReads.allSatisfy(\.authorized))
        XCTAssertEqual(started.ancestorReads.count, 1)
        let ancestry = try XCTUnwrap(started.ancestorReads.first)
        XCTAssertTrue(ancestry.authorized && ancestry.exactViewer && ancestry.status == 200)
        XCTAssertEqual(ancestry.musicLibraries, [fixture.musicLibrary])

        let minimize = app.buttons["playback.album.minimize"].firstMatch
        let open = app.buttons["playback.album.accessory.open"].firstMatch
        let queue = app.buttons["playback.queue"].firstMatch
        XCTAssertTrue(minimize.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(queue.exists, "Playing a Songs result must not enqueue other tracks from its album.")
        tapCenter(minimize)
        XCTAssertTrue(open.waitForExistence(timeout: 8), app.debugDescription)
        selectTab("Home")
        XCTAssertTrue(home.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(open.label, fixture.title)
        let next = app.buttons["playback.album.accessory.next"].firstMatch
        XCTAssertFalse(next.exists && next.isEnabled, app.debugDescription)
        let browseStart = try await state().progress.filter { $0.session == session }.compactMap(\.ticks).max() ?? 0
        _ = try await observe("The same single Music track advances while browsing Home.") {
            $0.progress.contains { $0.item == fixture.song && $0.session == session && $0.paused == false && ($0.ticks ?? 0) > browseStart }
        }
        tapCenter(open)
        XCTAssertTrue(minimize.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(queue.exists, app.debugDescription)
        let reopened = try await state()
        XCTAssertEqual(reopened.starts.map(\.session), [session])
        XCTAssertEqual(reopened.events.filter { $0.path.hasSuffix("/PlaybackInfo") }.map(\.path), ["/Items/\(fixture.song)/PlaybackInfo"])
        XCTAssertEqual(reopened.ancestorReads.count, 1)
        XCTAssertTrue(reopened.stops.isEmpty)

        tapCenter(minimize)
        tapCenter(app.buttons["playback.album.accessory.stop"].firstMatch)
        let stopped = try await observe("One accepted Stop for the same Music track and session.") {
            $0.stops.count == 1 && $0.stops.first?.status == 204
        }
        XCTAssertEqual(stopped.stops.map(\.session), [session])
        XCTAssertEqual(stopped.stops.map(\.item), [fixture.song])
        XCTAssertTrue(stopped.events.allSatisfy { $0.authorized && (200...299).contains($0.status) })
        XCTAssertEqual(stopped.starts.count, 1)
        XCTAssertTrue(stopped.unexpectedWrites.isEmpty)
        XCTAssertTrue(open.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(home.exists, app.debugDescription)
    }

    func testStockArtistPlayAllRetainsExactCreditedTracks() async throws {
        struct Receipt: Decodable {
            struct Track: Decodable {
                let id: String
                let title: String
            }

            struct TrackRead: Decodable {
                let artist: String
                let authorized: Bool
                let status: Int
                let start: String
                let order: String
                let recursive: String
                let total: Int?
                let items: [String]
            }

            struct Event: Decodable {
                let path: String
                let status: Int
                let authorized: Bool
                let item: String?
                let session: String?
                let ticks: Int64?
                let paused: Bool?
            }

            let viewer: String
            let artist: String
            let artistTitle: String
            let album: String
            let tracks: [Track]
            let albumCreditOnly: String
            let trackReads: [TrackRead]
            let events: [Event]
            let unexpectedWrites: [String]

            var starts: [Event] { events.filter { $0.path == "/Sessions/Playing" } }
            var stops: [Event] { events.filter { $0.path == "/Sessions/Playing/Stopped" } }
            var progress: [Event] { events.filter { $0.path == "/Sessions/Playing/Progress" } }
        }

        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_ARTIST_PLAY_URL"], let url = URL(string: address), url.host == "127.0.0.1",
              let password = environment["MOONFIN_ARTIST_PLAY_PASSWORD"],
              let key = environment["MOONFIN_ARTIST_PLAY_KEY"] else {
            throw XCTSkip("Run with the disposable stock Jellyfin Artist Details fixture.")
        }
        continueAfterFailure = false

        func state() async throws -> Receipt {
            var request = URLRequest(url: url.appending(path: "fixture/state"))
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }

        func observe(_ description: String, until predicate: (Receipt) -> Bool) async throws -> Receipt {
            let deadline = ContinuousClock.now + .seconds(20)
            var receipt = try await state()
            while !predicate(receipt), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(200))
                receipt = try await state()
            }
            XCTAssertTrue(predicate(receipt), description)
            return receipt
        }

        let fixture = try await state()
        XCTAssertEqual(fixture.tracks.map(\.title), ["First Tone", "Second Tone", "Third Disc Tone", "Guest Credit Tone"])
        let first = try XCTUnwrap(fixture.tracks.first)
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime", "-resumePlayback", "NO"]
        app.launch()
        defer { app.terminate() }

        func tapCenter(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertTrue(element.waitForExistence(timeout: 8), app.debugDescription, file: file, line: line)
            let frame = element.frame
            XCTAssertTrue(frame.intersects(app.frame) && !frame.isEmpty, app.debugDescription, file: file, line: line)
            app.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: frame.midX - app.frame.minX, dy: frame.midY - app.frame.minY)).tap()
        }

        func selectTab(_ title: String) {
            let tab = app.tabBars.buttons[title].firstMatch
            XCTAssertTrue(tab.waitForExistence(timeout: 8), app.debugDescription)
            for _ in 0..<3 {
                if tab.isSelected { return }
                tab.tap()
                let selected = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in tab.isSelected }, object: nil)
                if XCTWaiter.wait(for: [selected], timeout: 2) == .completed { return }
            }
            XCTAssertTrue(tab.isSelected, app.debugDescription)
        }

        for (field, value) in [(app.textFields["login.address"], address), (app.textFields["login.username"], fixture.viewer),
                               (app.secureTextFields["login.password"], password)] {
            XCTAssertTrue(field.waitForExistence(timeout: 8), app.debugDescription)
            field.tap()
            field.typeText(value)
        }
        app.buttons["login.signIn"].tap()
        let passwordSheet = app.sheets["Save Password?"]
        let postponePassword = passwordSheet.buttons["Not Now"]
        if postponePassword.waitForExistence(timeout: 3) {
            postponePassword.tap()
            if !passwordSheet.waitForNonExistence(timeout: 2), postponePassword.exists { tapCenter(postponePassword) }
            XCTAssertTrue(passwordSheet.waitForNonExistence(timeout: 5), app.debugDescription)
        }

        let home = app.navigationBars["Home"].firstMatch
        XCTAssertTrue(home.waitForExistence(timeout: 15), app.debugDescription)
        selectTab("Search")
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 10), app.debugDescription)
        search.tap()
        search.typeText(fixture.artistTitle)
        let artist = app.buttons["catalog.item." + fixture.artist].firstMatch
        tapCenter(artist.staticTexts[fixture.artistTitle].firstMatch)
        XCTAssertTrue(app.navigationBars["Details"].firstMatch.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.staticTexts[fixture.album].firstMatch.waitForExistence(timeout: 8), app.debugDescription)
        let playAll = app.buttons["detail.artist.play"].firstMatch
        XCTAssertEqual(playAll.label, "Play All")
        let initial = try await state()
        XCTAssertTrue(initial.trackReads.isEmpty && initial.events.isEmpty)

        tapCenter(playAll)
        let refusal = app.alerts["Media Details"].firstMatch
        XCTAssertTrue(refusal.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(refusal.staticTexts["This account doesn’t have permission for that action."].exists, app.debugDescription)
        let denied = try await state()
        XCTAssertEqual(denied.trackReads.map(\.status), [403])
        XCTAssertTrue(denied.events.isEmpty)
        refusal.buttons["OK"].tap()
        tapCenter(playAll)

        let started = try await observe("One authorized start from zero for the exact first credited track.") { $0.starts.count == 1 }
        let start = try XCTUnwrap(started.starts.first)
        let session = try XCTUnwrap(start.session)
        XCTAssertEqual(start.item, first.id)
        XCTAssertEqual(start.ticks, 0)
        XCTAssertEqual(started.trackReads.map(\.status), [403, 200])
        XCTAssertEqual(started.trackReads.last?.total, fixture.tracks.count + 1)
        XCTAssertTrue(started.trackReads.allSatisfy {
            $0.authorized && $0.artist == fixture.artist && $0.start == "0" && $0.recursive == "true"
                && $0.order == "Album,ParentIndexNumber,IndexNumber,SortName"
        })
        XCTAssertTrue(started.trackReads.last?.items.contains(fixture.albumCreditOnly) == true)

        let queue = app.buttons["playback.queue"].firstMatch
        let queueBar = app.navigationBars["Playback Queue"].firstMatch

        func checkQueue() {
            XCTAssertTrue(queue.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertEqual(queue.value as? String, first.title, app.debugDescription)
            tapCenter(queue)
            XCTAssertTrue(queueBar.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Previous: ")).firstMatch.exists)
            let prefix = "playback.queue.item."
            let upcoming = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", prefix)).allElementsBoundByIndex
                .sorted { $0.frame.minY < $1.frame.minY }.map { String($0.identifier.dropFirst(prefix.count)) }
            XCTAssertEqual(upcoming, Array(fixture.tracks.dropFirst().map(\.id)))
            app.buttons["Done"].firstMatch.tap()
            XCTAssertTrue(queueBar.waitForNonExistence(timeout: 8), app.debugDescription)
        }

        checkQueue()
        let minimize = app.buttons["playback.album.minimize"].firstMatch
        let open = app.buttons["playback.album.accessory.open"].firstMatch
        tapCenter(minimize)
        XCTAssertTrue(open.waitForExistence(timeout: 8), app.debugDescription)
        selectTab("Home")
        XCTAssertTrue(home.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(open.label, first.title)
        let browseStart = try await state().progress.filter { $0.session == session }.compactMap(\.ticks).max() ?? 0
        _ = try await observe("The exact track clock advances with the player minimized.") {
            $0.progress.contains {
                $0.item == first.id && $0.session == session && $0.paused == false && ($0.ticks ?? 0) > browseStart
            }
        }
        tapCenter(open)
        checkQueue()
        let reopened = try await state()
        XCTAssertEqual(reopened.starts.map(\.session), [session])
        XCTAssertEqual(reopened.events.filter { $0.path.hasSuffix("/PlaybackInfo") }.map(\.path), ["/Items/\(first.id)/PlaybackInfo"])
        XCTAssertEqual(reopened.trackReads.count, 2)
        XCTAssertTrue(reopened.stops.isEmpty)

        tapCenter(minimize)
        tapCenter(app.buttons["playback.album.accessory.stop"].firstMatch)
        let stopped = try await observe("One accepted Stop for the same artist track and session.") {
            $0.stops.count == 1 && $0.stops.first?.status == 204
        }
        XCTAssertEqual(stopped.stops.map(\.session), [session])
        XCTAssertEqual(stopped.stops.map(\.item), [first.id])
        XCTAssertTrue(stopped.events.allSatisfy { $0.authorized && (200...299).contains($0.status) })
        XCTAssertEqual(stopped.starts.count, 1)
        XCTAssertTrue(stopped.unexpectedWrites.isEmpty)
        XCTAssertTrue(open.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(home.exists, app.debugDescription)
    }

    func testStockArtistShuffleRetainsEveryCreditedTrack() async throws {
        struct Receipt: Decodable {
            struct Track: Decodable {
                let id: String
                let title: String
            }

            struct TrackRead: Decodable {
                let artist: String
                let authorized: Bool
                let status: Int
                let start: String
                let limit: String
                let order: String
                let recursive: String
                let total: Int?
                let items: [String]
            }

            struct Event: Decodable {
                let path: String
                let status: Int
                let authorized: Bool
                let item: String?
                let session: String?
                let ticks: Int64?
                let paused: Bool?
            }

            let viewer: String
            let artist: String
            let artistTitle: String
            let album: String
            let tracks: [Track]
            let albumCreditOnly: String
            let eligibilityReads: [TrackRead]
            let trackReads: [TrackRead]
            let events: [Event]
            let unexpectedWrites: [String]

            var starts: [Event] { events.filter { $0.path == "/Sessions/Playing" } }
            var stops: [Event] { events.filter { $0.path == "/Sessions/Playing/Stopped" } }
            var progress: [Event] { events.filter { $0.path == "/Sessions/Playing/Progress" } }
        }

        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_ARTIST_PLAY_URL"], let url = URL(string: address), url.host == "127.0.0.1",
              let password = environment["MOONFIN_ARTIST_PLAY_PASSWORD"],
              let key = environment["MOONFIN_ARTIST_PLAY_KEY"] else {
            throw XCTSkip("Run with the disposable stock Jellyfin Artist Shuffle fixture.")
        }
        continueAfterFailure = false

        func state() async throws -> Receipt {
            var request = URLRequest(url: url.appending(path: "fixture/state"))
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }

        func observe(_ description: String, until predicate: (Receipt) -> Bool) async throws -> Receipt {
            let deadline = ContinuousClock.now + .seconds(20)
            var receipt = try await state()
            while !predicate(receipt), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(200))
                receipt = try await state()
            }
            XCTAssertTrue(predicate(receipt), description)
            return receipt
        }

        let fixture = try await state()
        XCTAssertEqual(fixture.tracks.map(\.title), ["First Tone", "Second Tone", "Third Disc Tone", "Guest Credit Tone"])
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime", "-resumePlayback", "NO"]
        app.launch()
        defer { app.terminate() }

        func tapCenter(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertTrue(element.waitForExistence(timeout: 8), app.debugDescription, file: file, line: line)
            let frame = element.frame
            XCTAssertTrue(frame.intersects(app.frame) && !frame.isEmpty, app.debugDescription, file: file, line: line)
            app.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: frame.midX - app.frame.minX, dy: frame.midY - app.frame.minY)).tap()
        }

        func selectTab(_ title: String) {
            let tab = app.tabBars.buttons[title].firstMatch
            XCTAssertTrue(tab.waitForExistence(timeout: 8), app.debugDescription)
            for _ in 0..<3 {
                if tab.isSelected { return }
                tab.tap()
                let selected = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in tab.isSelected }, object: nil)
                if XCTWaiter.wait(for: [selected], timeout: 2) == .completed { return }
            }
            XCTAssertTrue(tab.isSelected, app.debugDescription)
        }

        for (field, value) in [(app.textFields["login.address"], address), (app.textFields["login.username"], fixture.viewer),
                               (app.secureTextFields["login.password"], password)] {
            XCTAssertTrue(field.waitForExistence(timeout: 8), app.debugDescription)
            field.tap()
            field.typeText(value)
        }
        app.buttons["login.signIn"].tap()
        let passwordSheet = app.sheets["Save Password?"]
        let postponePassword = passwordSheet.buttons["Not Now"]
        if postponePassword.waitForExistence(timeout: 3) {
            postponePassword.tap()
            if !passwordSheet.waitForNonExistence(timeout: 2), postponePassword.exists { tapCenter(postponePassword) }
            XCTAssertTrue(passwordSheet.waitForNonExistence(timeout: 5), app.debugDescription)
        }

        let home = app.navigationBars["Home"].firstMatch
        XCTAssertTrue(home.waitForExistence(timeout: 15), app.debugDescription)
        selectTab("Search")
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 10), app.debugDescription)
        search.tap()
        search.typeText(fixture.artistTitle)
        let artist = app.buttons["catalog.item." + fixture.artist].firstMatch
        tapCenter(artist.staticTexts[fixture.artistTitle].firstMatch)
        XCTAssertTrue(app.navigationBars["Details"].firstMatch.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.staticTexts[fixture.album].firstMatch.waitForExistence(timeout: 8), app.debugDescription)
        let playAll = app.buttons["detail.artist.play"].firstMatch
        XCTAssertEqual(playAll.label, "Play All")
        let shuffle = app.buttons["detail.artist.shuffle"].firstMatch
        XCTAssertTrue(shuffle.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(shuffle.label, "Shuffle")
        let initial = try await state()
        XCTAssertTrue(initial.trackReads.isEmpty && initial.events.isEmpty)
        XCTAssertEqual(initial.eligibilityReads.map(\.start), ["0"])
        let availability = try XCTUnwrap(initial.eligibilityReads.first)
        XCTAssertEqual(availability.items, Array(fixture.tracks.prefix(2).map(\.id)))
        XCTAssertTrue(availability.authorized && availability.status == 200 && availability.artist == fixture.artist)
        XCTAssertEqual(availability.limit, "2")

        tapCenter(shuffle)
        let refusal = app.alerts["Media Details"].firstMatch
        XCTAssertTrue(refusal.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(refusal.staticTexts["This account doesn’t have permission for that action."].exists, app.debugDescription)
        let denied = try await state()
        XCTAssertEqual(denied.trackReads.map(\.status), [403])
        XCTAssertTrue(denied.events.isEmpty)
        refusal.buttons["OK"].tap()
        tapCenter(shuffle)

        let started = try await observe("One authorized start from zero for the first shuffled occurrence.") { $0.starts.count == 1 }
        let start = try XCTUnwrap(started.starts.first)
        let session = try XCTUnwrap(start.session)
        let first = try XCTUnwrap(fixture.tracks.first { $0.id == start.item })
        XCTAssertEqual(start.ticks, 0)
        XCTAssertEqual(started.trackReads.map(\.status), [403, 200])
        XCTAssertEqual(started.trackReads.last?.total, fixture.tracks.count + 1)
        XCTAssertTrue(started.trackReads.allSatisfy {
            $0.authorized && $0.artist == fixture.artist && $0.start == "0" && $0.recursive == "true"
                && $0.order == "Album,ParentIndexNumber,IndexNumber,SortName" && $0.limit != "2"
        })
        XCTAssertTrue(started.trackReads.last?.items.contains(fixture.albumCreditOnly) == true)

        let queue = app.buttons["playback.queue"].firstMatch
        let queueBar = app.navigationBars["Playback Queue"].firstMatch

        func readQueue() -> [String] {
            XCTAssertTrue(queue.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertEqual(queue.value as? String, first.title, app.debugDescription)
            tapCenter(queue)
            XCTAssertTrue(queueBar.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Previous: ")).firstMatch.exists)
            let prefix = "playback.queue.item."
            let upcoming = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", prefix)).allElementsBoundByIndex
                .sorted { $0.frame.minY < $1.frame.minY }.map { String($0.identifier.dropFirst(prefix.count)) }
            app.buttons["Done"].firstMatch.tap()
            XCTAssertTrue(queueBar.waitForNonExistence(timeout: 8), app.debugDescription)
            return [first.id] + upcoming
        }

        let order = readQueue()
        XCTAssertEqual(order.sorted(), fixture.tracks.map(\.id).sorted())
        XCTAssertFalse(order.contains(fixture.albumCreditOnly))
        let minimize = app.buttons["playback.album.minimize"].firstMatch
        let open = app.buttons["playback.album.accessory.open"].firstMatch
        tapCenter(minimize)
        XCTAssertTrue(open.waitForExistence(timeout: 8), app.debugDescription)
        selectTab("Home")
        XCTAssertTrue(home.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(open.label, first.title)
        let browseStart = try await state().progress.filter { $0.session == session }.compactMap(\.ticks).max() ?? 0
        _ = try await observe("The exact track clock advances with the player minimized.") {
            $0.progress.contains {
                $0.item == first.id && $0.session == session && $0.paused == false && ($0.ticks ?? 0) > browseStart
            }
        }
        tapCenter(open)
        XCTAssertEqual(readQueue(), order)
        let reopened = try await state()
        XCTAssertEqual(reopened.starts.map(\.session), [session])
        XCTAssertEqual(reopened.events.filter { $0.path.hasSuffix("/PlaybackInfo") }.map(\.path), ["/Items/\(first.id)/PlaybackInfo"])
        XCTAssertEqual(reopened.trackReads.count, 2)
        XCTAssertTrue(reopened.stops.isEmpty)

        tapCenter(minimize)
        tapCenter(app.buttons["playback.album.accessory.stop"].firstMatch)
        let stopped = try await observe("One accepted Stop for the same artist track and session.") {
            $0.stops.count == 1 && $0.stops.first?.status == 204
        }
        XCTAssertEqual(stopped.stops.map(\.session), [session])
        XCTAssertEqual(stopped.stops.map(\.item), [first.id])
        XCTAssertTrue(stopped.events.allSatisfy { $0.authorized && (200...299).contains($0.status) })
        XCTAssertEqual(stopped.starts.count, 1)
        XCTAssertTrue(stopped.unexpectedWrites.isEmpty)
        XCTAssertTrue(open.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(home.exists, app.debugDescription)
    }

    func testStockPrivatePlaylistUsesTheSameFilteredOccurrencesForPlayback() async throws {
        struct Receipt: Decodable {
            struct Occurrence: Decodable {
                let id: String
                let title: String
                let entry: String
            }
            struct Event: Decodable {
                let path: String
                let item: String?
                let session: String?
                let ticks: Int64?
                let status: Int
                let authorized: Bool
            }
            let viewer: String
            let playlist: String
            let playlistTitle: String
            let playlistLibrary: String
            let original: [Occurrence]
            let updated: [Occurrence]
            let events: [Event]
            let unexpectedWrites: [String]
            let postChangeReads: Int
            var starts: [Event] { events.filter { $0.path == "/Sessions/Playing" } }
            var stops: [Event] { events.filter { $0.path == "/Sessions/Playing/Stopped" } }
            var negotiations: [Event] { events.filter { $0.path.hasSuffix("/PlaybackInfo") } }
        }
        let env = ProcessInfo.processInfo.environment
        guard let address = env["MOONFIN_PLAYLIST_PROJECTION_URL"], let url = URL(string: address), url.host == "127.0.0.1",
              let password = env["MOONFIN_PLAYLIST_PROJECTION_PASSWORD"], let key = env["MOONFIN_PLAYLIST_PROJECTION_KEY"] else {
            throw XCTSkip("Run with the disposable stock Jellyfin playlist view fixture.")
        }
        continueAfterFailure = false
        func state(appendSuffix: Bool = false) async throws -> Receipt {
            var request = URLRequest(url: url.appending(path: appendSuffix ? "fixture/append-suffix" : "fixture/state"))
            request.httpMethod = appendSuffix ? "POST" : "GET"
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }
        func observe(_ description: String, _ predicate: (Receipt) -> Bool) async throws -> Receipt {
            let deadline = ContinuousClock.now + .seconds(16)
            var receipt = try await state()
            while !predicate(receipt), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(180))
                receipt = try await state()
            }
            XCTAssertTrue(predicate(receipt), description)
            return receipt
        }

        let fixture = try await state()
        let original = fixture.original
        let staleOnly = env["MOONFIN_PLAYLIST_PROJECTION_STALE_ONLY"] == "1"
        XCTAssertEqual(original.count, 5)
        XCTAssertEqual(original[2].entry, original[4].entry)
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-alwaysAuthenticateSavedProfiles", "NO", "-resumePlayback", "NO"]
        app.launch()
        defer { app.terminate() }

        func reveal(_ element: XCUIElement, towardTop: Bool = false) {
            let collection = app.collectionViews.firstMatch
            let scroll = collection.exists ? collection : app.scrollViews.firstMatch
            for _ in 0..<5 where !element.exists || !element.isHittable {
                if towardTop { scroll.swipeDown(velocity: .slow) } else { scroll.swipeUp(velocity: .slow) }
            }
            XCTAssertTrue(element.waitForExistence(timeout: 8) && element.isHittable, app.debugDescription)
        }
        func tapCenter(_ element: XCUIElement) {
            XCTAssertTrue(element.waitForExistence(timeout: 8), app.debugDescription)
            let frame = element.frame
            XCTAssertTrue(frame.intersects(app.frame) && !frame.isEmpty, app.debugDescription)
            app.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: frame.midX - app.frame.minX, dy: frame.midY - app.frame.minY)).tap()
        }
        for (field, value) in [(app.textFields["login.address"], address), (app.textFields["login.username"], fixture.viewer),
                               (app.secureTextFields["login.password"], password)] {
            for _ in 0..<6 where !field.isHittable { app.swipeUp() }
            XCTAssertTrue(field.waitForExistence(timeout: 8) && field.isHittable, app.debugDescription)
            field.tap()
            field.typeText(value)
        }
        let signIn = app.buttons["login.signIn"]
        for _ in 0..<6 where !signIn.isHittable { app.swipeUp() }
        signIn.tap()
        let postpone = app.sheets["Save Password?"].buttons["Not Now"]
        if postpone.waitForExistence(timeout: 3) { tapCenter(postpone) }
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 15), app.debugDescription)
        if !staleOnly {
            // Use the viewer's native timeline so the smoke test can close the Movie with visible SwiftUI chrome.
            tapCenter(app.tabBars.buttons["Settings"].firstMatch)
            let settingsSearch = app.searchFields.firstMatch
            tapCenter(settingsSearch)
            settingsSearch.typeText("video timeline")
            tapCenter(app.buttons["settings.search.result.video-timeline"].firstMatch)
            let videoTimeline = app.switches["settings.videoTimeline.enabled"].firstMatch
            XCTAssertTrue(videoTimeline.waitForExistence(timeout: 8), app.debugDescription)
            if videoTimeline.value as? String != "1" {
                let nativeSwitch = videoTimeline.switches.firstMatch
                (nativeSwitch.exists ? nativeSwitch : videoTimeline).tap()
            }
            XCTAssertEqual(videoTimeline.value as? String, "1")
        }
        let libraries = app.tabBars.buttons["Libraries"]
        for _ in 0..<3 where !libraries.isSelected { libraries.tap() }
        XCTAssertTrue(app.navigationBars["Libraries"].waitForExistence(timeout: 8), app.debugDescription)
        app.buttons["catalog.library." + fixture.playlistLibrary].firstMatch.tap()
        app.buttons["catalog.item." + fixture.playlist].firstMatch.staticTexts[fixture.playlistTitle].firstMatch.tap()

        let details = app.navigationBars["Details"].firstMatch
        let playAll = app.buttons["detail.play-container"].firstMatch
        let shuffle = app.buttons["detail.playlist.shuffle"].firstMatch
        let sort = app.buttons["detail.playlist.sort"].firstMatch
        let filter = app.buttons["detail.playlist.filter"].firstMatch
        let reset = app.buttons["detail.playlist.reset"].firstMatch
        let count = app.staticTexts["detail.playlist.count"].firstMatch
        let queue = app.buttons["playback.queue"].firstMatch
        let queueBar = app.navigationBars["Playback Queue"].firstMatch
        let minimize = app.buttons["playback.album.minimize"].firstMatch
        let stop = app.buttons["playback.album.accessory.stop"].firstMatch
        let rowPlay = app.buttons["detail.playlist.track.play"].firstMatch
        func row(_ index: Int) -> XCUIElement { app.buttons["detail.playlist.track.\(index)"].firstMatch }
        func choose(_ control: XCUIElement, _ selection: () -> Void) {
            reveal(control)
            tapCenter(control)
            selection()
            app.buttons["Apply"].firstMatch.tap()
        }
        func option(_ identifier: String) -> XCUIElement { app.buttons["playlist-view." + identifier].firstMatch }
        func expectCount(_ expected: String) {
            XCTAssertTrue(count.wait(for: \.label, toEqual: expected, timeout: 8), app.debugDescription)
        }
        func menuForSecond() {
            reveal(row(1))
            row(1).press(forDuration: 1)
            XCTAssertTrue(rowPlay.waitForExistence(timeout: 8), app.debugDescription)
        }

        func applyAudioProjection() {
            choose(filter) {
                tapCenter(option("status.all"))
                let favorites = app.switches["playlist-view.favorites"].firstMatch
                XCTAssertTrue(favorites.waitForExistence(timeout: 8), app.debugDescription)
                if favorites.value as? String != "1" {
                    let nativeSwitch = favorites.switches.firstMatch
                    if nativeSwitch.exists {
                        nativeSwitch.tap()
                    } else {
                        favorites.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.5)).tap()
                    }
                }
                XCTAssertEqual(favorites.value as? String, "1")
                let songs = option("type.Audio")
                reveal(songs)
                tapCenter(songs)
            }
            expectCount("3 of 5")
        }

        func verifyStaleReset(expectedPlaybackCount: Int) async throws {
            reveal(playAll, towardTop: true)
            XCTAssertTrue(playAll.isEnabled, app.debugDescription)
            let changed = try await state(appendSuffix: true)
            XCTAssertEqual(changed.updated.count, 6)
            tapCenter(playAll)
            let error = app.alerts["Media Details"]
            XCTAssertTrue(error.waitForExistence(timeout: 8), app.debugDescription)
            error.buttons["OK"].tap()
            let final = try await observe("Refusal checks fresh playlist membership and reloads the visible rows.") {
                $0.postChangeReads >= 2
            }
            XCTAssertEqual(final.starts.count, expectedPlaybackCount)
            XCTAssertEqual(final.stops.count, expectedPlaybackCount)
            XCTAssertEqual(final.negotiations.count, expectedPlaybackCount)
            XCTAssertTrue(final.events.allSatisfy { $0.authorized && (200...299).contains($0.status) })
            XCTAssertTrue(final.unexpectedWrites.isEmpty)
            expectCount("4 of 6")
            reveal(reset)
            tapCenter(reset)
            XCTAssertTrue(row(0).wait(for: \.label, toEqual: original[0].title, timeout: 8), app.debugDescription)
            XCTAssertFalse(count.exists)
        }

        XCTAssertTrue(details.waitForExistence(timeout: 8), app.debugDescription)
        if staleOnly {
            choose(sort) { tapCenter(option("sort.name")) }
            applyAudioProjection()
            try await verifyStaleReset(expectedPlaybackCount: 0)
            return
        }
        choose(sort) {
            let random = option("sort.random")
            reveal(random)
            tapCenter(random)
        }
        XCTAssertTrue(row(0).waitForExistence(timeout: 8) && row(1).exists, app.debugDescription)
        let firstRandomTitles = [row(0).label, row(1).label]
        reveal(row(0))
        tapCenter(row(0))
        XCTAssertTrue(app.buttons["detail.play"].waitForExistence(timeout: 8), app.debugDescription)
        details.buttons["BackButton"].tap()
        XCTAssertTrue(sort.wait(for: \.isEnabled, toEqual: true, timeout: 8), app.debugDescription)
        XCTAssertEqual([row(0).label, row(1).label], firstRandomTitles)
        choose(sort) { tapCenter(option("sort.name")) }

        choose(filter) {
            tapCenter(option("status.played"))
            let movies = option("type.Movie")
            reveal(movies)
            tapCenter(movies)
        }
        XCTAssertTrue(app.staticTexts["No Matching Playlist Items"].waitForExistence(timeout: 8), app.debugDescription)
        expectCount("0 of 5")
        XCTAssertFalse(playAll.isEnabled)
        let empty = try await state()
        XCTAssertTrue(empty.events.isEmpty && empty.unexpectedWrites.isEmpty)
        choose(filter) { tapCenter(option("status.inProgress")) }
        expectCount("1 of 5")
        XCTAssertTrue(row(0).wait(for: \.label, toEqual: original[1].title, timeout: 8), app.debugDescription)
        reveal(playAll, towardTop: true)
        tapCenter(playAll)
        let movie = try await observe("The visible one-item Movie projection starts from its only occurrence.") {
            $0.starts.count == 1 && $0.starts.first?.item == original[1].id
        }
        let movieSession = try XCTUnwrap(movie.starts.first?.session)
        XCTAssertEqual(movie.starts.first?.ticks, 0)
        tapCenter(app.revealPlayerCloseControl())
        _ = try await observe("Closing the filtered Movie sends one Stop for that session.") {
            $0.stops.map(\.session) == [movieSession]
        }

        applyAudioProjection()
        XCTAssertTrue(row(1).wait(for: \.label, toEqual: original[2].title, timeout: 8), app.debugDescription)
        XCTAssertEqual(row(2).label, original[3].title)
        let more = app.buttons["detail.moreActions"].firstMatch
        reveal(more, towardTop: true)
        tapCenter(more)
        tapCenter(app.buttons["Edit Playlist"].firstMatch)
        let editor = app.navigationBars[fixture.playlistTitle]
        XCTAssertTrue(editor.waitForExistence(timeout: 8), app.debugDescription)
        tapCenter(app.buttons["library-list.edit.row.0." + original[0].entry].firstMatch)
        let moveDown = app.buttons["Move Down"].firstMatch
        XCTAssertTrue(moveDown.waitForExistence(timeout: 8) && !moveDown.isEnabled, app.debugDescription)
        tapCenter(editor)
        XCTAssertTrue(moveDown.waitForNonExistence(timeout: 8), app.debugDescription)
        tapCenter(editor.buttons["Done"].firstMatch)

        menuForSecond()
        tapCenter(rowPlay)
        let selected = try await observe("The second visible duplicate starts its exact Audio occurrence.") {
            $0.starts.count == 2 && $0.starts.last?.item == original[2].id
        }
        let selectedSession = try XCTUnwrap(selected.starts.last?.session)
        tapCenter(queue)
        XCTAssertTrue(queueBar.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.buttons["Previous: " + original[2].title].exists, app.debugDescription)
        XCTAssertTrue(app.buttons["playback.queue.item." + original[3].id].exists, app.debugDescription)
        XCTAssertFalse(app.buttons["playback.queue.item." + original[2].id].exists, app.debugDescription)
        XCTAssertFalse(app.buttons["playback.queue.item." + original[1].id].exists, app.debugDescription)
        app.buttons["Done"].firstMatch.tap()
        tapCenter(minimize)
        tapCenter(stop)
        _ = try await observe("Direct Stop retires the exact projected second occurrence once.") {
            $0.stops.map(\.session) == [movieSession, selectedSession]
        }

        reveal(shuffle, towardTop: true)
        tapCenter(shuffle)
        let shuffled = try await observe("Shuffle starts within the same visible Audio projection.") { $0.starts.count == 3 }
        let shuffledStart = try XCTUnwrap(shuffled.starts.last)
        let shuffledSession = try XCTUnwrap(shuffledStart.session)
        let shuffledItem = try XCTUnwrap(shuffledStart.item)
        tapCenter(queue)
        XCTAssertTrue(queueBar.waitForExistence(timeout: 8), app.debugDescription)
        let prefix = "playback.queue.item."
        let upcoming = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", prefix)).allElementsBoundByIndex
            .map { String($0.identifier.dropFirst(prefix.count)) }
        XCTAssertEqual(([shuffledItem] + upcoming).sorted(), [original[2].id, original[2].id, original[3].id].sorted())
        app.buttons["Done"].firstMatch.tap()
        tapCenter(minimize)
        tapCenter(stop)
        _ = try await observe("The shuffled projection stops exactly once.") {
            $0.stops.map(\.session) == [movieSession, selectedSession, shuffledSession]
        }

        try await verifyStaleReset(expectedPlaybackCount: 3)
    }

    func testStockPrivateMusicPlaylistShuffleRetainsEveryOccurrence() async throws {
        struct Receipt: Decodable {
            struct Track: Decodable, Equatable {
                let id: String
                let title: String
                let entry: String
            }

            struct List: Decodable {
                let id: String
                let title: String
                let occurrences: [Track]
            }

            struct Event: Decodable {
                let path: String
                let status: Int
                let authorized: Bool
                let item: String?
                let session: String?
                let ticks: Int64?
            }

            struct Read: Decodable {
                let path: String
                let status: Int
                let authorized: Bool
                let exactViewer: Bool
                let start: String?
            }

            let viewer: String
            let playlist: String
            let playlistTitle: String
            let playlistLibrary: String
            let original: [Track]
            let updated: [Track]
            let mixed: List
            let playlistReads: [Read]
            let events: [Event]
            let unexpectedWrites: [String]

            var starts: [Event] { events.filter { $0.path == "/Sessions/Playing" } }
            var stops: [Event] { events.filter { $0.path == "/Sessions/Playing/Stopped" } }
            var negotiations: [Event] { events.filter { $0.path.hasSuffix("/PlaybackInfo") } }
            var orderedReads: [Read] { playlistReads.filter { $0.path == "/Playlists/\(playlist)/Items" && $0.start != nil } }
        }

        let env = ProcessInfo.processInfo.environment
        guard let address = env["MOONFIN_PLAYLIST_ORDINAL_URL"], let url = URL(string: address), url.host() == "127.0.0.1",
              let password = env["MOONFIN_PLAYLIST_ORDINAL_PASSWORD"], let key = env["MOONFIN_PLAYLIST_ORDINAL_KEY"] else {
            throw XCTSkip("Run with the disposable stock Jellyfin playlist Shuffle fixture.")
        }
        continueAfterFailure = false

        func state(appendSuffix: Bool = false) async throws -> Receipt {
            var request = URLRequest(url: url.appending(path: appendSuffix ? "fixture/append-suffix" : "fixture/state"))
            request.httpMethod = appendSuffix ? "POST" : "GET"
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }

        func observe(_ description: String, _ predicate: (Receipt) -> Bool) async throws -> Receipt {
            let deadline = ContinuousClock.now + .seconds(16)
            var receipt = try await state()
            while !predicate(receipt), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(200))
                receipt = try await state()
            }
            XCTAssertTrue(predicate(receipt), description)
            return receipt
        }

        let fixture = try await state()
        XCTAssertEqual(fixture.original.count, 3)
        XCTAssertEqual(fixture.original[0], fixture.original[1])

        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime", "-resumePlayback", "NO"]
        app.launch()
        defer { app.terminate() }

        func tapCenter(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertTrue(element.waitForExistence(timeout: 8), app.debugDescription, file: file, line: line)
            let frame = element.frame
            XCTAssertTrue(frame.intersects(app.frame) && !frame.isEmpty, app.debugDescription, file: file, line: line)
            app.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: frame.midX - app.frame.minX, dy: frame.midY - app.frame.minY)).tap()
        }

        func selectTab(_ title: String) {
            let tab = app.tabBars.buttons[title].firstMatch
            XCTAssertTrue(tab.waitForExistence(timeout: 8), app.debugDescription)
            for _ in 0..<3 {
                if tab.isSelected { return }
                tab.tap()
                let selected = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in tab.isSelected }, object: nil)
                if XCTWaiter.wait(for: [selected], timeout: 2) == .completed { return }
            }
            XCTAssertTrue(tab.isSelected, app.debugDescription)
        }

        for (field, value) in [(app.textFields["login.address"], address), (app.textFields["login.username"], fixture.viewer),
                               (app.secureTextFields["login.password"], password)] {
            XCTAssertTrue(field.waitForExistence(timeout: 8), app.debugDescription)
            field.tap()
            field.typeText(value)
        }
        app.buttons["login.signIn"].tap()
        let passwordSheet = app.sheets["Save Password?"]
        let postponePassword = passwordSheet.buttons["Not Now"]
        if postponePassword.waitForExistence(timeout: 3) {
            postponePassword.tap()
            if !passwordSheet.waitForNonExistence(timeout: 2), postponePassword.exists { tapCenter(postponePassword) }
            XCTAssertTrue(passwordSheet.waitForNonExistence(timeout: 5), app.debugDescription)
        }

        let home = app.navigationBars["Home"].firstMatch
        let details = app.navigationBars["Details"].firstMatch
        let shuffle = app.buttons["detail.playlist.shuffle"].firstMatch
        let playAll = app.buttons["detail.play-container"].firstMatch
        XCTAssertTrue(home.waitForExistence(timeout: 15), app.debugDescription)
        selectTab("Libraries")
        XCTAssertTrue(app.navigationBars["Libraries"].waitForExistence(timeout: 8), app.debugDescription)
        tapCenter(app.buttons["catalog.library." + fixture.playlistLibrary].firstMatch)

        func openList(_ id: String, title: String) {
            let card = app.buttons["catalog.item." + id].firstMatch
            tapCenter(card.staticTexts[title].firstMatch)
            XCTAssertTrue(playAll.waitForExistence(timeout: 8), app.debugDescription)
        }

        openList(fixture.mixed.id, title: fixture.mixed.title)
        _ = try await observe("The active viewer loaded the actual mixed playlist.") {
            $0.playlistReads.contains { $0.path == "/Playlists/\(fixture.mixed.id)/Items" && $0.authorized && $0.status == 200 }
        }
        let mixedVideo = try XCTUnwrap(fixture.mixed.occurrences.last)
        XCTAssertTrue(app.staticTexts[mixedVideo.title].firstMatch.exists, app.debugDescription)
        XCTAssertFalse(shuffle.exists || app.buttons["Shuffle"].exists, app.debugDescription)
        details.buttons["BackButton"].firstMatch.tap()

        openList(fixture.playlist, title: fixture.playlistTitle)
        XCTAssertTrue(shuffle.waitForExistence(timeout: 8), app.debugDescription)
        let changed = try await state(appendSuffix: true)
        XCTAssertEqual(changed.updated.count, 4)
        XCTAssertEqual(Array(changed.updated.prefix(3)), fixture.original)
        XCTAssertTrue(changed.events.isEmpty)
        tapCenter(shuffle)
        let staleAlert = app.alerts["Media Details"].firstMatch
        XCTAssertTrue(staleAlert.waitForExistence(timeout: 8), app.debugDescription)
        let stale = try await state()
        XCTAssertEqual(stale.orderedReads.map(\.start), ["0"])
        XCTAssertTrue(stale.events.isEmpty)
        staleAlert.buttons["OK"].tap()
        tapCenter(shuffle)

        let started = try await observe("Shuffle starts the first chosen exact source once.") { $0.starts.count == 1 }
        let start = try XCTUnwrap(started.starts.first)
        let item = try XCTUnwrap(start.item)
        let session = try XCTUnwrap(start.session)
        let current = try XCTUnwrap(changed.updated.first { $0.id == item })
        XCTAssertEqual(start.ticks, 0)
        XCTAssertEqual(started.orderedReads.map(\.start), ["0", "0"])
        XCTAssertTrue(started.orderedReads.allSatisfy { $0.authorized && $0.exactViewer && $0.status == 200 })

        let queue = app.buttons["playback.queue"].firstMatch
        let queueBar = app.navigationBars["Playback Queue"].firstMatch

        func readQueueOrder() -> [String] {
            XCTAssertTrue(queue.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertEqual(queue.value as? String, current.title, app.debugDescription)
            tapCenter(queue)
            XCTAssertTrue(queueBar.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Previous: ")).firstMatch.exists)
            let prefix = "playback.queue.item."
            let upcoming = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", prefix)).allElementsBoundByIndex
                .sorted { $0.frame.minY < $1.frame.minY }.map { String($0.identifier.dropFirst(prefix.count)) }
            XCTAssertEqual(upcoming.count, changed.updated.count - 1)
            app.buttons["Done"].firstMatch.tap()
            XCTAssertTrue(queueBar.waitForNonExistence(timeout: 8), app.debugDescription)
            return [item] + upcoming
        }

        let firstOrder = readQueueOrder()
        XCTAssertEqual(firstOrder.sorted(), changed.updated.map(\.id).sorted())
        XCTAssertEqual(firstOrder.filter { $0 == fixture.original[0].id }.count, 2)
        let minimize = app.buttons["playback.album.minimize"].firstMatch
        let open = app.buttons["playback.album.accessory.open"].firstMatch
        tapCenter(minimize)
        XCTAssertTrue(open.waitForExistence(timeout: 8), app.debugDescription)
        selectTab("Home")
        XCTAssertTrue(home.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(open.label, current.title)
        tapCenter(open)
        XCTAssertEqual(readQueueOrder(), firstOrder)
        let reopened = try await state()
        XCTAssertEqual(reopened.starts.map(\.session), [session])
        XCTAssertEqual(reopened.negotiations.map(\.path), ["/Items/\(item)/PlaybackInfo"])
        XCTAssertEqual(reopened.orderedReads.count, 2)
        XCTAssertTrue(reopened.stops.isEmpty)

        tapCenter(minimize)
        tapCenter(app.buttons["playback.album.accessory.stop"].firstMatch)
        let finished = try await observe("Direct Stop retires just the original shuffled first occurrence.") {
            $0.stops.count == 1 && $0.stops.first?.session == session && $0.stops.first?.status == 204
        }
        XCTAssertEqual(finished.stops.first?.item, item)
        XCTAssertEqual(finished.starts.count, 1)
        XCTAssertTrue(finished.events.allSatisfy { $0.authorized && (200...299).contains($0.status) })
        XCTAssertTrue(finished.unexpectedWrites.isEmpty)
        XCTAssertTrue(open.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(home.exists, app.debugDescription)
    }

    func testStockPrivateMusicPlaylistStartsAtTheExactSelectedRepeat() async throws {
        struct Receipt: Decodable {
            struct Occurrence: Decodable, Equatable {
                let id: String
                let title: String
                let entry: String
            }

            struct Event: Decodable {
                let path: String
                let status: Int
                let authorized: Bool
                let item: String?
                let session: String?
            }

            struct Read: Decodable {
                let path: String
                let status: Int
                let authorized: Bool
                let exactViewer: Bool
                let start: String?
            }

            let viewer: String
            let playlist: String
            let playlistTitle: String
            let playlistLibrary: String
            let original: [Occurrence]
            let updated: [Occurrence]
            let playlistReads: [Read]
            let events: [Event]
            let unexpectedWrites: [String]

            var starts: [Event] { events.filter { $0.path == "/Sessions/Playing" } }
            var stops: [Event] { events.filter { $0.path == "/Sessions/Playing/Stopped" } }
            var negotiations: [Event] { events.filter { $0.path.hasSuffix("/PlaybackInfo") } }
            var orderedReads: [Read] { playlistReads.filter { $0.path == "/Playlists/\(playlist)/Items" && $0.start != nil } }
        }

        let env = ProcessInfo.processInfo.environment
        guard let address = env["MOONFIN_PLAYLIST_ORDINAL_URL"], let url = URL(string: address), url.host() == "127.0.0.1",
              let password = env["MOONFIN_PLAYLIST_ORDINAL_PASSWORD"], let key = env["MOONFIN_PLAYLIST_ORDINAL_KEY"] else {
            throw XCTSkip("Run with the disposable stock Jellyfin playlist occurrence fixture.")
        }
        continueAfterFailure = false

        func state(appendSuffix: Bool = false) async throws -> Receipt {
            var request = URLRequest(url: url.appending(path: appendSuffix ? "fixture/append-suffix" : "fixture/state"))
            request.httpMethod = appendSuffix ? "POST" : "GET"
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }

        func observe(_ description: String, _ predicate: (Receipt) -> Bool) async throws -> Receipt {
            let deadline = ContinuousClock.now + .seconds(16)
            var receipt = try await state()
            while !predicate(receipt), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(200))
                receipt = try await state()
            }
            XCTAssertTrue(predicate(receipt), description)
            return receipt
        }

        let fixture = try await state()
        XCTAssertEqual(fixture.original.count, 3)
        XCTAssertEqual(fixture.original[0], fixture.original[1])

        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime", "-resumePlayback", "NO"]
        app.launch()
        defer { app.terminate() }

        func tapCenter(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertTrue(element.waitForExistence(timeout: 8), app.debugDescription, file: file, line: line)
            let frame = element.frame
            XCTAssertTrue(frame.intersects(app.frame) && !frame.isEmpty, app.debugDescription, file: file, line: line)
            app.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: frame.midX - app.frame.minX, dy: frame.midY - app.frame.minY)).tap()
        }

        func selectTab(_ title: String) {
            let tab = app.tabBars.buttons[title].firstMatch
            XCTAssertTrue(tab.waitForExistence(timeout: 8), app.debugDescription)
            for _ in 0..<3 {
                if tab.isSelected { return }
                tab.tap()
                let selected = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in tab.isSelected }, object: nil)
                if XCTWaiter.wait(for: [selected], timeout: 2) == .completed { return }
            }
            XCTAssertTrue(tab.isSelected, app.debugDescription)
        }

        for (field, value) in [(app.textFields["login.address"], address), (app.textFields["login.username"], fixture.viewer),
                               (app.secureTextFields["login.password"], password)] {
            XCTAssertTrue(field.waitForExistence(timeout: 8), app.debugDescription)
            field.tap()
            field.typeText(value)
        }
        app.buttons["login.signIn"].tap()
        let passwordSheet = app.sheets["Save Password?"]
        let postponePassword = passwordSheet.buttons["Not Now"]
        if postponePassword.waitForExistence(timeout: 3) {
            postponePassword.tap()
            if !passwordSheet.waitForNonExistence(timeout: 2), postponePassword.exists { tapCenter(postponePassword) }
            XCTAssertTrue(passwordSheet.waitForNonExistence(timeout: 5), app.debugDescription)
        }
        let home = app.navigationBars["Home"].firstMatch
        XCTAssertTrue(home.waitForExistence(timeout: 15), app.debugDescription)
        selectTab("Libraries")
        XCTAssertTrue(app.navigationBars["Libraries"].waitForExistence(timeout: 8), app.debugDescription)
        tapCenter(app.buttons["catalog.library." + fixture.playlistLibrary].firstMatch)
        let card = app.buttons["catalog.item." + fixture.playlist].firstMatch
        tapCenter(card.staticTexts[fixture.playlistTitle].firstMatch)

        let first = app.buttons["detail.playlist.track.0"].firstMatch
        let second = app.buttons["detail.playlist.track.1"].firstMatch
        let playRow = app.buttons["detail.playlist.track.play"].firstMatch
        let directTitlePlay = app.buttons["detail.play"].firstMatch
        let fullClose = app.buttons["playback-close"].firstMatch
        tapCenter(first)
        XCTAssertTrue(directTitlePlay.waitForExistence(timeout: 8), app.debugDescription)
        var before = try await state()
        XCTAssertTrue(before.events.isEmpty)
        app.navigationBars["Details"].buttons["BackButton"].firstMatch.tap()

        func showPlayForSecond() {
            XCTAssertTrue(second.waitForExistence(timeout: 8), app.debugDescription)
            second.press(forDuration: 1)
            XCTAssertTrue(playRow.waitForExistence(timeout: 8), app.debugDescription)
        }

        showPlayForSecond()
        before = try await state(appendSuffix: true)
        let tracks = before.updated
        XCTAssertEqual(tracks.count, 4)
        XCTAssertEqual(Array(tracks.prefix(3)), fixture.original)
        XCTAssertEqual(Set(tracks.map(\.id)).count, 3)
        XCTAssertTrue(before.events.isEmpty)
        tapCenter(playRow)
        let staleAlert = app.alerts["Media Details"].firstMatch
        XCTAssertTrue(staleAlert.waitForExistence(timeout: 8), app.debugDescription)
        let declined = try await state()
        XCTAssertEqual(declined.orderedReads.map(\.start), ["0"])
        XCTAssertTrue(declined.events.isEmpty)
        XCTAssertFalse(fullClose.exists, app.debugDescription)
        staleAlert.buttons["OK"].tap()
        showPlayForSecond()
        tapCenter(playRow)

        let started = try await observe("The fresh queue starts one exact selected Alpha occurrence.") {
            $0.starts.count == 1 && $0.starts.first?.item == tracks[1].id
        }
        let session = try XCTUnwrap(started.starts.first?.session)
        XCTAssertEqual(started.orderedReads.map(\.start), ["0", "0"])
        XCTAssertTrue(started.orderedReads.allSatisfy { $0.authorized && $0.exactViewer && $0.status == 200 })
        let queue = app.buttons["playback.queue"].firstMatch
        let queueBar = app.navigationBars["Playback Queue"].firstMatch

        func checkQueue() {
            tapCenter(queue)
            XCTAssertTrue(queueBar.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(app.buttons["Previous: " + tracks[0].title].exists, app.debugDescription)
            XCTAssertFalse(app.buttons["playback.queue.item." + tracks[0].id].exists, app.debugDescription)
            let gamma = app.buttons["playback.queue.item." + tracks[3].id].firstMatch
            let beta = app.buttons["playback.queue.item." + tracks[2].id].firstMatch
            XCTAssertTrue(gamma.exists && beta.exists, app.debugDescription)
            XCTAssertLessThan(beta.frame.minY, gamma.frame.minY, app.debugDescription)
            app.buttons["Done"].firstMatch.tap()
            XCTAssertTrue(queueBar.waitForNonExistence(timeout: 8), app.debugDescription)
        }

        checkQueue()
        let minimize = app.buttons["playback.album.minimize"].firstMatch
        let open = app.buttons["playback.album.accessory.open"].firstMatch
        tapCenter(minimize)
        XCTAssertTrue(open.waitForExistence(timeout: 8), app.debugDescription)
        selectTab("Home")
        XCTAssertTrue(home.waitForExistence(timeout: 8), app.debugDescription)
        tapCenter(open)
        checkQueue()
        let reopened = try await state()
        XCTAssertEqual(reopened.starts.map(\.session), [session])
        XCTAssertEqual(reopened.negotiations.count, 1)
        XCTAssertEqual(reopened.orderedReads.count, 2)
        XCTAssertTrue(reopened.stops.isEmpty)
        tapCenter(minimize)
        tapCenter(app.buttons["playback.album.accessory.stop"].firstMatch)
        let finished = try await observe("Direct Stop retires only the selected occurrence's original session.") {
            $0.stops.count == 1 && $0.stops.first?.session == session && $0.stops.first?.status == 204
        }
        XCTAssertEqual(finished.stops.first?.item, tracks[1].id)
        XCTAssertEqual(finished.negotiations.count, 1)
        XCTAssertTrue(finished.events.allSatisfy { $0.authorized && (200...299).contains($0.status) })
        XCTAssertTrue(finished.unexpectedWrites.isEmpty)
        XCTAssertTrue(open.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(home.exists, app.debugDescription)
    }

    func testStockPrivateMusicPlaylistRetainsItsExactRepeatedOccurrences() async throws {
        struct Receipt: Decodable {
            struct List: Decodable {
                struct Occurrence: Decodable {
                    let id: String
                    let title: String
                    let entry: String
                    let type: String
                }

                let id: String
                let title: String
                let occurrences: [Occurrence]
            }

            struct Event: Decodable {
                let path: String
                let status: Int
                let authorized: Bool
                let item: String?
                let session: String?
            }

            struct Read: Decodable {
                let path: String
                let status: Int
                let authorized: Bool
                let exactViewer: Bool
                let start: String?
            }

            struct Artwork: Decodable {
                let path: String
                let tag: String
                let authorized: Bool
                let status: Int
            }

            let viewer: String
            let album: String
            let music: List
            let mixed: List
            let coverTag: String
            let playlistReads: [Read]
            let artwork: [Artwork]
            let events: [Event]
            let unexpectedWrites: [String]

            var starts: [Event] { events.filter { $0.path == "/Sessions/Playing" } }
            var stops: [Event] { events.filter { $0.path == "/Sessions/Playing/Stopped" } }
            var negotiations: [Event] { events.filter { $0.path.hasSuffix("/PlaybackInfo") } }

            func orderedReads(for list: List) -> [Read] {
                playlistReads.filter { $0.path == "/Playlists/\(list.id)/Items" && $0.start != nil }
            }
        }

        let env = ProcessInfo.processInfo.environment
        guard let address = env["MOONFIN_MUSIC_PLAYLIST_URL"], let url = URL(string: address), url.host() == "127.0.0.1",
              let password = env["MOONFIN_MUSIC_PLAYLIST_PASSWORD"], let key = env["MOONFIN_MUSIC_PLAYLIST_KEY"] else {
            throw XCTSkip("Run with the disposable stock Jellyfin music playlist fixture.")
        }
        continueAfterFailure = false

        func state() async throws -> Receipt {
            var request = URLRequest(url: url.appending(path: "fixture/state"))
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }

        func observe(_ description: String, _ predicate: (Receipt) -> Bool) async throws -> Receipt {
            let deadline = ContinuousClock.now + .seconds(16)
            var receipt = try await state()
            while !predicate(receipt), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(200))
                receipt = try await state()
            }
            XCTAssertTrue(predicate(receipt), description)
            return receipt
        }

        let fixture = try await state()
        let music = fixture.music.occurrences
        XCTAssertEqual(music.count, 3)
        XCTAssertEqual(music[0].id, music[1].id)
        XCTAssertEqual(music[0].entry, music[1].entry)
        XCTAssertNotEqual(music[1].id, music[2].id)
        XCTAssertEqual(fixture.mixed.occurrences.map(\.type), ["Audio", "Movie"])

        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime", "-resumePlayback", "NO"]
        app.launch()
        defer { app.terminate() }

        func tapCenter(_ element: XCUIElement) {
            XCTAssertTrue(element.waitForExistence(timeout: 8), app.debugDescription)
            let frame = element.frame
            XCTAssertTrue(frame.intersects(app.frame) && !frame.isEmpty, app.debugDescription)
            app.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: frame.midX - app.frame.minX, dy: frame.midY - app.frame.minY)).tap()
        }

        func selectTab(_ title: String) {
            let tab = app.tabBars.buttons[title].firstMatch
            XCTAssertTrue(tab.waitForExistence(timeout: 8), app.debugDescription)
            for _ in 0..<3 {
                if tab.isSelected { return }
                tab.tap()
                let selected = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in tab.isSelected }, object: nil)
                if XCTWaiter.wait(for: [selected], timeout: 2) == .completed { return }
            }
            XCTAssertTrue(tab.isSelected, app.debugDescription)
        }

        func openPlaylist(_ list: Receipt.List) {
            let card = app.buttons["catalog.item." + list.id].firstMatch
            XCTAssertTrue(card.waitForExistence(timeout: 8), app.debugDescription)
            tapCenter(card.staticTexts[list.title].firstMatch)
        }

        for (field, value) in [(app.textFields["login.address"], address), (app.textFields["login.username"], fixture.viewer),
                               (app.secureTextFields["login.password"], password)] {
            XCTAssertTrue(field.waitForExistence(timeout: 8), app.debugDescription)
            field.tap()
            field.typeText(value)
        }
        app.buttons["login.signIn"].tap()
        let passwordSheet = app.sheets["Save Password?"]
        let postponePassword = passwordSheet.buttons["Not Now"]
        if postponePassword.waitForExistence(timeout: 3) {
            postponePassword.tap()
            if !passwordSheet.waitForNonExistence(timeout: 2), postponePassword.exists { tapCenter(postponePassword) }
            XCTAssertTrue(passwordSheet.waitForNonExistence(timeout: 5), app.debugDescription)
        }
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 15), app.debugDescription)
        selectTab("Libraries")
        XCTAssertTrue(app.navigationBars["Libraries"].waitForExistence(timeout: 8), app.debugDescription)
        let playlistLibrary = app.buttons.matching(NSPredicate(format: "label == %@ AND identifier BEGINSWITH %@",
                                                               "Playlists", "catalog.library.")).firstMatch
        tapCenter(playlistLibrary)
        openPlaylist(fixture.music)

        let playAll = app.buttons["detail.play-container"].firstMatch
        let minimize = app.buttons["playback.album.minimize"]
        let fullControls = app.buttons["playback-close"]
        let open = app.buttons["playback.album.accessory.open"]
        let next = app.buttons["playback.album.accessory.next"]
        let stop = app.buttons["playback.album.accessory.stop"]
        tapCenter(playAll)
        let started = try await observe("Stock starts the first exact occurrence after a complete viewer-authorized queue read.") {
            $0.starts.count == 1 && $0.starts.first?.item == music[0].id
        }
        XCTAssertEqual(started.orderedReads(for: fixture.music).map(\.start), ["0"])
        XCTAssertTrue(started.orderedReads(for: fixture.music).allSatisfy { $0.authorized && $0.exactViewer && $0.status == 200 })
        tapCenter(minimize)
        XCTAssertTrue(open.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(open.label, music[0].title)
        XCTAssertFalse(fullControls.exists, app.debugDescription)
        selectTab("Home")
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 8), app.debugDescription)
        let browsing = try await observe("The correct authorized tagged artwork is loaded on the accessory.") {
            $0.artwork.contains { $0.path == "/Items/\(fixture.album)/Images/Primary" && $0.tag == fixture.coverTag
                && $0.authorized && $0.status == 200 }
        }
        XCTAssertEqual(browsing.starts.count, 1)
        XCTAssertTrue(browsing.stops.isEmpty)
        tapCenter(open)
        XCTAssertTrue(minimize.waitForExistence(timeout: 8), app.debugDescription)
        let reopened = try await state()
        XCTAssertEqual(reopened.starts.count, 1)
        XCTAssertEqual(reopened.negotiations.count, 1)
        XCTAssertEqual(reopened.orderedReads(for: fixture.music).count, 1)
        XCTAssertTrue(reopened.stops.isEmpty)
        tapCenter(minimize)
        XCTAssertTrue(open.waitForExistence(timeout: 8), app.debugDescription)

        var sessions = [try XCTUnwrap(started.starts.first?.session)]
        for index in 1...2 {
            tapCenter(next)
            let moved = try await observe("Each Next retires exactly one session before the next stock occurrence.") {
                $0.starts.count == index + 1 && $0.stops.count == index && $0.starts.last?.item == music[index].id
            }
            XCTAssertEqual(moved.stops.last?.session, sessions.last)
            XCTAssertEqual(moved.stops.last?.status, 204)
            let previousIndex = try XCTUnwrap(moved.events.lastIndex {
                $0.path == "/Sessions/Playing/Stopped" && $0.session == sessions.last && $0.status == 204
            })
            let nextPath = "/Items/\(music[index].id)/PlaybackInfo"
            let newIndex = try XCTUnwrap(moved.events.lastIndex { $0.path == nextPath })
            XCTAssertLessThan(previousIndex, newIndex)
            sessions.append(try XCTUnwrap(moved.starts.last?.session))
            XCTAssertTrue(open.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertEqual(open.label, music[index].title)
        }
        XCTAssertEqual(Set(sessions).count, music.count)
        XCTAssertFalse(next.isEnabled, app.debugDescription)
        tapCenter(stop)
        let finished = try await observe("Direct Stop retires the last exact occurrence and leaves the browsing screen open.") {
            $0.stops.map(\.session) == sessions
        }
        XCTAssertEqual(finished.starts.map(\.item), music.map(\.id))
        XCTAssertEqual(finished.stops.map(\.item), music.map(\.id))
        XCTAssertEqual(finished.negotiations.count, music.count)
        XCTAssertEqual(finished.orderedReads(for: fixture.music).count, 1)
        XCTAssertTrue(open.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.navigationBars["Home"].exists, app.debugDescription)

        selectTab("Libraries")
        app.navigationBars["Details"].buttons["BackButton"].firstMatch.tap()
        openPlaylist(fixture.mixed)
        tapCenter(playAll)
        let mixed = try await observe("Mixed playback keeps its ordinary first Audio item without a mini-player route.") {
            $0.starts.count == 4 && $0.starts.last?.item == fixture.mixed.occurrences.first?.id
        }
        XCTAssertTrue(fullControls.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(minimize.exists || open.exists, app.debugDescription)
        tapCenter(fullControls)
        let stopped = try await observe("Ordinary Close still retires the mixed playlist’s own session.") {
            $0.stops.count == 4 && $0.stops.last?.session == mixed.starts.last?.session
        }
        XCTAssertEqual(stopped.negotiations.count, 4)
        XCTAssertTrue(stopped.events.allSatisfy { $0.authorized && (200...299).contains($0.status) })
        XCTAssertTrue(stopped.unexpectedWrites.isEmpty)
    }

    func testStockAlbumUsesTheInlineMenuAfterScrollingAnIPhoneLibrary() async throws {
        struct Receipt: Decodable {
            struct Item: Decodable {
                let id: String
                let title: String
            }

            struct Event: Decodable {
                let path: String
                let status: Int
                let authorized: Bool
                let item: String?
                let session: String?
            }

            let viewer: String
            let album: String
            let library: String
            let libraryTitle: String
            let tracks: [Item]
            let browse: [Item]
            let events: [Event]
            let unexpectedWrites: [String]

            var starts: [Event] { events.filter { $0.path == "/Sessions/Playing" } }
            var stops: [Event] { events.filter { $0.path == "/Sessions/Playing/Stopped" } }
        }

        let env = ProcessInfo.processInfo.environment
        guard let address = env["MOONFIN_INLINE_ALBUM_URL"], let url = URL(string: address), url.host() == "127.0.0.1",
              let password = env["MOONFIN_INLINE_ALBUM_PASSWORD"], let key = env["MOONFIN_INLINE_ALBUM_KEY"] else {
            throw XCTSkip("Run with the disposable stock Jellyfin inline album fixture.")
        }
        continueAfterFailure = false

        func state(seed: Bool = false) async throws -> Receipt {
            var request = URLRequest(url: url.appending(path: seed ? "fixture/seed-browse" : "fixture/state"), timeoutInterval: 95)
            request.httpMethod = seed ? "POST" : "GET"
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }

        func observe(_ description: String, _ predicate: (Receipt) -> Bool) async throws -> Receipt {
            let deadline = ContinuousClock.now + .seconds(16)
            var receipt = try await state()
            while !predicate(receipt), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(200))
                receipt = try await state()
            }
            XCTAssertTrue(predicate(receipt), description)
            return receipt
        }

        let initial = try await state()
        XCTAssertEqual(initial.tracks.count, 3)
        let first = initial.tracks[0]
        let successor = initial.tracks[1]
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime", "-resumePlayback", "NO"]
        app.launch()
        defer { app.terminate() }

        func tapCenter(_ element: XCUIElement) {
            XCTAssertTrue(element.waitForExistence(timeout: 8), app.debugDescription)
            let frame = element.frame
            XCTAssertTrue(frame.intersects(app.frame) && !frame.isEmpty, app.debugDescription)
            let offset = CGVector(dx: frame.midX - app.frame.minX, dy: frame.midY - app.frame.minY)
            app.coordinate(withNormalizedOffset: .zero).withOffset(offset).tap()
        }

        for (field, value) in [(app.textFields["login.address"], address), (app.textFields["login.username"], initial.viewer),
                               (app.secureTextFields["login.password"], password)] {
            XCTAssertTrue(field.waitForExistence(timeout: 8), app.debugDescription)
            field.tap()
            field.typeText(value)
        }
        app.buttons["login.signIn"].tap()
        let passwordSheet = app.sheets["Save Password?"]
        let postponePassword = passwordSheet.buttons["Not Now"]
        if postponePassword.waitForExistence(timeout: 3) {
            postponePassword.tap()
            if !passwordSheet.waitForNonExistence(timeout: 2), postponePassword.exists { tapCenter(postponePassword) }
            XCTAssertTrue(passwordSheet.waitForNonExistence(timeout: 5), app.debugDescription)
        }
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 15), app.debugDescription)
        let album = app.buttons["catalog.item." + initial.album].firstMatch
        XCTAssertTrue(album.waitForExistence(timeout: 8), app.debugDescription)
        tapCenter(album.staticTexts[album.label].firstMatch)
        tapCenter(app.buttons["detail.play-container"].firstMatch)
        let minimize = app.buttons["playback.album.minimize"]
        XCTAssertTrue(minimize.waitForExistence(timeout: 12), app.debugDescription)
        minimize.tap()

        let open = app.buttons["playback.album.accessory.open"]
        let more = app.buttons["playback.album.accessory.actions"]
        let expandedNext = app.buttons["playback.album.accessory.next"]
        let expandedStop = app.buttons["playback.album.accessory.stop"]
        let fullControls = app.buttons["playback-close"]
        XCTAssertTrue(open.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(open.label, first.title)
        XCTAssertTrue(expandedNext.exists && expandedStop.exists, app.debugDescription)
        XCTAssertFalse(more.exists, app.debugDescription)
        let expandedCenter = open.frame.midY
        let baseline = try await observe("The first exact track starts before scrolling.") { $0.starts.first?.item == first.id }
        let original = try XCTUnwrap(baseline.starts.first?.session)

        let seeded = try await state(seed: true)
        XCTAssertGreaterThanOrEqual(seeded.browse.count, 35)
        let firstBrowse = try XCTUnwrap(seeded.browse.first)
        tapCenter(app.tabBars.buttons["Libraries"].firstMatch)
        tapCenter(app.buttons["catalog.library." + initial.library].firstMatch)
        XCTAssertTrue(app.navigationBars[initial.libraryTitle].waitForExistence(timeout: 10), app.debugDescription)
        let anchor = app.buttons["catalog.item." + firstBrowse.id].firstMatch
        XCTAssertTrue(anchor.waitForExistence(timeout: 10), app.debugDescription)
        let originalAnchor = anchor.frame.minY

        func scrollDown() {
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.54, dy: 0.72))
            let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.54, dy: 0.27))
            start.press(forDuration: 0.04, thenDragTo: end)
        }

        func requireInline() {
            for _ in 0..<6 where !more.exists { scrollDown() }
            let inline = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                more.exists && more.isEnabled && open.exists && !expandedNext.exists && !expandedStop.exists
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [inline], timeout: 8), .completed, app.debugDescription)
            XCTAssertGreaterThan(more.frame.midY, expandedCenter + 12,
                                 "The collapsed menu shares the lower native tab-bar band.\n" + app.debugDescription)
            XCTAssertFalse(fullControls.exists, app.debugDescription)
        }

        requireInline()
        XCTAssertTrue(!anchor.exists || anchor.frame.minY < originalAnchor - 35, app.debugDescription)
        let captured = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        captured.name = "Native inline album accessory"
        captured.lifetime = .keepAlways
        add(captured)

        tapCenter(more)
        let next = app.buttons["Next"].firstMatch
        let stop = app.buttons["Stop"].firstMatch
        XCTAssertTrue(next.waitForExistence(timeout: 8) && stop.exists, app.debugDescription)
        XCTAssertTrue(next.isEnabled && stop.isEnabled, app.debugDescription)
        XCTAssertFalse(app.keyboards.firstMatch.exists, app.debugDescription)
        let actions = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        actions.name = "Native inline album actions"
        actions.lifetime = .keepAlways
        add(actions)
        let openMenu = try await state()
        XCTAssertEqual(openMenu.starts.count, 1)
        XCTAssertTrue(openMenu.stops.isEmpty)
        tapCenter(next)

        let advanced = try await observe("Inline Next retires the original before starting the exact adjacent track.") {
            $0.starts.count == 2 && $0.starts.last?.item == successor.id && $0.stops.first?.session == original
        }
        let second = try XCTUnwrap(advanced.starts.last?.session)
        XCTAssertNotEqual(second, original)
        XCTAssertEqual(advanced.stops.map(\.status), [204])
        requireInline()
        XCTAssertEqual(open.label, successor.title)
        tapCenter(more)
        XCTAssertTrue(stop.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(app.keyboards.firstMatch.exists, app.debugDescription)
        tapCenter(stop)

        let finished = try await observe("Inline Stop retires the exact successor without reopening playback.") {
            $0.stops.count == 2 && $0.stops.last?.session == second && $0.stops.last?.status == 204
        }
        XCTAssertTrue(more.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(open.exists, app.debugDescription)
        XCTAssertFalse(fullControls.exists, app.debugDescription)
        XCTAssertTrue(app.navigationBars[initial.libraryTitle].exists, app.debugDescription)
        XCTAssertEqual(finished.starts.map(\.item), [first.id, successor.id])
        XCTAssertEqual(finished.stops.map(\.item), [first.id, successor.id])
        XCTAssertEqual(finished.stops.map(\.session), [original, second])
        XCTAssertEqual(finished.events.filter { $0.path.hasSuffix("/PlaybackInfo") }.count, 2)
        XCTAssertTrue(finished.events.allSatisfy { $0.authorized && (200...299).contains($0.status) })
        XCTAssertTrue(finished.unexpectedWrites.isEmpty)
    }

    func testStockPrivateMusicPlaylistAccessoryNextHonorsRepeat() async throws {
        struct Receipt: Decodable {
            struct Track: Decodable, Equatable {
                let id: String
                let title: String
                let entry: String
            }
            struct Event: Decodable {
                let path: String
                let status: Int
                let authorized: Bool
                let item: String?
                let source: String?
                let session: String?
                let ticks: Int64?
                let method: String?
            }
            struct StopAttempt: Decodable {
                let phase: String
                let item: String
                let session: String
                let authorized: Bool
            }
            let viewer: String
            let playlist: String
            let playlistTitle: String
            let playlistLibrary: String
            let original: [Track]
            let events: [Event]
            let stopAttempts: [StopAttempt]
            let unexpectedWrites: [String]
            var starts: [Event] { events.filter { $0.path == "/Sessions/Playing" } }
            var stops: [Event] { events.filter { $0.path == "/Sessions/Playing/Stopped" } }
        }
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_PLAYLIST_ORDINAL_URL"], let url = URL(string: address),
              url.host() == "127.0.0.1", let password = environment["MOONFIN_PLAYLIST_ORDINAL_PASSWORD"],
              let key = environment["MOONFIN_PLAYLIST_ORDINAL_KEY"] else {
            throw XCTSkip("Run the disposable iPhone Jellyfin private Music Playlist Repeat fixture.")
        }
        continueAfterFailure = false
        func state(_ action: String = "state") async throws -> Receipt {
            var request = URLRequest(url: url.appending(path: "fixture/" + action))
            request.httpMethod = action == "state" ? "GET" : "POST"
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }
        func wait(_ reason: String, seconds: Int = 20, _ matches: (Receipt) -> Bool) async throws -> Receipt {
            let deadline = ContinuousClock.now + .seconds(seconds)
            var receipt = try await state()
            while !matches(receipt), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(150))
                receipt = try await state()
            }
            XCTAssertTrue(matches(receipt), reason)
            return receipt
        }
        let fixture = try await state()
        XCTAssertEqual(fixture.original.count, 3)
        let head = fixture.original[0]
        let tail = fixture.original[2]
        XCTAssertEqual(fixture.original[1], tail)
        XCTAssertNotEqual(head, tail)

        let app = XCUIApplication()
        XCUIDevice.shared.orientation = .portrait
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime", "-resumePlayback", "NO"]
        app.launch()
        defer { app.terminate() }
        func tap(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertTrue(element.waitForExistence(timeout: 8), app.debugDescription, file: file, line: line)
            let frame = element.frame
            XCTAssertTrue(frame.intersects(app.frame) && !frame.isEmpty, app.debugDescription, file: file, line: line)
            app.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: frame.midX - app.frame.minX, dy: frame.midY - app.frame.minY)).tap()
        }
        for (field, value) in [(app.textFields["login.address"], address), (app.textFields["login.username"], fixture.viewer),
                               (app.secureTextFields["login.password"], password)] {
            for _ in 0..<7 where !field.isHittable { app.swipeUp() }
            tap(field)
            field.typeText(value)
        }
        let signIn = app.buttons["login.signIn"].firstMatch
        for _ in 0..<4 where !signIn.isHittable { app.swipeUp() }
        tap(signIn)
        let home = app.navigationBars["Home"].firstMatch
        XCTAssertTrue(home.waitForExistence(timeout: 15), app.debugDescription)
        let credentials = app.sheets["Save Password?"]
        let postpone = credentials.buttons["Not Now"].firstMatch
        if postpone.waitForExistence(timeout: 3) {
            postpone.tap()
            if !credentials.waitForNonExistence(timeout: 2), postpone.exists { tap(postpone) }
            XCTAssertTrue(credentials.waitForNonExistence(timeout: 5), app.debugDescription)
        }
        tap(app.tabBars.buttons["Libraries"].firstMatch)
        tap(app.buttons["catalog.library." + fixture.playlistLibrary].firstMatch)
        let playlist = app.buttons["catalog.item." + fixture.playlist].firstMatch
        tap(playlist.staticTexts[fixture.playlistTitle].firstMatch)

        let tailRow = app.buttons["detail.playlist.track.2"].firstMatch
        let repeatButton = app.buttons["playback.music.repeat"].firstMatch
        let queue = app.buttons["playback.queue"].firstMatch
        let queueBar = app.navigationBars["Playback Queue"].firstMatch
        let minimize = app.buttons["playback.album.minimize"].firstMatch
        let reopen = app.buttons["playback.album.accessory.open"].firstMatch
        let next = app.buttons["playback.album.accessory.next"].firstMatch
        let stop = app.buttons["playback.album.accessory.stop"].firstMatch
        let toggle = app.buttons["playback.album.accessory.toggle"].firstMatch

        func expectUI(_ reason: String, _ condition: @escaping () -> Bool) {
            let expectation = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in condition() }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: 8), .completed, reason + "\n" + app.debugDescription)
        }
        func checkMode(_ value: String) {
            expectUI("Repeat retains the exact selected mode.") { repeatButton.exists && repeatButton.value as? String == value }
        }
        func change(to value: String) {
            tap(repeatButton)
            checkMode(value)
        }
        func verifyOrdinal(previous: Receipt.Track?, upcoming: [Receipt.Track]) {
            tap(queue)
            XCTAssertTrue(queueBar.waitForExistence(timeout: 8), app.debugDescription)
            let rows = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "playback.queue.item."))
            let previousRow = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Previous: ")).firstMatch
            XCTAssertEqual(previousRow.exists ? previousRow.label : nil, previous.map { "Previous: " + $0.title })
            XCTAssertEqual(rows.allElementsBoundByIndex.map(\.identifier), upcoming.map { "playback.queue.item." + $0.id })
            tap(app.buttons["Done"].firstMatch)
            XCTAssertTrue(queueBar.waitForNonExistence(timeout: 8), app.debugDescription)
        }
        func minimizeTrack(_ track: Receipt.Track, expectsNext: Bool = true) {
            tap(minimize)
            expectUI("The accessory exposes the expected Next for this exact minimized occurrence.") {
                reopen.exists && reopen.label == track.title && !repeatButton.exists && stop.isEnabled
                    && (expectsNext ? next.exists && next.isEnabled : !next.exists || !next.isEnabled)
            }
        }
        func playing(_ track: Receipt.Track, count: Int) async throws -> String {
            let receipt = try await wait("Exactly one expected authorized original starts.") { $0.starts.count >= count }
            XCTAssertEqual(receipt.starts.count, count)
            let start = try XCTUnwrap(receipt.starts.last)
            XCTAssertEqual(start.item, track.id)
            XCTAssertEqual(start.source, track.id)
            XCTAssertEqual(start.method, "DirectPlay")
            XCTAssertEqual(start.ticks, 0)
            XCTAssertTrue(start.authorized)
            return try XCTUnwrap(start.session)
        }
        func holdNext(from session: String, track: Receipt.Track, after count: Int) async throws {
            _ = try await state("hold")
            tap(next)
            let held = try await wait("The accessory action reaches the exact predecessor Stop.", seconds: 12) {
                $0.stopAttempts.contains { $0.session == session && $0.phase == "hold" }
            }
            XCTAssertEqual(held.starts.count, count)
            XCTAssertFalse(held.stops.contains { $0.session == session })
            let attempt = try XCTUnwrap(held.stopAttempts.last)
            XCTAssertEqual(attempt.session, session)
            XCTAssertEqual(attempt.item, track.id)
            XCTAssertTrue(attempt.authorized)
            XCTAssertEqual(reopen.label, track.title)
        }

        for _ in 0..<5 where !tailRow.isHittable { app.swipeUp() }
        XCTAssertTrue(tailRow.isHittable, app.debugDescription)
        tailRow.press(forDuration: 0.8)
        tap(app.buttons["detail.playlist.track.play"].firstMatch)
        let selectedTail = try await playing(tail, count: 1)
        verifyOrdinal(previous: tail, upcoming: [])
        checkMode("Off")
        minimizeTrack(tail, expectsNext: false)
        tap(reopen)
        checkMode("Off")
        change(to: "All")
        change(to: "One")
        minimizeTrack(tail)
        try await holdNext(from: selectedTail, track: tail, after: 1)
        _ = try await state("release")
        let repeatedTail = try await playing(tail, count: 2)
        tap(reopen)
        checkMode("One")
        verifyOrdinal(previous: tail, upcoming: [])

        change(to: "Off")
        change(to: "All")
        minimizeTrack(tail)
        try await holdNext(from: repeatedTail, track: tail, after: 2)
        _ = try await state("release")
        let wrappedHead = try await playing(head, count: 3)
        expectUI("Wrapping updates the compact title to the exact first occurrence.") { reopen.label == head.title }
        tap(reopen)
        checkMode("All")
        verifyOrdinal(previous: nil, upcoming: [tail, tail])

        change(to: "One")
        change(to: "Off")
        minimizeTrack(head)
        tap(next)
        let firstDuplicate = try await playing(tail, count: 4)
        expectUI("Ordinary Next updates the compact title to the adjacent duplicate.") { reopen.label == tail.title }
        tap(reopen)
        checkMode("Off")
        verifyOrdinal(previous: head, upcoming: [tail])

        change(to: "All")
        change(to: "One")
        minimizeTrack(tail)
        try await holdNext(from: firstDuplicate, track: tail, after: 4)
        _ = try await state("release-denied")
        let refusedAlert = app.alerts["Jellyfin couldn’t confirm that the current title stopped."]
        XCTAssertTrue(refusedAlert.waitForExistence(timeout: 8), app.debugDescription)
        tap(refusedAlert.buttons["OK"].firstMatch)
        expectUI("A refused Repeat One action preserves running playback in the mini-player.") {
            next.isEnabled && stop.isEnabled && toggle.label == "Pause" && reopen.label == tail.title && !repeatButton.exists
        }
        let refused = try await state()
        XCTAssertEqual(refused.starts.count, 4)
        XCTAssertEqual(refused.stops.last?.status, 403)
        XCTAssertEqual(refused.stops.last?.session, firstDuplicate)
        tap(reopen)
        checkMode("One")
        verifyOrdinal(previous: head, upcoming: [tail])
        minimizeTrack(tail)
        tap(stop)
        XCTAssertTrue(reopen.waitForNonExistence(timeout: 8), app.debugDescription)
        let final = try await wait("The explicit Stop retires the original occurrence after refusal.") {
            $0.stops.last?.session == firstDuplicate && $0.stops.last?.status == 204
        }
        let sessions = [selectedTail, repeatedTail, wrappedHead, firstDuplicate]
        XCTAssertEqual(Set(sessions).count, 4)
        XCTAssertEqual(final.starts.compactMap(\.session), sessions)
        XCTAssertEqual(final.stops.compactMap(\.session), sessions + [firstDuplicate])
        XCTAssertEqual(final.stops.map(\.status), [204, 204, 204, 403, 204])
        XCTAssertEqual(final.stops.compactMap(\.item), [tail.id, tail.id, head.id, tail.id, tail.id])
        XCTAssertEqual(final.stops[0].ticks, 430_000_000)
        XCTAssertLessThan(try XCTUnwrap(final.stops[1].ticks), 430_000_000)
        XCTAssertEqual(final.stopAttempts.map(\.phase), ["hold", "hold", "allow", "hold", "allow"])
        XCTAssertTrue((final.starts + final.stops).allSatisfy { $0.authorized && $0.method == "DirectPlay" && $0.item == $0.source })
        XCTAssertTrue(final.unexpectedWrites.isEmpty)
    }


    func testStockIPhoneRepeatsExactPrivateMusicPlaylistOccurrences() async throws {
        struct Receipt: Decodable {
            struct Track: Decodable, Equatable {
                let id: String
                let title: String
                let entry: String
            }
            struct Event: Decodable {
                let path: String
                let status: Int
                let authorized: Bool
                let item: String?
                let source: String?
                let session: String?
                let ticks: Int64?
                let method: String?
            }
            struct StopAttempt: Decodable {
                let phase: String
                let item: String
                let session: String
                let authorized: Bool
            }
            let viewer: String
            let playlist: String
            let playlistTitle: String
            let playlistLibrary: String
            let original: [Track]
            let events: [Event]
            let stopAttempts: [StopAttempt]
            let unexpectedWrites: [String]
            var starts: [Event] { events.filter { $0.path == "/Sessions/Playing" } }
            var stops: [Event] { events.filter { $0.path == "/Sessions/Playing/Stopped" } }
        }
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_PLAYLIST_ORDINAL_URL"], let url = URL(string: address),
              url.host() == "127.0.0.1", let password = environment["MOONFIN_PLAYLIST_ORDINAL_PASSWORD"],
              let key = environment["MOONFIN_PLAYLIST_ORDINAL_KEY"] else {
            throw XCTSkip("Run the disposable iPhone Jellyfin private Music Playlist Repeat fixture.")
        }
        continueAfterFailure = false
        func state(_ action: String = "state") async throws -> Receipt {
            var request = URLRequest(url: url.appending(path: "fixture/" + action))
            request.httpMethod = action == "state" ? "GET" : "POST"
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }
        func wait(_ reason: String, seconds: Int = 20, _ matches: (Receipt) -> Bool) async throws -> Receipt {
            let deadline = ContinuousClock.now + .seconds(seconds)
            var receipt = try await state()
            while !matches(receipt), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(150))
                receipt = try await state()
            }
            XCTAssertTrue(matches(receipt), reason)
            return receipt
        }
        let fixture = try await state()
        XCTAssertEqual(fixture.original.count, 3)
        let head = fixture.original[0]
        let tail = fixture.original[2]
        XCTAssertEqual(fixture.original[1], tail)
        XCTAssertNotEqual(head, tail)

        let app = XCUIApplication()
        XCUIDevice.shared.orientation = .portrait
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime", "-resumePlayback", "NO"]
        app.launch()
        defer { app.terminate() }
        func tap(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertTrue(element.waitForExistence(timeout: 8), app.debugDescription, file: file, line: line)
            let frame = element.frame
            XCTAssertTrue(frame.intersects(app.frame) && !frame.isEmpty, app.debugDescription, file: file, line: line)
            app.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: frame.midX - app.frame.minX, dy: frame.midY - app.frame.minY)).tap()
        }
        for (field, value) in [(app.textFields["login.address"], address), (app.textFields["login.username"], fixture.viewer),
                               (app.secureTextFields["login.password"], password)] {
            for _ in 0..<7 where !field.isHittable { app.swipeUp() }
            tap(field)
            field.typeText(value)
        }
        let signIn = app.buttons["login.signIn"].firstMatch
        for _ in 0..<4 where !signIn.isHittable { app.swipeUp() }
        tap(signIn)
        let home = app.navigationBars["Home"].firstMatch
        XCTAssertTrue(home.waitForExistence(timeout: 15), app.debugDescription)
        let credentials = app.sheets["Save Password?"]
        let postpone = credentials.buttons["Not Now"].firstMatch
        if postpone.waitForExistence(timeout: 3) {
            postpone.tap()
            if !credentials.waitForNonExistence(timeout: 2), postpone.exists { tap(postpone) }
            XCTAssertTrue(credentials.waitForNonExistence(timeout: 5), app.debugDescription)
        }
        tap(app.tabBars.buttons["Libraries"].firstMatch)
        tap(app.buttons["catalog.library." + fixture.playlistLibrary].firstMatch)
        let playlist = app.buttons["catalog.item." + fixture.playlist].firstMatch
        tap(playlist.staticTexts[fixture.playlistTitle].firstMatch)

        let tailRow = app.buttons["detail.playlist.track.2"].firstMatch
        let close = app.buttons["playback-close"].firstMatch
        let repeatButton = app.buttons["playback.music.repeat"].firstMatch
        let queue = app.buttons["playback.queue"].firstMatch
        let queueBar = app.navigationBars["Playback Queue"].firstMatch
        let minimize = app.buttons["playback.album.minimize"].firstMatch
        let reopen = app.buttons["playback.album.accessory.open"].firstMatch
        let playAgain = app.buttons["Play Again"].firstMatch
        func startTail() {
            for _ in 0..<5 where !tailRow.isHittable { app.swipeUp() }
            XCTAssertTrue(tailRow.isHittable, app.debugDescription)
            tailRow.press(forDuration: 0.8)
            tap(app.buttons["detail.playlist.track.play"].firstMatch)
        }
        func mode(_ value: String, file: StaticString = #filePath, line: UInt = #line) {
            for _ in 0..<3 where !repeatButton.isHittable { app.swipeUp() }
            XCTAssertTrue(repeatButton.waitForExistence(timeout: 8), app.debugDescription, file: file, line: line)
            XCTAssertEqual(repeatButton.value as? String, value, app.debugDescription, file: file, line: line)
        }
        func change(to value: String) {
            tap(repeatButton)
            mode(value)
        }
        func verifyOrdinal(tailSelected: Bool) {
            tap(queue)
            XCTAssertTrue(queueBar.waitForExistence(timeout: 8), app.debugDescription)
            let rows = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "playback.queue.item."))
            let previous = app.buttons["Previous: " + tail.title].firstMatch
            if tailSelected {
                XCTAssertTrue(previous.exists, app.debugDescription)
                XCTAssertTrue(rows.allElementsBoundByIndex.isEmpty, app.debugDescription)
            } else {
                XCTAssertFalse(previous.exists, app.debugDescription)
                XCTAssertEqual(rows.allElementsBoundByIndex.map(\.identifier), Array(repeating: "playback.queue.item." + tail.id, count: 2))
            }
            tap(app.buttons["Done"].firstMatch)
            XCTAssertTrue(queueBar.waitForNonExistence(timeout: 8), app.debugDescription)
        }
        func playing(_ track: Receipt.Track, count: Int) async throws -> String {
            let receipt = try await wait("The expected exact occurrence starts.", seconds: 55) { $0.starts.count >= count }
            XCTAssertEqual(receipt.starts.count, count)
            let start = try XCTUnwrap(receipt.starts.last)
            XCTAssertEqual(start.item, track.id)
            XCTAssertEqual(start.source, track.id)
            XCTAssertEqual(start.method, "DirectPlay")
            XCTAssertEqual(start.ticks, 0)
            XCTAssertTrue(start.authorized)
            return try XCTUnwrap(start.session)
        }
        func seekNearEnd() {
            let timeline = app.sliders["playback.audio.transport.position"].firstMatch
            for _ in 0..<4 where !timeline.isHittable { app.swipeDown() }
            XCTAssertTrue(timeline.waitForExistence(timeout: 8) && timeline.isHittable, app.debugDescription)
            timeline.adjust(toNormalizedSliderPosition: 0.78)
        }
        func waitForHeld(_ session: String, after count: Int) async throws {
            let held = try await wait("The original occurrence must reach its held natural Stop.", seconds: 55) {
                $0.stopAttempts.contains { $0.phase == "hold" && $0.session == session }
            }
            XCTAssertEqual(held.starts.count, count)
            XCTAssertFalse(held.stops.contains { $0.session == session })
            let attempt = try XCTUnwrap(held.stopAttempts.first { $0.session == session })
            XCTAssertEqual(attempt.item, tail.id)
            XCTAssertTrue(attempt.authorized)
            XCTAssertFalse(playAgain.exists, app.debugDescription)
        }

        startTail()
        let selected = try await playing(tail, count: 1)
        verifyOrdinal(tailSelected: true)
        mode("Off")
        change(to: "All")
        change(to: "One")
        _ = try await state("hold")
        seekNearEnd()
        try await waitForHeld(selected, after: 1)
        _ = try await state("release")
        let repeated = try await playing(tail, count: 2)
        verifyOrdinal(tailSelected: true)
        mode("One")
        XCTAssertNotEqual(selected, repeated)
        change(to: "Off")
        change(to: "All")
        seekNearEnd()
        tap(minimize)
        XCTAssertTrue(reopen.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(close.exists || repeatButton.exists, app.debugDescription)
        let wrapped = try await playing(head, count: 3)
        XCTAssertEqual(reopen.label, head.title, app.debugDescription)
        tap(reopen)
        mode("All")
        verifyOrdinal(tailSelected: false)
        let reopened = try await state()
        XCTAssertEqual(reopened.starts.last?.session, wrapped)
        XCTAssertEqual(reopened.stops.compactMap(\.session), [selected, repeated])
        tap(close)
        XCTAssertTrue(tailRow.waitForExistence(timeout: 8), app.debugDescription)
        _ = try await wait("Explicit Close retires only the active wrapped track.") {
            $0.stops.contains { $0.session == wrapped && $0.status == 204 }
        }

        startTail()
        let ordinary = try await playing(tail, count: 4)
        mode("Off")
        seekNearEnd()
        let stopped = try await wait("Repeat Off stops the final selected occurrence.", seconds: 55) {
            $0.stops.contains { $0.session == ordinary && $0.status == 204 }
        }
        XCTAssertTrue(playAgain.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(stopped.starts.count, 4)
        tap(close)
        XCTAssertTrue(tailRow.waitForExistence(timeout: 8), app.debugDescription)

        startTail()
        let refused = try await playing(tail, count: 5)
        mode("Off")
        change(to: "All")
        change(to: "One")
        _ = try await state("hold")
        seekNearEnd()
        try await waitForHeld(refused, after: 5)
        _ = try await state("release-denied")
        let rejected = app.alerts["Playback Unavailable"].firstMatch
        XCTAssertTrue(rejected.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(rejected.staticTexts["Jellyfin couldn’t confirm that the current title stopped."].exists)
        tap(rejected.buttons["Close Player"].firstMatch)
        XCTAssertTrue(tailRow.waitForExistence(timeout: 8), app.debugDescription)

        let final = try await state()
        let sessions = [selected, repeated, wrapped, ordinary, refused]
        XCTAssertEqual(Set(sessions).count, 5)
        XCTAssertEqual(final.starts.compactMap(\.session), sessions)
        XCTAssertEqual(final.stops.compactMap(\.session), sessions)
        XCTAssertEqual(final.stops.map(\.status), [204, 204, 204, 204, 403])
        XCTAssertEqual(final.stops.compactMap(\.item), [tail.id, tail.id, head.id, tail.id, tail.id])
        let paired = final.events.filter { $0.path == "/Sessions/Playing" || $0.path == "/Sessions/Playing/Stopped" }
        XCTAssertEqual(paired.compactMap(\.session), sessions.flatMap { [$0, $0] })
        XCTAssertTrue(paired.allSatisfy { $0.authorized && $0.method == "DirectPlay" && $0.item == $0.source })
        XCTAssertTrue(final.unexpectedWrites.isEmpty)
    }

    func testStockIPhoneMusicSleepTimerHoldsOnlyTheExactFinishedTrack() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["MOONFIN_ALBUM_SLEEP_TIMER"] == "YES",
              let address = environment["MOONFIN_ALBUM_CONTROLS_URL"], let url = URL(string: address), url.host == "127.0.0.1",
              let password = environment["MOONFIN_ALBUM_CONTROLS_PASSWORD"],
              let key = environment["MOONFIN_ALBUM_CONTROLS_KEY"], !key.isEmpty else {
            throw XCTSkip("Run the disposable Jellyfin Music Sleep Timer fixture.")
        }
        continueAfterFailure = false
        executionTimeAllowance = 300

        struct Receipt: Decodable {
            struct Track: Decodable { let id: String; let title: String }
            struct Event: Decodable {
                let path: String
                let status: Int
                let authorized: Bool
                let item: String?
                let source: String?
                let session: String?
                let ticks: Int64?
                let method: String?
            }
            struct Stop: Decodable { let item: String?; let session: String?; let authorized: Bool; let phase: String }
            let viewer: String
            let album: String
            let tracks: [Track]
            let events: [Event]
            let stopAttempts: [Stop]
            let unexpectedWrites: [String]
            var starts: [Event] { events.filter { $0.path == "/Sessions/Playing" && $0.status == 204 } }
            var stops: [Event] { events.filter { $0.path == "/Sessions/Playing/Stopped" } }
        }

        func stock(_ action: String = "state") async throws -> Receipt {
            var request = URLRequest(url: url.appending(path: "fixture/" + action))
            request.httpMethod = action == "state" ? "GET" : "POST"
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }

        func waitForStock(_ message: String, seconds: Int = 16, _ ready: (Receipt) -> Bool) async throws -> Receipt {
            let deadline = ContinuousClock.now + .seconds(seconds)
            var latest = try await stock()
            while !ready(latest) && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(150))
                latest = try await stock()
            }
            XCTAssertTrue(ready(latest), message)
            return latest
        }

        let initial = try await stock()
        let tracks = initial.tracks
        XCTAssertEqual(tracks.count, 3)
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime", "-resumePlayback", "NO"]
        app.launch()
        defer { app.terminate() }
        for (field, value) in [(app.textFields["login.address"], address), (app.textFields["login.username"], initial.viewer),
                               (app.secureTextFields["login.password"], password)] {
            XCTAssertTrue(field.waitForExistence(timeout: 8), app.debugDescription)
            field.tap()
            field.typeText(value)
        }
        app.buttons["login.signIn"].tap()
        let passwordSheet = app.sheets["Save Password?"]
        let later = passwordSheet.buttons["Not Now"].firstMatch
        if later.waitForExistence(timeout: 3) {
            later.tap()
            if !passwordSheet.waitForNonExistence(timeout: 2), later.exists { tapAlbumControl(later, in: app) }
            XCTAssertTrue(passwordSheet.waitForNonExistence(timeout: 5))
        }
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 15), app.debugDescription)
        let album = app.buttons["catalog.item." + initial.album].firstMatch
        XCTAssertTrue(album.waitForExistence(timeout: 12), app.debugDescription)
        tapAlbumControl(album.staticTexts[album.label].firstMatch, in: app)
        tapAlbumControl(app.buttons["detail.play-container"].firstMatch, in: app)
        let first = try await waitForStock("The exact original album track begins Direct Play.") {
            $0.starts.contains { $0.item == tracks[0].id && $0.method == "DirectPlay" && $0.authorized }
        }
        let original = try XCTUnwrap(first.starts.first?.session)
        let timer = app.buttons["playback.music.sleepTimer"].firstMatch
        let repeatControl = app.buttons["playback.music.repeat"].firstMatch
        let speed = app.buttons["playback.music.speed"].firstMatch
        let close = app.buttons["playback-close"].firstMatch

        func checkTimer(_ title: String) {
            XCTAssertTrue(timer.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertEqual(timer.value as? String, title)
        }
        func chooseTimer(_ title: String) {
            tapAlbumControl(timer, in: app)
            tapAlbumControl(app.buttons[title].firstMatch, in: app)
            checkTimer(title)
        }

        checkTimer("Off")
        tapAlbumControl(timer, in: app)
        for title in ["Off", "15 min", "30 min", "60 min", "End of track"] {
            XCTAssertTrue(app.buttons[title].firstMatch.waitForExistence(timeout: 5), title)
        }
        let presets = XCTAttachment(screenshot: app.screenshot())
        presets.name = "Native Jellyfin album sleep timer choices"
        presets.lifetime = .keepAlways
        add(presets)
        tapAlbumControl(app.buttons["15 min"].firstMatch, in: app)
        checkTimer("15 min")
        chooseTimer("Off")
        tapAlbumControl(repeatControl, in: app)
        XCTAssertEqual(repeatControl.value as? String, "All")
        chooseTimer("End of track")
        tapAlbumControl(speed, in: app)
        tapAlbumControl(app.buttons["2×"].firstMatch, in: app)
        XCTAssertEqual(speed.value as? String, "2×")
        _ = try await stock("hold")
        let held = try await waitForStock("At the exact source end, no successor may start while the original Stop is held.", seconds: 40) {
            $0.stopAttempts.contains { $0.session == original && $0.item == tracks[0].id && $0.authorized && $0.phase == "hold" }
        }
        XCTAssertEqual(held.starts.compactMap(\.item), [tracks[0].id])
        XCTAssertFalse(held.stops.contains { $0.session == original })
        _ = try await stock("release")
        let stopped = try await waitForStock("Stock accepts the original Stop at the real source ending.") {
            $0.stops.contains { $0.session == original && $0.status == 204 }
        }
        let exactStop = try XCTUnwrap(stopped.stops.first { $0.session == original })
        XCTAssertEqual(exactStop.source, tracks[0].id)
        XCTAssertEqual(Double(exactStop.ticks ?? 0) / 10_000_000, 55, accuracy: 0.12)
        XCTAssertTrue(app.buttons["Play Again"].waitForExistence(timeout: 8), app.debugDescription)
        let asleep = try await stock()
        XCTAssertEqual(asleep.starts.compactMap(\.item), [tracks[0].id])

        tapAlbumControl(app.buttons["playback.queue"].firstMatch, in: app)
        XCTAssertTrue(app.navigationBars["Playback Queue"].waitForExistence(timeout: 8), app.debugDescription)
        tapAlbumControl(app.buttons["playback.queue.item." + tracks[1].id].firstMatch, in: app)
        let second = try await waitForStock("Deliberate Queue selection opens the next exact album track.") {
            $0.starts.contains { $0.item == tracks[1].id && $0.status == 204 }
        }
        let secondSession = try XCTUnwrap(second.starts.last?.session)
        checkTimer("Off")
        let unmodifiedRepeat = try XCTUnwrap(repeatControl.value as? String)
        XCTAssertEqual(unmodifiedRepeat, "All")
        tapAlbumControl(repeatControl, in: app)
        XCTAssertEqual(repeatControl.value as? String, "One")
        tapAlbumControl(repeatControl, in: app)
        XCTAssertEqual(repeatControl.value as? String, "Off")

        chooseTimer("End of track")
        tapAlbumControl(app.buttons["playback.album.minimize"].firstMatch, in: app)
        let reopen = app.buttons["playback.album.accessory.open"].firstMatch
        XCTAssertTrue(reopen.waitForExistence(timeout: 8))
        XCTAssertEqual(reopen.label, tracks[1].title)
        tapAlbumControl(reopen, in: app)
        checkTimer("Off")
        chooseTimer("End of track")
        chooseTimer("Off")
        let third = try await waitForStock("Off leaves ordinary natural progression intact.", seconds: 42) {
            $0.starts.contains { $0.item == tracks[2].id && $0.status == 204 }
        }
        let finalSession = try XCTUnwrap(third.starts.last?.session)
        checkTimer("Off")
        tapAlbumControl(close, in: app)
        let finished = try await waitForStock("Native Close stops the final exact album track once.") {
            $0.stops.contains { $0.session == finalSession && $0.status == 204 }
        }
        XCTAssertEqual(finished.starts.compactMap(\.item), tracks.map(\.id))
        XCTAssertEqual(finished.stops.compactMap(\.session), [original, secondSession, finalSession])
        XCTAssertEqual(finished.stopAttempts.count, 3)
        XCTAssertTrue((finished.starts + finished.stops).allSatisfy { $0.status == 204 && $0.authorized && $0.method == "DirectPlay" })
        XCTAssertTrue(finished.unexpectedWrites.isEmpty)
    }

    func testStockIPhoneAlbumRadioUsesOwnedTracksAfterExactStop() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_STOCK_ALBUM_RADIO_URL"], let url = URL(string: address),
              url.host == "127.0.0.1", let password = environment["MOONFIN_STOCK_ALBUM_RADIO_PASSWORD"],
              let key = environment["MOONFIN_STOCK_ALBUM_RADIO_KEY"], !key.isEmpty else {
            throw XCTSkip("Run the disposable stock Jellyfin iPhone album radio fixture.")
        }
        continueAfterFailure = false
        executionTimeAllowance = 420

        struct Receipt: Decodable {
            struct Track: Decodable { let id: String; let title: String }
            struct Radio: Decodable { let id: String; let title: String; let frequency: Double }
            struct Event: Decodable {
                let item: String?
                let session: String?
                let status: Int
                let path: String
                let authorized: Bool
                let method: String?
                let ticks: Int64?
            }
            struct Stop: Decodable { let item: String?; let session: String?; let phase: String; let authorized: Bool }
            struct Mix: Decodable {
                let item: String
                let user: String?
                let items: [String]
                let authorized: Bool
                let held: Bool
                let returned: Bool
            }
            struct Read: Decodable { let item: String; let status: Int; let authorized: Bool }
            struct Stream: Decodable { let item: String; let status: Int; let bytes: Int; let authorized: Bool; let `static`: String? }
            struct Negotiation: Decodable { let item: String; let source: String?; let status: Int; let authorized: Bool }
            let viewer: String
            let viewerID: String
            let album: String
            let tracks: [Track]
            let radio: Radio
            let restricted: String
            let events: [Event]
            let stopAttempts: [Stop]
            let mixes: [Mix]
            let reads: [Read]
            let streams: [Stream]
            let negotiations: [Negotiation]
            let unexpectedWrites: [String]

            var starts: [Event] { events.filter { $0.path == "/Sessions/Playing" && $0.status == 204 } }
            var stops: [Event] { events.filter { $0.path == "/Sessions/Playing/Stopped" } }
        }

        func state(_ action: String = "state") async throws -> Receipt {
            var request = URLRequest(url: url.appending(path: "fixture/" + action))
            request.httpMethod = action == "state" ? "GET" : "POST"
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }

        func waitForStock(_ message: String, seconds: Int = 18, _ ready: (Receipt) -> Bool) async throws -> Receipt {
            let deadline = ContinuousClock.now + .seconds(seconds)
            var result = try await state()
            while !ready(result), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(140))
                result = try await state()
            }
            XCTAssertTrue(ready(result), message)
            return result
        }

        let initial = try await state()
        let tracks = initial.tracks
        let radio = initial.radio
        XCTAssertEqual(tracks.count, 4)
        XCTAssertEqual(radio.frequency, 733, accuracy: 2)
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime", "-resumePlayback", "NO"]
        app.launch()
        defer { app.terminate() }
        for (field, value) in [(app.textFields["login.address"], address), (app.textFields["login.username"], initial.viewer),
                               (app.secureTextFields["login.password"], password)] {
            XCTAssertTrue(field.waitForExistence(timeout: 8), app.debugDescription)
            field.tap()
            field.typeText(value)
        }
        app.buttons["login.signIn"].tap()
        let passwordSheet = app.sheets["Save Password?"]
        let later = passwordSheet.buttons["Not Now"].firstMatch
        if later.waitForExistence(timeout: 3) {
            later.tap()
            if !passwordSheet.waitForNonExistence(timeout: 2), later.exists { tapAlbumControl(later, in: app) }
            XCTAssertTrue(passwordSheet.waitForNonExistence(timeout: 5))
        }
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 15), app.debugDescription)
        let album = app.buttons["catalog.item." + initial.album].firstMatch
        XCTAssertTrue(album.waitForExistence(timeout: 12), app.debugDescription)
        tapAlbumControl(album.staticTexts[album.label].firstMatch, in: app)
        let startAlbum = app.buttons["detail.play-container"].firstMatch
        let next = app.buttons["playback.music.next"].firstMatch
        let repeatButton = app.buttons["playback.music.repeat"].firstMatch
        let minimize = app.buttons["playback.album.minimize"].firstMatch
        let reopen = app.buttons["playback.album.accessory.open"].firstMatch
        let queueButton = app.buttons["playback.queue"].firstMatch
        let radioRow = app.buttons["playback.queue.item." + radio.id].firstMatch
        let restrictedRow = app.buttons["playback.queue.item." + initial.restricted].firstMatch
        let close = app.buttons["playback-close"].firstMatch

        func assertRepeat(_ label: String) {
            XCTAssertTrue(repeatButton.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertEqual(repeatButton.value as? String, label)
        }
        func openQueue() {
            tapAlbumControl(queueButton, in: app)
            XCTAssertTrue(app.navigationBars["Playback Queue"].waitForExistence(timeout: 8))
        }
        func closeQueue() {
            tapAlbumControl(app.navigationBars["Playback Queue"].buttons["Done"], in: app)
        }
        func starts(_ count: Int, _ item: String) async throws -> Receipt {
            let result = try await waitForStock("The exact requested album occurrence must start.", seconds: 28) {
                $0.starts.count >= count
            }
            XCTAssertEqual(result.starts.count, count)
            XCTAssertEqual(result.starts.last?.item, item)
            XCTAssertTrue(result.starts.last?.authorized == true)
            return result
        }

        tapAlbumControl(startAlbum, in: app)
        let original = try await starts(1, tracks[0].id)
        XCTAssertTrue(original.mixes.isEmpty)
        assertRepeat("Off")
        tapAlbumControl(repeatButton, in: app)
        assertRepeat("All")
        tapAlbumControl(next, in: app)
        let second = try await starts(2, tracks[1].id)
        XCTAssertTrue(second.mixes.isEmpty)
        tapAlbumControl(repeatButton, in: app)
        assertRepeat("One")
        _ = try await state("hold-mix")
        tapAlbumControl(repeatButton, in: app)
        assertRepeat("Off")
        let heldMix = try await waitForStock("Repeat Off may query the exact current authorized track.") {
            $0.mixes.contains { $0.item == tracks[1].id && $0.held && !$0.returned }
        }
        XCTAssertEqual(heldMix.starts.compactMap(\.item), Array(tracks.prefix(2)).map(\.id))
        tapAlbumControl(minimize, in: app)
        XCTAssertTrue(reopen.waitForExistence(timeout: 8), app.debugDescription)
        _ = try await state("release-mix")
        let stale = try await waitForStock("The old full-screen recommendation can return after minimizing.") {
            $0.mixes.contains { $0.held && $0.returned }
        }
        XCTAssertFalse(stale.reads.contains { $0.item == radio.id })
        XCTAssertFalse(stale.starts.contains { $0.item == radio.id })
        tapAlbumControl(reopen, in: app)
        assertRepeat("Off")
        _ = try await waitForStock("The mounted same album verifies the exact newly recommended song.") {
            $0.reads.contains { $0.item == radio.id && $0.authorized && $0.status == 200 }
        }
        openQueue()
        XCTAssertTrue(radioRow.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(app.buttons.matching(identifier: "playback.queue.item." + radio.id).count, 1)
        XCTAssertFalse(restrictedRow.exists)
        XCTAssertNotEqual(radioRow.label, tracks[2].title)
        closeQueue()

        tapAlbumControl(next, in: app)
        _ = try await starts(3, tracks[2].id)
        let fourth = try await starts(4, tracks[3].id)
        let predecessor = try XCTUnwrap(fourth.starts.last?.session)
        _ = try await state("hold")
        let heldStop = try await waitForStock("Natural album completion must report the exact last original Stop.", seconds: 28) {
            $0.stopAttempts.contains { $0.session == predecessor && $0.phase == "hold" && $0.authorized }
        }
        XCTAssertEqual(heldStop.starts.compactMap(\.item), tracks.map(\.id))
        XCTAssertFalse(heldStop.streams.contains { $0.item == radio.id })
        XCTAssertFalse(heldStop.negotiations.contains { $0.item == radio.id })
        XCTAssertFalse(heldStop.stops.contains { $0.session == predecessor })
        _ = try await state("release")
        let recommended = try await starts(5, radio.id)
        let radioSession = try XCTUnwrap(recommended.starts.last?.session)
        let audible = try await waitForStock("The actual recommended Direct Play stream must deliver stock bytes and advance.") { receipt in
            receipt.streams.contains { $0.item == radio.id && $0.authorized && $0.bytes > 1_024
                && $0.static?.lowercased() == "true" }
                && receipt.events.contains { $0.session == radioSession && $0.path.hasSuffix("/Progress")
                    && $0.status == 204 && ($0.ticks ?? 0) > 10_000_000 }
        }
        XCTAssertEqual(audible.starts.last?.method, "DirectPlay")
        let exactNegotiation = try XCTUnwrap(audible.negotiations.first { $0.item == radio.id })
        XCTAssertEqual(exactNegotiation.status, 200)
        XCTAssertTrue(exactNegotiation.authorized)
        XCTAssertEqual(exactNegotiation.source, radio.id)
        let predecessorStop = try XCTUnwrap(audible.events.firstIndex { $0.session == predecessor && $0.path.hasSuffix("/Stopped") })
        let radioStart = try XCTUnwrap(audible.events.firstIndex { $0.session == radioSession && $0.path == "/Sessions/Playing" })
        XCTAssertLessThan(predecessorStop, radioStart)
        XCTAssertEqual(audible.events[predecessorStop].status, 204)
        tapAlbumControl(close, in: app)
        let closed = try await waitForStock("Close stops the exact adopted radio session once.") {
            $0.stops.contains { $0.session == radioSession && $0.status == 204 }
        }

        tapAlbumControl(startAlbum, in: app)
        _ = try await starts(6, tracks[0].id)
        tapAlbumControl(next, in: app)
        _ = try await starts(7, tracks[1].id)
        _ = try await waitForStock("The newly mounted second album track loads a new recommendation without another gesture.") {
            $0.mixes.dropFirst(closed.mixes.count).contains {
                $0.item == tracks[1].id && $0.authorized && $0.returned && $0.items.contains(radio.id)
            }
        }
        openQueue()
        XCTAssertTrue(radioRow.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(restrictedRow.exists)
        closeQueue()
        tapAlbumControl(next, in: app)
        _ = try await starts(8, tracks[2].id)
        let secondLast = try await starts(9, tracks[3].id)
        let refused = try XCTUnwrap(secondLast.starts.last?.session)
        _ = try await state("deny")
        _ = try await waitForStock("The exact second last-track Stop must be refused.", seconds: 28) {
            $0.stops.contains { $0.session == refused && $0.status == 403 && $0.authorized }
        }
        let unavailable = app.alerts["Playback Unavailable"]
        XCTAssertTrue(unavailable.waitForExistence(timeout: 8), app.debugDescription)
        let final = try await state()
        XCTAssertEqual(final.starts.compactMap(\.item), tracks.map(\.id) + [radio.id] + tracks.map(\.id))
        XCTAssertEqual(final.starts.filter { $0.item == radio.id }.count, 1)
        XCTAssertEqual(final.negotiations.filter { $0.item == radio.id }.count, 1)
        XCTAssertEqual(final.stops.filter { $0.session == radioSession && $0.status == 204 }.count, 1)
        XCTAssertEqual(final.stops.filter { $0.session == refused }.count, 1)
        XCTAssertTrue(final.mixes.allSatisfy { $0.user == initial.viewerID && $0.authorized && !$0.items.contains(initial.restricted) })
        XCTAssertTrue(final.events.allSatisfy(\.authorized))
        XCTAssertFalse(final.reads.contains { $0.item == initial.restricted })
        XCTAssertTrue(final.unexpectedWrites.isEmpty)
        _ = try await state("allow")
        tapAlbumControl(unavailable.buttons["Close Player"], in: app)
        XCTAssertTrue(close.waitForNonExistence(timeout: 8), app.debugDescription)
        let dismissed = try await state()
        XCTAssertEqual(dismissed.stops.filter { $0.session == refused }.count, 1)
    }

    private func tapAlbumControl(_ element: XCUIElement, in app: XCUIApplication,
                                 file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(element.waitForExistence(timeout: 12), app.debugDescription, file: file, line: line)
        let frame = element.frame
        XCTAssertTrue(frame.intersects(app.frame) && !frame.isEmpty, app.debugDescription, file: file, line: line)
        let center = CGVector(dx: frame.midX - app.frame.minX, dy: frame.midY - app.frame.minY)
        app.coordinate(withNormalizedOffset: .zero).withOffset(center).tap()
    }

    func testStockIPhoneRepeatsTheExactOrdinaryAlbumOccurrences() async throws {
        struct Receipt: Decodable {
            struct Track: Decodable {
                let id: String
                let title: String
            }

            struct Event: Decodable {
                let path: String
                let status: Int
                let authorized: Bool
                let item: String?
                let session: String?
                let ticks: Int64?
                let paused: Bool?
                let muted: Bool?
                let volume: Int?
                let method: String?
            }

            struct StopAttempt: Decodable {
                let phase: String
                let item: String
                let session: String
                let authorized: Bool
            }

            let viewer: String
            let album: String
            let tracks: [Track]
            let events: [Event]
            let stopAttempts: [StopAttempt]
            let unexpectedWrites: [String]

            var starts: [Event] { events.filter { $0.path == "/Sessions/Playing" } }
            var stops: [Event] { events.filter { $0.path == "/Sessions/Playing/Stopped" } }
            var acceptedStops: [Event] { stops.filter { $0.status == 204 } }

        }

        let env = ProcessInfo.processInfo.environment
        guard let address = env["MOONFIN_ALBUM_CONTROLS_URL"], let url = URL(string: address), url.host() == "127.0.0.1",
              let password = env["MOONFIN_ALBUM_CONTROLS_PASSWORD"], let key = env["MOONFIN_ALBUM_CONTROLS_KEY"] else {
            throw XCTSkip("Run with the disposable stock Jellyfin album controls fixture in repeat mode.")
        }
        continueAfterFailure = false

        func state(_ action: String = "state") async throws -> Receipt {
            var request = URLRequest(url: url.appending(path: "fixture/" + action))
            request.httpMethod = action == "state" ? "GET" : "POST"
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }

        func observe(_ description: String, seconds: Int = 20, _ ready: (Receipt) -> Bool) async throws -> Receipt {
            let deadline = ContinuousClock.now + .seconds(seconds)
            var receipt = try await state()
            while !ready(receipt), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(150))
                receipt = try await state()
            }
            XCTAssertTrue(ready(receipt), description)
            return receipt
        }

        let initial = try await state()
        XCTAssertEqual(initial.tracks.count, 3)
        let tracks = initial.tracks
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime", "-resumePlayback", "NO"]
        app.launch()
        defer { app.terminate() }

        for (field, value) in [(app.textFields["login.address"], address), (app.textFields["login.username"], initial.viewer),
                               (app.secureTextFields["login.password"], password)] {
            XCTAssertTrue(field.waitForExistence(timeout: 8), app.debugDescription)
            field.tap()
            field.typeText(value)
        }
        app.buttons["login.signIn"].tap()
        let passwordSheet = app.sheets["Save Password?"]
        let postponePassword = passwordSheet.buttons["Not Now"].firstMatch
        if postponePassword.waitForExistence(timeout: 3) {
            postponePassword.tap()
            if !passwordSheet.waitForNonExistence(timeout: 2), postponePassword.exists {
                let frame = postponePassword.frame
                app.coordinate(withNormalizedOffset: .zero)
                    .withOffset(CGVector(dx: frame.midX - app.frame.minX, dy: frame.midY - app.frame.minY)).tap()
            }
            XCTAssertTrue(passwordSheet.waitForNonExistence(timeout: 5), app.debugDescription)
        }
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 15), app.debugDescription)

        func tapCenter(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertTrue(element.waitForExistence(timeout: 8), app.debugDescription, file: file, line: line)
            let frame = element.frame
            XCTAssertTrue(frame.intersects(app.frame) && !frame.isEmpty, app.debugDescription, file: file, line: line)
            let center = CGVector(dx: frame.midX - app.frame.minX, dy: frame.midY - app.frame.minY)
            app.coordinate(withNormalizedOffset: .zero).withOffset(center).tap()
        }

        let album = app.buttons["catalog.item." + initial.album].firstMatch
        XCTAssertTrue(album.waitForExistence(timeout: 8), app.debugDescription)
        tapCenter(album.staticTexts[album.label].firstMatch)
        tapCenter(app.buttons["detail.play-container"].firstMatch)

        let repeatButton = app.buttons["playback.music.repeat"].firstMatch
        let next = app.buttons["playback.music.next"].firstMatch
        let title = app.staticTexts["playback.audio.title"].firstMatch
        let minimize = app.buttons["playback.album.minimize"].firstMatch
        let reopen = app.buttons["playback.album.accessory.open"].firstMatch
        let accessoryNext = app.buttons["playback.album.accessory.next"].firstMatch
        let close = app.buttons["playback-close"].firstMatch

        func waitForTrack(_ index: Int, starts: Int, seconds: Int = 20,
                          file: StaticString = #filePath, line: UInt = #line) async throws -> String {
            let receipt = try await observe("The next exact playback belongs to album track \(index + 1).", seconds: seconds) {
                $0.starts.count >= starts
            }
            XCTAssertEqual(receipt.starts.count, starts, file: file, line: line)
            XCTAssertEqual(receipt.starts.last?.item, tracks[index].id, file: file, line: line)
            return try XCTUnwrap(receipt.starts.last?.session, file: file, line: line)
        }

        func assertMode(_ mode: String, file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertTrue(repeatButton.waitForExistence(timeout: 8), app.debugDescription, file: file, line: line)
            XCTAssertEqual(repeatButton.value as? String, mode, app.debugDescription, file: file, line: line)
        }

        func minimizeAlbum(at index: Int, file: StaticString = #filePath, line: UInt = #line) {
            tapCenter(minimize, file: file, line: line)
            XCTAssertTrue(reopen.waitForExistence(timeout: 8), app.debugDescription, file: file, line: line)
            XCTAssertEqual(reopen.label, tracks[index].title, file: file, line: line)
            XCTAssertFalse(repeatButton.exists || next.exists, app.debugDescription, file: file, line: line)
        }

        func reopenAlbum(at index: Int, mode: String, file: StaticString = #filePath, line: UInt = #line) {
            tapCenter(reopen, file: file, line: line)
            assertMode(mode, file: file, line: line)
            XCTAssertEqual(title.label, tracks[index].title, file: file, line: line)
        }

        let original = try await waitForTrack(0, starts: 1)
        assertMode("Off")
        tapCenter(repeatButton)
        assertMode("All")
        let onlyModeChanged = try await state()
        XCTAssertEqual(onlyModeChanged.starts.compactMap(\.session), [original])
        XCTAssertTrue(onlyModeChanged.stops.isEmpty)
        tapCenter(next)
        _ = try await waitForTrack(1, starts: 2)
        minimizeAlbum(at: 1)
        let naturalWrap = try await waitForTrack(0, starts: 4, seconds: 48)
        let wrapped = try await state()
        XCTAssertEqual(wrapped.starts.compactMap(\.item), [0, 1, 2, 0].map { tracks[$0].id })
        XCTAssertEqual(wrapped.acceptedStops.compactMap(\.item), tracks.map(\.id))
        reopenAlbum(at: 0, mode: "All")
        let afterBrowse = try await state()
        XCTAssertEqual(afterBrowse.starts.last?.session, naturalWrap)
        XCTAssertEqual(afterBrowse.acceptedStops.count, 3)

        tapCenter(next)
        _ = try await waitForTrack(1, starts: 5)
        tapCenter(next)
        let last = try await waitForTrack(2, starts: 6)
        minimizeAlbum(at: 2)
        XCTAssertTrue(accessoryNext.exists && accessoryNext.isEnabled, app.debugDescription)
        tapCenter(accessoryNext)
        _ = try await waitForTrack(0, starts: 7)
        let accessoryWrap = try await state()
        XCTAssertEqual(accessoryWrap.acceptedStops.last?.session, last)
        reopenAlbum(at: 0, mode: "All")

        tapCenter(repeatButton)
        assertMode("One")
        tapCenter(next)
        _ = try await waitForTrack(0, starts: 8)
        minimizeAlbum(at: 0)
        tapCenter(accessoryNext)
        let accessoryRepeat = try await waitForTrack(0, starts: 9)
        reopenAlbum(at: 0, mode: "One")

        _ = try await state("hold")
        let held = try await observe("The natural Repeat One waits for the exact accessory-started track to stop.", seconds: 55) {
            $0.stopAttempts.last?.phase == "hold"
        }
        XCTAssertEqual(held.starts.count, 9)
        XCTAssertEqual(held.acceptedStops.count, 8)
        XCTAssertEqual(held.stopAttempts.last?.session, accessoryRepeat)
        XCTAssertTrue(repeatButton.waitForNonExistence(timeout: 5), app.debugDescription)
        XCTAssertFalse(app.buttons["Play Again"].exists, app.debugDescription)
        let stillHeld = try await state()
        XCTAssertEqual(stillHeld.starts.compactMap(\.session), held.starts.compactMap(\.session))
        XCTAssertEqual(stillHeld.acceptedStops.compactMap(\.session), held.acceptedStops.compactMap(\.session))
        _ = try await state("release")
        let finalSession = try await waitForTrack(0, starts: 10)
        assertMode("One")
        tapCenter(repeatButton)
        assertMode("Off")
        let off = try await state()
        XCTAssertEqual(off.starts.last?.session, finalSession)
        XCTAssertEqual(off.starts.count, 10)
        XCTAssertEqual(off.acceptedStops.count, 9)
        tapCenter(close)
        XCTAssertTrue(close.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(reopen.exists, app.debugDescription)

        let closed = try await observe("Explicit Close accepts one Stop for the final existing playback.") {
            $0.acceptedStops.count >= 10
        }
        let sessions = closed.starts.compactMap(\.session)
        XCTAssertEqual(closed.starts.compactMap(\.item), [0, 1, 2, 0, 1, 2, 0, 0, 0, 0].map { tracks[$0].id })
        XCTAssertEqual(Set(sessions).count, 10)
        XCTAssertEqual(closed.acceptedStops.compactMap(\.session), sessions)
        XCTAssertEqual(closed.stops.count, 10)
        XCTAssertEqual(closed.stopAttempts.count, 10)
        XCTAssertTrue((closed.starts + closed.stops).allSatisfy { $0.authorized && $0.method == "DirectPlay" })
        let paired = closed.events.filter {
            $0.status == 204 && ($0.path == "/Sessions/Playing" || $0.path.hasSuffix("/Stopped"))
        }
        XCTAssertEqual(paired.count, 20)
        for (index, session) in sessions.enumerated() {
            XCTAssertEqual(paired[index * 2].path, "/Sessions/Playing")
            XCTAssertEqual(paired[index * 2 + 1].path, "/Sessions/Playing/Stopped")
            XCTAssertEqual(paired[index * 2].session, session)
            XCTAssertEqual(paired[index * 2 + 1].session, session)
        }
        XCTAssertTrue(closed.unexpectedWrites.isEmpty)
    }

    func testStockIPhoneManuallyStepsTheExactOrdinaryAlbumOccurrences() async throws {
        struct Receipt: Decodable {
            struct Track: Decodable {
                let id: String
                let title: String
            }

            struct Event: Decodable {
                let path: String
                let status: Int
                let authorized: Bool
                let item: String?
                let session: String?
                let ticks: Int64?
                let paused: Bool?
                let muted: Bool?
                let volume: Int?
                let method: String?
            }

            struct StopAttempt: Decodable {
                let phase: String
                let item: String
                let session: String
                let authorized: Bool
            }

            let viewer: String
            let album: String
            let tracks: [Track]
            let events: [Event]
            let stopAttempts: [StopAttempt]
            let unexpectedWrites: [String]

            var starts: [Event] { events.filter { $0.path == "/Sessions/Playing" } }
            var stops: [Event] { events.filter { $0.path == "/Sessions/Playing/Stopped" } }
            var acceptedStops: [Event] { stops.filter { $0.status == 204 } }

            func audibleProgress(_ session: String) -> [Event] {
                events.filter { $0.path == "/Sessions/Playing/Progress" && $0.session == session
                    && $0.status == 204 && $0.authorized && $0.paused == false && $0.muted == false && ($0.volume ?? 0) > 0
                }
            }
        }

        let env = ProcessInfo.processInfo.environment
        guard let address = env["MOONFIN_ALBUM_CONTROLS_URL"], let url = URL(string: address), url.host() == "127.0.0.1",
              let password = env["MOONFIN_ALBUM_CONTROLS_PASSWORD"], let key = env["MOONFIN_ALBUM_CONTROLS_KEY"] else {
            throw XCTSkip("Run with the disposable stock Jellyfin album controls fixture in manual mode.")
        }
        continueAfterFailure = false

        func state(_ action: String = "state") async throws -> Receipt {
            var request = URLRequest(url: url.appending(path: "fixture/" + action))
            request.httpMethod = action == "state" ? "GET" : "POST"
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }

        func observe(_ description: String, _ ready: (Receipt) -> Bool) async throws -> Receipt {
            let deadline = ContinuousClock.now + .seconds(20)
            var receipt = try await state()
            while !ready(receipt), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(150))
                receipt = try await state()
            }
            XCTAssertTrue(ready(receipt), description)
            return receipt
        }

        let initial = try await state()
        XCTAssertEqual(initial.tracks.count, 3)
        let tracks = initial.tracks
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime", "-resumePlayback", "NO"]
        app.launch()
        defer { app.terminate() }

        for (field, value) in [(app.textFields["login.address"], address), (app.textFields["login.username"], initial.viewer),
                               (app.secureTextFields["login.password"], password)] {
            XCTAssertTrue(field.waitForExistence(timeout: 8), app.debugDescription)
            field.tap()
            field.typeText(value)
        }
        app.buttons["login.signIn"].tap()
        let passwordSheet = app.sheets["Save Password?"]
        let postponePassword = passwordSheet.buttons["Not Now"].firstMatch
        if postponePassword.waitForExistence(timeout: 3) {
            postponePassword.tap()
            if !passwordSheet.waitForNonExistence(timeout: 2), postponePassword.exists {
                let frame = postponePassword.frame
                app.coordinate(withNormalizedOffset: .zero)
                    .withOffset(CGVector(dx: frame.midX - app.frame.minX, dy: frame.midY - app.frame.minY)).tap()
            }
            XCTAssertTrue(passwordSheet.waitForNonExistence(timeout: 5), app.debugDescription)
        }
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 15), app.debugDescription)

        func tapCenter(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertTrue(element.waitForExistence(timeout: 8), app.debugDescription, file: file, line: line)
            let frame = element.frame
            XCTAssertTrue(frame.intersects(app.frame) && !frame.isEmpty, app.debugDescription, file: file, line: line)
            let center = CGVector(dx: frame.midX - app.frame.minX, dy: frame.midY - app.frame.minY)
            app.coordinate(withNormalizedOffset: .zero).withOffset(center).tap()
        }

        let album = app.buttons["catalog.item." + initial.album].firstMatch
        XCTAssertTrue(album.waitForExistence(timeout: 8), app.debugDescription)
        tapCenter(album.staticTexts[album.label].firstMatch)
        tapCenter(app.buttons["detail.play-container"].firstMatch)

        let previous = app.buttons["playback.music.previous"].firstMatch
        let next = app.buttons["playback.music.next"].firstMatch
        let title = app.staticTexts["playback.audio.title"].firstMatch
        let minimize = app.buttons["playback.album.minimize"].firstMatch
        let reopen = app.buttons["playback.album.accessory.open"].firstMatch
        let close = app.buttons["playback-close"].firstMatch

        func waitForTrack(_ index: Int, starts: Int, file: StaticString = #filePath, line: UInt = #line) async throws -> String {
            let receipt = try await observe("The next exact playback belongs to album track \(index + 1).") {
                $0.starts.count >= starts
            }
            XCTAssertEqual(receipt.starts.count, starts, file: file, line: line)
            XCTAssertEqual(receipt.starts.last?.item, tracks[index].id, file: file, line: line)
            return try XCTUnwrap(receipt.starts.last?.session, file: file, line: line)
        }

        let original = try await waitForTrack(0, starts: 1)
        XCTAssertTrue(previous.waitForExistence(timeout: 8) && next.exists, app.debugDescription)
        XCTAssertTrue(app.buttons["playback.audio.transport.back"].exists && app.buttons["playback.audio.transport.forward"].exists)
        XCTAssertEqual(title.label, tracks[0].title)
        let established = try await observe("The authorized opening track is audible above four elapsed seconds.") {
            $0.audibleProgress(original).contains { ($0.ticks ?? 0) > 45_000_000 }
        }
        let progressCount = established.audibleProgress(original).count
        tapCenter(previous)
        let rewound = try await observe("Late Previous seeks to zero without replacing the opening playback.") {
            $0.audibleProgress(original).dropFirst(progressCount).contains { ($0.ticks ?? 10_000_000) < 10_000_000 }
        }
        XCTAssertEqual(rewound.starts.compactMap(\.session), [original])
        XCTAssertTrue(rewound.stops.isEmpty)

        _ = try await state("hold")
        tapCenter(next)
        let held = try await observe("One exact first-track Stop arrives while the new title is withheld.") {
            $0.stopAttempts.count == 1
        }
        let attempt = try XCTUnwrap(held.stopAttempts.first)
        XCTAssertEqual(attempt.phase, "hold")
        XCTAssertEqual(attempt.item, tracks[0].id)
        XCTAssertEqual(attempt.session, original)
        XCTAssertTrue(attempt.authorized)
        XCTAssertTrue(held.stops.isEmpty)
        XCTAssertFalse(next.isEnabled || previous.isEnabled, app.debugDescription)
        tapCenter(next)
        let duplicate = try await state()
        XCTAssertEqual(duplicate.stopAttempts.count, 1)
        XCTAssertEqual(duplicate.starts.compactMap(\.session), [original])

        _ = try await state("release-denied")
        let refusal = app.alerts["Playback Unavailable"].firstMatch
        XCTAssertTrue(refusal.waitForExistence(timeout: 8), app.debugDescription)
        tapCenter(refusal.buttons["OK"].firstMatch)
        XCTAssertTrue(refusal.waitForNonExistence(timeout: 8), app.debugDescription)
        let refused = try await observe("Refusal resumes audible progress for the exact original playback.") { snapshot in
            guard let stop = snapshot.stops.first, stop.status == 403 else { return false }
            return snapshot.audibleProgress(original).dropFirst(rewound.audibleProgress(original).count)
                .contains { ($0.ticks ?? 0) > (stop.ticks ?? 0) }
        }
        XCTAssertEqual(refused.stops.map(\.status), [403])
        XCTAssertEqual(refused.stops.compactMap(\.session), [original])
        XCTAssertEqual(refused.starts.compactMap(\.session), [original])
        XCTAssertEqual(title.label, tracks[0].title)
        XCTAssertTrue(next.isEnabled, app.debugDescription)
        tapCenter(next)

        let beta = try await waitForTrack(1, starts: 2)
        tapCenter(previous)
        let returned = try await waitForTrack(0, starts: 3)
        let early = try await state()
        XCTAssertLessThan(try XCTUnwrap(early.acceptedStops.first(where: { $0.session == beta })?.ticks), 40_000_000)

        tapCenter(minimize)
        XCTAssertTrue(reopen.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(reopen.label, tracks[0].title)
        XCTAssertFalse(previous.exists || next.exists, app.debugDescription)
        tapCenter(reopen)
        XCTAssertTrue(next.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(title.label, tracks[0].title)
        let retained = try await state()
        XCTAssertEqual(retained.starts.last?.session, returned)
        XCTAssertEqual(retained.starts.count, 3)
        XCTAssertEqual(retained.acceptedStops.count, 2)

        tapCenter(next)
        _ = try await waitForTrack(1, starts: 4)
        tapCenter(next)
        let last = try await waitForTrack(2, starts: 5)
        tapCenter(next)
        let finished = try await observe("Terminal Next finishes at album duration without replacing the last song.") {
            $0.acceptedStops.count >= 5
        }
        XCTAssertGreaterThan(try XCTUnwrap(finished.acceptedStops.last?.ticks), 1_400_000_000)
        XCTAssertEqual(finished.acceptedStops.last?.session, last)
        XCTAssertTrue(app.buttons["Play Again"].firstMatch.waitForExistence(timeout: 8), app.debugDescription)
        tapCenter(close)
        XCTAssertTrue(close.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(reopen.exists, app.debugDescription)

        let closed = try await state()
        let sessions = closed.starts.compactMap(\.session)
        XCTAssertEqual(closed.starts.compactMap(\.item), [0, 1, 0, 1, 2].map { tracks[$0].id })
        XCTAssertEqual(Set(sessions).count, 5)
        XCTAssertEqual(closed.acceptedStops.compactMap(\.session), sessions)
        XCTAssertEqual(closed.stopAttempts.count, 6)
        XCTAssertEqual(closed.stops.count, 6)
        XCTAssertTrue((closed.starts + closed.stops).allSatisfy { $0.authorized && $0.method == "DirectPlay" })
        let paired = closed.events.filter {
            $0.status == 204 && ($0.path == "/Sessions/Playing" || $0.path.hasSuffix("/Stopped"))
        }
        XCTAssertEqual(paired.count, 10)
        for (index, session) in sessions.enumerated() {
            XCTAssertEqual(paired[index * 2].path, "/Sessions/Playing")
            XCTAssertEqual(paired[index * 2 + 1].path, "/Sessions/Playing/Stopped")
            XCTAssertEqual(paired[index * 2].session, session)
            XCTAssertEqual(paired[index * 2 + 1].session, session)
        }
        XCTAssertTrue(closed.unexpectedWrites.isEmpty)
    }

    func testStockAlbumAccessoryShowsExactArtworkAndConfirmsNextAndStop() async throws {
        struct Receipt: Decodable {
            struct Track: Decodable {
                let id: String
                let title: String
            }

            struct Event: Decodable {
                let path: String
                let status: Int
                let authorized: Bool
                let item: String?
                let session: String?
                let paused: Bool?
            }

            struct StopAttempt: Decodable {
                let phase: String
                let item: String
                let session: String
                let authorized: Bool
            }

            struct Artwork: Decodable {
                let path: String
                let tag: String
                let authorized: Bool
                let status: Int
            }

            let viewer: String
            let album: String
            let tracks: [Track]
            let coverTag: String
            let artwork: [Artwork]
            let events: [Event]
            let stopAttempts: [StopAttempt]
            let unexpectedWrites: [String]

            var starts: [Event] { events.filter { $0.path == "/Sessions/Playing" } }
            var stops: [Event] { events.filter { $0.path == "/Sessions/Playing/Stopped" } }
        }

        let env = ProcessInfo.processInfo.environment
        guard let address = env["MOONFIN_ALBUM_CONTROLS_URL"], let url = URL(string: address), url.host() == "127.0.0.1",
              let password = env["MOONFIN_ALBUM_CONTROLS_PASSWORD"], let key = env["MOONFIN_ALBUM_CONTROLS_KEY"] else {
            throw XCTSkip("Run with the disposable stock Jellyfin album controls fixture.")
        }
        continueAfterFailure = false

        func state(_ action: String = "state") async throws -> Receipt {
            var request = URLRequest(url: url.appending(path: "fixture/" + action))
            request.httpMethod = action == "state" ? "GET" : "POST"
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }

        func observe(_ description: String, _ predicate: (Receipt) -> Bool) async throws -> Receipt {
            let deadline = ContinuousClock.now + .seconds(16)
            var receipt = try await state()
            while !predicate(receipt), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(250))
                receipt = try await state()
            }
            XCTAssertTrue(predicate(receipt), description)
            return receipt
        }

        let initial = try await state()
        XCTAssertEqual(initial.tracks.count, 3)
        let first = initial.tracks[0]
        let second = initial.tracks[1]
        let last = initial.tracks[2]
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime", "-resumePlayback", "NO"]
        app.launch()
        defer { app.terminate() }

        for (field, value) in [(app.textFields["login.address"], address), (app.textFields["login.username"], initial.viewer),
                               (app.secureTextFields["login.password"], password)] {
            XCTAssertTrue(field.waitForExistence(timeout: 8), app.debugDescription)
            field.tap()
            field.typeText(value)
        }
        app.buttons["login.signIn"].tap()
        let passwordSheet = app.sheets["Save Password?"]
        let postponePassword = passwordSheet.buttons["Not Now"]
        if postponePassword.waitForExistence(timeout: 3) {
            postponePassword.tap()
            if !passwordSheet.waitForNonExistence(timeout: 2), postponePassword.exists {
                let center = CGVector(dx: postponePassword.frame.midX - app.frame.minX,
                                      dy: postponePassword.frame.midY - app.frame.minY)
                app.coordinate(withNormalizedOffset: .zero).withOffset(center).tap()
            }
            XCTAssertTrue(passwordSheet.waitForNonExistence(timeout: 5), app.debugDescription)
        }
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 15), app.debugDescription)

        func tapCenter(_ element: XCUIElement) {
            XCTAssertTrue(element.waitForExistence(timeout: 8), app.debugDescription)
            let frame = element.frame
            XCTAssertTrue(frame.intersects(app.frame) && !frame.isEmpty, app.debugDescription)
            let center = CGVector(dx: frame.midX - app.frame.minX, dy: frame.midY - app.frame.minY)
            app.coordinate(withNormalizedOffset: .zero).withOffset(center).tap()
        }

        let album = app.buttons["catalog.item." + initial.album].firstMatch
        XCTAssertTrue(album.waitForExistence(timeout: 8), app.debugDescription)
        tapCenter(album.staticTexts[album.label].firstMatch)
        let play = app.buttons["detail.play-container"].firstMatch
        XCTAssertTrue(play.waitForExistence(timeout: 8) && play.isHittable, app.debugDescription)
        play.tap()

        let minimize = app.buttons["playback.album.minimize"]
        let player = app.staticTexts["playback.audio.title"]
        let reopen = app.buttons["playback.album.accessory.open"]
        let next = app.buttons["playback.album.accessory.next"]
        let stop = app.buttons["playback.album.accessory.stop"]
        let toggle = app.buttons["playback.album.accessory.toggle"]
        let error = app.alerts["Jellyfin couldn’t confirm that the current title stopped."]

        func waitFor(_ description: String, _ predicate: @escaping () -> Bool) {
            let state = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in predicate() }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [state], timeout: 8), .completed, description + "\n" + app.debugDescription)
        }

        func minimizeAlbum(_ track: Receipt.Track) {
            XCTAssertTrue(minimize.waitForExistence(timeout: 8), app.debugDescription)
            minimize.tap()
            waitFor("The accessory names the current track and keeps the player controls out of browsing.") {
                reopen.exists && reopen.label == track.title && !player.exists
            }
        }

        minimizeAlbum(first)
        let ready = try await observe("The active track uses its exact authorized album artwork.") {
            $0.starts.count == 1 && $0.artwork.contains { $0.path == "/Items/" + initial.album + "/Images/Primary"
                && $0.status == 200 && $0.tag == initial.coverTag && $0.authorized }
        }
        let firstSession = try XCTUnwrap(ready.starts.first?.session)
        XCTAssertEqual(ready.starts.first?.item, first.id)
        XCTAssertTrue(next.isEnabled && stop.isEnabled)

        _ = try await state("deny")
        tapCenter(next)
        XCTAssertTrue(error.waitForExistence(timeout: 8), app.debugDescription)
        error.buttons["OK"].tap()
        waitFor("Refused Next retains the first track and its running transport.") {
            next.exists && next.isEnabled && reopen.label == first.title && toggle.label == "Pause"
        }
        let refused = try await state()
        XCTAssertEqual(refused.starts.map(\.item), [first.id])
        XCTAssertEqual(refused.stops.map(\.status), [403])
        XCTAssertEqual(refused.stops.first?.session, firstSession)

        _ = try await state("hold")
        tapCenter(next)
        let holding = try await observe("The exact first Stop reaches the held stock fixture once.") {
            $0.stopAttempts.last?.phase == "hold" && $0.stopAttempts.last?.session == firstSession
        }
        XCTAssertEqual(holding.starts.count, 1)
        waitFor("Both compact mutations wait while Stop is outstanding.") { !next.isEnabled && !stop.isEnabled }
        tapCenter(next)
        let stillHeld = try await state()
        XCTAssertEqual(stillHeld.stopAttempts.count, 2)
        XCTAssertEqual(stillHeld.starts.count, 1)
        XCTAssertEqual(reopen.label, first.title)
        _ = try await state("release")
        let advanced = try await observe("The next exact occurrence starts after the accepted first Stop.") {
            $0.starts.last?.item == second.id
        }
        let secondSession = try XCTUnwrap(advanced.starts.last?.session)
        XCTAssertNotEqual(secondSession, firstSession)
        XCTAssertEqual(advanced.stops.map(\.status), [403, 204])
        waitFor("Next updates the compact title to the exact second track.") { reopen.label == second.title }

        tapCenter(reopen)
        waitFor("Reopening preserves the second track.") { player.exists && player.label == second.title }
        let queue = app.buttons["playback.queue"]
        XCTAssertTrue(queue.waitForExistence(timeout: 8), app.debugDescription)
        queue.tap()
        XCTAssertTrue(app.buttons["Previous: " + first.title].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.buttons["playback.queue.item." + last.id].exists, app.debugDescription)
        XCTAssertFalse(app.buttons["playback.queue.item." + first.id].exists, app.debugDescription)
        app.buttons["Done"].tap()
        minimizeAlbum(second)

        tapCenter(next)
        let terminal = try await observe("Next chooses the last existing album occurrence once.") { $0.starts.last?.item == last.id }
        let lastSession = try XCTUnwrap(terminal.starts.last?.session)
        waitFor("The last track has a Stop action and no enabled Next action.") {
            reopen.label == last.title && stop.isEnabled && (!next.exists || !next.isEnabled)
        }

        _ = try await state("deny")
        tapCenter(stop)
        XCTAssertTrue(error.waitForExistence(timeout: 8), app.debugDescription)
        error.buttons["OK"].tap()
        waitFor("The refused direct Stop preserves the final track in browsing.") {
            reopen.label == last.title && stop.isEnabled && toggle.label == "Pause" && !player.exists
        }
        _ = try await state("allow")
        tapCenter(stop)
        XCTAssertTrue(reopen.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(player.exists, app.debugDescription)

        let final = try await observe("Compact Stop retires the final stock session directly from browsing.") {
            $0.stops.last?.session == lastSession && $0.stops.last?.status == 204
        }
        XCTAssertEqual(final.starts.map(\.item), [first.id, second.id, last.id])
        XCTAssertEqual(final.stops.map(\.session), [firstSession, firstSession, secondSession, lastSession, lastSession])
        XCTAssertEqual(final.stops.map(\.status), [403, 204, 204, 403, 204])
        XCTAssertEqual(final.stopAttempts.map(\.phase), ["deny", "hold", "allow", "deny", "allow"])
        XCTAssertTrue(final.stopAttempts.allSatisfy(\.authorized))
        XCTAssertEqual(final.events.filter { $0.path.hasSuffix("/PlaybackInfo") }.count, 3)
        XCTAssertTrue(final.artwork.allSatisfy { $0.path == "/Items/" + initial.album + "/Images/Primary"
            && $0.tag == initial.coverTag && $0.authorized && $0.status == 200 })
        XCTAssertTrue(final.unexpectedWrites.isEmpty)
    }

    func testStockAlbumContinuesAcrossIPhoneBrowsingAndRetiresWithItsProfile() async throws {
        struct Receipt: Decodable {
            struct Track: Decodable {
                let id: String
                let title: String
            }

            struct Event: Decodable {
                let path: String
                let status: Int
                let authorized: Bool
                let item: String?
                let ticks: Int64?
                let session: String?
                let paused: Bool?
            }

            let viewer: String
            let peer: String
            let album: String
            let tracks: [Track]
            let signedIn: [String]
            let events: [Event]
            let unexpectedWrites: [String]

            func events(at path: String, session: String? = nil) -> [Event] {
                events.filter { $0.path == path && (session == nil || $0.session == session) }
            }
        }

        let env = ProcessInfo.processInfo.environment
        guard let address = env["MOONFIN_ALBUM_ACCESSORY_URL"], let url = URL(string: address), url.host() == "127.0.0.1",
              let password = env["MOONFIN_ALBUM_ACCESSORY_PASSWORD"],
              let peerPassword = env["MOONFIN_ALBUM_ACCESSORY_PEER_PASSWORD"],
              let key = env["MOONFIN_ALBUM_ACCESSORY_KEY"] else {
            throw XCTSkip("Run with the disposable stock Jellyfin album accessory fixture.")
        }
        continueAfterFailure = false
        let playing = "/Sessions/Playing"
        let progress = playing + "/Progress"
        let stopped = playing + "/Stopped"

        func state() async throws -> Receipt {
            var request = URLRequest(url: url.appending(path: "fixture/state"))
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }

        func observe(_ description: String, _ predicate: (Receipt) -> Bool) async throws -> Receipt {
            let deadline = ContinuousClock.now + .seconds(18)
            var receipt = try await state()
            while !predicate(receipt), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(250))
                receipt = try await state()
            }
            XCTAssertTrue(predicate(receipt), description)
            return receipt
        }

        let initial = try await state()
        XCTAssertEqual(initial.tracks.count, 3)
        let current = try XCTUnwrap(initial.tracks.first)
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-resumePlayback", "NO"]
        app.launch()
        defer { app.terminate() }

        func signIn(_ name: String, password: String) {
            for (field, value) in [(app.textFields["login.address"], address), (app.textFields["login.username"], name),
                                   (app.secureTextFields["login.password"], password)] {
                XCTAssertTrue(field.waitForExistence(timeout: 8), app.debugDescription)
                if field.value as? String == value { continue }
                field.tap()
                field.typeText(value)
            }
            app.buttons["login.signIn"].tap()
            let passwordSheet = app.sheets["Save Password?"]
            let postponePassword = passwordSheet.buttons["Not Now"]
            if postponePassword.waitForExistence(timeout: 3) {
                postponePassword.tap()
                if !passwordSheet.waitForNonExistence(timeout: 2), postponePassword.exists {
                    let center = CGVector(dx: postponePassword.frame.midX - app.frame.minX,
                                          dy: postponePassword.frame.midY - app.frame.minY)
                    app.coordinate(withNormalizedOffset: .zero).withOffset(center).tap()
                }
                XCTAssertTrue(passwordSheet.waitForNonExistence(timeout: 5), app.debugDescription)
            }
            XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 15), app.debugDescription)
        }

        signIn(initial.viewer, password: password)
        let album = app.buttons["catalog.item." + initial.album].firstMatch
        XCTAssertTrue(album.waitForExistence(timeout: 8) && album.isHittable, app.debugDescription)
        album.tap()
        let play = app.buttons["detail.play-container"].firstMatch
        let title = app.staticTexts["playback.audio.title"]
        let minimize = app.buttons["playback.album.minimize"]
        let reopen = app.buttons["playback.album.accessory.open"]
        let miniToggle = app.buttons["playback.album.accessory.toggle"]
        let close = app.buttons["playback-close"]

        func playAlbum() {
            XCTAssertTrue(play.waitForExistence(timeout: 8) && play.isHittable, app.debugDescription)
            play.tap()
            XCTAssertTrue(title.waitForExistence(timeout: 12), app.debugDescription)
            XCTAssertEqual(title.label, current.title)
        }

        func expectQueue() {
            let queue = app.buttons["playback.queue"]
            XCTAssertTrue(queue.waitForExistence(timeout: 8), app.debugDescription)
            queue.tap()
            XCTAssertTrue(app.staticTexts[current.title].firstMatch.waitForExistence(timeout: 8), app.debugDescription)
            var previousRowY = -CGFloat.infinity
            for track in initial.tracks.dropFirst() {
                let row = app.buttons["playback.queue.item." + track.id]
                XCTAssertTrue(row.waitForExistence(timeout: 8), app.debugDescription)
                XCTAssertGreaterThan(row.frame.minY, previousRowY)
                previousRowY = row.frame.minY
            }
            app.buttons["Done"].tap()
        }

        func minimizeAlbum() {
            XCTAssertTrue(minimize.waitForExistence(timeout: 8) && minimize.isHittable, app.debugDescription)
            minimize.tap()
            let interactive = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                reopen.exists && reopen.frame.intersects(app.frame) && !close.exists && !title.exists
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [interactive], timeout: 8), .completed, app.debugDescription)
            XCTAssertEqual(reopen.label, current.title)
        }

        func selectTab(_ title: String) {
            let button = app.tabBars.buttons[title].firstMatch
            XCTAssertTrue(button.waitForExistence(timeout: 8) && button.isHittable, app.debugDescription)
            button.tap()
        }

        func tapAccessory(_ button: XCUIElement) {
            XCTAssertTrue(button.waitForExistence(timeout: 8), app.debugDescription)
            let frame = button.frame
            XCTAssertTrue(frame.intersects(app.frame) && !frame.isEmpty, app.debugDescription)
            let center = CGVector(dx: frame.midX - app.frame.minX, dy: frame.midY - app.frame.minY)
            app.coordinate(withNormalizedOffset: .zero).withOffset(center).tap()
        }

        playAlbum()
        expectQueue()
        let started = try await observe("The stock viewer started the exact first album track once.") {
            $0.events(at: playing).contains { $0.item == current.id && $0.authorized }
        }
        let original = try XCTUnwrap(started.events(at: playing).first?.session)
        XCTAssertEqual(started.events(at: playing).count, 1)
        minimizeAlbum()
        XCTAssertTrue(play.isHittable, app.debugDescription)
        selectTab("Libraries")
        XCTAssertTrue(app.navigationBars["Libraries"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(reopen.frame.intersects(app.frame), app.debugDescription)

        let beforeBackground = try await state()
        let lastReportedPosition = beforeBackground.events(at: progress, session: original).compactMap(\.ticks).max() ?? 0
        XCUIDevice.shared.press(.home)
        let background = try await observe("The same exact unpaused session advances while the app is in the background.") {
            $0.events(at: progress, session: original).contains {
                $0.item == current.id && $0.authorized && $0.paused == false && ($0.ticks ?? 0) > lastReportedPosition
            }
        }
        XCTAssertTrue(background.events(at: stopped).isEmpty)
        app.activate()
        XCTAssertTrue(app.navigationBars["Libraries"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(miniToggle.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(miniToggle.label, "Pause")
        let beforePause = try await state().events(at: progress, session: original).count
        tapAccessory(miniToggle)
        let paused = try await observe("Pausing the accessory reaches the same authorized stock session.") {
            $0.events(at: progress, session: original).dropFirst(beforePause).contains {
                $0.item == current.id && $0.authorized && $0.paused == true
            }
        }
        let pausedTicks = try XCTUnwrap(paused.events(at: progress, session: original).last { $0.paused == true }?.ticks)
        XCTAssertEqual(miniToggle.label, "Play")
        let beforeResume = paused.events(at: progress, session: original).count
        tapAccessory(miniToggle)
        _ = try await observe("Playing the accessory resumes from the same position in the same stock session.") {
            $0.events(at: progress, session: original).dropFirst(beforeResume).contains {
                $0.item == current.id && $0.authorized && $0.paused == false && ($0.ticks ?? 0) >= pausedTicks
            }
        }

        tapAccessory(reopen)
        XCTAssertTrue(title.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(title.label, current.title)
        XCTAssertFalse(reopen.exists, app.debugDescription)
        expectQueue()
        let reopened = try await state()
        XCTAssertEqual(reopened.events(at: playing).count, 1)
        XCTAssertEqual(reopened.events(at: "/Items/" + current.id + "/PlaybackInfo").count, 1)
        XCTAssertTrue(reopened.events(at: stopped).isEmpty)
        close.tap()
        let closed = try await observe("Explicit Close stops the one previously retained stock session.") {
            $0.events(at: stopped, session: original).count == 1
        }
        XCTAssertEqual(closed.events(at: stopped).count, 1)
        XCTAssertFalse(reopen.exists, app.debugDescription)
        XCTAssertTrue(app.navigationBars["Libraries"].exists, app.debugDescription)

        selectTab("Home")
        playAlbum()
        let replayed = try await observe("The deliberate second Play opens a different session for the same track.") {
            $0.events(at: playing).count == 2
        }
        let second = try XCTUnwrap(replayed.events(at: playing).last?.session)
        XCTAssertNotEqual(second, original)
        minimizeAlbum()
        selectTab("Settings")
        let switchAccount = app.buttons["Switch or Add Account"]
        XCTAssertTrue(switchAccount.waitForExistence(timeout: 8) && switchAccount.isHittable, app.debugDescription)
        switchAccount.tap()
        signIn(initial.peer, password: peerPassword)
        XCTAssertFalse(reopen.exists, app.debugDescription)
        XCTAssertFalse(miniToggle.exists, app.debugDescription)
        XCTAssertFalse(close.exists, app.debugDescription)
        let final = try await observe("Switching away retires the exact old stock session without playing for the peer.") {
            $0.events(at: stopped, session: second).count == 1
        }
        XCTAssertEqual(final.signedIn, [initial.viewer, initial.peer])
        XCTAssertEqual(final.events(at: playing).map(\.session), [original, second])
        XCTAssertEqual(final.events(at: stopped).map(\.session), [original, second])
        XCTAssertTrue(final.events.allSatisfy { $0.authorized && (200...299).contains($0.status) })
        XCTAssertTrue(final.unexpectedWrites.isEmpty)
    }
}

@MainActor
final class SyncPlayAlbumCreationUITests: XCTestCase {
    func testStockJellyfinCreatesGroupFromExactPlayingIPhoneAlbum() async throws {
        struct Receipt: Decodable {
            struct Track: Decodable {
                let id: String
                let title: String
            }

            struct Group: Decodable {
                let participants: [String]
                let name: String
                let state: String
            }

            struct Creation: Decodable {
                let group: String
                let phase: String
            }

            struct Queue: Decodable {
                let group: String
                let ids: [String]
                let items: [String]
                let index: Int
                let position: Int64
                let reason: String
            }

            struct Event: Decodable {
                let path: String
                let status: Int
                let authorized: Bool
                let phase: String
                let group: String?
                let item: String?
                let ticks: Int64?
                let session: String?
                let paused: Bool?
                let occurrence: String?
                let items: [String]?
                let index: Int?
                let position: Int64?
            }

            let viewer: String
            let other: String
            let album: String
            let albumTitle: String
            let artist: String
            let library: String
            let libraryTitle: String
            let tracks: [Track]
            let newGroup: String
            let created: [Creation]
            let events: [Event]
            let heldQueue: Queue?
            let stock: [String: Group]
            let otherWrites: [String]

            var membership: [Event] {
                events.filter { ["/SyncPlay/New", "/SyncPlay/SetNewQueue", "/SyncPlay/Leave"].contains($0.path) }
            }

            func starts(for item: String) -> [Event] { events.filter { $0.path == "/Sessions/Playing" && $0.item == item } }
            func stops(for session: String) -> [Event] {
                events.filter { $0.path == "/Sessions/Playing/Stopped" && $0.session == session }
            }
        }

        let env = ProcessInfo.processInfo.environment
        guard let address = env["MOONFIN_SYNCPLAY_ALBUM_URL"], let url = URL(string: address), url.host() == "127.0.0.1",
              let password = env["MOONFIN_SYNCPLAY_ALBUM_PASSWORD"], let key = env["MOONFIN_SYNCPLAY_ALBUM_KEY"] else {
            throw XCTSkip("Run with the disposable stock Jellyfin album and ordinary CreateAndJoinGroups viewer.")
        }
        continueAfterFailure = false

        func state(_ action: String = "state") async throws -> Receipt {
            var request = URLRequest(url: url.appending(path: "fixture/" + action))
            request.httpMethod = action == "state" ? "GET" : "POST"
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }

        func observed(_ description: String, _ predicate: (Receipt) -> Bool) async throws -> Receipt {
            let deadline = ContinuousClock.now + .seconds(15)
            var receipt = try await state()
            while !predicate(receipt) && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(150))
                receipt = try await state()
            }
            XCTAssertTrue(predicate(receipt), description)
            return receipt
        }

        let initial = try await state()
        let tracks = initial.tracks
        XCTAssertEqual(tracks.count, 3)
        let current = tracks[1]
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime"]
        app.launch()
        defer { app.terminate() }

        for (field, value) in [(app.textFields["login.address"], address), (app.textFields["login.username"], initial.viewer),
                               (app.secureTextFields["login.password"], password)] {
            XCTAssertTrue(field.waitForExistence(timeout: 8), app.debugDescription)
            field.tap()
            field.typeText(value)
        }
        app.buttons["login.signIn"].tap()
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 15), app.debugDescription)
        let skipSave = app.buttons["Not Now"]
        if skipSave.waitForExistence(timeout: 3) { skipSave.tap() }

        let libraries = app.buttons["Libraries"].firstMatch
        XCTAssertTrue(libraries.waitForExistence(timeout: 8), app.debugDescription)
        libraries.tap()
        let music = app.descendants(matching: .any)["catalog.library." + initial.library].firstMatch
        XCTAssertTrue(music.waitForExistence(timeout: 8), app.debugDescription)
        music.tap()
        let artist = app.buttons[initial.artist].firstMatch
        XCTAssertTrue(artist.waitForExistence(timeout: 8), app.debugDescription)
        artist.tap()
        let album = app.buttons["catalog.item." + initial.album].firstMatch
        let accessibleAlbum = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", initial.albumTitle)).firstMatch
        let albumCard = album.waitForExistence(timeout: 3) ? album : accessibleAlbum
        XCTAssertTrue(albumCard.waitForExistence(timeout: 8), app.debugDescription)
        albumCard.tap()
        let play = app.buttons["detail.play-container"].firstMatch
        XCTAssertTrue(play.waitForExistence(timeout: 8), app.debugDescription)
        play.tap()

        let title = app.staticTexts["playback.audio.title"]
        func expectTitle(_ name: String) {
            let match = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in title.exists && title.label == name }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [match], timeout: 12), .completed, app.debugDescription)
        }

        expectTitle(tracks[0].title)
        let localQueue = app.buttons["playback.queue"]
        XCTAssertTrue(localQueue.waitForExistence(timeout: 8), app.debugDescription)
        localQueue.tap()
        let next = app.buttons["playback.queue.item." + current.id]
        XCTAssertTrue(next.waitForExistence(timeout: 8), app.debugDescription)
        next.tap()
        expectTitle(current.title)
        let toggle = app.buttons["playback.audio.transport.toggle"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 8), app.debugDescription)
        if toggle.label == "Pause" { toggle.tap() }
        XCTAssertEqual(toggle.label, "Play", app.debugDescription)
        app.buttons["playback.audio.transport.forward"].tap()
        let baseline = try await observed("The exact original middle track is paused at a nonzero clock.") {
            $0.starts(for: current.id).count == 1 && $0.events.contains {
                $0.path == "/Sessions/Playing/Progress" && $0.authorized && $0.item == current.id
                    && $0.paused == true && ($0.ticks ?? 0) >= 100_000_000
            }
        }
        let localSession = try XCTUnwrap(baseline.starts(for: current.id).first?.session)
        let position = try XCTUnwrap(baseline.events.last {
            $0.path == "/Sessions/Playing/Progress" && $0.session == localSession
                && $0.paused == true && ($0.ticks ?? 0) >= 100_000_000
        }?.ticks)
        let elapsed = app.staticTexts["playback.audio.elapsed"]
        let localElapsed = try XCTUnwrap(elapsed.value as? String)

        let watch = app.buttons["playback.syncPlay.album"]
        let name = app.textFields["syncPlay.album.name"]
        let create = app.buttons["syncPlay.album.create"]
        let cancel = app.buttons["syncPlay.album.cancel"]
        let error = app.staticTexts["syncPlay.album.error"]
        let pending = app.descendants(matching: .any)["syncPlay.album.pending"].firstMatch

        func openCreate() {
            XCTAssertTrue(watch.waitForExistence(timeout: 8), app.debugDescription)
            watch.tap()
            XCTAssertTrue(name.waitForExistence(timeout: 8), app.debugDescription)
        }

        func submit() {
            openCreate()
            name.tap()
            name.typeText(initial.newGroup)
            XCTAssertTrue(create.exists && create.isEnabled, app.debugDescription)
            create.tap()
        }

        func returnToOriginal(_ receipt: Receipt) {
            XCTAssertTrue(cancel.isEnabled, app.debugDescription)
            cancel.tap()
            XCTAssertTrue(name.waitForNonExistence(timeout: 8), app.debugDescription)
            expectTitle(current.title)
            XCTAssertEqual(toggle.label, "Play", app.debugDescription)
            XCTAssertEqual(elapsed.value as? String, localElapsed, app.debugDescription)
            XCTAssertEqual(receipt.starts(for: current.id).count, 1)
            XCTAssertTrue(receipt.stops(for: localSession).isEmpty)
            XCTAssertEqual(receipt.stock.keys.sorted(), [initial.other])
            XCTAssertEqual(receipt.stock[initial.other]?.participants, initial.stock[initial.other]?.participants)
            XCTAssertTrue(receipt.otherWrites.isEmpty)
        }

        openCreate()
        let beforeCancel = try await state()
        XCTAssertTrue(beforeCancel.membership.isEmpty)
        returnToOriginal(beforeCancel)

        _ = try await state("deny-new")
        submit()
        XCTAssertTrue(error.waitForExistence(timeout: 8), app.debugDescription)
        let deniedNew = try await state()
        XCTAssertEqual(deniedNew.membership.map(\.path), ["/SyncPlay/New"])
        XCTAssertEqual(deniedNew.membership.map(\.status), [403])
        XCTAssertTrue(deniedNew.membership.allSatisfy(\.authorized))
        returnToOriginal(deniedNew)

        _ = try await state("deny-queue")
        submit()
        XCTAssertTrue(error.waitForExistence(timeout: 8), app.debugDescription)
        let deniedQueue = try await observed("Only the group created by this failed handoff was cleaned up.") {
            $0.membership.count == 4 && $0.stock.keys.sorted() == [initial.other]
        }
        let canceledGroup = try XCTUnwrap(deniedQueue.created.first?.group)
        XCTAssertEqual(deniedQueue.created.first?.phase, "deny-queue")
        XCTAssertEqual(deniedQueue.membership.map(\.path),
                       ["/SyncPlay/New", "/SyncPlay/New", "/SyncPlay/SetNewQueue", "/SyncPlay/Leave"])
        XCTAssertEqual(deniedQueue.membership.map(\.status), [403, 200, 403, 204])
        XCTAssertTrue(deniedQueue.membership.allSatisfy(\.authorized))
        XCTAssertEqual(deniedQueue.membership[2].group, canceledGroup)
        XCTAssertEqual(deniedQueue.membership[2].items, tracks.map(\.id))
        XCTAssertEqual(deniedQueue.membership[2].index, 1)
        XCTAssertEqual(deniedQueue.membership[3].group, canceledGroup)
        XCTAssertNotEqual(canceledGroup, initial.other)
        returnToOriginal(deniedQueue)

        _ = try await state("hold-queue")
        submit()
        let held = try await observed("Stock has accepted the new group and queue while the exact PlayQueue is held.") {
            $0.membership.count == 6 && $0.heldQueue != nil
        }
        let acceptedGroup = try XCTUnwrap(held.created.last?.group)
        let published = try XCTUnwrap(held.heldQueue)
        XCTAssertNotEqual(acceptedGroup, canceledGroup)
        XCTAssertEqual(published.group, acceptedGroup)
        XCTAssertEqual(published.items, tracks.map(\.id))
        XCTAssertEqual(published.index, 1)
        XCTAssertEqual(published.reason, "NewPlaylist")
        XCTAssertEqual(Set(published.ids).count, 3)
        XCTAssertLessThan(abs(published.position - position), 2_500_000)
        XCTAssertTrue(pending.exists && !cancel.isEnabled, app.debugDescription)
        XCTAssertEqual(held.starts(for: current.id).count, 1)
        XCTAssertTrue(held.stops(for: localSession).isEmpty)

        _ = try await state("release")
        let started = try await observed("The original stopped before one synchronized start and Ready on the exact occurrence.") {
            $0.starts(for: current.id).count == 2 && $0.stops(for: localSession).count == 1
                && $0.events.contains { $0.path == "/SyncPlay/Ready" && $0.authorized && $0.occurrence == published.ids[1] }
        }
        let oldStop = try XCTUnwrap(started.stops(for: localSession).first)
        XCTAssertTrue(oldStop.authorized && oldStop.status == 204)
        XCTAssertEqual(oldStop.item, current.id)
        XCTAssertLessThan(abs((oldStop.ticks ?? 0) - published.position), 2_500_000)
        let synchronized = try XCTUnwrap(started.starts(for: current.id).last)
        XCTAssertTrue(synchronized.authorized)
        XCTAssertNotEqual(synchronized.session, localSession)
        XCTAssertLessThan(abs((synchronized.ticks ?? 0) - published.position), 5_000_000)
        let oldStopIndex = try XCTUnwrap(started.events.firstIndex { $0.path == oldStop.path && $0.session == localSession })
        let newStartIndex = try XCTUnwrap(started.events.firstIndex { $0.path == synchronized.path && $0.session == synchronized.session })
        XCTAssertLessThan(oldStopIndex, newStartIndex)
        XCTAssertTrue(name.waitForNonExistence(timeout: 8), app.debugDescription)
        let groupQueue = app.buttons["syncPlay.transport.queue"]
        XCTAssertTrue(groupQueue.waitForExistence(timeout: 8), app.debugDescription)
        let synchronizedTitle = app.staticTexts.matching(NSPredicate(format: "label == %@", current.title))
        XCTAssertTrue(synchronizedTitle.allElementsBoundByIndex.contains(where: \.isHittable), app.debugDescription)
        groupQueue.tap()
        XCTAssertTrue(app.navigationBars["Group Queue"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(app.buttons["syncPlay.queue.item." + published.ids[1]].value as? String, "Now Playing")

        let final = try await state("finish")
        XCTAssertEqual(final.membership.map(\.path),
                       ["/SyncPlay/New", "/SyncPlay/New", "/SyncPlay/SetNewQueue", "/SyncPlay/Leave", "/SyncPlay/New", "/SyncPlay/SetNewQueue"])
        XCTAssertEqual(final.membership.map(\.status), [403, 200, 403, 204, 200, 204])
        XCTAssertTrue(final.membership.allSatisfy(\.authorized))
        XCTAssertEqual(final.stock[acceptedGroup]?.participants, [initial.viewer])
        XCTAssertEqual(final.stock[initial.other]?.participants, initial.stock[initial.other]?.participants)
        XCTAssertNil(final.stock[canceledGroup])
        XCTAssertTrue(final.otherWrites.isEmpty)
    }
}


@MainActor
final class SyncPlayAlbumJoinUITests: XCTestCase {
    func testStockJellyfinJoinsExactExistingGroupFromPlayingIPhoneAlbum() async throws {
        struct Receipt: Decodable {
            struct Track: Decodable {
                let id: String
                let title: String
            }

            struct Group: Decodable {
                let participants: [String]
                let state: String
            }

            struct Queue: Decodable {
                let group: String
                let ids: [String]
                let items: [String]
                let index: Int
                let position: Int64
            }

            struct Event: Decodable {
                let path: String
                let status: Int
                let authorized: Bool
                let group: String?
                let item: String?
                let ticks: Int64?
                let session: String?
                let paused: Bool?
                let occurrence: String?
            }

            struct ItemRead: Decodable {
                let phase: String
                let item: String
                let status: Int
                let authorized: Bool
            }

            let viewer: String
            let host: String
            let other: String
            let target: String
            let targetName: String
            let album: String
            let tracks: [Track]
            let original: Queue
            let heldQueue: Queue?
            let ownerQueue: Queue?
            let itemReads: [ItemRead]
            let events: [Event]
            let stock: [String: Group]
            let otherWrites: [String]

            var membership: [Event] { events.filter { ["/SyncPlay/Join", "/SyncPlay/Leave"].contains($0.path) } }

            func starts(for item: String) -> [Event] { events.filter { $0.path == "/Sessions/Playing" && $0.item == item } }
            func stops(for session: String) -> [Event] {
                events.filter { $0.path == "/Sessions/Playing/Stopped" && $0.session == session }
            }
        }

        let env = ProcessInfo.processInfo.environment
        guard let address = env["MOONFIN_SYNCPLAY_ALBUM_JOIN_URL"], let url = URL(string: address), url.host() == "127.0.0.1",
              let password = env["MOONFIN_SYNCPLAY_ALBUM_JOIN_PASSWORD"], let key = env["MOONFIN_SYNCPLAY_ALBUM_JOIN_KEY"] else {
            throw XCTSkip("Run with the disposable stock Jellyfin album and ordinary JoinGroups viewer.")
        }
        continueAfterFailure = false

        func state(_ action: String = "state") async throws -> Receipt {
            var request = URLRequest(url: url.appending(path: "fixture/" + action))
            request.httpMethod = action == "state" ? "GET" : "POST"
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }

        func observed(_ description: String, _ predicate: (Receipt) -> Bool) async throws -> Receipt {
            let deadline = ContinuousClock.now + .seconds(15)
            var receipt = try await state()
            while !predicate(receipt) && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(150))
                receipt = try await state()
            }
            XCTAssertTrue(predicate(receipt), description)
            return receipt
        }

        let initial = try await state()
        let tracks = initial.tracks
        XCTAssertEqual(tracks.count, 3)
        let current = tracks[1]
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime"]
        app.launch()
        defer { app.terminate() }

        for (field, value) in [(app.textFields["login.address"], address), (app.textFields["login.username"], initial.viewer),
                               (app.secureTextFields["login.password"], password)] {
            XCTAssertTrue(field.waitForExistence(timeout: 8), app.debugDescription)
            field.tap()
            field.typeText(value)
        }
        app.buttons["login.signIn"].tap()
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 15), app.debugDescription)
        let passwordSheet = app.sheets["Save Password?"]
        let postponePassword = passwordSheet.buttons["Not Now"]
        if postponePassword.waitForExistence(timeout: 3) {
            postponePassword.tap()
            if !passwordSheet.waitForNonExistence(timeout: 2), postponePassword.exists {
                let buttonCenter = CGVector(dx: postponePassword.frame.midX - app.frame.minX,
                                            dy: postponePassword.frame.midY - app.frame.minY)
                app.coordinate(withNormalizedOffset: .zero).withOffset(buttonCenter).tap()
            }
            XCTAssertTrue(passwordSheet.waitForNonExistence(timeout: 5), app.debugDescription)
        }

        let album = app.buttons["catalog.item." + initial.album].firstMatch
        XCTAssertTrue(album.waitForExistence(timeout: 8) && album.isHittable, app.debugDescription)
        album.tap()
        let play = app.buttons["detail.play-container"].firstMatch
        XCTAssertTrue(play.waitForExistence(timeout: 8), app.debugDescription)
        play.tap()

        let title = app.staticTexts["playback.audio.title"]
        func expectTitle(_ name: String) {
            let match = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in title.exists && title.label == name }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [match], timeout: 12), .completed, app.debugDescription)
        }

        expectTitle(tracks[0].title)
        let localQueue = app.buttons["playback.queue"]
        XCTAssertTrue(localQueue.waitForExistence(timeout: 8), app.debugDescription)
        localQueue.tap()
        let next = app.buttons["playback.queue.item." + current.id]
        XCTAssertTrue(next.waitForExistence(timeout: 8), app.debugDescription)
        next.tap()
        expectTitle(current.title)
        let toggle = app.buttons["playback.audio.transport.toggle"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 8), app.debugDescription)
        if toggle.label == "Pause" { toggle.tap() }
        XCTAssertEqual(toggle.label, "Play", app.debugDescription)
        app.buttons["playback.audio.transport.forward"].tap()
        let baseline = try await observed("The exact original middle track is paused at a nonzero clock.") {
            $0.starts(for: current.id).count == 1 && $0.events.contains {
                $0.path == "/Sessions/Playing/Progress" && $0.authorized && $0.item == current.id
                    && $0.paused == true && ($0.ticks ?? 0) >= 100_000_000
            }
        }
        let localSession = try XCTUnwrap(baseline.starts(for: current.id).first?.session)
        let position = try XCTUnwrap(baseline.events.last {
            $0.path == "/Sessions/Playing/Progress" && $0.session == localSession
                && $0.paused == true && ($0.ticks ?? 0) >= 100_000_000
        }?.ticks)
        let elapsed = app.staticTexts["playback.audio.elapsed"]
        let localElapsed = try XCTUnwrap(elapsed.value as? String)

        let target = tracks[2]
        let watch = app.buttons["playback.syncPlay.album"]
        let openJoin = app.buttons["syncPlay.album.join.open"]
        let selectedGroup = app.buttons["syncPlay.album.join." + initial.target]
        let joinBack = app.buttons["syncPlay.album.join.back"]
        let closeWatchTogether = app.buttons["syncPlay.album.cancel"]
        let error = app.staticTexts["syncPlay.album.join.error"]
        let pending = app.descendants(matching: .any)["syncPlay.album.join.pending"].firstMatch

        func offerJoin() {
            XCTAssertTrue(watch.waitForExistence(timeout: 8), app.debugDescription)
            watch.tap()
            XCTAssertTrue(openJoin.waitForExistence(timeout: 8), app.debugDescription)
            openJoin.tap()
            let allowed = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                selectedGroup.exists && selectedGroup.isEnabled && selectedGroup.label.contains(initial.targetName)
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [allowed], timeout: 8), .completed, app.debugDescription)
            selectedGroup.tap()
            XCTAssertTrue(app.alerts["Join SyncPlay group?"].waitForExistence(timeout: 8), app.debugDescription)
        }

        func confirmJoin() {
            offerJoin()
            app.alerts["Join SyncPlay group?"].buttons["Join"].tap()
        }

        func closeChooser() {
            XCTAssertTrue(joinBack.waitForExistence(timeout: 8) && joinBack.isEnabled, app.debugDescription)
            joinBack.tap()
            XCTAssertTrue(closeWatchTogether.waitForExistence(timeout: 8), app.debugDescription)
            closeWatchTogether.tap()
            XCTAssertTrue(watch.waitForExistence(timeout: 8), app.debugDescription)
        }

        func expectUnmodifiedHost(_ receipt: Receipt) {
            XCTAssertEqual(receipt.ownerQueue?.group, initial.target)
            XCTAssertEqual(receipt.ownerQueue?.ids, initial.original.ids)
            XCTAssertEqual(receipt.ownerQueue?.items, initial.original.items)
            XCTAssertEqual(receipt.ownerQueue?.index, initial.original.index)
            XCTAssertEqual(receipt.ownerQueue?.position, initial.original.position)
            XCTAssertEqual(receipt.stock[initial.other]?.participants, initial.stock[initial.other]?.participants)
            XCTAssertTrue(receipt.otherWrites.isEmpty)
        }

        func expectOriginalPlayer(_ receipt: Receipt) {
            expectTitle(current.title)
            XCTAssertEqual(toggle.label, "Play", app.debugDescription)
            XCTAssertEqual(elapsed.value as? String, localElapsed, app.debugDescription)
            XCTAssertEqual(receipt.starts(for: current.id).count, 1)
            XCTAssertTrue(receipt.stops(for: localSession).isEmpty)
            XCTAssertTrue(receipt.starts(for: target.id).isEmpty)
            XCTAssertEqual(receipt.stock[initial.target]?.participants, [initial.host])
            XCTAssertEqual(receipt.stock[initial.target]?.state, "Paused")
            expectUnmodifiedHost(receipt)
        }

        offerJoin()
        app.alerts["Join SyncPlay group?"].buttons["Cancel"].tap()
        closeChooser()
        let canceled = try await state()
        XCTAssertTrue(canceled.membership.isEmpty)
        expectOriginalPlayer(canceled)

        _ = try await state("deny-join")
        confirmJoin()
        XCTAssertTrue(error.waitForExistence(timeout: 8), app.debugDescription)
        let refused = try await state()
        XCTAssertEqual(refused.membership.map(\.path), ["/SyncPlay/Join"])
        XCTAssertEqual(refused.membership.map(\.group), [initial.target])
        XCTAssertEqual(refused.membership.map(\.status), [403])
        XCTAssertTrue(refused.membership.allSatisfy(\.authorized))
        XCTAssertTrue(refused.itemReads.isEmpty)
        closeChooser()
        expectOriginalPlayer(refused)

        _ = try await state("deny-item")
        confirmJoin()
        XCTAssertTrue(error.waitForExistence(timeout: 8), app.debugDescription)
        let compensated = try await observed("Only the exact membership accepted for this attempt was left after the selected Audio read was refused.") {
            $0.membership.count == 3 && $0.stock[initial.target]?.participants == [initial.host]
        }
        XCTAssertEqual(compensated.membership.map(\.path), ["/SyncPlay/Join", "/SyncPlay/Join", "/SyncPlay/Leave"])
        XCTAssertEqual(compensated.membership.map(\.status), [403, 204, 204])
        XCTAssertTrue(compensated.membership.allSatisfy { $0.authorized && $0.group == initial.target })
        XCTAssertEqual(compensated.itemReads.count, 1)
        XCTAssertEqual(compensated.itemReads.first?.item, target.id)
        XCTAssertEqual(compensated.itemReads.first?.status, 403)
        XCTAssertEqual(compensated.itemReads.first?.authorized, true)
        closeChooser()
        expectOriginalPlayer(compensated)

        _ = try await state("hold-join")
        confirmJoin()
        let held = try await observed("Stock accepted the exact Join and sent its authoritative existing queue.") {
            $0.membership.count == 4 && $0.heldQueue != nil
        }
        let stockQueue = try XCTUnwrap(held.heldQueue)
        XCTAssertEqual(stockQueue.group, initial.target)
        XCTAssertEqual(stockQueue.ids, initial.original.ids)
        XCTAssertEqual(stockQueue.items, [target.id, tracks[0].id, target.id])
        XCTAssertEqual(stockQueue.index, 2)
        XCTAssertEqual(stockQueue.position, initial.original.position)
        XCTAssertNotEqual(stockQueue.ids[0], stockQueue.ids[2])
        XCTAssertNotEqual(stockQueue.position, position)
        XCTAssertTrue(pending.exists && !joinBack.isEnabled, app.debugDescription)
        XCTAssertTrue(held.stops(for: localSession).isEmpty)
        XCTAssertTrue(held.starts(for: target.id).isEmpty)
        XCTAssertTrue(held.itemReads.allSatisfy { $0.phase == "deny-item" })
        XCTAssertEqual(Set(held.stock[initial.target]?.participants ?? []), Set([initial.host, initial.viewer]))
        expectUnmodifiedHost(held)

        _ = try await state("release")
        let started = try await observed("The authorized selected item was read, the original stopped, and the new group started its exact occurrence.") {
            $0.starts(for: target.id).count == 1 && $0.stops(for: localSession).count == 1
                && $0.events.contains { $0.path == "/SyncPlay/Ready" && $0.authorized && $0.occurrence == stockQueue.ids[2] }
        }
        let read = try XCTUnwrap(started.itemReads.last)
        XCTAssertEqual(read.item, target.id)
        XCTAssertEqual(read.status, 200)
        XCTAssertTrue(read.authorized)
        let oldStop = try XCTUnwrap(started.stops(for: localSession).first)
        XCTAssertTrue(oldStop.authorized && oldStop.status == 204)
        XCTAssertEqual(oldStop.item, current.id)
        XCTAssertLessThan(abs((oldStop.ticks ?? 0) - position), 2_500_000)
        let synchronized = try XCTUnwrap(started.starts(for: target.id).first)
        XCTAssertTrue(synchronized.authorized)
        XCTAssertNotEqual(synchronized.session, localSession)
        XCTAssertLessThan(abs((synchronized.ticks ?? 0) - stockQueue.position), 5_000_000)
        let oldStopIndex = try XCTUnwrap(started.events.firstIndex { $0.path == oldStop.path && $0.session == localSession })
        let newStartIndex = try XCTUnwrap(started.events.firstIndex { $0.path == synchronized.path && $0.session == synchronized.session })
        XCTAssertLessThan(oldStopIndex, newStartIndex)
        XCTAssertTrue(selectedGroup.waitForNonExistence(timeout: 8), app.debugDescription)

        let groupQueue = app.buttons["syncPlay.transport.queue"]
        XCTAssertTrue(groupQueue.waitForExistence(timeout: 8), app.debugDescription)
        let synchronizedTitle = app.staticTexts.matching(NSPredicate(format: "label == %@", target.title))
        XCTAssertTrue(synchronizedTitle.allElementsBoundByIndex.contains(where: \.isHittable), app.debugDescription)
        groupQueue.tap()
        XCTAssertTrue(app.navigationBars["Group Queue"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(app.buttons["syncPlay.queue.item." + stockQueue.ids[0]].value as? String, "1")
        XCTAssertEqual(app.buttons["syncPlay.queue.item." + stockQueue.ids[2]].value as? String, "Now Playing")

        let final = try await state("finish")
        XCTAssertEqual(final.membership.map(\.path), ["/SyncPlay/Join", "/SyncPlay/Join", "/SyncPlay/Leave", "/SyncPlay/Join"])
        XCTAssertEqual(final.membership.map(\.status), [403, 204, 204, 204])
        XCTAssertTrue(final.membership.allSatisfy { $0.authorized && $0.group == initial.target })
        XCTAssertEqual(Set(final.stock[initial.target]?.participants ?? []), Set([initial.host, initial.viewer]))
        XCTAssertEqual(final.stock[initial.target]?.state, "Paused")
        expectUnmodifiedHost(final)
    }
}

#elseif os(tvOS)
import XCTest

@MainActor
final class TVSyncPlayDiscoveryUITests: XCTestCase {
    func testAppleTVDiscoversSameNameSyncPlayGroupsByExactRoster() async throws {
        struct Receipt: Decodable {
            struct Group: Decodable {
                let id: String
                let name: String
                let state: String
                let participants: [String]

                enum CodingKeys: String, CodingKey {
                    case id = "GroupId", name = "GroupName", state = "State", participants = "Participants"
                }
            }

            struct ListRead: Decodable {
                let status: Int
                let authorized: Bool
                let groups: [String: Group]?
            }

            struct Membership: Decodable {
                let path: String
                let status: Int
                let authorized: Bool
                let group: String?
            }

            let selected: String
            let other: String
            let name: String
            let guest: String
            let owner: String
            let neighbor: String
            let friend: String
            let lists: [ListRead]
            let heldList: ListRead?
            let refusedLists: [ListRead]
            let membership: [Membership]
            let playback: [String]
            let otherWrites: [String]
            let stock: [String: Group]
        }

        let env = ProcessInfo.processInfo.environment
        guard let address = env["MOONFIN_SYNCPLAY_DISCOVERY_URL"], let url = URL(string: address), url.host() == "127.0.0.1",
              let userID = env["MOONFIN_SYNCPLAY_DISCOVERY_USER"], let key = env["MOONFIN_SYNCPLAY_DISCOVERY_KEY"] else {
            throw XCTSkip("Run with the stock same-name fixture and signed Apple TV JoinGroups seed.")
        }
        continueAfterFailure = false

        func state(_ action: String = "state") async throws -> Receipt {
            var request = URLRequest(url: url.appending(path: "fixture/" + action))
            request.httpMethod = action == "state" ? "GET" : "POST"
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }

        func observed(_ message: String, _ predicate: (Receipt) -> Bool) async throws -> Receipt {
            let deadline = ContinuousClock.now + .seconds(10)
            var current = try await state()
            while !predicate(current) && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(150))
                current = try await state()
            }
            XCTAssertTrue(predicate(current), message)
            return current
        }

        let initial = try await state()
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "useThisProfile",
                               "-preferredStartupAccount", "jellyfin|\(address)|\(userID)",
                               "-alwaysAuthenticateSavedProfiles", "NO"]
        app.launch()
        defer { app.terminate() }
        let home = app.navigationBars["Home"]
        let groupLink = home.buttons["Watch Together"].firstMatch
        let discovery = app.navigationBars["SyncPlay"]
        let refresh = app.buttons["syncPlay.refresh"].firstMatch
        let selected = app.buttons["syncPlay.join." + initial.selected].firstMatch
        let other = app.buttons["syncPlay.join." + initial.other].firstMatch
        let create = app.buttons["syncPlay.create"].firstMatch
        let reconnect = app.buttons["syncPlay.reconnect"].firstMatch
        let leave = app.buttons["syncPlay.leave"].firstMatch

        func focused(_ element: XCUIElement) -> Bool {
            guard element.exists else { return false }
            return element.hasFocus || element.descendants(matching: .any).allElementsBoundByIndex.contains(where: \.hasFocus)
                || app.cells.containing(element.elementType, identifier: element.identifier)
                    .allElementsBoundByIndex.contains(where: \.hasFocus)
        }

        func expectFocus(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
            let match = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in focused(element) }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [match], timeout: 6), .completed, app.debugDescription, file: file, line: line)
        }

        func select(_ element: XCUIElement, moving directions: [XCUIRemote.Button],
                    file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertTrue(element.waitForExistence(timeout: 8), app.debugDescription, file: file, line: line)
            for direction in directions where !focused(element) { remote.press(direction) }
            expectFocus(element, file: file, line: line)
            remote.press(.select)
        }

        let featured = app.buttons["catalog.featured"].firstMatch
        let homeTab = app.buttons["house"].firstMatch

        func openDiscovery() {
            XCTAssertTrue(home.waitForExistence(timeout: 12), app.debugDescription)
            let directions: [XCUIRemote.Button] = focused(featured)
                ? [.up, .right, .right, .down, .up, .right, .right]
                : [.down, .up, .right, .right, .down, .up, .right, .right]
            select(groupLink, moving: directions)
            XCTAssertTrue(discovery.waitForExistence(timeout: 8), app.debugDescription)
        }

        func goBack() {
            remote.press(.menu)
            XCTAssertTrue(home.waitForExistence(timeout: 8) && !discovery.exists, app.debugDescription)
            let nativeLanding = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                focused(featured) || focused(homeTab) || focused(groupLink)
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [nativeLanding], timeout: 6), .completed, app.debugDescription)
        }

        func refreshDirectory() {
            let directions: [XCUIRemote.Button] = focused(create)
                ? [.down]
                : [.up, .up, .down, .down, .up, .down]
            select(refresh, moving: directions)
        }

        func contains(_ name: String, in row: XCUIElement) -> Bool {
            row.label.contains(name) || row.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", name)).firstMatch.exists
        }

        func expectRows(friendPresent: Bool, enabled: Bool) {
            let match = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                selected.exists && other.exists && contains(initial.name, in: selected) && contains(initial.name, in: other)
                    && contains(initial.owner, in: selected) && contains(initial.neighbor, in: other)
                    && !contains(initial.neighbor, in: selected) && !contains(initial.owner, in: other)
                    && contains(initial.friend, in: selected) == friendPresent && !contains(initial.friend, in: other)
                    && !contains(initial.guest, in: selected) && !contains(initial.guest, in: other)
                    && selected.isEnabled == enabled && other.isEnabled == enabled
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [match], timeout: 7), .completed, app.debugDescription)
        }

        func tryCachedSelection() {
            XCTAssertFalse(selected.isEnabled, app.debugDescription)
            XCTAssertFalse(other.isEnabled, app.debugDescription)
            remote.press(.down)
            if focused(selected) || focused(other) { remote.press(.select) }
            XCTAssertTrue(discovery.exists && !leave.exists, app.debugDescription)
        }

        func expectIdleWithoutPlayback(_ receipt: Receipt) {
            XCTAssertEqual(receipt.stock.count, 2)
            XCTAssertEqual(receipt.stock[initial.selected]?.state, "Idle")
            XCTAssertEqual(receipt.stock[initial.other]?.state, "Idle")
            XCTAssertEqual(receipt.stock[initial.other]?.participants, [initial.neighbor])
            XCTAssertTrue(receipt.playback.isEmpty)
            XCTAssertTrue(receipt.otherWrites.isEmpty)
        }

        openDiscovery()
        expectRows(friendPresent: false, enabled: true)
        goBack()
        let passive = try await state()
        XCTAssertTrue(passive.membership.isEmpty)
        XCTAssertTrue(passive.lists.contains { read in
            read.authorized && read.groups?[initial.selected]?.participants == [initial.owner]
                && read.groups?[initial.other]?.participants == [initial.neighbor]
        })

        openDiscovery()
        expectRows(friendPresent: false, enabled: true)
        _ = try await state("hold-refresh")
        refreshDirectory()
        let held = try await observed("Stock listed the exact changed roster before the response reached the app.") {
            $0.heldList?.authorized == true
        }
        XCTAssertEqual(Set(held.heldList?.groups?[initial.selected]?.participants ?? []), Set([initial.owner, initial.friend]))
        XCTAssertEqual(held.heldList?.groups?[initial.other]?.participants, [initial.neighbor])
        expectRows(friendPresent: false, enabled: false)
        expectFocus(refresh)
        remote.press(.select)
        tryCachedSelection()
        XCTAssertTrue(focused(refresh) || focused(create), app.debugDescription)
        let whileHeld = try await state()
        XCTAssertEqual(whileHeld.lists.count, held.lists.count)
        XCTAssertTrue(whileHeld.membership.isEmpty)
        _ = try await state("release-refresh")
        expectRows(friendPresent: true, enabled: true)

        _ = try await state("deny-refresh")
        refreshDirectory()
        let denied = try await observed("Stock discovery was refused for this authorized viewer.") {
            $0.refusedLists.count == 1
        }
        XCTAssertEqual(denied.refusedLists.first?.status, 403)
        XCTAssertEqual(denied.refusedLists.first?.authorized, true)
        let failure = app.alerts.firstMatch
        XCTAssertTrue(failure.waitForExistence(timeout: 7), app.debugDescription)
        remote.press(.menu)
        XCTAssertTrue(failure.waitForNonExistence(timeout: 8) && discovery.exists, app.debugDescription)
        expectRows(friendPresent: true, enabled: false)
        tryCachedSelection()
        let afterRefusal = try await state()
        XCTAssertTrue(afterRefusal.membership.isEmpty)

        _ = try await state("allow-refresh")
        refreshDirectory()
        expectRows(friendPresent: true, enabled: true)
        select(selected, moving: [.down, .down, .down, .down, .up, .up, .down])
        XCTAssertTrue(leave.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@ AND label CONTAINS %@",
            initial.owner, initial.friend, initial.guest)).firstMatch.exists, app.debugDescription)
        let joined = try await observed("The exact idle group accepted the only authorized join.") {
            $0.membership.count == 1 && Set($0.stock[initial.selected]?.participants ?? []) == Set([initial.owner, initial.friend, initial.guest])
        }
        XCTAssertEqual(joined.membership.first?.group, initial.selected)
        XCTAssertEqual(joined.membership.first?.status, 204)
        XCTAssertEqual(joined.membership.first?.authorized, true)
        expectIdleWithoutPlayback(joined)
        expectFocus(reconnect)

        goBack()
        let returnedWhileJoined = try await state()
        XCTAssertEqual(returnedWhileJoined.membership.count, 1)
        XCTAssertTrue(returnedWhileJoined.stock[initial.selected]?.participants.contains(initial.guest) == true)
        openDiscovery()
        XCTAssertTrue(leave.waitForExistence(timeout: 8), app.debugDescription)
        expectFocus(reconnect)
        select(leave, moving: [.down, .down, .down, .up, .down])
        expectRows(friendPresent: true, enabled: true)
        expectFocus(refresh)
        for _ in 0..<2 where !focused(selected) { remote.press(.down) }
        expectFocus(selected)
        goBack()
        let final = try await state("finish")
        XCTAssertEqual(final.membership.map(\.path), ["/SyncPlay/Join", "/SyncPlay/Leave"])
        XCTAssertEqual(final.membership.map(\.status), [204, 204])
        XCTAssertTrue(final.membership.allSatisfy(\.authorized))
        XCTAssertEqual(Set(final.stock[initial.selected]?.participants ?? []), Set([initial.owner, initial.friend]))
        expectIdleWithoutPlayback(final)
    }
}

@MainActor
final class TVSyncPlayPlaybackUITests: XCTestCase {
    func testAppleTVConfirmsGroupQueueModesWithoutChangingPlayback() async throws {
        struct Receipt: Decodable {
            struct Group: Decodable {
                let id: String
                let participants: [String]
                let state: String

                enum CodingKeys: String, CodingKey {
                    case id = "GroupId", participants = "Participants", state = "State"
                }
            }

            struct Queue: Decodable {
                let group: String
                let ids: [String]
                let index: Int
                let repeatMode: String
                let shuffleMode: String

                enum CodingKeys: String, CodingKey {
                    case group, ids, index
                    case repeatMode = "repeat", shuffleMode = "shuffle"
                }
            }

            struct Event: Decodable {
                let path: String
                let status: Int
                let authorized: Bool
                let item: String?
                let session: String?
                let ticks: Int64?
                let paused: Bool?
                let occurrence: String?
                let requestedMode: String?
            }

            let id: String
            let item: String
            let title: String
            let owner: String
            let guest: String
            let events: [Event]
            let stock: Group
            let otherWrites: [String]
            let ownerQueue: Queue?
            let heldModes: [String: Queue]

            var modeChanges: [Event] { events.filter { ["/SyncPlay/SetRepeatMode", "/SyncPlay/SetShuffleMode"].contains($0.path) } }
            var starts: [Event] { events.filter { $0.path == "/Sessions/Playing" } }
            var progress: [Event] { events.filter { $0.path == "/Sessions/Playing/Progress" } }
        }

        let env = ProcessInfo.processInfo.environment
        guard env["MOONFIN_SYNCPLAY_QUEUE_FEATURE"] == "modes",
              let address = env["MOONFIN_SYNCPLAY_QUEUE_URL"], let url = URL(string: address), url.host() == "127.0.0.1",
              let userID = env["MOONFIN_SYNCPLAY_QUEUE_USER"], let key = env["MOONFIN_SYNCPLAY_QUEUE_KEY"] else {
            throw XCTSkip("Run with the signed stock Apple TV SyncPlay queue seed and separate owner.")
        }
        continueAfterFailure = false

        func state(_ action: String = "state") async throws -> Receipt {
            var request = URLRequest(url: url.appending(path: "fixture/" + action))
            request.httpMethod = action == "state" ? "GET" : "POST"
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }

        func observed(_ description: String, _ predicate: (Receipt) -> Bool) async throws -> Receipt {
            let deadline = ContinuousClock.now + .seconds(12)
            var receipt = try await state()
            while !predicate(receipt), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(150))
                receipt = try await state()
            }
            XCTAssertTrue(predicate(receipt), description)
            return receipt
        }

        let initial = try await state()
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "useThisProfile",
                               "-preferredStartupAccount", "jellyfin|\(address)|\(userID)",
                               "-alwaysAuthenticateSavedProfiles", "NO"]
        app.launch()
        defer { app.terminate() }

        func focused(_ control: XCUIElement) -> Bool {
            guard control.exists else { return false }
            return control.hasFocus || control.descendants(matching: .any).allElementsBoundByIndex.contains(where: \.hasFocus)
                || app.cells.containing(control.elementType, identifier: control.identifier)
                    .allElementsBoundByIndex.contains(where: \.hasFocus)
        }

        func expectFocus(_ control: XCUIElement, timeout: TimeInterval = 8,
                         file: StaticString = #filePath, line: UInt = #line) {
            let expectation = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in focused(control) }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: timeout), .completed, app.debugDescription,
                           file: file, line: line)
        }

        func select(_ control: XCUIElement, moving directions: [XCUIRemote.Button],
                    file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertTrue(control.waitForExistence(timeout: 12), app.debugDescription, file: file, line: line)
            for direction in directions where !focused(control) { remote.press(direction) }
            expectFocus(control, file: file, line: line)
            remote.press(.select)
        }

        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 15), app.debugDescription)
        let homeGroup = app.navigationBars["Home"].buttons["Watch Together"].firstMatch
        select(homeGroup, moving: [.down, .up, .right, .right, .down, .up, .right, .right])
        let settings = app.navigationBars["SyncPlay"]
        let join = app.buttons["syncPlay.join." + initial.id]
        XCTAssertTrue(settings.waitForExistence(timeout: 8), app.debugDescription)
        select(join, moving: [.down, .down, .down, .up])

        let viewers = Set([initial.owner, initial.guest])
        _ = try await observed("The stock group contains the exact owner and real JoinGroups guest.") {
            $0.stock.id == initial.id && Set($0.stock.participants) == viewers
        }

        let started = try await state("start")
        let original = try XCTUnwrap(started.ownerQueue?.ids)
        XCTAssertEqual(original.count, 3)
        XCTAssertEqual(Set(original).count, 3)
        let currentIndex = try XCTUnwrap(started.ownerQueue?.index)
        XCTAssertEqual(currentIndex, 1)
        let current = original[currentIndex]

        let initialPlayback = try await observed("The exact guest playback started paused at eight seconds.") {
            $0.starts.count == 1 && $0.progress.contains {
                $0.authorized && $0.item == initial.item && $0.paused == true && $0.ticks == 80_000_000
            } && $0.events.contains { $0.path == "/SyncPlay/Ready" && $0.authorized && $0.occurrence == current }
        }
        let session = try XCTUnwrap(initialPlayback.starts.first?.session)
        _ = try await state("prepare-paused")
        let playing = try await observed("The owner paused the exact original item before the guest queue edits.") {
            $0.stock.state == "Paused" && $0.progress.last?.authorized == true && $0.progress.last?.paused == true
        }
        let pausedTicks = try XCTUnwrap(playing.progress.last?.ticks)
        XCTAssertLessThan(abs(pausedTicks - 80_000_000), 20_000_000)

        let queue = app.buttons["syncPlay.transport.queue"]
        let sheet = app.navigationBars["Group Queue"]
        let repeatMenu = app.buttons["syncPlay.queue.repeat"].firstMatch
        let shuffleMenu = app.buttons["syncPlay.queue.shuffle"].firstMatch
        let pending = app.descendants(matching: .any)["syncPlay.queue.modeUpdating"].firstMatch
        let refusal = app.staticTexts["syncPlay.queue.modeError"]
        let groupToggle = app.buttons["syncPlay.transport.toggle"]
        let transportDirections: [XCUIRemote.Button] = [.down, .down, .right, .right, .right, .right, .down, .right]

        func openQueue() {
            select(queue, moving: transportDirections)
            XCTAssertTrue(sheet.waitForExistence(timeout: 8), app.debugDescription)
        }

        func focusMenu(_ control: XCUIElement) {
            XCTAssertTrue(control.waitForExistence(timeout: 6), app.debugDescription)
            for _ in 0..<7 where !focused(control) {
                let fromRepeat = control == shuffleMenu && focused(repeatMenu)
                remote.press(fromRepeat || focused(sheet.buttons["Done"].firstMatch) ? .down : .up)
            }
            expectFocus(control)
        }

        func menuAction(_ title: String) -> XCUIElement {
            app.otherElements.matching(NSPredicate(format: "label == %@", title)).firstMatch
        }

        func menuItemHasFocus(_ title: String) -> Bool {
            menuAction(title).hasFocus || app.cells.containing(.other, identifier: title)
                .allElementsBoundByIndex.contains(where: \.hasFocus)
        }

        func chooseMode(_ title: String, in control: XCUIElement) {
            focusMenu(control)
            remote.press(.select)
            XCTAssertTrue(menuAction(title).waitForExistence(timeout: 6), app.debugDescription)
            for _ in 0..<4 where !menuItemHasFocus(title) { remote.press(.down) }
            XCTAssertTrue(menuItemHasFocus(title), app.debugDescription)
            remote.press(.select)
        }

        func expectModes(repeat repeatValue: String, shuffle shuffleValue: String) {
            let expectation = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                repeatMenu.value as? String == repeatValue && shuffleMenu.value as? String == shuffleValue
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: 6), .completed, app.debugDescription)
        }

        func expectSamePlayback(_ receipt: Receipt, index: Int) {
            XCTAssertEqual(receipt.stock.id, initial.id)
            XCTAssertEqual(Set(receipt.stock.participants), viewers)
            XCTAssertEqual(receipt.stock.state, "Paused")
            XCTAssertEqual(receipt.ownerQueue?.group, initial.id)
            XCTAssertEqual(receipt.ownerQueue?.index, index)
            if let ownerQueue = receipt.ownerQueue {
                XCTAssertTrue(ownerQueue.ids.indices.contains(index))
                XCTAssertEqual(ownerQueue.ids[index], current)
                XCTAssertEqual(Set(ownerQueue.ids), Set(original))
            }
            XCTAssertEqual(receipt.starts.count, 1)
            XCTAssertTrue(receipt.otherWrites.isEmpty)
            XCTAssertFalse(receipt.events.contains {
                ["/SyncPlay/Leave", "/SyncPlay/Stop", "/SyncPlay/Pause", "/SyncPlay/Unpause", "/SyncPlay/Seek",
                 "/SyncPlay/MovePlaylistItem", "/SyncPlay/RemoveFromPlaylist", "/Sessions/Playing/Stopped"].contains($0.path)
            })
            XCTAssertTrue(receipt.progress.dropFirst(playing.progress.count - 1).allSatisfy {
                $0.authorized && $0.item == initial.item && $0.session == session && $0.paused == true
                    && abs(($0.ticks ?? 0) - pausedTicks) < 2_500_000
            })
        }

        func expectMode(_ action: String, count: Int, status: Int, value: String,
                        repeatMode: String, shuffleMode: String, index: Int) async throws -> Receipt {
            let receipt = try await observed("The exact authorized queue mode change, with independent stock readback.") {
                $0.modeChanges.count == count && $0.modeChanges.last?.status == status
                    && $0.ownerQueue?.repeatMode == repeatMode && $0.ownerQueue?.shuffleMode == shuffleMode
                    && (!action.hasPrefix("hold-") || $0.heldModes[action]?.index == index)
            }
            XCTAssertTrue(receipt.modeChanges.allSatisfy(\.authorized))
            XCTAssertEqual(receipt.modeChanges.last?.requestedMode, value)
            expectSamePlayback(receipt, index: index)
            return receipt
        }

        openQueue()
        expectModes(repeat: "Off", shuffle: "Disabled")
        focusMenu(repeatMenu)
        remote.press(.right)
        focusMenu(repeatMenu)
        remote.press(.select)
        XCTAssertTrue(menuAction("One").waitForExistence(timeout: 6), app.debugDescription)
        remote.press(.menu)
        XCTAssertTrue(menuAction("One").waitForNonExistence(timeout: 6), app.debugDescription)
        expectFocus(repeatMenu)
        chooseMode("Off", in: repeatMenu)
        let unchanged = try await state()
        XCTAssertTrue(unchanged.modeChanges.isEmpty)
        _ = try await state("hold-repeat")
        chooseMode("One", in: repeatMenu)
        _ = try await expectMode("hold-repeat", count: 1, status: 204, value: "RepeatOne",
                                 repeatMode: "RepeatOne", shuffleMode: "Sorted", index: 1)
        XCTAssertTrue(pending.exists && repeatMenu.isEnabled && shuffleMenu.isEnabled, app.debugDescription)
        XCTAssertEqual(repeatMenu.value as? String, "Off")
        XCTAssertEqual(shuffleMenu.value as? String, "Disabled")
        expectFocus(repeatMenu, timeout: 3)
        remote.press(.down)
        expectFocus(shuffleMenu, timeout: 2)
        XCTAssertTrue(pending.exists, app.debugDescription)
        _ = try await state("release-mode")
        XCTAssertTrue(pending.waitForNonExistence(timeout: 8), app.debugDescription)
        expectModes(repeat: "One", shuffle: "Disabled")
        expectFocus(shuffleMenu)

        _ = try await state("deny-all")
        chooseMode("All", in: repeatMenu)
        XCTAssertTrue(refusal.waitForExistence(timeout: 8), app.debugDescription)
        _ = try await expectMode("deny-all", count: 2, status: 403, value: "RepeatAll",
                                 repeatMode: "RepeatOne", shuffleMode: "Sorted", index: 1)
        expectModes(repeat: "One", shuffle: "Disabled")
        expectFocus(repeatMenu)

        _ = try await state("allow-all")
        chooseMode("All", in: repeatMenu)
        _ = try await expectMode("allow-all", count: 3, status: 204, value: "RepeatAll",
                                 repeatMode: "RepeatAll", shuffleMode: "Sorted", index: 1)
        expectModes(repeat: "All", shuffle: "Disabled")
        XCTAssertFalse(refusal.exists, app.debugDescription)

        _ = try await state("allow-off")
        chooseMode("Off", in: repeatMenu)
        _ = try await expectMode("allow-off", count: 4, status: 204, value: "RepeatNone",
                                 repeatMode: "RepeatNone", shuffleMode: "Sorted", index: 1)
        expectModes(repeat: "Off", shuffle: "Disabled")

        _ = try await state("hold-shuffle")
        chooseMode("Enabled", in: shuffleMenu)
        _ = try await expectMode("hold-shuffle", count: 5, status: 204, value: "Shuffle",
                                 repeatMode: "RepeatNone", shuffleMode: "Shuffle", index: 0)
        XCTAssertTrue(pending.exists && repeatMenu.isEnabled && shuffleMenu.isEnabled, app.debugDescription)
        XCTAssertEqual(shuffleMenu.value as? String, "Disabled")
        _ = try await state("release-mode")
        XCTAssertTrue(pending.waitForNonExistence(timeout: 8), app.debugDescription)
        expectModes(repeat: "Off", shuffle: "Enabled")

        expectFocus(shuffleMenu)

        _ = try await state("deny-sorted")
        chooseMode("Disabled", in: shuffleMenu)
        XCTAssertTrue(refusal.waitForExistence(timeout: 8), app.debugDescription)
        _ = try await expectMode("deny-sorted", count: 6, status: 403, value: "Sorted",
                                 repeatMode: "RepeatNone", shuffleMode: "Shuffle", index: 0)
        expectModes(repeat: "Off", shuffle: "Enabled")
        expectFocus(shuffleMenu)

        _ = try await state("allow-sorted")
        chooseMode("Disabled", in: shuffleMenu)
        let sorted = try await expectMode("allow-sorted", count: 7, status: 204, value: "Sorted",
                                          repeatMode: "RepeatNone", shuffleMode: "Sorted", index: 1)
        XCTAssertEqual(sorted.ownerQueue?.ids, original)
        expectModes(repeat: "Off", shuffle: "Disabled")
        XCTAssertFalse(refusal.exists, app.debugDescription)

        XCTAssertEqual(app.buttons["syncPlay.queue.item." + current].value as? String, "Now Playing")
        remote.press(.menu)
        XCTAssertTrue(sheet.waitForNonExistence(timeout: 8) && queue.exists && groupToggle.exists, app.debugDescription)
        expectFocus(queue)
        openQueue()
        expectModes(repeat: "Off", shuffle: "Disabled")
        let finished = try await state("finish")
        XCTAssertEqual(finished.modeChanges.map(\.status), [204, 403, 204, 204, 204, 403, 204])
        XCTAssertEqual(finished.modeChanges.map(\.path), Array(repeating: "/SyncPlay/SetRepeatMode", count: 4)
                       + Array(repeating: "/SyncPlay/SetShuffleMode", count: 3))
        expectSamePlayback(finished, index: 1)
    }

    func testAppleTVEditsOnlyTheExactUpcomingSyncPlayDuplicate() async throws {
        struct Receipt: Decodable {
            struct Group: Decodable {
                let id: String
                let participants: [String]
                let state: String

                enum CodingKeys: String, CodingKey {
                    case id = "GroupId", participants = "Participants", state = "State"
                }
            }

            struct Queue: Decodable {
                let group: String
                let ids: [String]
                let index: Int
            }

            struct Event: Decodable {
                let path: String
                let status: Int
                let authorized: Bool
                let item: String?
                let session: String?
                let ticks: Int64?
                let paused: Bool?
                let occurrence: String?
                let index: Int?
                let removals: [String]?
                let clear: Bool?
                let clearPlaying: Bool?
            }

            let id: String
            let item: String
            let title: String
            let owner: String
            let guest: String
            let events: [Event]
            let stock: Group
            let otherWrites: [String]
            let ownerQueue: Queue?
            let heldQueue: Queue?
            let target: String?

            var edits: [Event] { events.filter { ["/SyncPlay/MovePlaylistItem", "/SyncPlay/RemoveFromPlaylist"].contains($0.path) } }
            var starts: [Event] { events.filter { $0.path == "/Sessions/Playing" } }
            var progress: [Event] { events.filter { $0.path == "/Sessions/Playing/Progress" } }
        }

        let env = ProcessInfo.processInfo.environment
        guard let address = env["MOONFIN_SYNCPLAY_QUEUE_URL"], let url = URL(string: address), url.host() == "127.0.0.1",
              let userID = env["MOONFIN_SYNCPLAY_QUEUE_USER"], let key = env["MOONFIN_SYNCPLAY_QUEUE_KEY"] else {
            throw XCTSkip("Run with the signed stock Apple TV SyncPlay queue seed and separate owner.")
        }
        continueAfterFailure = false

        func state(_ action: String = "state") async throws -> Receipt {
            var request = URLRequest(url: url.appending(path: "fixture/" + action))
            request.httpMethod = action == "state" ? "GET" : "POST"
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }

        func observed(_ description: String, _ predicate: (Receipt) -> Bool) async throws -> Receipt {
            let deadline = ContinuousClock.now + .seconds(12)
            var receipt = try await state()
            while !predicate(receipt), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(150))
                receipt = try await state()
            }
            XCTAssertTrue(predicate(receipt), description)
            return receipt
        }

        let initial = try await state()
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "useThisProfile",
                               "-preferredStartupAccount", "jellyfin|\(address)|\(userID)",
                               "-alwaysAuthenticateSavedProfiles", "NO"]
        app.launch()
        defer { app.terminate() }

        func focused(_ control: XCUIElement) -> Bool {
            guard control.exists else { return false }
            return control.hasFocus || control.descendants(matching: .any).allElementsBoundByIndex.contains(where: \.hasFocus)
                || app.cells.containing(control.elementType, identifier: control.identifier)
                    .allElementsBoundByIndex.contains(where: \.hasFocus)
        }

        func expectFocus(_ control: XCUIElement, timeout: TimeInterval = 8,
                         file: StaticString = #filePath, line: UInt = #line) {
            let expectation = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in focused(control) }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: timeout), .completed, app.debugDescription,
                           file: file, line: line)
        }

        func select(_ control: XCUIElement, moving directions: [XCUIRemote.Button],
                    file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertTrue(control.waitForExistence(timeout: 12), app.debugDescription, file: file, line: line)
            for direction in directions where !focused(control) { remote.press(direction) }
            expectFocus(control, file: file, line: line)
            remote.press(.select)
        }

        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 15), app.debugDescription)
        let homeGroup = app.navigationBars["Home"].buttons["Watch Together"].firstMatch
        select(homeGroup, moving: [.down, .up, .right, .right, .down, .up, .right, .right])
        let settings = app.navigationBars["SyncPlay"]
        let join = app.buttons["syncPlay.join." + initial.id]
        XCTAssertTrue(settings.waitForExistence(timeout: 8), app.debugDescription)
        select(join, moving: [.down, .down, .down, .up])

        let viewers = Set([initial.owner, initial.guest])
        _ = try await observed("The stock group contains the exact owner and real JoinGroups guest.") {
            $0.stock.id == initial.id && Set($0.stock.participants) == viewers
        }

        let started = try await state("start")
        let original = try XCTUnwrap(started.ownerQueue?.ids)
        XCTAssertEqual(original.count, 3)
        XCTAssertEqual(Set(original).count, 3)
        let current = original[0]
        let other = original[1]
        let target = original[2]
        let moved = [current, target, other]
        let remaining = [current, other]

        let initialPlayback = try await observed("The exact guest playback started paused at eight seconds.") {
            $0.starts.count == 1 && $0.progress.contains {
                $0.authorized && $0.item == initial.item && $0.paused == true && $0.ticks == 80_000_000
            } && $0.events.contains { $0.path == "/SyncPlay/Ready" && $0.authorized && $0.occurrence == current }
        }
        let session = try XCTUnwrap(initialPlayback.starts.first?.session)
        _ = try await state("prepare-paused")
        let playing = try await observed("The owner paused the exact original item before the guest queue edits.") {
            $0.stock.state == "Paused" && $0.progress.last?.authorized == true && $0.progress.last?.paused == true
        }
        let pausedTicks = try XCTUnwrap(playing.progress.last?.ticks)
        XCTAssertLessThan(abs(pausedTicks - 80_000_000), 20_000_000)

        let queue = app.buttons["syncPlay.transport.queue"]
        let sheet = app.navigationBars["Group Queue"]
        let pending = app.descendants(matching: .any)["syncPlay.queue.updating"].firstMatch
        let refusal = app.staticTexts["syncPlay.queue.editError"]
        let groupToggle = app.buttons["syncPlay.transport.toggle"]
        let transportDirections: [XCUIRemote.Button] = [.down, .down, .right, .right, .right, .right, .down, .right]

        func option(_ id: String) -> XCUIElement { app.buttons["syncPlay.queue.options." + id].firstMatch }
        func row(_ id: String) -> XCUIElement { app.buttons["syncPlay.queue.item." + id].firstMatch }

        func expectOrder(_ ids: [String]) {
            for (index, id) in ids.enumerated() {
                let value = index == 0 ? "Now Playing" : String(index + 1)
                let expectation = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                    let occurrence = row(id)
                    return occurrence.exists && occurrence.label.contains(initial.title) && occurrence.value as? String == value
                }, object: nil)
                XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: 6), .completed, app.debugDescription)
            }
        }

        func openQueue() {
            select(queue, moving: transportDirections)
            XCTAssertTrue(sheet.waitForExistence(timeout: 8), app.debugDescription)
        }

        func focusOptions(_ id: String) {
            let control = option(id)
            for _ in 0..<10 where !focused(control) {
                if focused(row(id)) {
                    remote.press(.right)
                    break
                }
                let focusedID = [current, other, target].first { focused(row($0)) || focused(option($0)) }
                if let focusedID {
                    remote.press(row(focusedID).frame.midY < row(id).frame.midY ? .down : .up)
                } else {
                    remote.press(focused(app.buttons["syncPlay.queue.clear"]) ? .up : .down)
                }
            }
            expectFocus(control)
        }

        func menuAction(_ name: String) -> XCUIElement {
            app.otherElements.matching(NSPredicate(format: "label == %@", name)).firstMatch
        }

        func menuItemHasFocus(_ name: String) -> Bool {
            menuAction(name).hasFocus || app.cells.containing(.other, identifier: name)
                .allElementsBoundByIndex.contains(where: \.hasFocus)
        }

        func choose(_ name: String) {
            focusOptions(target)
            remote.press(.select)
            XCTAssertTrue(menuAction(name).waitForExistence(timeout: 6), app.debugDescription)
            for _ in 0..<3 where !menuItemHasFocus(name) { remote.press(.down) }
            XCTAssertTrue(menuItemHasFocus(name), app.debugDescription)
            remote.press(.select)
        }

        func expectSamePlayback(_ receipt: Receipt, order: [String]) {
            XCTAssertEqual(receipt.stock.id, initial.id)
            XCTAssertEqual(Set(receipt.stock.participants), viewers)
            XCTAssertEqual(receipt.stock.state, "Paused")
            XCTAssertEqual(receipt.ownerQueue?.group, initial.id)
            XCTAssertEqual(receipt.ownerQueue?.ids, order)
            XCTAssertEqual(receipt.ownerQueue?.index, 0)
            XCTAssertEqual(receipt.starts.count, 1)
            XCTAssertTrue(receipt.otherWrites.isEmpty)
            XCTAssertFalse(receipt.events.contains {
                ["/SyncPlay/Leave", "/SyncPlay/Stop", "/SyncPlay/Pause", "/SyncPlay/Unpause", "/SyncPlay/Seek",
                 "/SyncPlay/SetNewQueue", "/Sessions/Playing/Stopped"].contains($0.path)
            })
            let samples = receipt.progress.dropFirst(playing.progress.count - 1)
            XCTAssertTrue(samples.allSatisfy {
                $0.authorized && $0.item == initial.item && $0.session == session && $0.paused == true
                    && abs(($0.ticks ?? 0) - pausedTicks) < 2_500_000
            })
        }

        openQueue()
        expectOrder(original)
        focusOptions(target)
        remote.press(.select)
        XCTAssertTrue(menuAction("Move Up").waitForExistence(timeout: 6), app.debugDescription)
        remote.press(.menu)
        XCTAssertTrue(menuAction("Move Up").waitForNonExistence(timeout: 6), app.debugDescription)
        expectFocus(option(target))
        let beforeMove = try await state("hold-move")
        XCTAssertTrue(beforeMove.edits.isEmpty)
        XCTAssertEqual(beforeMove.target, target)

        choose("Move Up")
        let held = try await observed("Stock owner confirmed the exact move while the guest broadcast remains held.") {
            $0.edits.count == 1 && $0.edits.first?.status == 204 && $0.ownerQueue?.ids == moved && $0.heldQueue?.ids == moved
        }
        XCTAssertEqual(held.edits.first?.path, "/SyncPlay/MovePlaylistItem")
        XCTAssertEqual(held.edits.first?.occurrence, target)
        XCTAssertEqual(held.edits.first?.index, 1)
        XCTAssertTrue(held.edits.first?.authorized == true)
        XCTAssertTrue(pending.exists && option(target).isEnabled, app.debugDescription)
        XCTAssertEqual(row(target).value as? String, "3")
        XCTAssertEqual(row(other).value as? String, "2")
        expectFocus(option(target), timeout: 3)
        remote.press(.up)
        expectFocus(option(other), timeout: 2)
        XCTAssertTrue(pending.exists, app.debugDescription)
        _ = try await state("release-move")
        XCTAssertTrue(pending.waitForNonExistence(timeout: 8), app.debugDescription)
        expectOrder(moved)
        expectFocus(option(other))
        expectSamePlayback(held, order: moved)

        _ = try await state("allow-move")
        choose("Move Down")
        let down = try await observed("The same duplicate returned to its exact former position.") {
            $0.edits.count == 2 && $0.edits.last?.status == 204 && $0.ownerQueue?.ids == original
        }
        XCTAssertEqual(down.edits.last?.occurrence, target)
        XCTAssertEqual(down.edits.last?.index, 2)
        XCTAssertTrue(pending.waitForNonExistence(timeout: 8), app.debugDescription)
        expectOrder(original)
        expectFocus(option(target))
        expectSamePlayback(down, order: original)

        _ = try await state("deny-remove")
        choose("Remove from Queue")
        XCTAssertTrue(refusal.waitForExistence(timeout: 8), app.debugDescription)
        let refused = try await state()
        XCTAssertEqual(refused.edits.map(\.status), [204, 204, 403])
        XCTAssertEqual(refused.edits.last?.removals, [target])
        XCTAssertTrue(pending.waitForNonExistence(timeout: 8), app.debugDescription)
        expectOrder(original)
        expectFocus(option(target))
        expectSamePlayback(refused, order: original)

        _ = try await state("allow-remove")
        choose("Remove from Queue")
        let removed = try await observed("The stock owner now sees only the current occurrence and the untouched duplicate.") {
            $0.edits.count == 4 && $0.edits.last?.status == 204 && $0.ownerQueue?.ids == remaining
        }
        XCTAssertEqual(removed.edits.last?.removals, [target])
        XCTAssertEqual(removed.edits.last?.clear, false)
        XCTAssertEqual(removed.edits.last?.clearPlaying, false)
        XCTAssertTrue(removed.edits.allSatisfy(\.authorized))
        XCTAssertTrue(row(target).waitForNonExistence(timeout: 8) && !pending.exists && !refusal.exists, app.debugDescription)
        expectOrder(remaining)
        expectFocus(option(other))
        expectSamePlayback(removed, order: remaining)

        remote.press(.menu)
        XCTAssertTrue(sheet.waitForNonExistence(timeout: 8) && queue.exists && groupToggle.exists, app.debugDescription)
        expectFocus(queue)
        openQueue()
        expectOrder(remaining)
        expectSamePlayback(try await state("finish"), order: remaining)
    }

    // The pinned Apple TV switch changes only the current SyncPlay member's wait preference.
    func testAppleTVConfirmsIgnoreWaitForOnlyTheCurrentSyncPlayMember() async throws {
        struct Receipt: Decodable {
            struct StockGroup: Decodable {
                let id: String
                let participants: [String]
                let state: String

                enum CodingKeys: String, CodingKey {
                    case id = "GroupId", participants = "Participants", state = "State"
                }
            }

            struct Event: Decodable {
                let path: String
                let status: Int
                let authorized: Bool
                let item: String?
                let session: String?
                let ticks: Int64?
                let paused: Bool?
                let occurrence: String?
                let ignoreWait: Bool?
            }

            let id: String
            let name: String
            let item: String
            let owner: String
            let guest: String
            let events: [Event]
            let stock: StockGroup
            let otherWrites: [String]

            var changes: [Event] { events.filter { $0.path == "/SyncPlay/SetIgnoreWait" } }
            var starts: [Event] { events.filter { $0.path == "/Sessions/Playing" } }
            var progress: [Event] { events.filter { $0.path == "/Sessions/Playing/Progress" } }
        }

        let env = ProcessInfo.processInfo.environment
        guard let address = env["MOONFIN_SYNCPLAY_IGNORE_WAIT_URL"], let url = URL(string: address), url.host() == "127.0.0.1",
              let userID = env["MOONFIN_SYNCPLAY_IGNORE_WAIT_USER"], let key = env["MOONFIN_SYNCPLAY_IGNORE_WAIT_KEY"] else {
            throw XCTSkip("Run with the signed stock Apple TV SyncPlay seed and separate owner.")
        }
        continueAfterFailure = false

        func state(_ action: String = "state") async throws -> Receipt {
            var request = URLRequest(url: url.appending(path: "fixture/" + action))
            request.httpMethod = action == "state" ? "GET" : "POST"
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }

        func observed(_ description: String, _ predicate: (Receipt) -> Bool) async throws -> Receipt {
            let deadline = ContinuousClock.now + .seconds(12)
            var current = try await state()
            while !predicate(current), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(150))
                current = try await state()
            }
            XCTAssertTrue(predicate(current), description)
            return current
        }

        let initial = try await state()
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "useThisProfile",
                               "-preferredStartupAccount", "jellyfin|\(address)|\(userID)",
                               "-alwaysAuthenticateSavedProfiles", "NO"]
        app.launch()
        defer { app.terminate() }

        func focused(_ control: XCUIElement) -> Bool {
            guard control.exists else { return false }
            return control.hasFocus || control.descendants(matching: .any).allElementsBoundByIndex.contains(where: \.hasFocus)
                || app.cells.containing(control.elementType, identifier: control.identifier)
                    .allElementsBoundByIndex.contains(where: \.hasFocus)
        }

        func expectFocus(_ control: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
            let expectation = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in focused(control) }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: 8), .completed, app.debugDescription,
                           file: file, line: line)
        }

        func select(_ control: XCUIElement, moving directions: [XCUIRemote.Button],
                    file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertTrue(control.waitForExistence(timeout: 12), app.debugDescription, file: file, line: line)
            for direction in directions where !focused(control) { remote.press(direction) }
            expectFocus(control, file: file, line: line)
            remote.press(.select)
        }

        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 15), app.debugDescription)
        let homeGroup = app.navigationBars["Home"].buttons["Watch Together"].firstMatch
        select(homeGroup, moving: [.down, .up, .right, .right, .down, .up, .right, .right])
        let settings = app.navigationBars["SyncPlay"]
        let join = app.buttons["syncPlay.join." + initial.id]
        XCTAssertTrue(settings.waitForExistence(timeout: 8), app.debugDescription)
        select(join, moving: [.down, .down, .down, .up])

        let expectedUsers = Set([initial.owner, initial.guest])
        _ = try await observed("The stock owner and the exact JoinGroups Apple TV viewer are in the same group.") {
            $0.stock.id == initial.id && Set($0.stock.participants) == expectedUsers
        }
        _ = try await state("start")

        let group = app.buttons["syncPlay.player.group"]
        let queue = app.buttons["syncPlay.transport.queue"]
        let groupToggle = app.buttons["syncPlay.transport.toggle"]
        let sheet = app.navigationBars["SyncPlay Group"]
        let toggle = app.switches["syncPlay.player.ignoreWait"]
        let refusal = app.staticTexts["syncPlay.player.ignoreWaitError"]
        let transportDirections: [XCUIRemote.Button] = [.down, .down, .right, .right, .right, .right, .down, .right]
        XCTAssertTrue(group.waitForExistence(timeout: 20) && queue.exists && groupToggle.exists, app.debugDescription)

        let initialPlayback = try await observed("The exact group occurrence is paused at eight seconds on this Apple TV.") {
            $0.starts.count == 1 && $0.progress.contains {
                $0.authorized && $0.item == initial.item && $0.paused == true && $0.ticks == 80_000_000
            } && $0.events.contains { $0.path == "/SyncPlay/Ready" && $0.authorized && $0.occurrence != nil }
        }
        let session = try XCTUnwrap(initialPlayback.starts.first?.session)
        _ = try await state("prepare-paused")
        let playing = try await observed("The local Apple TV and stock owner have the exact paused fixture.") {
            $0.stock.state == "Paused" && $0.progress.last?.authorized == true && $0.progress.last?.paused == true
        }
        let pausedTicks = try XCTUnwrap(playing.progress.last?.ticks)
        XCTAssertLessThan(abs(pausedTicks - 80_000_000), 20_000_000)

        func expectToggle(_ value: String) {
            let expectation = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                toggle.exists && toggle.isEnabled && toggle.value as? String == value
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: 6), .completed, app.debugDescription)
        }

        func openGroup(confirmedValue: String) {
            select(group, moving: transportDirections)
            XCTAssertTrue(sheet.waitForExistence(timeout: 8), app.debugDescription)
            let title = app.staticTexts.matching(NSPredicate(format: "label IN %@", [initial.name, "Group, " + initial.name]))
            XCTAssertTrue(title.firstMatch.exists, app.debugDescription)
            expectToggle(confirmedValue)
        }

        func closeGroup() {
            remote.press(.menu)
            XCTAssertTrue(sheet.waitForNonExistence(timeout: 8) && groupToggle.exists && queue.exists, app.debugDescription)
            expectFocus(group)
        }

        func expectSamePlayback(_ receipt: Receipt) {
            XCTAssertEqual(receipt.stock.id, initial.id)
            XCTAssertEqual(Set(receipt.stock.participants), expectedUsers)
            XCTAssertEqual(receipt.stock.state, "Paused")
            XCTAssertEqual(receipt.starts.count, 1)
            XCTAssertTrue(receipt.otherWrites.isEmpty)
            XCTAssertFalse(receipt.events.contains {
                ["/SyncPlay/Leave", "/SyncPlay/Stop", "/SyncPlay/Pause", "/SyncPlay/Unpause", "/SyncPlay/Seek",
                 "/SyncPlay/SetNewQueue", "/Sessions/Playing/Stopped"].contains($0.path)
            })
            let settledReports = receipt.progress.dropFirst(playing.progress.count - 1)
            XCTAssertTrue(settledReports.allSatisfy {
                $0.authorized && $0.item == initial.item && $0.session == session && $0.paused == true
                    && abs(($0.ticks ?? 0) - pausedTicks) < 2_500_000
            })
        }

        openGroup(confirmedValue: "0")
        let baseline = try await state("hold-enable")
        XCTAssertTrue(baseline.changes.isEmpty)
        expectSamePlayback(baseline)

        select(toggle, moving: [.down, .down, .up, .down])
        let held = try await observed("Stock accepted one authorized ON before its acknowledgement reached the Apple TV.") {
            $0.changes.contains { $0.authorized && $0.ignoreWait == true && $0.status == 204 }
        }
        XCTAssertEqual(held.changes.count, 1)
        XCTAssertTrue(toggle.exists && !toggle.isEnabled && toggle.value as? String == "0", app.debugDescription)
        remote.press(.select)
        let released = try await state("release-enable")
        XCTAssertTrue(sheet.exists, app.debugDescription)
        XCTAssertEqual(released.changes.count, 1)
        expectSamePlayback(released)
        expectToggle("1")
        closeGroup()
        openGroup(confirmedValue: "1")

        _ = try await state("deny-disable")
        select(toggle, moving: [.down, .down, .up, .down])
        XCTAssertTrue(refusal.waitForExistence(timeout: 8), app.debugDescription)
        expectToggle("1")
        let refused = try await state()
        XCTAssertEqual(refused.changes.map(\.status), [204, 403])
        XCTAssertEqual(refused.changes.compactMap(\.ignoreWait), [true, false])
        expectSamePlayback(refused)

        _ = try await state("allow-disable")
        select(toggle, moving: [.up, .down, .up, .down])
        expectToggle("0")
        XCTAssertFalse(refusal.exists, app.debugDescription)
        closeGroup()
        openGroup(confirmedValue: "0")
        closeGroup()
        let final = try await state("finish")
        XCTAssertEqual(final.changes.map(\.status), [204, 403, 204])
        XCTAssertEqual(final.changes.compactMap(\.ignoreWait), [true, false, false])
        XCTAssertTrue(final.changes.allSatisfy(\.authorized))
        expectSamePlayback(final)
    }

    // The pinned Siri Remote sheet can leave SyncPlay and keep playing the same local item.
    func testAppleTVLeavesSyncPlayAndKeepsTheExactLocalPlayer() async throws {
        struct Receipt: Decodable {
            struct StockGroup: Decodable {
                let id: String
                let participants: [String]

                enum CodingKeys: String, CodingKey {
                    case id = "GroupId", participants = "Participants"
                }
            }

            struct Event: Decodable {
                let path: String
                let status: Int
                let authorized: Bool
                let item: String?
                let session: String?
                let ticks: Int64?
                let paused: Bool?
                let occurrence: String?
            }

            let id: String
            let name: String
            let item: String
            let owner: String
            let guest: String
            let events: [Event]
            let ownerSeeks: [Int64]
            let stock: StockGroup

            var leaves: [Event] { events.filter { $0.path == "/SyncPlay/Leave" } }
            var starts: [Event] { events.filter { $0.path == "/Sessions/Playing" } }
            var stops: [Event] { events.filter { $0.path == "/Sessions/Playing/Stopped" } }
            var groupTransport: [Event] {
                events.filter { ["/SyncPlay/Stop", "/SyncPlay/Pause", "/SyncPlay/Unpause", "/SyncPlay/Seek",
                                 "/SyncPlay/SetNewQueue"].contains($0.path) }
            }
        }

        let env = ProcessInfo.processInfo.environment
        guard let address = env["MOONFIN_SYNCPLAY_LEAVE_URL"], let url = URL(string: address), url.host() == "127.0.0.1",
              let userID = env["MOONFIN_SYNCPLAY_LEAVE_USER"], let key = env["MOONFIN_SYNCPLAY_LEAVE_KEY"] else {
            throw XCTSkip("Run with the signed stock Jellyfin Apple TV SyncPlay guest seed and separate owner.")
        }
        continueAfterFailure = false

        func state(_ action: String = "state") async throws -> Receipt {
            var request = URLRequest(url: url.appending(path: "fixture/" + action))
            request.httpMethod = action == "state" ? "GET" : "POST"
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }

        func observed(_ description: String, _ predicate: (Receipt) -> Bool) async throws -> Receipt {
            let deadline = ContinuousClock.now + .seconds(14)
            var current = try await state()
            while !predicate(current), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(200))
                current = try await state()
            }
            XCTAssertTrue(predicate(current), description)
            return current
        }

        let initial = try await state()
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "useThisProfile",
                               "-preferredStartupAccount", "jellyfin|\(address)|\(userID)",
                               "-alwaysAuthenticateSavedProfiles", "NO"]
        app.launch()
        defer { app.terminate() }

        func focused(_ control: XCUIElement) -> Bool {
            guard control.exists else { return false }
            return control.hasFocus || control.descendants(matching: .any).allElementsBoundByIndex.contains(where: \.hasFocus)
                || app.cells.containing(control.elementType, identifier: control.identifier)
                    .allElementsBoundByIndex.contains(where: \.hasFocus)
        }

        func expectFocus(_ control: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
            let expectation = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in focused(control) }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: 8), .completed, app.debugDescription,
                           file: file, line: line)
        }

        func select(_ control: XCUIElement, moving directions: [XCUIRemote.Button],
                    file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertTrue(control.waitForExistence(timeout: 12), app.debugDescription, file: file, line: line)
            for direction in directions where !focused(control) { remote.press(direction) }
            expectFocus(control, file: file, line: line)
            remote.press(.select)
        }

        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 15), app.debugDescription)
        let homeGroup = app.navigationBars["Home"].buttons["Watch Together"].firstMatch
        select(homeGroup, moving: [.down, .up, .right, .right, .down, .up, .right, .right])
        let settings = app.navigationBars["SyncPlay"]
        let join = app.buttons["syncPlay.join." + initial.id]
        XCTAssertTrue(settings.waitForExistence(timeout: 8), app.debugDescription)
        select(join, moving: [.down, .down, .down, .up])
        _ = try await observed("Stock group has the exact Apple TV guest and separate owner.") {
            $0.stock.id == initial.id && Set($0.stock.participants) == Set([initial.owner, initial.guest])
        }
        _ = try await state("start")

        let group = app.buttons["syncPlay.player.group"]
        let queue = app.buttons["syncPlay.transport.queue"]
        let groupToggle = app.buttons["syncPlay.transport.toggle"]
        let sheet = app.navigationBars["SyncPlay Group"]
        let leave = app.buttons["syncPlay.player.leave"]
        let transportDirections: [XCUIRemote.Button] = [.down, .down, .right, .right, .right, .right, .down, .right]
        XCTAssertTrue(group.waitForExistence(timeout: 20) && queue.exists && groupToggle.exists, app.debugDescription)
        _ = try await observed("The guest started the stock item and reported Ready for its exact group occurrence.") {
            $0.starts.contains { $0.authorized && $0.item == initial.item && $0.session != nil }
                && $0.events.contains { $0.path == "/SyncPlay/Ready" && $0.authorized && $0.occurrence != nil && (200..<300).contains($0.status) }
        }
        _ = try await state("pause")

        func progress(_ event: Receipt.Event, paused: Bool, session: String? = nil) -> Bool {
            event.path == "/Sessions/Playing/Progress" && event.authorized && event.item == initial.item
                && event.paused == paused && (session == nil || event.session == session)
        }

        let ready = try await observed("The exact Apple TV guest player is paused at eight seconds.") {
            $0.stock.id == initial.id && Set($0.stock.participants) == Set([initial.owner, initial.guest])
                && $0.events.contains { progress($0, paused: true) && abs(($0.ticks ?? 0) - 80_000_000) < 10_000_000 }
        }
        XCTAssertEqual(ready.starts.count, 1)
        let session = try XCTUnwrap(ready.starts.first?.session)

        func openGroup() {
            select(group, moving: transportDirections)
            XCTAssertTrue(sheet.waitForExistence(timeout: 8) && leave.exists, app.debugDescription)
            let title = app.staticTexts.matching(NSPredicate(format: "label IN %@", [initial.name, "Group, " + initial.name]))
            XCTAssertTrue(title.firstMatch.exists, app.debugDescription)
            for viewer in [initial.owner, initial.guest] {
                XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", viewer)).firstMatch.exists,
                              app.debugDescription)
            }
            XCTAssertTrue(app.switches["syncPlay.player.ignoreWait"].exists, app.debugDescription)
        }

        openGroup()
        remote.press(.menu)
        XCTAssertTrue(sheet.waitForNonExistence(timeout: 8) && groupToggle.exists, app.debugDescription)
        expectFocus(group)

        select(queue, moving: [.left])
        let queueSheet = app.navigationBars["Group Queue"]
        XCTAssertTrue(queueSheet.waitForExistence(timeout: 8), app.debugDescription)
        remote.press(.menu)
        XCTAssertTrue(queueSheet.waitForNonExistence(timeout: 8) && groupToggle.exists, app.debugDescription)
        let passive = try await state()
        XCTAssertTrue(passive.leaves.isEmpty && passive.stops.isEmpty && passive.groupTransport.isEmpty)
        XCTAssertEqual(Set(passive.stock.participants), Set([initial.owner, initial.guest]))

        openGroup()
        _ = try await state("deny")
        select(leave, moving: [.down, .down, .down, .up, .down])
        XCTAssertTrue(app.staticTexts["syncPlay.player.leaveError"].waitForExistence(timeout: 8), app.debugDescription)
        let refused = try await state()
        XCTAssertTrue(sheet.exists && leave.isEnabled, app.debugDescription)
        XCTAssertEqual(refused.leaves.map(\.status), [403])
        XCTAssertEqual(Set(refused.stock.participants), Set([initial.owner, initial.guest]))
        XCTAssertTrue(refused.stops.isEmpty && refused.groupTransport.isEmpty)
        _ = try await state("allow")

        select(leave, moving: [.down, .down, .up, .down])
        XCTAssertTrue(sheet.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(group.waitForNonExistence(timeout: 8) && !queue.exists && !groupToggle.exists, app.debugDescription)
        let detached = try await observed("Stock acknowledges one guest Leave and preserves the exact owner/group.") {
            $0.stock.id == initial.id && $0.stock.participants == [initial.owner]
                && $0.leaves.contains { $0.authorized && (200..<300).contains($0.status) }
        }
        XCTAssertEqual(detached.leaves.count, 2)
        XCTAssertTrue(detached.leaves.allSatisfy(\.authorized) && detached.groupTransport.isEmpty && detached.stops.isEmpty)
        XCTAssertEqual(detached.starts.count, 1)
        let peerSeek = try await state("owner-seek")

        remote.press(.playPause)
        let resumed = try await observed("The first bare Play/Pause resumes local playback at the same eight-second source.") {
            $0.events.dropFirst(peerSeek.events.count).contains {
                progress($0, paused: false, session: session) && abs(($0.ticks ?? 0) - 80_000_000) < 15_000_000
            }
        }
        remote.press(.playPause)
        let paused = try await observed("A second bare Play/Pause pauses only that local playback session.") {
            $0.events.dropFirst(resumed.events.count).contains { progress($0, paused: true, session: session) }
        }
        let localPause = try XCTUnwrap(paused.events.dropFirst(resumed.events.count).first {
            progress($0, paused: true, session: session)
        })
        let localTicks = try XCTUnwrap(localPause.ticks)
        XCTAssertLessThan(abs(localTicks - 80_000_000), 30_000_000)

        remote.press(.menu)
        let stopped = try await observed("One bare Menu stops only the original local session and returns to the group list.") {
            $0.stops.count == 1 && $0.stops[0].session == session && $0.stops[0].item == initial.item
        }
        XCTAssertEqual(stopped.starts.count, 1)
        XCTAssertEqual(stopped.leaves.count, 2)
        XCTAssertEqual(stopped.ownerSeeks, [80_000_000, 160_000_000])
        XCTAssertEqual(stopped.stock.participants, [initial.owner])
        let final = try XCTUnwrap(stopped.stops.first)
        XCTAssertTrue(final.authorized && (200..<300).contains(final.status))
        XCTAssertEqual(Double(try XCTUnwrap(final.ticks)) / 10_000_000, Double(localTicks) / 10_000_000, accuracy: 0.75)
        let reports = stopped.events.dropFirst(peerSeek.events.count)
            .filter { $0.path == "/Sessions/Playing/Progress" && $0.authorized && $0.session == session }
            .compactMap(\.paused)
        let firstResume = try XCTUnwrap(reports.firstIndex(of: false))
        var localStates: [Bool] = []
        for paused in reports[firstResume...] where localStates.last != paused { localStates.append(paused) }
        XCTAssertEqual(localStates, [false, true], "The two bare remote presses must not dispatch twice.")
        XCTAssertTrue(stopped.groupTransport.isEmpty)
        XCTAssertTrue(settings.waitForExistence(timeout: 8), app.debugDescription)
    }
}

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
@MainActor
final class TVJellyfinAlbumBrowsingUITests: XCTestCase {
    func testAppleTVAddsOnlyTheExactPlayingJellyfinAudioToOwnedPrivateMusicPlaylist() async throws {
        struct Receipt: Decodable {
            struct List: Decodable { let id: String; let title: String }
            struct Entry: Decodable, Equatable { let id: String; let type: String; let entry: String }
            struct Read: Decodable { let path: String; let status: Int; let authorized: Bool; let exactViewer: Bool; let start: String? }
            struct Write: Decodable { let path: String; let items: [String]; let authorized: Bool; let status: Int }
            struct Event: Decodable {
                let path: String
                let item: String?
                let session: String?
                let status: Int
                let authorized: Bool
                let ticks: Int64?
                let paused: Bool?
                let muted: Bool?
                let volume: Int?
                let method: String?
            }
            let viewerID: String
            let album: String
            let active: String
            let destination: List
            let stale: List
            let mixed: List
            let `public`: List
            let peer: List
            let initial: [String: [Entry]]
            let writes: [Write]
            let events: [Event]
            let playlistReads: [Read]
            let unexpectedWrites: [String]
            var starts: [Event] { events.filter { $0.path == "/Sessions/Playing" } }
            var stops: [Event] { events.filter { $0.path == "/Sessions/Playing/Stopped" } }

            func positivePosition(session: String) -> Int64 {
                events.filter {
                    $0.path == "/Sessions/Playing/Progress" && $0.session == session && $0.status == 204
                        && $0.authorized && $0.paused == false && $0.muted == false && ($0.volume ?? 0) > 0
                }.compactMap(\.ticks).max() ?? 0
            }
        }

        let env = ProcessInfo.processInfo.environment
        guard let address = env["MOONFIN_PLAYING_AUDIO_PLAYLIST_URL"], let url = URL(string: address), url.host == "127.0.0.1",
              let key = env["MOONFIN_PLAYING_AUDIO_PLAYLIST_KEY"], let owner = env["MOONFIN_PLAYING_AUDIO_PLAYLIST_USER_ID"] else {
            throw XCTSkip("Run with the disposable stock Apple TV active Audio playlist fixture.")
        }
        continueAfterFailure = false

        func fixture<Value: Decodable>(_ action: String, method: String = "GET") async throws -> Value {
            var request = URLRequest(url: url.appending(path: "fixture/" + action))
            request.httpMethod = method
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Value.self, from: data)
        }

        func state() async throws -> Receipt {
            try await fixture("state")
        }

        func observe(_ description: String, _ ready: (Receipt) -> Bool) async throws -> Receipt {
            let deadline = ContinuousClock.now + .seconds(20)
            var receipt = try await state()
            while !ready(receipt), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(150))
                receipt = try await state()
            }
            XCTAssertTrue(ready(receipt), description)
            return receipt
        }

        let stock = try await state()
        XCTAssertEqual(stock.viewerID, owner)
        let before = try XCTUnwrap(stock.initial["destination"])
        XCTAssertEqual(before.count, 3)
        XCTAssertEqual(before[0], before[2])
        XCTAssertFalse(before.contains { $0.id == stock.active })
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "useThisProfile",
                               "-preferredStartupAccount", "jellyfin|\(address)|\(owner)", "-alwaysAuthenticateSavedProfiles", "NO",
                               "-resumePlayback", "NO"]
        app.launch()
        defer { app.terminate() }

        func focused(_ control: XCUIElement) -> Bool {
            control.exists && (control.hasFocus
                || control.descendants(matching: .any).allElementsBoundByIndex.contains(where: \.hasFocus)
                || app.cells.containing(control.elementType, identifier: control.identifier).allElementsBoundByIndex.contains(where: \.hasFocus))
        }

        func choose(_ control: XCUIElement, moves: [XCUIRemote.Button], file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertTrue(control.waitForExistence(timeout: 10), app.debugDescription, file: file, line: line)
            for move in moves where !focused(control) { remote.press(move) }
            XCTAssertTrue(focused(control), app.debugDescription, file: file, line: line)
            remote.press(.select)
        }

        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 15), app.debugDescription)
        choose(app.buttons["catalog.item." + stock.album].firstMatch, moves: [.down, .down, .down, .right, .left, .up, .down])
        choose(app.buttons["detail.play-container"].firstMatch, moves: [.down, .left, .left, .up])

        let action = app.buttons["playback.music.playlist"].firstMatch
        let close = app.buttons["playback-close"].firstMatch
        let picker = app.navigationBars["Add to Playlist"].firstMatch
        let target = app.buttons["library-list.item." + stock.destination.id].firstMatch
        let stale = app.buttons["library-list.item." + stock.stale.id].firstMatch
        let verify = app.buttons["library-list.verify-audio"].firstMatch

        func focusPlayer(_ control: XCUIElement) {
            let dock = [app.buttons["playback.music.favorite"].firstMatch, action,
                        app.buttons["playback.information.open"].firstMatch, app.buttons["playback.lyrics"].firstMatch,
                        app.buttons["playback.music.previous"].firstMatch, app.buttons["playback.music.next"].firstMatch,
                        app.buttons["playback.music.repeat"].firstMatch, app.buttons["playback.queue"].firstMatch, close]
            XCTAssertTrue(control.waitForExistence(timeout: 10), app.debugDescription)
            for direction in [XCUIRemote.Button.up, .up, .up, .down, .up] where !dock.contains(where: focused) {
                remote.press(direction)
            }
            for _ in dock.indices where !focused(control) {
                guard let current = dock.first(where: focused) else { break }
                remote.press(current.frame.midX < control.frame.midX ? .right : .left)
            }
            XCTAssertTrue(focused(control), app.debugDescription)
        }

        func openPicker() {
            focusPlayer(action)
            remote.press(.select)
            XCTAssertTrue(picker.waitForExistence(timeout: 8) && target.waitForExistence(timeout: 10), app.debugDescription)
        }

        func verifyReturn() {
            XCTAssertTrue(picker.waitForNonExistence(timeout: 8), app.debugDescription)
            let expectation = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in focused(action) }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: 8), .completed, app.debugDescription)
        }

        let playing = try await observe("The exact local source plays at positive gain before opening any playlist.") {
            guard let session = $0.starts.first?.session else { return false }
            return $0.starts.count == 1 && $0.starts[0].item == stock.active && $0.positivePosition(session: session) > 0
        }
        let started = try XCTUnwrap(playing.starts.first)
        let session = try XCTUnwrap(started.session)
        XCTAssertEqual(started.method, "DirectPlay")

        openPicker()
        XCTAssertTrue(stale.exists && app.buttons["Cancel"].exists, app.debugDescription)
        for id in [stock.mixed.id, stock.public.id, stock.peer.id] {
            XCTAssertFalse(app.buttons["library-list.item." + id].exists, app.debugDescription)
        }
        remote.press(.menu)
        verifyReturn()
        let cancelled = try await state()
        XCTAssertTrue(cancelled.writes.isEmpty && cancelled.stops.isEmpty)

        openPicker()
        XCTAssertTrue(stale.exists, app.debugDescription)
        let _: Receipt = try await fixture("stale-private", method: "POST")
        choose(stale, moves: [.down, .down, .down, .up, .up])
        let stalePath = "/Playlists/" + stock.stale.id
        let refused = try await observe("The selected playlist lost verified private scope and cannot be mutated.") { receipt in
            receipt.playlistReads.dropFirst(cancelled.playlistReads.count).contains {
                $0.path == stalePath && $0.authorized && $0.status == 200
            }
        }
        XCTAssertTrue(refused.writes.isEmpty && refused.stops.isEmpty && refused.unexpectedWrites.isEmpty)
        XCTAssertTrue(picker.exists && target.exists, app.debugDescription)

        let _: Receipt = try await fixture("deny-readback", method: "POST")
        choose(target, moves: [.up, .up, .down, .down])
        XCTAssertTrue(verify.waitForExistence(timeout: 10), app.debugDescription)
        let pending = try await state()
        let destinationPath = "/Playlists/" + stock.destination.id + "/Items"
        let write = try XCTUnwrap(pending.writes.first)
        XCTAssertEqual(pending.writes.count, 1)
        XCTAssertEqual(write.path, destinationPath)
        XCTAssertEqual(write.items, [stock.active])
        XCTAssertTrue(write.authorized && write.status == 204)
        XCTAssertTrue(pending.playlistReads.contains {
            $0.path == destinationPath && $0.authorized && $0.exactViewer && $0.status == 403 && $0.start == "0"
        })

        remote.press(.menu)
        verifyReturn()
        openPicker()
        XCTAssertTrue(verify.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(target.isEnabled, "Reopening the same current song must never offer a second append.")
        let reopened = try await state()
        XCTAssertEqual(reopened.writes.count, 1)
        choose(verify, moves: [.down, .down, .down, .up, .up, .down])
        verifyReturn()
        let after = try await observe("The original exact session continues at positive gain after the read-only receipt retry.") {
            $0.positivePosition(session: session) > playing.positivePosition(session: session) + 10_000_000
        }
        XCTAssertEqual(after.starts.map(\.session), [session])
        XCTAssertTrue(after.stops.isEmpty && after.unexpectedWrites.isEmpty)
        XCTAssertTrue(after.events.filter { $0.path == "/Sessions/Playing/Progress" && $0.session == session }
            .allSatisfy { $0.paused == false })
        XCTAssertEqual(after.writes.count, 1)
        XCTAssertTrue(after.playlistReads.dropFirst(reopened.playlistReads.count).contains {
            $0.path == destinationPath && $0.authorized && $0.exactViewer && $0.status == 200 && $0.start == "0"
        })
        let lists: [String: [Receipt.Entry]] = try await fixture("lists")
        let ordered = try XCTUnwrap(lists["destination"])
        XCTAssertEqual(Array(ordered.dropLast()), before)
        XCTAssertEqual(ordered.last?.id, stock.active)
        XCTAssertEqual(ordered.last?.type, "Audio")
        XCTAssertEqual(ordered.count, before.count + 1)
        for alias in ["stale", "mixed", "public", "peer"] {
            XCTAssertEqual(lists[alias], stock.initial[alias])
        }

        focusPlayer(close)
        remote.press(.select)
        let stopped = try await observe("Explicit Close sends the only Stop for the unchanged playing track.") {
            $0.stops.count == 1 && $0.stops.first?.session == session && $0.stops.first?.status == 204
        }
        XCTAssertEqual(stopped.stops.first?.item, stock.active)
        XCTAssertEqual(stopped.starts.count, 1)
        XCTAssertEqual(stopped.writes.count, 1)
        XCTAssertTrue(stopped.events.allSatisfy { $0.authorized && (200..<300).contains($0.status) })
    }

    func testAppleTVFavoritesOnlyTheExactPlayingJellyfinAlbumTrack() async throws {
        struct Receipt: Decodable {
            struct Track: Decodable { let id: String; let title: String }
            struct Preflight: Decodable { let item: String; let authorized: Bool; let status: Int }
            struct FavoriteWrite: Decodable { let item: String; let enabled: Bool; let authorized: Bool; let status: Int }
            struct Favorites: Decodable { let viewer: [Bool]; let peer: [Bool] }
            struct Event: Decodable {
                let path: String
                let status: Int
                let authorized: Bool
                let item: String?
                let session: String?
                let ticks: Int64?
                let paused: Bool?
                let method: String?
            }
            let album: String
            let tracks: [Track]
            let heldFavoriteRead: Bool
            let preflights: [Preflight]
            let favoriteWrites: [FavoriteWrite]
            let stockFavorites: Favorites?
            let events: [Event]
            let unexpectedWrites: [String]

            var starts: [Event] { events.filter { $0.path == "/Sessions/Playing" } }
            var stops: [Event] { events.filter { $0.path == "/Sessions/Playing/Stopped" } }

            func position(for session: String) -> Int64 {
                events.filter { $0.path == "/Sessions/Playing/Progress" && $0.session == session &&
                    $0.authorized && $0.status == 204 && $0.paused == false }.compactMap(\.ticks).max() ?? 0
            }
        }

        let env = ProcessInfo.processInfo.environment
        guard let address = env["MOONFIN_TV_ALBUM_BROWSING_URL"], let url = URL(string: address), url.host() == "127.0.0.1",
              let user = env["MOONFIN_TV_ALBUM_BROWSING_USER"], let key = env["MOONFIN_TV_ALBUM_BROWSING_KEY"] else {
            throw XCTSkip("Use the disposable Apple TV Jellyfin album track Favorite fixture.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()

        func fixture(_ action: String = "state") async throws -> Receipt {
            var request = URLRequest(url: url.appending(path: "fixture/" + action))
            if action == "hold-favorite-read" || action == "refuse-favorite-read" { request.httpMethod = "POST" }
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }

        func observe(_ description: String, _ predicate: (Receipt) -> Bool) async throws -> Receipt {
            let deadline = ContinuousClock.now + .seconds(16)
            var result = try await fixture()
            while !predicate(result), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(200))
                result = try await fixture()
            }
            XCTAssertTrue(predicate(result), description + " " + app.debugDescription)
            return result
        }

        func checkFavorites(_ owner: [Bool], _ other: [Bool]) async throws {
            let snapshot = try await fixture("favorite-readback")
            let favorites = try XCTUnwrap(snapshot.stockFavorites)
            XCTAssertEqual(favorites.viewer, owner)
            XCTAssertEqual(favorites.peer, other)
        }

        let stock = try await fixture()
        let track = try XCTUnwrap(stock.tracks.first)
        XCTAssertEqual(stock.tracks.count, 3)
        try await checkFavorites([false, true, false], [true, false, true])

        let remote = XCUIRemote.shared
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "useThisProfile",
                               "-preferredStartupAccount", "jellyfin|\(address)|\(user)", "-alwaysAuthenticateSavedProfiles", "NO",
                               "-resumePlayback", "NO"]
        app.launch()
        defer { app.terminate() }

        func focus(_ element: XCUIElement) -> Bool {
            element.exists && (element.hasFocus || element.descendants(matching: .any).allElementsBoundByIndex.contains(where: \.hasFocus) ||
                app.cells.containing(element.elementType, identifier: element.identifier).allElementsBoundByIndex.contains(where: \.hasFocus))
        }
        func choose(_ element: XCUIElement, moves: [XCUIRemote.Button], file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertTrue(element.waitForExistence(timeout: 8), app.debugDescription, file: file, line: line)
            for move in moves where !focus(element) { remote.press(move) }
            XCTAssertTrue(focus(element), app.debugDescription, file: file, line: line)
            remote.press(.select)
        }

        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 12), app.debugDescription)
        choose(app.buttons["catalog.item." + stock.album].firstMatch, moves: [.down, .down, .down, .right, .left, .up, .down])
        choose(app.buttons["detail.play-container"].firstMatch, moves: [.down, .left, .left, .up])
        let favorite = app.buttons["playback.music.favorite"].firstMatch
        let error = app.descendants(matching: .any)["playback.music.favorite.error"].firstMatch
        let close = app.buttons["playback-close"].firstMatch
        let info = app.buttons["playback.information.open"].firstMatch
        let lyrics = app.buttons["playback.lyrics"].firstMatch
        let actions = [favorite, info, lyrics] + ["playback.music.previous", "playback.music.next",
                       "playback.music.repeat", "playback.queue", "playback-close"].map { app.buttons[$0].firstMatch }

        func focusAction(_ target: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
            for move in [XCUIRemote.Button.up, .up, .up, .down, .up] where !actions.contains(where: focus) {
                remote.press(move)
            }
            for _ in actions.indices where !focus(target) {
                guard let current = actions.first(where: focus) else { break }
                remote.press(current.frame.midX < target.frame.midX ? .right : .left)
            }
            XCTAssertTrue(focus(target), app.debugDescription, file: file, line: line)
        }

        let starts = try await observe("The exact album song continues playing while its Favorite control is available.") {
            guard let flow = $0.starts.first?.session else { return false }
            return $0.starts.count == 1 && $0.starts[0].item == track.id && $0.position(for: flow) > 0
        }
        let session = try XCTUnwrap(starts.starts.first?.session)
        XCTAssertEqual(starts.starts.first?.method, "DirectPlay")
        let initialTicks = starts.position(for: session)
        XCTAssertTrue(favorite.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(favorite.label, "Add to Favorites")
        focusAction(favorite)
        remote.press(.right)
        XCTAssertTrue(info.hasFocus, app.debugDescription)
        remote.press(.right)
        XCTAssertTrue(lyrics.hasFocus, app.debugDescription)
        focusAction(favorite)

        _ = try await fixture("hold-favorite-read")
        remote.press(.select)
        let held = try await observe("The exact current track’s fresh stock preflight is held.") { $0.heldFavoriteRead }
        XCTAssertTrue(held.favoriteWrites.isEmpty)
        XCTAssertTrue(favorite.hasFocus, app.debugDescription)
        XCTAssertEqual(favorite.label, "Add to Favorites")
        remote.press(.select)
        let stillHeld = try await fixture()
        XCTAssertTrue(stillHeld.favoriteWrites.isEmpty)
        XCTAssertTrue(stillHeld.heldFavoriteRead)

        _ = try await fixture("refuse-favorite-read")
        XCTAssertTrue(error.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(favorite.hasFocus, app.debugDescription)
        XCTAssertEqual(favorite.label, "Add to Favorites")
        let refused = try await fixture()
        XCTAssertEqual(refused.preflights.filter { $0.status == 403 }.map(\.item), [track.id])
        XCTAssertTrue(refused.favoriteWrites.isEmpty)
        try await checkFavorites([false, true, false], [true, false, true])

        remote.press(.select)
        XCTAssertTrue(favorite.wait(for: \.label, toEqual: "Remove from Favorites", timeout: 8), app.debugDescription)
        XCTAssertTrue(favorite.hasFocus, app.debugDescription)
        XCTAssertFalse(error.exists)
        try await checkFavorites([true, true, false], [true, false, true])

        remote.press(.select)
        XCTAssertTrue(favorite.wait(for: \.label, toEqual: "Add to Favorites", timeout: 8), app.debugDescription)
        XCTAssertTrue(favorite.hasFocus, app.debugDescription)
        try await checkFavorites([false, true, false], [true, false, true])
        let verified = try await observe("The same exact album session advances after both Favorite changes.") {
            $0.position(for: session) > initialTicks && $0.favoriteWrites.count == 2
        }
        XCTAssertEqual(verified.favoriteWrites.map(\.item), [track.id, track.id])
        XCTAssertEqual(verified.favoriteWrites.map(\.enabled), [true, false])
        XCTAssertTrue(verified.favoriteWrites.allSatisfy { $0.authorized && (200..<300).contains($0.status) })
        XCTAssertEqual(verified.starts.count, 1)
        XCTAssertTrue(verified.stops.isEmpty)

        focusAction(close)
        remote.press(.select)
        XCTAssertTrue(close.waitForNonExistence(timeout: 8), app.debugDescription)
        let stopped = try await observe("Close reports one accepted Stop for the original playing song.") { $0.stops.count == 1 }
        XCTAssertEqual(stopped.starts.count, 1)
        XCTAssertEqual(stopped.stops.first?.item, track.id)
        XCTAssertEqual(stopped.stops.first?.session, session)
        XCTAssertEqual(stopped.stops.first?.status, 204)
        XCTAssertTrue(stopped.stops.first?.authorized == true)
        XCTAssertTrue(stopped.unexpectedWrites.isEmpty)
    }

    func testAppleTVPresentsStockAlbumRadioAndAwaitsTheExactNaturalPredecessorStop() async throws {
        struct Receipt: Decodable {
            struct Track: Decodable { let id: String; let title: String }
            struct Radio: Decodable { let id: String; let frequency: Double }
            struct Event: Decodable {
                let path: String
                let status: Int
                let authorized: Bool
                let item: String?
                let session: String?
                let method: String?
                let ticks: Int64?
                let volume: Int?
                let paused: Bool?
                let muted: Bool?
            }
            struct Stop: Decodable { let item: String?; let session: String?; let phase: String; let authorized: Bool }
            struct Mix: Decodable {
                let item: String
                let user: String?
                let items: [String]
                let authorized: Bool
                let held: Bool
                let returned: Bool
            }
            struct Read: Decodable { let item: String; let status: Int; let authorized: Bool }
            struct Stream: Decodable { let item: String; let status: Int; let bytes: Int; let authorized: Bool; let `static`: String? }
            struct Negotiation: Decodable { let item: String; let source: String?; let status: Int; let authorized: Bool }
            let viewerID: String
            let album: String
            let tracks: [Track]
            let radio: Radio
            let restricted: String
            let events: [Event]
            let stopAttempts: [Stop]
            let mixes: [Mix]
            let reads: [Read]
            let streams: [Stream]
            let negotiations: [Negotiation]
            let unexpectedWrites: [String]

            var starts: [Event] { events.filter { $0.path == "/Sessions/Playing" } }
            var stops: [Event] { events.filter { $0.path == "/Sessions/Playing/Stopped" } }
        }

        let env = ProcessInfo.processInfo.environment
        guard let address = env["MOONFIN_STOCK_ALBUM_RADIO_URL"], let url = URL(string: address), url.host == "127.0.0.1",
              let user = env["MOONFIN_STOCK_ALBUM_RADIO_USER_ID"], let key = env["MOONFIN_STOCK_ALBUM_RADIO_KEY"] else {
            throw XCTSkip("Run with the disposable Apple TV stock Jellyfin Album Radio fixture.")
        }
        continueAfterFailure = false
        executionTimeAllowance = 420

        func state(_ action: String = "state") async throws -> Receipt {
            var request = URLRequest(url: url.appending(path: "fixture/" + action))
            request.httpMethod = action == "state" ? "GET" : "POST"
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }

        func observe(_ description: String, seconds: Int = 20, _ ready: (Receipt) -> Bool) async throws -> Receipt {
            let deadline = ContinuousClock.now + .seconds(seconds)
            var receipt = try await state()
            while !ready(receipt), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(150))
                receipt = try await state()
            }
            XCTAssertTrue(ready(receipt), description)
            return receipt
        }

        let stock = try await state()
        let tracks = stock.tracks
        let radio = stock.radio.id
        XCTAssertEqual(tracks.count, 4)
        XCTAssertEqual(stock.viewerID, user)
        XCTAssertEqual(stock.radio.frequency, 733, accuracy: 2)
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "useThisProfile",
                               "-preferredStartupAccount", "jellyfin|\(address)|\(user)", "-alwaysAuthenticateSavedProfiles", "NO",
                               "-resumePlayback", "NO"]
        app.launch()
        defer { app.terminate() }

        func focused(_ control: XCUIElement) -> Bool {
            control.exists && (control.hasFocus
                || control.descendants(matching: .any).allElementsBoundByIndex.contains(where: \.hasFocus)
                || app.cells.containing(control.elementType, identifier: control.identifier).allElementsBoundByIndex.contains(where: \.hasFocus))
        }

        func choose(_ control: XCUIElement, moves: [XCUIRemote.Button], file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertTrue(control.waitForExistence(timeout: 10), app.debugDescription, file: file, line: line)
            for move in moves where !focused(control) { remote.press(move) }
            XCTAssertTrue(focused(control), app.debugDescription, file: file, line: line)
            remote.press(.select)
        }

        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 15), app.debugDescription)
        choose(app.buttons["catalog.item." + stock.album].firstMatch, moves: [.down, .down, .down, .right, .left, .up, .down])
        choose(app.buttons["detail.play-container"].firstMatch, moves: [.down, .left, .left, .up])

        let previous = app.buttons["playback.music.previous"].firstMatch
        let next = app.buttons["playback.music.next"].firstMatch
        let repeatButton = app.buttons["playback.music.repeat"].firstMatch
        let queueAction = app.buttons["playback.queue"].firstMatch
        let close = app.buttons["playback-close"].firstMatch
        let queue = app.navigationBars["Playback Queue"].firstMatch
        let radioRow = app.buttons["playback.queue.item." + radio].firstMatch
        let restricted = app.buttons["playback.queue.item." + stock.restricted].firstMatch

        func choosePlayerAction(_ target: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
            let controls = [app.buttons["playback.music.favorite"].firstMatch, app.buttons["playback.information.open"].firstMatch,
                            app.buttons["playback.lyrics"].firstMatch, previous, next, repeatButton, queueAction, close]
            for move in [XCUIRemote.Button.up, .up, .up, .down, .up] where !controls.contains(where: focused) {
                remote.press(move)
            }
            for _ in controls.indices where !focused(target) {
                guard let current = controls.first(where: focused) else { break }
                remote.press(current.frame.midX < target.frame.midX ? .right : .left)
            }
            choose(target, moves: [], file: file, line: line)
        }

        func repeatMode(_ label: String) {
            XCTAssertTrue(repeatButton.waitForExistence(timeout: 10), app.debugDescription)
            XCTAssertEqual(repeatButton.value as? String, label)
        }

        func start(_ item: String, count: Int) async throws -> Receipt {
            let result = try await observe("The exact next occurrence starts.", seconds: 32) { $0.starts.count >= count }
            XCTAssertEqual(result.starts.count, count)
            XCTAssertEqual(result.starts.last?.item, item)
            XCTAssertTrue(result.starts.last?.authorized == true)
            XCTAssertEqual(result.starts.last?.method, "DirectPlay")
            return result
        }

        let initial = try await start(tracks[0].id, count: 1)
        XCTAssertTrue(initial.mixes.isEmpty)
        repeatMode("Off")
        choosePlayerAction(repeatButton)
        repeatMode("All")
        choosePlayerAction(next)
        let beta = try await start(tracks[1].id, count: 2)
        XCTAssertTrue(beta.mixes.isEmpty)
        choosePlayerAction(repeatButton)
        repeatMode("One")
        let repeatOne = try await observe("Repeat One remains on the exact playing album without recommending tracks.") { receipt in
            receipt.events.contains { $0.item == tracks[1].id && $0.path.hasSuffix("/Progress") && ($0.ticks ?? 0) > 20_000_000 }
        }
        XCTAssertTrue(repeatOne.mixes.isEmpty)

        _ = try await state("hold-mix")
        choosePlayerAction(repeatButton)
        repeatMode("Off")
        let held = try await observe("Only Repeat Off requests the exact current ordinary-viewer seed.") {
            $0.mixes.contains { $0.item == tracks[1].id && $0.held && !$0.returned }
        }
        XCTAssertEqual(held.starts.count, 2)
        choosePlayerAction(repeatButton)
        repeatMode("All")
        _ = try await state("release-mix")
        let stale = try await observe("The old recommendation reply returns after Repeat is enabled.") {
            $0.mixes.contains { $0.held && $0.returned }
        }
        XCTAssertFalse(stale.reads.contains { $0.item == radio })
        choosePlayerAction(repeatButton)
        repeatMode("One")
        _ = try await state("refuse-radio-read")
        choosePlayerAction(repeatButton)
        repeatMode("Off")
        let refused = try await observe("The authorized exact recommended track revalidation is refused.") {
            $0.reads.contains { $0.item == radio && $0.authorized && $0.status == 403 }
        }
        XCTAssertFalse(refused.negotiations.contains { $0.item == radio })
        choosePlayerAction(queueAction)
        XCTAssertTrue(queue.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(radioRow.exists || restricted.exists, app.debugDescription)
        remote.press(.menu)
        XCTAssertTrue(queue.waitForNonExistence(timeout: 8) && close.exists, app.debugDescription)

        choosePlayerAction(next)
        let gamma = try await start(tracks[2].id, count: 3)
        _ = try await observe("The next authorized seed verifies the exact owned recommendation.") {
            $0.reads.contains { $0.item == radio && $0.authorized && $0.status == 200 }
        }
        choosePlayerAction(queueAction)
        XCTAssertTrue(queue.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(radioRow.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(app.buttons.matching(identifier: "playback.queue.item." + radio).count, 1)
        XCTAssertTrue(app.buttons["playback.queue.item." + tracks[3].id].exists && !restricted.exists, app.debugDescription)
        remote.press(.menu)
        XCTAssertTrue(queue.waitForNonExistence(timeout: 8) && close.exists, app.debugDescription)
        let returned = try await state()
        XCTAssertEqual(returned.starts.map(\.session), gamma.starts.map(\.session))
        XCTAssertEqual(returned.stops.count, gamma.stops.count)

        let delta = try await start(tracks[3].id, count: 4)
        let predecessor = try XCTUnwrap(delta.starts.last?.session)
        _ = try await state("hold")
        let heldStop = try await observe("The final unmodified album occurrence must Stop before Radio starts.", seconds: 27) {
            $0.stopAttempts.contains { $0.session == predecessor && $0.phase == "hold" && $0.authorized }
        }
        XCTAssertEqual(heldStop.starts.count, 4)
        XCTAssertFalse(heldStop.stops.contains { $0.session == predecessor })
        XCTAssertFalse(heldStop.negotiations.contains { $0.item == radio })
        XCTAssertFalse(heldStop.streams.contains { $0.item == radio })
        XCTAssertFalse(app.buttons["Play Again"].exists, app.debugDescription)
        _ = try await state("release")
        let recommendation = try await start(radio, count: 5)
        let radioSession = try XCTUnwrap(recommendation.starts.last?.session)
        let audible = try await observe("The exact owned static Audio source reaches positive-gain playback.") { receipt in
            receipt.streams.contains { $0.item == radio && $0.authorized && $0.bytes > 1_024 && $0.static?.lowercased() == "true" }
                && receipt.events.contains {
                    $0.session == radioSession && $0.path.hasSuffix("/Progress") && $0.status == 204
                        && ($0.ticks ?? 0) > 10_000_000 && $0.paused == false && $0.muted == false && ($0.volume ?? 0) > 0
                }
        }
        let oldStop = try XCTUnwrap(audible.events.firstIndex { $0.session == predecessor && $0.path.hasSuffix("/Stopped") })
        let radioStart = try XCTUnwrap(audible.events.firstIndex { $0.session == radioSession && $0.path == "/Sessions/Playing" })
        XCTAssertLessThan(oldStop, radioStart)
        XCTAssertEqual(audible.events[oldStop].status, 204)
        XCTAssertTrue(audible.negotiations.contains { $0.item == radio && $0.source == radio && $0.authorized && $0.status == 200 })
        choosePlayerAction(close)
        let finished = try await observe("Explicit Close reports exactly one Stop for the current recommended song.") {
            $0.stops.contains { $0.session == radioSession && $0.authorized && $0.status == 204 }
        }
        XCTAssertEqual(finished.starts.compactMap(\.item), tracks.map(\.id) + [radio])
        XCTAssertEqual(finished.stops.filter { $0.session == predecessor }.count, 1)
        XCTAssertEqual(finished.stops.filter { $0.session == radioSession }.count, 1)
        XCTAssertTrue(finished.mixes.allSatisfy { $0.user == user && $0.authorized && !$0.items.contains(stock.restricted) })
        XCTAssertFalse(finished.streams.contains { $0.item == stock.restricted })
        XCTAssertTrue(finished.unexpectedWrites.isEmpty)
    }

    func testAppleTVKeepsAlbumLyricsOpenAcrossTheExactNaturalTrackChange() async throws {
        struct Receipt: Decodable {
            struct Track: Decodable {
                let id: String
                let title: String
                let lines: [String]
            }
            struct Lookup: Decodable {
                let item: String
                let status: Int
                let authorized: Bool
            }
            struct Event: Decodable {
                let path: String
                let status: Int
                let authorized: Bool
                let item: String?
                let session: String?
                let ticks: Int64?
                let method: String?
                let paused: Bool?
            }
            let album: String
            let tracks: [Track]
            let lookups: [Lookup]
            let heldRepeatStop: Bool
            let awaitingSuccessorLyrics: Bool
            let events: [Event]
            let unexpectedWrites: [String]

            var starts: [Event] { events.filter { $0.path == "/Sessions/Playing" } }
            var stops: [Event] { events.filter { $0.path == "/Sessions/Playing/Stopped" } }
        }

        let env = ProcessInfo.processInfo.environment
        guard let address = env["MOONFIN_TV_ALBUM_BROWSING_URL"], let url = URL(string: address), url.host() == "127.0.0.1",
              let user = env["MOONFIN_TV_ALBUM_BROWSING_USER"], let key = env["MOONFIN_TV_ALBUM_BROWSING_KEY"] else {
            throw XCTSkip("Use the disposable Apple TV Jellyfin album Lyrics stock fixture.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()

        func fixture(_ action: String = "state") async throws -> Receipt {
            var request = URLRequest(url: url.appending(path: "fixture/" + action))
            if action != "state" { request.httpMethod = "POST" }
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode
            if action == "release-repeat-stop" {
                XCTAssertEqual(status, 204)
                return try await fixture()
            }
            XCTAssertEqual(status, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }
        func observe(_ description: String, seconds: Int = 15, _ predicate: (Receipt) -> Bool) async throws -> Receipt {
            let deadline = ContinuousClock.now + .seconds(seconds)
            var receipt = try await fixture()
            while !predicate(receipt), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(200))
                receipt = try await fixture()
            }
            XCTAssertTrue(predicate(receipt), description + " " + app.debugDescription)
            return receipt
        }

        let stock = try await fixture()
        XCTAssertEqual(stock.tracks.count, 3)
        let first = stock.tracks[0]
        let second = stock.tracks[1]
        let remote = XCUIRemote.shared
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "useThisProfile",
                               "-preferredStartupAccount", "jellyfin|\(address)|\(user)", "-alwaysAuthenticateSavedProfiles", "NO",
                               "-resumePlayback", "NO"]
        app.launch()
        defer { app.terminate() }

        func focus(_ target: XCUIElement) -> Bool {
            target.exists && (target.hasFocus || target.descendants(matching: .any).allElementsBoundByIndex.contains(where: \.hasFocus) ||
                app.cells.containing(target.elementType, identifier: target.identifier).allElementsBoundByIndex.contains(where: \.hasFocus))
        }
        func select(_ target: XCUIElement, moves: [XCUIRemote.Button] = [], file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertTrue(target.waitForExistence(timeout: 8), app.debugDescription, file: file, line: line)
            for move in moves where !focus(target) { remote.press(move) }
            XCTAssertTrue(focus(target), app.debugDescription, file: file, line: line)
            remote.press(.select)
        }

        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 15), app.debugDescription)
        select(app.buttons["catalog.item." + stock.album].firstMatch, moves: [.down, .down, .down, .right, .left, .up, .down])
        select(app.buttons["detail.play-container"].firstMatch, moves: [.down, .left, .left, .up])
        let lyricsAction = app.buttons["playback.lyrics"].firstMatch
        let closePlayer = app.buttons["playback-close"].firstMatch
        let controls = [app.buttons["playback.music.favorite"].firstMatch, app.buttons["playback.information.open"].firstMatch, lyricsAction,
                        app.buttons["playback.music.previous"].firstMatch, app.buttons["playback.music.next"].firstMatch,
                        app.buttons["playback.music.repeat"].firstMatch, app.buttons["playback.queue"].firstMatch, closePlayer]
        func selectPlayerAction(_ target: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
            for move in [XCUIRemote.Button.up, .up, .up, .down, .up] where !controls.contains(where: focus) {
                remote.press(move)
            }
            for _ in controls.indices where !focus(target) {
                guard let focusedAction = controls.first(where: focus) else { break }
                remote.press(focusedAction.frame.midX < target.frame.midX ? .right : .left)
            }
            select(target, file: file, line: line)
        }

        let started = try await observe("The exact first track reports one natural Direct Play start.") {
            $0.starts.count == 1 && $0.starts[0].item == first.id
        }
        let firstSession = try XCTUnwrap(started.starts.first?.session)
        selectPlayerAction(lyricsAction)
        let panel = app.navigationBars["Lyrics"].firstMatch
        let firstLine = app.buttons[try XCTUnwrap(first.lines.first)].firstMatch
        XCTAssertTrue(panel.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(firstLine.waitForExistence(timeout: 8), app.debugDescription)

        let held = try await observe("The original audio reaches its natural end before its exact Stop is acknowledged.", seconds: 60) {
            $0.heldRepeatStop
        }
        XCTAssertEqual(held.starts.map(\.item), [first.id])
        XCTAssertTrue(held.stops.isEmpty)
        XCTAssertEqual(held.lookups.map(\.item), [first.id])
        XCTAssertTrue(panel.exists, app.debugDescription)
        XCTAssertFalse(firstLine.exists, app.debugDescription)
        _ = try await fixture("release-repeat-stop")

        let transitioning = try await observe("The exact next track and its held Lyrics lookup arrive without reopening the panel.") {
            $0.awaitingSuccessorLyrics && $0.starts.count == 2
        }
        XCTAssertEqual(transitioning.starts.map(\.item), [first.id, second.id])
        XCTAssertTrue(transitioning.starts.allSatisfy { $0.authorized && $0.status == 204 && $0.method == "DirectPlay" })
        let secondSession = try XCTUnwrap(transitioning.starts.last?.session)
        XCTAssertNotEqual(firstSession, secondSession)
        XCTAssertEqual(transitioning.stops.count, 1)
        XCTAssertEqual(transitioning.stops.first?.item, first.id)
        XCTAssertEqual(transitioning.stops.first?.session, firstSession)
        XCTAssertEqual(transitioning.stops.first?.status, 204)
        let firstStopIndex = try XCTUnwrap(transitioning.events.firstIndex { $0.path == "/Sessions/Playing/Stopped" })
        let nextStartIndex = try XCTUnwrap(transitioning.events.firstIndex { $0.path == "/Sessions/Playing" && $0.item == second.id })
        XCTAssertLessThan(firstStopIndex, nextStartIndex)
        XCTAssertTrue(panel.exists, app.debugDescription)
        XCTAssertFalse(firstLine.exists)
        for line in second.lines { XCTAssertFalse(app.staticTexts[line].exists) }
        _ = try await fixture("release-lyrics")

        for line in second.lines {
            XCTAssertTrue(app.staticTexts[line].waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertFalse(app.buttons[line].exists)
        }
        let flowing = try await observe("The exact successor’s clock keeps advancing inside Lyrics.") { receipt in
            receipt.events.contains { $0.path == "/Sessions/Playing/Progress" && $0.item == second.id &&
                $0.session == secondSession && $0.authorized && $0.paused == false && ($0.ticks ?? 0) > 0 }
        }
        XCTAssertEqual(flowing.lookups.map(\.item), [first.id, second.id])
        XCTAssertTrue(flowing.lookups.allSatisfy { $0.authorized && $0.status == 200 })

        remote.press(.menu)
        XCTAssertTrue(panel.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(closePlayer.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(lyricsAction.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
        let returned = try await fixture()
        XCTAssertEqual(returned.stops.count, 1)
        XCTAssertEqual(returned.starts.count, 2)

        selectPlayerAction(closePlayer)
        XCTAssertTrue(closePlayer.waitForNonExistence(timeout: 8), app.debugDescription)
        let closed = try await observe("Close accepts precisely one Stop for the successor.") { $0.stops.count == 2 }
        XCTAssertEqual(closed.stops.map(\.session), [firstSession, secondSession])
        XCTAssertEqual(closed.stops.map(\.item), [first.id, second.id])
        XCTAssertTrue(closed.stops.allSatisfy { $0.authorized && $0.status == 204 })
        XCTAssertEqual(closed.starts.count, 2)
        XCTAssertTrue(closed.unexpectedWrites.isEmpty)
    }

    func testAppleTVStandaloneSongDetailsRetainsOnlyTheExactMusicTrack() async throws {
        struct Receipt: Decodable {
            struct Read: Decodable {
                let status: Int
                let authorized: Bool
            }

            struct Ancestors: Decodable {
                let status: Int
                let authorized: Bool
                let exactViewer: Bool
                let musicLibraries: [String]
            }

            struct Event: Decodable {
                let path: String
                let status: Int
                let authorized: Bool
                let item: String?
                let session: String?
                let ticks: Int64?
                let paused: Bool?
                let muted: Bool?
                let volume: Int?
            }

            let song: String
            let title: String
            let musicLibrary: String
            let leafReads: [Read]
            let ancestorReads: [Ancestors]
            let events: [Event]
            let unexpectedWrites: [String]

            var starts: [Event] { events.filter { $0.path == "/Sessions/Playing" } }
            var stops: [Event] { events.filter { $0.path == "/Sessions/Playing/Stopped" } }
            var progress: [Event] { events.filter { $0.path == "/Sessions/Playing/Progress" } }
            var negotiations: [Event] { events.filter { $0.path.hasSuffix("/PlaybackInfo") } }

            func audibleProgress(_ session: String) -> [Event] {
                progress.filter {
                    $0.item == song && $0.session == session && $0.authorized && $0.status == 204
                        && $0.paused == false && $0.muted == false && ($0.volume ?? 0) > 0
                }
            }
        }

        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_TV_SINGLE_SONG_URL"], let url = URL(string: address), url.host == "127.0.0.1",
              let user = environment["MOONFIN_TV_SINGLE_SONG_USER"], let key = environment["MOONFIN_TV_SINGLE_SONG_KEY"] else {
            throw XCTSkip("Run with the disposable stock Apple TV standalone Music fixture.")
        }
        continueAfterFailure = false

        func state(denyNextLeaf: Bool = false) async throws -> Receipt {
            var request = URLRequest(url: url.appending(path: denyNextLeaf ? "fixture/deny-leaf" : "fixture/state"))
            if denyNextLeaf { request.httpMethod = "POST" }
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }

        func observe(_ description: String, until predicate: (Receipt) -> Bool) async throws -> Receipt {
            let deadline = ContinuousClock.now + .seconds(20)
            var receipt = try await state()
            while !predicate(receipt), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(200))
                receipt = try await state()
            }
            XCTAssertTrue(predicate(receipt), description)
            return receipt
        }

        let fixture = try await state()
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "useThisProfile",
                               "-preferredStartupAccount", "jellyfin|\(address)|\(user)", "-alwaysAuthenticateSavedProfiles", "NO",
                               "-resumePlayback", "NO"]
        app.launch()
        defer { app.terminate() }

        func focused(_ control: XCUIElement) -> Bool {
            guard control.exists else { return false }
            if control.elementType == .cell { return control.hasFocus }
            return control.hasFocus || control.descendants(matching: .any).allElementsBoundByIndex.contains(where: \.hasFocus)
                || app.cells.containing(control.elementType, identifier: control.identifier).allElementsBoundByIndex.contains(where: \.hasFocus)
        }

        func choose(_ control: XCUIElement, moves: [XCUIRemote.Button], file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertTrue(control.waitForExistence(timeout: 10), app.debugDescription, file: file, line: line)
            for move in moves where !focused(control) { remote.press(move) }
            XCTAssertTrue(focused(control), app.debugDescription, file: file, line: line)
            remote.press(.select)
        }

        func focusTab(_ title: String, file: StaticString = #filePath, line: UInt = #line) -> XCUIElement {
            let tabs = app.tabBars.buttons
            let target = tabs[title].firstMatch
            XCTAssertTrue(target.waitForExistence(timeout: 10), app.debugDescription, file: file, line: line)
            for _ in 0..<6 where !tabs.allElementsBoundByIndex.contains(where: focused) { remote.press(.up) }
            for _ in 0..<8 where !focused(target) {
                guard let prior = tabs.allElementsBoundByIndex.first(where: focused) else { break }
                remote.press(prior.frame.midX < target.frame.midX ? .right : .left)
            }
            XCTAssertTrue(focused(target), app.debugDescription, file: file, line: line)
            return target
        }

        let home = app.navigationBars["Home"].firstMatch
        let details = app.navigationBars["Details"].firstMatch
        let play = app.buttons["detail.play"].firstMatch
        let songCard = app.buttons["catalog.item." + fixture.song].firstMatch
        let close = app.buttons["playback-close"].firstMatch
        let queue = app.buttons["playback.queue"].firstMatch
        let nowPlayingTab = app.tabBars.buttons["Now Playing"].firstMatch
        let reopen = app.buttons["playback.tv.album.reopen"].firstMatch

        func chooseClose() {
            let controls = [app.buttons["playback.information.open"].firstMatch, app.buttons["playback.lyrics"].firstMatch, close]
            for move in [XCUIRemote.Button.up, .up, .up, .down, .up] where !controls.contains(where: focused) {
                remote.press(move)
            }
            for _ in 0..<4 where !focused(close) {
                guard let prior = controls.first(where: focused) else { break }
                remote.press(prior.frame.midX < close.frame.midX ? .right : .left)
            }
            choose(close, moves: [])
        }

        XCTAssertTrue(home.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertFalse(nowPlayingTab.exists, app.debugDescription)
        let searchTab = focusTab("Search")
        let field = app.searchFields.firstMatch
        if !field.waitForExistence(timeout: 2) { choose(searchTab, moves: []) }
        XCTAssertTrue(field.waitForExistence(timeout: 8), app.debugDescription)
        remote.press(.down)
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 8), app.debugDescription)
        field.typeText(fixture.title)
        XCTAssertEqual(field.value as? String, fixture.title)
        XCTAssertTrue(songCard.waitForExistence(timeout: 10), app.debugDescription)
        let categories = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "catalog.search.category."))
        let songs = app.buttons["catalog.search.category.Songs"].firstMatch
        for _ in 0..<8 where !focused(songCard) && !categories.allElementsBoundByIndex.contains(where: focused) {
            remote.press(.down)
        }
        if songs.exists && !focused(songCard) {
            for _ in 0..<6 where !focused(songs) {
                guard let prior = categories.allElementsBoundByIndex.first(where: focused) else { break }
                remote.press(prior.frame.midX < songs.frame.midX ? .right : .left)
            }
            XCTAssertTrue(focused(songs), app.debugDescription)
        }
        choose(songCard, moves: [.down, .left, .right, .down])
        XCTAssertTrue(details.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(play.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(play.label, "Play")
        _ = try await observe("Ordinary Apple TV Song Details reads the exact authorized leaf.") {
            $0.leafReads.contains { $0.authorized && $0.status == 200 }
        }

        let armed = try await state(denyNextLeaf: true)
        XCTAssertTrue(armed.ancestorReads.isEmpty && armed.events.isEmpty)
        choose(play, moves: [.up, .left, .left, .down])
        let refusal = app.alerts["Media Details"].firstMatch
        XCTAssertTrue(refusal.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(refusal.staticTexts["This account doesn’t have permission for that action."].exists, app.debugDescription)
        let denied = try await state()
        XCTAssertEqual(denied.leafReads.dropFirst(armed.leafReads.count).map(\.status), [403])
        XCTAssertTrue(denied.ancestorReads.isEmpty && denied.events.isEmpty)
        XCTAssertFalse(nowPlayingTab.exists || close.exists, app.debugDescription)
        choose(refusal.buttons["OK"].firstMatch, moves: [.down, .up])

        choose(play, moves: [.up, .left, .left, .down])
        let started = try await observe("The exact authorized Music leaf starts alone at positive gain.") {
            guard let session = $0.starts.first?.session else { return false }
            return $0.starts.count == 1 && !$0.audibleProgress(session).isEmpty
        }
        let start = try XCTUnwrap(started.starts.first)
        let session = try XCTUnwrap(start.session)
        XCTAssertEqual(start.item, fixture.song)
        XCTAssertEqual(started.leafReads.dropFirst(armed.leafReads.count).map(\.status), [403, 200])
        XCTAssertTrue(started.leafReads.allSatisfy(\.authorized))
        XCTAssertEqual(started.ancestorReads.count, 1)
        let ancestry = try XCTUnwrap(started.ancestorReads.first)
        XCTAssertTrue(ancestry.authorized && ancestry.exactViewer && ancestry.status == 200)
        XCTAssertEqual(ancestry.musicLibraries, [fixture.musicLibrary])
        XCTAssertTrue(close.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(queue.exists, "The single Songs result must not enqueue album siblings.")

        remote.press(.down)
        remote.press(.playPause)
        let paused = try await observe("The ordinary Siri Play/Pause command pauses the exact retained session.") {
            $0.events.dropFirst(started.events.count).contains {
                $0.path == "/Sessions/Playing/Progress" && $0.item == fixture.song && $0.session == session && $0.paused == true
            }
        }
        remote.press(.playPause)
        _ = try await observe("The next ordinary Siri Play/Pause command resumes the same track.") {
            $0.events.dropFirst(paused.events.count).contains {
                $0.path == "/Sessions/Playing/Progress" && $0.item == fixture.song && $0.session == session
                    && $0.paused == false && $0.muted == false && ($0.volume ?? 0) > 0
            }
        }

        remote.press(.menu)
        XCTAssertTrue(details.waitForExistence(timeout: 8), app.debugDescription)
        let restoredPlay = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in focused(play) }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [restoredPlay], timeout: 8), .completed, app.debugDescription)
        XCTAssertTrue(nowPlayingTab.waitForExistence(timeout: 8), app.debugDescription)
        remote.press(.menu)
        XCTAssertTrue(songCard.waitForExistence(timeout: 8), app.debugDescription)
        let restoredSong = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in focused(songCard) }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [restoredSong], timeout: 8), .completed, app.debugDescription)
        XCTAssertEqual(field.value as? String, fixture.title)

        choose(focusTab("Home"), moves: [])
        XCTAssertTrue(home.waitForExistence(timeout: 8), app.debugDescription)
        remote.press(.down)
        let browseStart = try await state()
        let position = browseStart.audibleProgress(session).compactMap(\.ticks).max() ?? 0
        XCTAssertTrue(browseStart.stops.isEmpty)
        _ = try await observe("The exact Music leaf advances at positive gain while browsing Home.") {
            $0.audibleProgress(session).contains { ($0.ticks ?? 0) > position }
        }

        choose(focusTab("Now Playing"), moves: [])
        XCTAssertTrue(reopen.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(reopen.value as? String, fixture.title)
        choose(reopen, moves: [.down, .down, .right, .up])
        XCTAssertTrue(close.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(queue.exists, app.debugDescription)
        let reopened = try await state()
        XCTAssertEqual(reopened.starts.map(\.session), [session])
        XCTAssertEqual(reopened.negotiations.map(\.path), ["/Items/\(fixture.song)/PlaybackInfo"])
        XCTAssertEqual(reopened.ancestorReads.count, 1)
        XCTAssertTrue(reopened.stops.isEmpty)

        chooseClose()
        let stopped = try await observe("One accepted Close for the original exact Music leaf and session.") {
            $0.stops.count == 1 && $0.stops.first?.status == 204
        }
        XCTAssertEqual(stopped.stops.map(\.session), [session])
        XCTAssertEqual(stopped.stops.map(\.item), [fixture.song])
        XCTAssertGreaterThan(stopped.stops.first?.ticks ?? 0, position)
        XCTAssertTrue(stopped.events.allSatisfy { $0.authorized && (200...299).contains($0.status) })
        XCTAssertEqual(stopped.starts.count, 1)
        XCTAssertTrue(stopped.unexpectedWrites.isEmpty)
        XCTAssertTrue(nowPlayingTab.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(home.waitForExistence(timeout: 8), app.debugDescription)
    }

    func testAppleTVArtistPlayAllRetainsExactCreditedTracks() async throws {
        struct Receipt: Decodable {
            struct Track: Decodable {
                let id: String
                let title: String
            }

            struct TrackRead: Decodable {
                let artist: String
                let authorized: Bool
                let status: Int
                let start: String
                let order: String
                let recursive: String
                let total: Int?
                let items: [String]
            }

            struct Event: Decodable {
                let path: String
                let status: Int
                let authorized: Bool
                let item: String?
                let session: String?
                let ticks: Int64?
                let paused: Bool?
                let muted: Bool?
                let volume: Int?
            }

            let artist: String
            let artistTitle: String
            let album: String
            let tracks: [Track]
            let albumCreditOnly: String
            let trackReads: [TrackRead]
            let events: [Event]
            let unexpectedWrites: [String]

            var starts: [Event] { events.filter { $0.path == "/Sessions/Playing" } }
            var stops: [Event] { events.filter { $0.path == "/Sessions/Playing/Stopped" } }
            var negotiations: [Event] { events.filter { $0.path.hasSuffix("/PlaybackInfo") } }

            func audibleProgress(_ session: String) -> [Event] {
                events.filter {
                    $0.path == "/Sessions/Playing/Progress" && $0.session == session && $0.authorized && $0.status == 204
                        && $0.paused == false && $0.muted == false && ($0.volume ?? 0) > 0
                }
            }
        }

        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_TV_ARTIST_PLAY_URL"], let url = URL(string: address), url.host == "127.0.0.1",
              let user = environment["MOONFIN_TV_ARTIST_PLAY_USER"], let key = environment["MOONFIN_TV_ARTIST_PLAY_KEY"] else {
            throw XCTSkip("Run with the disposable stock Apple TV Artist Details fixture.")
        }
        continueAfterFailure = false

        func state() async throws -> Receipt {
            var request = URLRequest(url: url.appending(path: "fixture/state"))
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }

        func observe(_ description: String, until predicate: (Receipt) -> Bool) async throws -> Receipt {
            let deadline = ContinuousClock.now + .seconds(20)
            var receipt = try await state()
            while !predicate(receipt), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(200))
                receipt = try await state()
            }
            XCTAssertTrue(predicate(receipt), description)
            return receipt
        }

        let fixture = try await state()
        XCTAssertEqual(fixture.tracks.map(\.title), ["First Tone", "Second Tone", "Third Disc Tone", "Guest Credit Tone"])
        let first = try XCTUnwrap(fixture.tracks.first)
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "useThisProfile",
                               "-preferredStartupAccount", "jellyfin|\(address)|\(user)", "-alwaysAuthenticateSavedProfiles", "NO",
                               "-resumePlayback", "NO"]
        app.launch()
        defer { app.terminate() }

        func focused(_ control: XCUIElement) -> Bool {
            guard control.exists else { return false }
            if control.elementType == .cell { return control.hasFocus }
            return control.hasFocus || control.descendants(matching: .any).allElementsBoundByIndex.contains(where: \.hasFocus)
                || app.cells.containing(control.elementType, identifier: control.identifier).allElementsBoundByIndex.contains(where: \.hasFocus)
        }

        func choose(_ control: XCUIElement, moves: [XCUIRemote.Button], file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertTrue(control.waitForExistence(timeout: 10), app.debugDescription, file: file, line: line)
            for move in moves where !focused(control) { remote.press(move) }
            XCTAssertTrue(focused(control), app.debugDescription, file: file, line: line)
            remote.press(.select)
        }

        func focusTab(_ title: String, file: StaticString = #filePath, line: UInt = #line) -> XCUIElement {
            let tabs = app.tabBars.buttons
            let target = tabs[title].firstMatch
            XCTAssertTrue(target.waitForExistence(timeout: 10), app.debugDescription, file: file, line: line)
            for _ in 0..<6 where !tabs.allElementsBoundByIndex.contains(where: focused) { remote.press(.up) }
            for _ in 0..<8 where !focused(target) {
                guard let prior = tabs.allElementsBoundByIndex.first(where: focused) else { break }
                remote.press(prior.frame.midX < target.frame.midX ? .right : .left)
            }
            XCTAssertTrue(focused(target), app.debugDescription, file: file, line: line)
            return target
        }

        let home = app.navigationBars["Home"].firstMatch
        let details = app.navigationBars["Details"].firstMatch
        let playAll = app.buttons["detail.artist.play"].firstMatch
        let artistCard = app.buttons["catalog.item." + fixture.artist].firstMatch
        let queue = app.buttons["playback.queue"].firstMatch
        let queueBar = app.navigationBars["Playback Queue"].firstMatch
        let close = app.buttons["playback-close"].firstMatch
        let nowPlayingTab = app.tabBars.buttons["Now Playing"].firstMatch
        let reopen = app.buttons["playback.tv.album.reopen"].firstMatch

        func choosePlayerAction(_ target: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
            let controls = [app.buttons["playback.information.open"].firstMatch,
                            app.buttons["playback.lyrics"].firstMatch, queue, close]
            for move in [XCUIRemote.Button.up, .up, .up, .down, .up] where !controls.contains(where: focused) {
                remote.press(move)
            }
            for _ in 0..<4 where !focused(target) {
                guard let prior = controls.first(where: focused) else { break }
                remote.press(prior.frame.midX < target.frame.midX ? .right : .left)
            }
            choose(target, moves: [], file: file, line: line)
        }

        XCTAssertTrue(home.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertFalse(nowPlayingTab.exists, app.debugDescription)
        let searchTab = focusTab("Search")
        let field = app.searchFields.firstMatch
        if !field.waitForExistence(timeout: 2) { choose(searchTab, moves: []) }
        XCTAssertTrue(field.waitForExistence(timeout: 8), app.debugDescription)
        remote.press(.down)
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 8), app.debugDescription)
        field.typeText(fixture.artistTitle)
        XCTAssertEqual(field.value as? String, fixture.artistTitle)
        XCTAssertTrue(artistCard.waitForExistence(timeout: 10), app.debugDescription)
        let categories = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "catalog.search.category."))
        let artists = app.buttons["catalog.search.category.Artists"].firstMatch
        for _ in 0..<8 where !focused(artistCard) && !categories.allElementsBoundByIndex.contains(where: focused) {
            remote.press(.down)
        }
        if artists.exists && !focused(artistCard) {
            for _ in 0..<6 where !focused(artists) {
                guard let prior = categories.allElementsBoundByIndex.first(where: focused) else { break }
                remote.press(prior.frame.midX < artists.frame.midX ? .right : .left)
            }
            XCTAssertTrue(focused(artists), app.debugDescription)
        }
        choose(artistCard, moves: [.down, .left, .right, .down])
        XCTAssertTrue(details.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.staticTexts[fixture.album].firstMatch.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(playAll.label, "Play All")
        let initial = try await state()
        XCTAssertTrue(initial.trackReads.isEmpty && initial.events.isEmpty)

        choose(playAll, moves: [.up, .left, .left, .down])
        let refusal = app.alerts["Media Details"].firstMatch
        XCTAssertTrue(refusal.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(refusal.staticTexts["This account doesn’t have permission for that action."].exists, app.debugDescription)
        let denied = try await state()
        XCTAssertEqual(denied.trackReads.map(\.status), [403])
        XCTAssertTrue(denied.events.isEmpty)
        XCTAssertFalse(nowPlayingTab.exists || close.exists, app.debugDescription)
        choose(refusal.buttons["OK"].firstMatch, moves: [.down, .up])
        choose(playAll, moves: [.up, .left, .left, .down])

        let started = try await observe("The exact first artist track starts at positive gain.") {
            guard let session = $0.starts.first?.session else { return false }
            return $0.starts.count == 1 && !$0.audibleProgress(session).isEmpty
        }
        let start = try XCTUnwrap(started.starts.first)
        let session = try XCTUnwrap(start.session)
        XCTAssertEqual(start.item, first.id)
        XCTAssertEqual(start.ticks, 0)
        XCTAssertEqual(started.trackReads.map(\.status), [403, 200])
        XCTAssertEqual(started.trackReads.last?.total, fixture.tracks.count + 1)
        XCTAssertTrue(started.trackReads.allSatisfy {
            $0.authorized && $0.artist == fixture.artist && $0.start == "0" && $0.recursive == "true"
                && $0.order == "Album,ParentIndexNumber,IndexNumber,SortName"
        })
        XCTAssertTrue(started.trackReads.last?.items.contains(fixture.albumCreditOnly) == true)

        func checkQueue() {
            XCTAssertTrue(queue.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertEqual(queue.value as? String, first.title, app.debugDescription)
            choosePlayerAction(queue)
            XCTAssertTrue(queueBar.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Previous: ")).firstMatch.exists)
            let prefix = "playback.queue.item."
            let upcoming = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", prefix)).allElementsBoundByIndex
                .sorted { $0.frame.minY < $1.frame.minY }.map { String($0.identifier.dropFirst(prefix.count)) }
            XCTAssertEqual(upcoming, fixture.tracks.dropFirst().map(\.id))
            remote.press(.menu)
            XCTAssertTrue(queueBar.waitForNonExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(close.exists && !nowPlayingTab.exists, app.debugDescription)
        }

        checkQueue()
        remote.press(.menu)
        XCTAssertTrue(details.waitForExistence(timeout: 8), app.debugDescription)
        let restoredPlay = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in focused(playAll) }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [restoredPlay], timeout: 8), .completed, app.debugDescription)
        XCTAssertTrue(nowPlayingTab.waitForExistence(timeout: 8), app.debugDescription)
        remote.press(.menu)
        XCTAssertTrue(artistCard.waitForExistence(timeout: 8), app.debugDescription)
        let restoredArtist = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in focused(artistCard) }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [restoredArtist], timeout: 8), .completed, app.debugDescription)
        XCTAssertEqual(field.value as? String, fixture.artistTitle)

        choose(focusTab("Home"), moves: [])
        XCTAssertTrue(home.waitForExistence(timeout: 8), app.debugDescription)
        remote.press(.down)
        let browseStart = try await state()
        let position = browseStart.audibleProgress(session).compactMap(\.ticks).max() ?? 0
        XCTAssertTrue(browseStart.stops.isEmpty)
        _ = try await observe("The original artist track advances at positive gain while browsing Home.") {
            $0.audibleProgress(session).contains { $0.item == first.id && ($0.ticks ?? 0) > position }
        }

        choose(focusTab("Now Playing"), moves: [])
        XCTAssertTrue(reopen.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(reopen.value as? String, first.title)
        choose(reopen, moves: [.down, .down, .right, .up])
        checkQueue()
        let reopened = try await state()
        XCTAssertEqual(reopened.starts.map(\.session), [session])
        XCTAssertEqual(reopened.negotiations.map(\.path), ["/Items/\(first.id)/PlaybackInfo"])
        XCTAssertEqual(reopened.trackReads.count, 2)
        XCTAssertTrue(reopened.stops.isEmpty)

        choosePlayerAction(close)
        let stopped = try await observe("One accepted Close for the original artist track and session.") {
            $0.stops.count == 1 && $0.stops.first?.status == 204
        }
        XCTAssertEqual(stopped.stops.map(\.session), [session])
        XCTAssertEqual(stopped.stops.map(\.item), [first.id])
        XCTAssertGreaterThan(stopped.stops.first?.ticks ?? 0, position)
        XCTAssertTrue(stopped.events.allSatisfy { $0.authorized && (200...299).contains($0.status) })
        XCTAssertEqual(stopped.starts.count, 1)
        XCTAssertTrue(stopped.unexpectedWrites.isEmpty)
        XCTAssertTrue(nowPlayingTab.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(home.waitForExistence(timeout: 8), app.debugDescription)
    }

    func testAppleTVArtistShuffleRetainsEveryCreditedTrack() async throws {
        struct Receipt: Decodable {
            struct Track: Decodable {
                let id: String
                let title: String
            }

            struct TrackRead: Decodable {
                let artist: String
                let authorized: Bool
                let status: Int
                let start: String
                let limit: String
                let order: String
                let recursive: String
                let total: Int?
                let items: [String]
            }

            struct Event: Decodable {
                let path: String
                let status: Int
                let authorized: Bool
                let item: String?
                let session: String?
                let ticks: Int64?
                let paused: Bool?
                let muted: Bool?
                let volume: Int?
            }

            let artist: String
            let artistTitle: String
            let album: String
            let tracks: [Track]
            let albumCreditOnly: String
            let eligibilityReads: [TrackRead]
            let trackReads: [TrackRead]
            let events: [Event]
            let unexpectedWrites: [String]

            var starts: [Event] { events.filter { $0.path == "/Sessions/Playing" } }
            var stops: [Event] { events.filter { $0.path == "/Sessions/Playing/Stopped" } }
            var negotiations: [Event] { events.filter { $0.path.hasSuffix("/PlaybackInfo") } }

            func audibleProgress(_ session: String) -> [Event] {
                events.filter {
                    $0.path == "/Sessions/Playing/Progress" && $0.session == session && $0.authorized && $0.status == 204
                        && $0.paused == false && $0.muted == false && ($0.volume ?? 0) > 0
                }
            }
        }

        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_TV_ARTIST_PLAY_URL"], let url = URL(string: address), url.host == "127.0.0.1",
              let user = environment["MOONFIN_TV_ARTIST_PLAY_USER"], let key = environment["MOONFIN_TV_ARTIST_PLAY_KEY"] else {
            throw XCTSkip("Run with the disposable stock Apple TV Artist Details fixture.")
        }
        continueAfterFailure = false

        func state() async throws -> Receipt {
            var request = URLRequest(url: url.appending(path: "fixture/state"))
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }

        func observe(_ description: String, until predicate: (Receipt) -> Bool) async throws -> Receipt {
            let deadline = ContinuousClock.now + .seconds(20)
            var receipt = try await state()
            while !predicate(receipt), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(200))
                receipt = try await state()
            }
            XCTAssertTrue(predicate(receipt), description)
            return receipt
        }

        let fixture = try await state()
        XCTAssertEqual(fixture.tracks.map(\.title), ["First Tone", "Second Tone", "Third Disc Tone", "Guest Credit Tone"])
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "useThisProfile",
                               "-preferredStartupAccount", "jellyfin|\(address)|\(user)", "-alwaysAuthenticateSavedProfiles", "NO",
                               "-resumePlayback", "NO"]
        app.launch()
        defer { app.terminate() }

        func focused(_ control: XCUIElement) -> Bool {
            guard control.exists else { return false }
            if control.elementType == .cell { return control.hasFocus }
            return control.hasFocus || control.descendants(matching: .any).allElementsBoundByIndex.contains(where: \.hasFocus)
                || app.cells.containing(control.elementType, identifier: control.identifier).allElementsBoundByIndex.contains(where: \.hasFocus)
        }

        func choose(_ control: XCUIElement, moves: [XCUIRemote.Button], file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertTrue(control.waitForExistence(timeout: 10), app.debugDescription, file: file, line: line)
            for move in moves where !focused(control) { remote.press(move) }
            XCTAssertTrue(focused(control), app.debugDescription, file: file, line: line)
            remote.press(.select)
        }

        func focusTab(_ title: String, file: StaticString = #filePath, line: UInt = #line) -> XCUIElement {
            let tabs = app.tabBars.buttons
            let target = tabs[title].firstMatch
            XCTAssertTrue(target.waitForExistence(timeout: 10), app.debugDescription, file: file, line: line)
            for _ in 0..<6 where !tabs.allElementsBoundByIndex.contains(where: focused) { remote.press(.up) }
            for _ in 0..<8 where !focused(target) {
                guard let prior = tabs.allElementsBoundByIndex.first(where: focused) else { break }
                remote.press(prior.frame.midX < target.frame.midX ? .right : .left)
            }
            XCTAssertTrue(focused(target), app.debugDescription, file: file, line: line)
            return target
        }

        let home = app.navigationBars["Home"].firstMatch
        let details = app.navigationBars["Details"].firstMatch
        let playAll = app.buttons["detail.artist.play"].firstMatch
        let shuffle = app.buttons["detail.artist.shuffle"].firstMatch
        let artistCard = app.buttons["catalog.item." + fixture.artist].firstMatch
        let queue = app.buttons["playback.queue"].firstMatch
        let queueBar = app.navigationBars["Playback Queue"].firstMatch
        let close = app.buttons["playback-close"].firstMatch
        let nowPlayingTab = app.tabBars.buttons["Now Playing"].firstMatch
        let reopen = app.buttons["playback.tv.album.reopen"].firstMatch

        func chooseShuffle(file: StaticString = #filePath, line: UInt = #line) {
            let actions = [playAll, shuffle, app.buttons["detail.favorite"].firstMatch,
                           app.buttons["detail.personal-rating"].firstMatch, app.buttons["detail.moreActions"].firstMatch]
            for move in [XCUIRemote.Button.up, .down, .up] where !actions.contains(where: focused) {
                remote.press(move)
            }
            for _ in 0..<5 where !focused(shuffle) {
                guard let prior = actions.first(where: focused) else { break }
                remote.press(prior.frame.midX < shuffle.frame.midX ? .right : .left)
            }
            choose(shuffle, moves: [], file: file, line: line)
        }

        func choosePlayerAction(_ target: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
            let controls = [app.buttons["playback.information.open"].firstMatch,
                            app.buttons["playback.lyrics"].firstMatch, queue, close]
            for move in [XCUIRemote.Button.up, .up, .up, .down, .up] where !controls.contains(where: focused) {
                remote.press(move)
            }
            for _ in 0..<4 where !focused(target) {
                guard let prior = controls.first(where: focused) else { break }
                remote.press(prior.frame.midX < target.frame.midX ? .right : .left)
            }
            choose(target, moves: [], file: file, line: line)
        }

        XCTAssertTrue(home.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertFalse(nowPlayingTab.exists, app.debugDescription)
        let searchTab = focusTab("Search")
        let field = app.searchFields.firstMatch
        if !field.waitForExistence(timeout: 2) { choose(searchTab, moves: []) }
        XCTAssertTrue(field.waitForExistence(timeout: 8), app.debugDescription)
        remote.press(.down)
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 8), app.debugDescription)
        field.typeText(fixture.artistTitle)
        XCTAssertEqual(field.value as? String, fixture.artistTitle)
        XCTAssertTrue(artistCard.waitForExistence(timeout: 10), app.debugDescription)
        let categories = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "catalog.search.category."))
        let artists = app.buttons["catalog.search.category.Artists"].firstMatch
        for _ in 0..<8 where !focused(artistCard) && !categories.allElementsBoundByIndex.contains(where: focused) {
            remote.press(.down)
        }
        if artists.exists && !focused(artistCard) {
            for _ in 0..<6 where !focused(artists) {
                guard let prior = categories.allElementsBoundByIndex.first(where: focused) else { break }
                remote.press(prior.frame.midX < artists.frame.midX ? .right : .left)
            }
            XCTAssertTrue(focused(artists), app.debugDescription)
        }
        choose(artistCard, moves: [.down, .left, .right, .down])
        XCTAssertTrue(details.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.staticTexts[fixture.album].firstMatch.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(playAll.label, "Play All")
        XCTAssertTrue(shuffle.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(shuffle.label, "Shuffle")
        let initial = try await state()
        XCTAssertTrue(initial.trackReads.isEmpty && initial.events.isEmpty)
        XCTAssertEqual(initial.eligibilityReads.map(\.start), ["0"])
        let availability = try XCTUnwrap(initial.eligibilityReads.first)
        XCTAssertEqual(availability.items, Array(fixture.tracks.prefix(2).map(\.id)))
        XCTAssertEqual(availability.limit, "2")
        XCTAssertTrue(availability.authorized && availability.artist == fixture.artist && availability.status == 200)

        chooseShuffle()
        let refusal = app.alerts["Media Details"].firstMatch
        XCTAssertTrue(refusal.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(refusal.staticTexts["This account doesn’t have permission for that action."].exists, app.debugDescription)
        let denied = try await state()
        XCTAssertEqual(denied.trackReads.map(\.status), [403])
        XCTAssertTrue(denied.events.isEmpty)
        XCTAssertFalse(nowPlayingTab.exists || close.exists, app.debugDescription)
        choose(refusal.buttons["OK"].firstMatch, moves: [.down, .up])
        chooseShuffle()

        let started = try await observe("The exact first shuffled artist track starts at positive gain.") {
            guard let session = $0.starts.first?.session else { return false }
            return $0.starts.count == 1 && !$0.audibleProgress(session).isEmpty
        }
        let start = try XCTUnwrap(started.starts.first)
        let session = try XCTUnwrap(start.session)
        let first = try XCTUnwrap(fixture.tracks.first { $0.id == start.item })
        XCTAssertEqual(start.ticks, 0)
        XCTAssertEqual(started.trackReads.map(\.status), [403, 200])
        XCTAssertEqual(started.trackReads.last?.total, fixture.tracks.count + 1)
        XCTAssertTrue(started.trackReads.allSatisfy {
            $0.authorized && $0.artist == fixture.artist && $0.start == "0" && $0.recursive == "true"
                && $0.order == "Album,ParentIndexNumber,IndexNumber,SortName" && $0.limit != "2"
        })
        XCTAssertTrue(started.trackReads.last?.items.contains(fixture.albumCreditOnly) == true)

        func readQueue() -> [String] {
            XCTAssertTrue(queue.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertEqual(queue.value as? String, first.title, app.debugDescription)
            choosePlayerAction(queue)
            XCTAssertTrue(queueBar.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Previous: ")).firstMatch.exists)
            let prefix = "playback.queue.item."
            let upcoming = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", prefix)).allElementsBoundByIndex
                .sorted { $0.frame.minY < $1.frame.minY }.map { String($0.identifier.dropFirst(prefix.count)) }
            remote.press(.menu)
            XCTAssertTrue(queueBar.waitForNonExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(close.exists && !nowPlayingTab.exists, app.debugDescription)
            return [first.id] + upcoming
        }

        let order = readQueue()
        XCTAssertEqual(order.sorted(), fixture.tracks.map(\.id).sorted())
        XCTAssertFalse(order.contains(fixture.albumCreditOnly))
        remote.press(.menu)
        XCTAssertTrue(details.waitForExistence(timeout: 8), app.debugDescription)
        let restoredShuffle = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in focused(shuffle) }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [restoredShuffle], timeout: 8), .completed, app.debugDescription)
        XCTAssertTrue(nowPlayingTab.waitForExistence(timeout: 8), app.debugDescription)
        remote.press(.menu)
        XCTAssertTrue(artistCard.waitForExistence(timeout: 8), app.debugDescription)
        let restoredArtist = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in focused(artistCard) }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [restoredArtist], timeout: 8), .completed, app.debugDescription)
        XCTAssertEqual(field.value as? String, fixture.artistTitle)

        choose(focusTab("Home"), moves: [])
        XCTAssertTrue(home.waitForExistence(timeout: 8), app.debugDescription)
        remote.press(.down)
        let browseStart = try await state()
        let position = browseStart.audibleProgress(session).compactMap(\.ticks).max() ?? 0
        XCTAssertTrue(browseStart.stops.isEmpty)
        _ = try await observe("The original artist track advances at positive gain while browsing Home.") {
            $0.audibleProgress(session).contains { $0.item == first.id && ($0.ticks ?? 0) > position }
        }

        choose(focusTab("Now Playing"), moves: [])
        XCTAssertTrue(reopen.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(reopen.value as? String, first.title)
        choose(reopen, moves: [.down, .down, .right, .up])
        XCTAssertEqual(readQueue(), order)
        let reopened = try await state()
        XCTAssertEqual(reopened.starts.map(\.session), [session])
        XCTAssertEqual(reopened.negotiations.map(\.path), ["/Items/\(first.id)/PlaybackInfo"])
        XCTAssertEqual(reopened.trackReads.count, 2)
        XCTAssertTrue(reopened.stops.isEmpty)

        choosePlayerAction(close)
        let stopped = try await observe("One accepted Close for the original artist track and session.") {
            $0.stops.count == 1 && $0.stops.first?.status == 204
        }
        XCTAssertEqual(stopped.stops.map(\.session), [session])
        XCTAssertEqual(stopped.stops.map(\.item), [first.id])
        XCTAssertGreaterThan(stopped.stops.first?.ticks ?? 0, position)
        XCTAssertTrue(stopped.events.allSatisfy { $0.authorized && (200...299).contains($0.status) })
        XCTAssertEqual(stopped.starts.count, 1)
        XCTAssertTrue(stopped.unexpectedWrites.isEmpty)
        XCTAssertTrue(nowPlayingTab.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(home.waitForExistence(timeout: 8), app.debugDescription)
    }

    func testAppleTVShuffleRetainsEveryVerifiedMusicPlaylistOccurrence() async throws {
        struct Receipt: Decodable {
            struct Track: Decodable, Equatable {
                let id: String
                let title: String
                let entry: String
            }

            struct Playlist: Decodable {
                let id: String
                let title: String
                let occurrences: [Track]
            }

            struct Event: Decodable {
                let path: String
                let status: Int
                let authorized: Bool
                let item: String?
                let session: String?
                let ticks: Int64?
                let paused: Bool?
                let muted: Bool?
                let volume: Int?
            }

            struct Read: Decodable {
                let path: String
                let status: Int
                let authorized: Bool
                let exactViewer: Bool
                let start: String?
            }

            let playlist: String
            let playlistTitle: String
            let playlistLibrary: String
            let original: [Track]
            let updated: [Track]
            let mixed: Playlist
            let playlistReads: [Read]
            let events: [Event]
            let unexpectedWrites: [String]

            var starts: [Event] { events.filter { $0.path == "/Sessions/Playing" } }
            var stops: [Event] { events.filter { $0.path == "/Sessions/Playing/Stopped" } }
            var negotiations: [Event] { events.filter { $0.path.hasSuffix("/PlaybackInfo") } }

            func orderedReads(for id: String) -> [Read] {
                playlistReads.filter { $0.path == "/Playlists/\(id)/Items" && $0.start != nil }
            }

            func playingProgress(_ session: String) -> [Event] {
                events.filter { $0.path == "/Sessions/Playing/Progress" && $0.session == session
                    && $0.authorized && $0.status == 204 && $0.paused == false && $0.muted == false && ($0.volume ?? 0) > 0 }
            }
        }

        let env = ProcessInfo.processInfo.environment
        guard let address = env["MOONFIN_TV_PLAYLIST_ORDINAL_URL"], let url = URL(string: address), url.host() == "127.0.0.1",
              let user = env["MOONFIN_TV_PLAYLIST_ORDINAL_USER"], let key = env["MOONFIN_TV_PLAYLIST_ORDINAL_KEY"] else {
            throw XCTSkip("Run with the disposable stock Apple TV playlist Shuffle fixture.")
        }
        continueAfterFailure = false

        func state(appendSuffix: Bool = false) async throws -> Receipt {
            var request = URLRequest(url: url.appending(path: appendSuffix ? "fixture/append-suffix" : "fixture/state"))
            request.httpMethod = appendSuffix ? "POST" : "GET"
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }

        func observe(_ description: String, _ predicate: (Receipt) -> Bool) async throws -> Receipt {
            let deadline = ContinuousClock.now + .seconds(20)
            var receipt = try await state()
            while !predicate(receipt), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(200))
                receipt = try await state()
            }
            XCTAssertTrue(predicate(receipt), description)
            return receipt
        }

        let fixture = try await state()
        XCTAssertEqual(fixture.original.count, 3)
        XCTAssertEqual(fixture.original[0], fixture.original[1])

        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "useThisProfile",
                               "-preferredStartupAccount", "jellyfin|\(address)|\(user)", "-alwaysAuthenticateSavedProfiles", "NO",
                               "-resumePlayback", "NO"]
        app.launch()
        defer { app.terminate() }

        func focused(_ control: XCUIElement) -> Bool {
            guard control.exists else { return false }
            if control.elementType == .cell { return control.hasFocus }
            return control.hasFocus || control.descendants(matching: .any).allElementsBoundByIndex.contains(where: \.hasFocus)
                || app.cells.containing(control.elementType, identifier: control.identifier).allElementsBoundByIndex.contains(where: \.hasFocus)
        }

        func choose(_ control: XCUIElement, moves: [XCUIRemote.Button], file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertTrue(control.waitForExistence(timeout: 10), app.debugDescription, file: file, line: line)
            for move in moves where !focused(control) { remote.press(move) }
            XCTAssertTrue(focused(control), app.debugDescription, file: file, line: line)
            remote.press(.select)
        }

        func chooseTab(_ label: String, file: StaticString = #filePath, line: UInt = #line) {
            let tabs = app.tabBars.buttons
            let target = tabs[label].firstMatch
            XCTAssertTrue(target.waitForExistence(timeout: 10), app.debugDescription, file: file, line: line)
            for _ in 0..<6 where !tabs.allElementsBoundByIndex.contains(where: focused) { remote.press(.up) }
            for _ in 0..<6 where !focused(target) {
                guard let prior = tabs.allElementsBoundByIndex.first(where: focused) else { break }
                remote.press(prior.frame.midX < target.frame.midX ? .right : .left)
            }
            choose(target, moves: [], file: file, line: line)
        }

        let details = app.navigationBars["Details"].firstMatch
        let home = app.navigationBars["Home"].firstMatch
        let libraries = app.navigationBars["Libraries"].firstMatch
        let shuffle = app.buttons["Shuffle"].firstMatch
        let playAll = app.buttons["detail.play-container"].firstMatch
        let queue = app.buttons["playback.queue"].firstMatch
        let queueBar = app.navigationBars["Playback Queue"].firstMatch
        let close = app.buttons["playback-close"].firstMatch
        let nowPlayingTab = app.tabBars.buttons["Now Playing"].firstMatch
        let nowPlaying = app.buttons["playback.tv.album.reopen"].firstMatch

        func chooseShuffle(file: StaticString = #filePath, line: UInt = #line) {
            let actions = [playAll, shuffle, app.buttons["detail.favorite"].firstMatch,
                           app.buttons["detail.moreActions"].firstMatch]
            let tracks = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "detail.playlist.track."))
            for _ in 0..<8 where !focused(shuffle) {
                if let prior = actions.first(where: focused) {
                    remote.press(prior.frame.midX < shuffle.frame.midX ? .right : .left)
                } else if tracks.allElementsBoundByIndex.contains(where: focused) {
                    remote.press(.up)
                } else {
                    remote.press(.down)
                }
            }
            choose(shuffle, moves: [], file: file, line: line)
        }

        func choosePlayerAction(_ target: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
            let controls = [app.buttons["playback.information.open"].firstMatch,
                            app.buttons["playback.lyrics"].firstMatch, queue, close]
            for move in [XCUIRemote.Button.up, .up, .up, .down, .up] where !controls.contains(where: focused) {
                remote.press(move)
            }
            for _ in 0..<4 where !focused(target) {
                guard let prior = controls.first(where: focused) else { break }
                remote.press(prior.frame.midX < target.frame.midX ? .right : .left)
            }
            choose(target, moves: [], file: file, line: line)
        }

        XCTAssertTrue(home.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertFalse(nowPlayingTab.exists, app.debugDescription)
        chooseTab("Libraries")
        let playlistLibrary = app.cells.containing(.button, identifier: "catalog.library." + fixture.playlistLibrary).firstMatch
        choose(playlistLibrary, moves: Array(repeating: .down, count: 8))
        let musicCard = app.buttons["catalog.item." + fixture.playlist].firstMatch
        choose(musicCard, moves: [.down, .down, .left, .down, .left, .down])
        XCTAssertTrue(shuffle.waitForExistence(timeout: 8), app.debugDescription)

        let changed = try await state(appendSuffix: true)
        XCTAssertEqual(changed.updated.count, 4)
        XCTAssertEqual(Array(changed.updated.prefix(3)), fixture.original)
        XCTAssertTrue(changed.events.isEmpty)
        chooseShuffle()
        let alert = app.alerts["Media Details"].firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 8), app.debugDescription)
        let declined = try await state()
        XCTAssertEqual(declined.orderedReads(for: fixture.playlist).map(\.start), ["0"])
        XCTAssertTrue(declined.events.isEmpty)
        XCTAssertFalse(close.exists || nowPlayingTab.exists, app.debugDescription)
        choose(alert.buttons["OK"].firstMatch, moves: [.down, .up])

        chooseShuffle()
        let started = try await observe("The fully authorized Shuffle starts one exact occurrence at positive gain.") {
            guard let session = $0.starts.first?.session else { return false }
            return $0.starts.count == 1 && !$0.playingProgress(session).isEmpty
        }
        let item = try XCTUnwrap(started.starts.first?.item)
        let session = try XCTUnwrap(started.starts.first?.session)
        let first = try XCTUnwrap(changed.updated.first { $0.id == item })
        XCTAssertEqual(started.starts.first?.ticks, 0)
        XCTAssertEqual(started.orderedReads(for: fixture.playlist).map(\.start), ["0", "0"])
        XCTAssertTrue(started.orderedReads(for: fixture.playlist).allSatisfy { $0.authorized && $0.exactViewer && $0.status == 200 })

        func readQueueOrder() -> [String] {
            XCTAssertTrue(queue.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertEqual(queue.value as? String, first.title, app.debugDescription)
            choosePlayerAction(queue)
            XCTAssertTrue(queueBar.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Previous: ")).firstMatch.exists)
            let prefix = "playback.queue.item."
            let upcoming = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", prefix)).allElementsBoundByIndex
                .sorted { $0.frame.minY < $1.frame.minY }.map { String($0.identifier.dropFirst(prefix.count)) }
            XCTAssertEqual(upcoming.count, changed.updated.count - 1)
            remote.press(.menu)
            XCTAssertTrue(queueBar.waitForNonExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(close.exists && !nowPlayingTab.exists, app.debugDescription)
            return [item] + upcoming
        }

        let firstOrder = readQueueOrder()
        XCTAssertEqual(firstOrder.sorted(), changed.updated.map(\.id).sorted())
        XCTAssertEqual(firstOrder.filter { $0 == fixture.original[0].id }.count, 2)
        let titles = firstOrder.compactMap { id in changed.updated.first(where: { $0.id == id })?.title }
        let orderAttachment = XCTAttachment(string: titles.joined(separator: "\n"))
        orderAttachment.name = "Verified Shuffle Queue Order"
        orderAttachment.lifetime = .keepAlways
        add(orderAttachment)

        remote.press(.menu)
        XCTAssertTrue(shuffle.waitForExistence(timeout: 8), app.debugDescription)
        let restored = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in focused(shuffle) }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [restored], timeout: 8), .completed, app.debugDescription)
        XCTAssertTrue(app.staticTexts[fixture.playlistTitle].firstMatch.exists, app.debugDescription)
        let atMenu = try await state()
        let position = atMenu.playingProgress(session).compactMap(\.ticks).max() ?? 0
        XCTAssertTrue(atMenu.stops.isEmpty)
        remote.press(.menu)
        XCTAssertTrue(musicCard.waitForExistence(timeout: 8), app.debugDescription)
        remote.press(.menu)
        XCTAssertTrue(libraries.waitForExistence(timeout: 8), app.debugDescription)
        chooseTab("Home")
        XCTAssertTrue(home.waitForExistence(timeout: 8), app.debugDescription)
        remote.press(.down)
        let browsing = try await observe("The shuffled first occurrence continues at positive gain in the original session.") {
            $0.playingProgress(session).contains { $0.item == item && ($0.ticks ?? 0) > position + 5_000_000 }
        }
        XCTAssertEqual(browsing.starts.count, 1)
        XCTAssertTrue(browsing.stops.isEmpty)

        chooseTab("Now Playing")
        XCTAssertTrue(nowPlaying.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(nowPlaying.value as? String, first.title)
        choose(nowPlaying, moves: [.down, .down, .right, .up])
        XCTAssertEqual(readQueueOrder(), firstOrder)
        let reopened = try await state()
        XCTAssertEqual(reopened.starts.map(\.session), [session])
        XCTAssertEqual(reopened.negotiations.map(\.path), ["/Items/\(item)/PlaybackInfo"])
        XCTAssertEqual(reopened.orderedReads(for: fixture.playlist).count, 2)
        choosePlayerAction(close)
        let stopped = try await observe("Explicit Close retires only the original shuffled session.") {
            $0.stops.count == 1 && $0.stops.first?.session == session && $0.stops.first?.status == 204
        }
        XCTAssertEqual(stopped.stops.first?.item, item)
        XCTAssertGreaterThan(stopped.stops.first?.ticks ?? 0, position)
        XCTAssertTrue(home.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(nowPlayingTab.waitForNonExistence(timeout: 8), app.debugDescription)

        chooseTab("Libraries")
        choose(playlistLibrary, moves: Array(repeating: .down, count: 8))
        let mixedCard = app.buttons["catalog.item." + fixture.mixed.id].firstMatch
        choose(mixedCard, moves: [.down, .right, .down, .right, .down])
        chooseShuffle()
        let mixed = try await observe("The ordinary mixed Shuffle still starts one of its authorized entries.") { receipt in
            guard let item = receipt.starts.last?.item else { return false }
            return receipt.starts.count == 2 && fixture.mixed.occurrences.contains { $0.id == item }
        }
        let mixedItem = try XCTUnwrap(mixed.starts.last?.item)
        XCTAssertTrue(fixture.mixed.occurrences.contains { $0.id == mixedItem })
        let mixedSession = try XCTUnwrap(mixed.starts.last?.session)
        XCTAssertTrue(close.waitForExistence(timeout: 8), app.debugDescription)
        remote.press(.menu)
        XCTAssertTrue(details.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(nowPlayingTab.exists || close.exists, app.debugDescription)
        XCTAssertTrue(focused(shuffle), app.debugDescription)
        let finished = try await observe("Ordinary mixed Menu retires exactly its own Shuffle session.") {
            $0.stops.map(\.session) == [session, mixedSession] && $0.stops.last?.status == 204
        }
        XCTAssertEqual(finished.stops.last?.item, mixedItem)
        XCTAssertTrue(finished.orderedReads(for: fixture.mixed.id).isEmpty)
        XCTAssertEqual(finished.negotiations.count, 2)
        XCTAssertTrue(finished.events.allSatisfy { $0.authorized && (200...299).contains($0.status) })
        XCTAssertTrue(finished.unexpectedWrites.isEmpty)
    }

    func testAppleTVRetainsTheExactSelectedPlaylistOccurrence() async throws {
        struct Receipt: Decodable {
            struct Occurrence: Decodable, Equatable {
                let id: String
                let title: String
                let entry: String
            }

            struct List: Decodable {
                let id: String
                let title: String
                let occurrences: [Occurrence]
            }

            struct Event: Decodable {
                let path: String
                let status: Int
                let authorized: Bool
                let item: String?
                let session: String?
                let ticks: Int64?
                let paused: Bool?
                let muted: Bool?
                let volume: Int?
            }

            struct Read: Decodable {
                let path: String
                let status: Int
                let authorized: Bool
                let exactViewer: Bool
                let start: String?
            }

            let playlist: String
            let playlistTitle: String
            let playlistLibrary: String
            let original: [Occurrence]
            let updated: [Occurrence]
            let mixed: List
            let stockToneHz: Int
            let playlistReads: [Read]
            let events: [Event]
            let unexpectedWrites: [String]

            var starts: [Event] { events.filter { $0.path == "/Sessions/Playing" } }
            var stops: [Event] { events.filter { $0.path == "/Sessions/Playing/Stopped" } }
            var negotiations: [Event] { events.filter { $0.path.hasSuffix("/PlaybackInfo") } }
            var orderedReads: [Read] { playlistReads.filter { $0.path == "/Playlists/\(playlist)/Items" && $0.start != nil } }

            func playingProgress(_ session: String) -> [Event] {
                events.filter { $0.path == "/Sessions/Playing/Progress" && $0.session == session
                    && $0.authorized && $0.status == 204 && $0.paused == false && $0.muted == false && ($0.volume ?? 0) > 0 }
            }
        }

        let env = ProcessInfo.processInfo.environment
        guard let address = env["MOONFIN_TV_PLAYLIST_ORDINAL_URL"], let url = URL(string: address), url.host() == "127.0.0.1",
              let user = env["MOONFIN_TV_PLAYLIST_ORDINAL_USER"], let key = env["MOONFIN_TV_PLAYLIST_ORDINAL_KEY"] else {
            throw XCTSkip("Run with the disposable stock Apple TV playlist occurrence fixture.")
        }
        continueAfterFailure = false

        func state(appendSuffix: Bool = false) async throws -> Receipt {
            var request = URLRequest(url: url.appending(path: appendSuffix ? "fixture/append-suffix" : "fixture/state"))
            request.httpMethod = appendSuffix ? "POST" : "GET"
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }

        func observe(_ description: String, _ predicate: (Receipt) -> Bool) async throws -> Receipt {
            let deadline = ContinuousClock.now + .seconds(20)
            var receipt = try await state()
            while !predicate(receipt), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(200))
                receipt = try await state()
            }
            XCTAssertTrue(predicate(receipt), description)
            return receipt
        }

        let fixture = try await state()
        XCTAssertEqual(fixture.original.count, 3)
        XCTAssertEqual(fixture.original[0], fixture.original[1])
        XCTAssertLessThanOrEqual(abs(fixture.stockToneHz - 433), 2)

        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "useThisProfile",
                               "-preferredStartupAccount", "jellyfin|\(address)|\(user)", "-alwaysAuthenticateSavedProfiles", "NO",
                               "-resumePlayback", "NO"]
        app.launch()
        defer { app.terminate() }

        func focused(_ control: XCUIElement) -> Bool {
            guard control.exists else { return false }
            if control.elementType == .cell { return control.hasFocus }
            return control.hasFocus || control.descendants(matching: .any).allElementsBoundByIndex.contains(where: \.hasFocus)
                || app.cells.containing(control.elementType, identifier: control.identifier).allElementsBoundByIndex.contains(where: \.hasFocus)
        }

        func focus(_ control: XCUIElement, moves: [XCUIRemote.Button], file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertTrue(control.waitForExistence(timeout: 10), app.debugDescription, file: file, line: line)
            for move in moves where !focused(control) { remote.press(move) }
            XCTAssertTrue(focused(control), app.debugDescription, file: file, line: line)
        }

        func choose(_ control: XCUIElement, moves: [XCUIRemote.Button], file: StaticString = #filePath, line: UInt = #line) {
            focus(control, moves: moves, file: file, line: line)
            remote.press(.select)
        }

        func chooseTab(_ label: String, file: StaticString = #filePath, line: UInt = #line) {
            let tabs = app.tabBars.buttons
            let target = tabs[label].firstMatch
            XCTAssertTrue(target.waitForExistence(timeout: 10), app.debugDescription, file: file, line: line)
            for _ in 0..<6 where !tabs.allElementsBoundByIndex.contains(where: focused) { remote.press(.up) }
            for _ in 0..<6 where !focused(target) {
                guard let prior = tabs.allElementsBoundByIndex.first(where: focused) else { break }
                remote.press(prior.frame.midX < target.frame.midX ? .right : .left)
            }
            choose(target, moves: [], file: file, line: line)
        }

        let first = app.buttons["detail.playlist.track.0"].firstMatch
        let second = app.buttons["detail.playlist.track.1"].firstMatch
        let fourth = app.buttons["detail.playlist.track.3"].firstMatch
        let details = app.navigationBars["Details"].firstMatch
        let home = app.navigationBars["Home"].firstMatch
        let libraries = app.navigationBars["Libraries"].firstMatch
        let queue = app.buttons["playback.queue"].firstMatch
        let queueBar = app.navigationBars["Playback Queue"].firstMatch
        let close = app.buttons["playback-close"].firstMatch
        let nowPlayingTab = app.tabBars.buttons["Now Playing"].firstMatch
        let nowPlaying = app.buttons["playback.tv.album.reopen"].firstMatch

        func focusTrack(at index: Int, file: StaticString = #filePath, line: UInt = #line) {
            let rows = (0..<4).map { app.buttons["detail.playlist.track.\($0)"].firstMatch }
            let target = rows[index]
            XCTAssertTrue(target.waitForExistence(timeout: 8), app.debugDescription, file: file, line: line)
            for _ in 0..<9 where !focused(target) {
                if let current = rows.firstIndex(where: focused) {
                    remote.press(current < index ? .down : .up)
                } else {
                    remote.press(.down)
                }
            }
            focus(target, moves: [], file: file, line: line)
        }

        func openSecondMenu() {
            focusTrack(at: 1)
            remote.press(.select, forDuration: 1)
            XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "View Details").firstMatch
                .waitForExistence(timeout: 8), app.debugDescription)
        }

        func chooseMenu(_ label: String) {
            let row = app.cells.containing(.other, identifier: label).firstMatch
            choose(row, moves: [.down, .down, .up, .up, .down])
        }

        func choosePlayerAction(_ target: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
            let controls = [app.buttons["playback.information.open"].firstMatch,
                            app.buttons["playback.lyrics"].firstMatch, queue, close]
            for move in [XCUIRemote.Button.up, .up, .up, .down, .up] where !controls.contains(where: focused) {
                remote.press(move)
            }
            for _ in 0..<4 where !focused(target) {
                guard let prior = controls.first(where: focused) else { break }
                remote.press(prior.frame.midX < target.frame.midX ? .right : .left)
            }
            choose(target, moves: [], file: file, line: line)
        }

        XCTAssertTrue(home.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertFalse(nowPlayingTab.exists, app.debugDescription)
        chooseTab("Libraries")
        let playlistLibrary = app.cells.containing(.button, identifier: "catalog.library." + fixture.playlistLibrary).firstMatch
        choose(playlistLibrary, moves: Array(repeating: .down, count: 8))
        let musicCard = app.buttons["catalog.item." + fixture.playlist].firstMatch
        choose(musicCard, moves: [.down, .down, .left, .down, .left, .down])
        XCTAssertTrue(details.waitForExistence(timeout: 8), app.debugDescription)

        openSecondMenu()
        chooseMenu("View Details")
        XCTAssertTrue(app.buttons["detail.play"].firstMatch.waitForExistence(timeout: 8), app.debugDescription)
        let ordinaryDetails = try await state()
        XCTAssertTrue(ordinaryDetails.events.isEmpty)
        remote.press(.menu)

        openSecondMenu()
        let changed = try await state(appendSuffix: true)
        let tracks = changed.updated
        XCTAssertEqual(tracks.count, 4)
        XCTAssertEqual(Array(tracks.prefix(3)), fixture.original)
        XCTAssertTrue(changed.events.isEmpty)
        chooseMenu("Play")
        XCTAssertTrue(fourth.waitForExistence(timeout: 10), app.debugDescription)
        let declined = try await state()
        XCTAssertEqual(declined.orderedReads.map(\.start), ["0"])
        XCTAssertTrue(declined.events.isEmpty)
        XCTAssertFalse(close.exists || nowPlayingTab.exists, app.debugDescription)

        focusTrack(at: 1)
        remote.press(.select)
        let started = try await observe("Short Select starts the exact second occurrence once at positive gain.") {
            guard let session = $0.starts.first?.session else { return false }
            return $0.starts.count == 1 && $0.starts.first?.item == tracks[1].id && !$0.playingProgress(session).isEmpty
        }
        let session = try XCTUnwrap(started.starts.first?.session)
        XCTAssertEqual(started.starts.first?.ticks, 0)
        XCTAssertEqual(started.orderedReads.map(\.start), ["0", "0"])
        XCTAssertTrue(started.orderedReads.allSatisfy { $0.authorized && $0.exactViewer && $0.status == 200 })

        func checkQueue() {
            choosePlayerAction(queue)
            XCTAssertTrue(queueBar.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(app.buttons["Previous: " + tracks[0].title].exists, app.debugDescription)
            XCTAssertFalse(app.buttons["playback.queue.item." + tracks[0].id].exists, app.debugDescription)
            let beta = app.buttons["playback.queue.item." + tracks[2].id].firstMatch
            let gamma = app.buttons["playback.queue.item." + tracks[3].id].firstMatch
            XCTAssertTrue(beta.exists && gamma.exists, app.debugDescription)
            XCTAssertLessThan(beta.frame.minY, gamma.frame.minY, app.debugDescription)
            remote.press(.menu)
            XCTAssertTrue(queueBar.waitForNonExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(close.exists && !nowPlayingTab.exists, app.debugDescription)
        }

        checkQueue()
        remote.press(.menu)
        XCTAssertTrue(second.waitForExistence(timeout: 8), app.debugDescription)
        let restored = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in focused(second) }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [restored], timeout: 8), .completed, app.debugDescription)
        XCTAssertFalse(close.exists, app.debugDescription)
        let atMenu = try await state()
        let position = atMenu.playingProgress(session).compactMap(\.ticks).max() ?? 0
        XCTAssertTrue(atMenu.stops.isEmpty)
        remote.press(.menu)
        XCTAssertTrue(musicCard.waitForExistence(timeout: 8), app.debugDescription)
        remote.press(.menu)
        XCTAssertTrue(libraries.waitForExistence(timeout: 8), app.debugDescription)
        chooseTab("Home")
        XCTAssertTrue(home.waitForExistence(timeout: 8), app.debugDescription)
        remote.press(.down)
        let browsing = try await observe("The selected occurrence continues in the exact original session while browsing.") {
            $0.playingProgress(session).contains { $0.item == tracks[1].id && ($0.ticks ?? 0) > position + 5_000_000 }
        }
        XCTAssertEqual(browsing.starts.count, 1)
        XCTAssertTrue(browsing.stops.isEmpty)
        chooseTab("Now Playing")
        XCTAssertTrue(nowPlaying.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(nowPlaying.value as? String, tracks[1].title)
        choose(nowPlaying, moves: [.down, .down, .right, .up])
        checkQueue()
        let reopened = try await state()
        XCTAssertEqual(reopened.starts.map(\.session), [session])
        XCTAssertEqual(reopened.negotiations.count, 1)
        XCTAssertEqual(reopened.orderedReads.count, 2)
        choosePlayerAction(close)
        let stopped = try await observe("Explicit Close retires only the selected exact session.") {
            $0.stops.count == 1 && $0.stops.first?.session == session && $0.stops.first?.status == 204
        }
        XCTAssertEqual(stopped.stops.first?.item, tracks[1].id)
        XCTAssertGreaterThan(stopped.stops.first?.ticks ?? 0, position)
        XCTAssertTrue(home.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(nowPlayingTab.waitForNonExistence(timeout: 8), app.debugDescription)

        chooseTab("Libraries")
        choose(playlistLibrary, moves: Array(repeating: .down, count: 8))
        let mixedCard = app.buttons["catalog.item." + fixture.mixed.id].firstMatch
        choose(mixedCard, moves: [.down, .right, .down, .right, .down])
        focusTrack(at: 0)
        remote.press(.select)
        let mixed = try await observe("The existing mixed playlist row still plays its ordinary exact Audio item.") {
            $0.starts.count == 2 && $0.starts.last?.item == fixture.mixed.occurrences.first?.id
        }
        let mixedSession = try XCTUnwrap(mixed.starts.last?.session)
        XCTAssertTrue(close.waitForExistence(timeout: 8), app.debugDescription)
        remote.press(.menu)
        XCTAssertTrue(first.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(nowPlayingTab.exists || close.exists, app.debugDescription)
        let finished = try await observe("Ordinary mixed Menu still retires its one exact session.") {
            $0.stops.map(\.session) == [session, mixedSession] && $0.stops.last?.status == 204
        }
        XCTAssertEqual(finished.negotiations.count, 2)
        XCTAssertTrue(finished.events.allSatisfy { $0.authorized && (200...299).contains($0.status) })
        XCTAssertTrue(finished.unexpectedWrites.isEmpty)
    }

    func testAppleTVReopensTheSamePrivateMusicPlaylistWithItsRepeatedOccurrence() async throws {
        struct Receipt: Decodable {
            struct Playlist: Decodable {
                struct Occurrence: Decodable {
                    let id: String
                    let title: String
                    let type: String
                    let entry: String
                }

                let id: String
                let title: String
                let occurrences: [Occurrence]
            }

            struct Event: Decodable {
                let path: String
                let status: Int
                let authorized: Bool
                let item: String?
                let session: String?
                let ticks: Int64?
                let paused: Bool?
                let muted: Bool?
                let volume: Int?
            }

            struct Read: Decodable {
                let path: String
                let status: Int
                let authorized: Bool
                let exactViewer: Bool
                let start: String?
            }

            let music: Playlist
            let mixed: Playlist
            let playlistLibrary: String
            let stockToneHz: Int
            let playlistReads: [Read]
            let events: [Event]
            let unexpectedWrites: [String]

            var starts: [Event] { events.filter { $0.path == "/Sessions/Playing" } }
            var stops: [Event] { events.filter { $0.path == "/Sessions/Playing/Stopped" } }
            var negotiations: [Event] { events.filter { $0.path.hasSuffix("/PlaybackInfo") } }

            func playingProgress(_ session: String) -> [Event] {
                events.filter { $0.path == "/Sessions/Playing/Progress" && $0.session == session
                    && $0.authorized && $0.status == 204 && $0.paused == false && $0.muted == false && ($0.volume ?? 0) > 0 }
            }

            func exactReads(for playlist: Playlist) -> [Read] {
                playlistReads.filter { $0.path == "/Playlists/\(playlist.id)/Items" && $0.start != nil }
            }
        }

        let env = ProcessInfo.processInfo.environment
        guard let address = env["MOONFIN_TV_MUSIC_PLAYLIST_URL"], let url = URL(string: address), url.host() == "127.0.0.1",
              let user = env["MOONFIN_TV_MUSIC_PLAYLIST_USER"], let key = env["MOONFIN_TV_MUSIC_PLAYLIST_KEY"] else {
            throw XCTSkip("Run with the disposable Apple TV stock Jellyfin music playlist fixture.")
        }
        continueAfterFailure = false

        func state() async throws -> Receipt {
            var request = URLRequest(url: url.appending(path: "fixture/state"))
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }

        func observe(_ description: String, _ predicate: (Receipt) -> Bool) async throws -> Receipt {
            let deadline = ContinuousClock.now + .seconds(20)
            var receipt = try await state()
            while !predicate(receipt), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(200))
                receipt = try await state()
            }
            XCTAssertTrue(predicate(receipt), description)
            return receipt
        }

        let fixture = try await state()
        let tracks = fixture.music.occurrences
        XCTAssertEqual(tracks.count, 3)
        XCTAssertEqual(tracks[0].id, tracks[1].id)
        XCTAssertEqual(tracks[0].entry, tracks[1].entry)
        XCTAssertNotEqual(tracks[1].id, tracks[2].id)
        XCTAssertEqual(fixture.mixed.occurrences.map(\.type), ["Audio", "Movie"])
        XCTAssertLessThanOrEqual(abs(fixture.stockToneHz - 433), 2)

        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "useThisProfile",
                               "-preferredStartupAccount", "jellyfin|\(address)|\(user)", "-alwaysAuthenticateSavedProfiles", "NO",
                               "-resumePlayback", "NO"]
        app.launch()
        defer { app.terminate() }

        func focused(_ control: XCUIElement) -> Bool {
            guard control.exists else { return false }
            if control.elementType == .cell { return control.hasFocus }
            return control.hasFocus || control.descendants(matching: .any).allElementsBoundByIndex.contains(where: \.hasFocus)
                || app.cells.containing(control.elementType, identifier: control.identifier).allElementsBoundByIndex.contains(where: \.hasFocus)
        }

        func choose(_ control: XCUIElement, moves: [XCUIRemote.Button], file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertTrue(control.waitForExistence(timeout: 10), app.debugDescription, file: file, line: line)
            for move in moves where !focused(control) { remote.press(move) }
            XCTAssertTrue(focused(control), app.debugDescription, file: file, line: line)
            remote.press(.select)
        }

        func chooseTab(_ label: String, file: StaticString = #filePath, line: UInt = #line) {
            let tabs = app.tabBars.buttons
            let target = tabs[label].firstMatch
            XCTAssertTrue(target.waitForExistence(timeout: 10), app.debugDescription, file: file, line: line)
            for _ in 0..<6 where !tabs.allElementsBoundByIndex.contains(where: focused) { remote.press(.up) }
            for _ in 0..<6 where !focused(target) {
                guard let prior = tabs.allElementsBoundByIndex.first(where: focused) else { break }
                remote.press(prior.frame.midX < target.frame.midX ? .right : .left)
            }
            choose(target, moves: [], file: file, line: line)
        }

        let play = app.buttons["detail.play-container"].firstMatch
        let queue = app.buttons["playback.queue"].firstMatch
        let close = app.buttons["playback-close"].firstMatch
        let nowPlayingTab = app.tabBars.buttons["Now Playing"].firstMatch
        let nowPlaying = app.buttons["playback.tv.album.reopen"].firstMatch
        let fullQueue = app.navigationBars["Playback Queue"].firstMatch
        let home = app.navigationBars["Home"].firstMatch
        let libraries = app.navigationBars["Libraries"].firstMatch
        let details = app.navigationBars["Details"].firstMatch

        func choosePlayerAction(_ target: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
            let controls = [app.buttons["playback.information.open"].firstMatch,
                            app.buttons["playback.lyrics"].firstMatch, queue, close]
            for move in [XCUIRemote.Button.up, .up, .up, .down, .up] where !controls.contains(where: focused) {
                remote.press(move)
            }
            for _ in 0..<4 where !focused(target) {
                guard let prior = controls.first(where: focused) else { break }
                remote.press(prior.frame.midX < target.frame.midX ? .right : .left)
            }
            choose(target, moves: [], file: file, line: line)
        }

        func checkQueue(session: String, file: StaticString = #filePath, line: UInt = #line) async throws {
            choosePlayerAction(queue, file: file, line: line)
            XCTAssertTrue(fullQueue.waitForExistence(timeout: 8), app.debugDescription, file: file, line: line)
            let current = app.staticTexts[tracks[0].title].firstMatch
            let duplicate = app.buttons["playback.queue.item." + tracks[1].id].firstMatch
            let third = app.buttons["playback.queue.item." + tracks[2].id].firstMatch
            XCTAssertTrue(current.exists && duplicate.exists && third.exists, app.debugDescription, file: file, line: line)
            XCTAssertEqual(duplicate.label, tracks[1].title, file: file, line: line)
            XCTAssertLessThan(current.frame.minY, duplicate.frame.minY, app.debugDescription, file: file, line: line)
            XCTAssertLessThan(duplicate.frame.minY, third.frame.minY, app.debugDescription, file: file, line: line)
            remote.press(.menu)
            XCTAssertTrue(fullQueue.waitForNonExistence(timeout: 8), app.debugDescription, file: file, line: line)
            XCTAssertTrue(close.exists && !nowPlayingTab.exists, app.debugDescription, file: file, line: line)
            let returned = try await state()
            XCTAssertEqual(returned.starts.map(\.session), [session], file: file, line: line)
            XCTAssertTrue(returned.stops.isEmpty, file: file, line: line)
        }

        XCTAssertTrue(home.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertFalse(nowPlayingTab.exists, app.debugDescription)
        chooseTab("Libraries")
        let playlistLibrary = app.cells.containing(.button, identifier: "catalog.library." + fixture.playlistLibrary).firstMatch
        choose(playlistLibrary, moves: Array(repeating: .down, count: 8))
        let musicRow = app.buttons["catalog.item." + fixture.music.id].firstMatch
        choose(musicRow, moves: [.down, .down, .left, .down, .left, .down])
        XCTAssertTrue(details.waitForExistence(timeout: 8), app.debugDescription)
        choose(play, moves: [.down, .down, .left, .left, .up])

        let started = try await observe("Play All reads the exact queue and starts its first stock tone at positive gain.") {
            guard let session = $0.starts.first?.session else { return false }
            return $0.starts.count == 1 && $0.starts.first?.item == tracks[0].id && !$0.playingProgress(session).isEmpty
        }
        let session = try XCTUnwrap(started.starts.first?.session)
        XCTAssertEqual(started.exactReads(for: fixture.music).map(\.start), ["0"])
        XCTAssertTrue(started.exactReads(for: fixture.music).allSatisfy { $0.authorized && $0.exactViewer && $0.status == 200 })
        XCTAssertFalse(app.cells["Watch Together"].exists, app.debugDescription)
        try await checkQueue(session: session)

        remote.press(.menu)
        XCTAssertTrue(play.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.staticTexts[fixture.music.title].firstMatch.exists, app.debugDescription)
        XCTAssertFalse(close.exists, app.debugDescription)
        let atMenu = try await state()
        let position = atMenu.playingProgress(session).compactMap(\.ticks).max() ?? 0
        XCTAssertTrue(atMenu.stops.isEmpty)
        remote.press(.menu)
        XCTAssertTrue(musicRow.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(play.exists, app.debugDescription)
        remote.press(.menu)
        XCTAssertTrue(libraries.waitForExistence(timeout: 8), app.debugDescription)
        chooseTab("Home")
        XCTAssertTrue(home.waitForExistence(timeout: 8), app.debugDescription)
        remote.press(.down)
        let browsing = try await observe("The same original audio occurrence keeps progressing at positive gain while browsing.") {
            $0.playingProgress(session).contains { $0.item == tracks[0].id && ($0.ticks ?? 0) > position + 5_000_000 }
        }
        XCTAssertEqual(browsing.starts.count, 1)
        XCTAssertTrue(browsing.stops.isEmpty)

        func reopen(file: StaticString = #filePath, line: UInt = #line) {
            chooseTab("Now Playing", file: file, line: line)
            XCTAssertTrue(nowPlaying.waitForExistence(timeout: 8), app.debugDescription, file: file, line: line)
            XCTAssertEqual(nowPlaying.value as? String, tracks[0].title, file: file, line: line)
            XCTAssertFalse(close.exists, app.debugDescription, file: file, line: line)
            choose(nowPlaying, moves: [.down, .down, .right, .up], file: file, line: line)
            XCTAssertTrue(close.waitForExistence(timeout: 8), app.debugDescription, file: file, line: line)
        }

        reopen()
        try await checkQueue(session: session)
        let reopened = try await state()
        XCTAssertEqual(reopened.negotiations.count, 1)
        XCTAssertEqual(reopened.exactReads(for: fixture.music).count, 1)
        choosePlayerAction(close)
        let stopped = try await observe("Explicit Close sends one authorized Stop for the original exact occurrence.") {
            $0.stops.count == 1 && $0.stops.first?.session == session && $0.stops.first?.status == 204
        }
        XCTAssertEqual(stopped.stops.first?.item, tracks[0].id)
        XCTAssertGreaterThan(stopped.stops.first?.ticks ?? 0, position)
        XCTAssertTrue(home.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(nowPlayingTab.waitForNonExistence(timeout: 8), app.debugDescription)

        chooseTab("Libraries")
        XCTAssertTrue(libraries.waitForExistence(timeout: 8), app.debugDescription)
        choose(playlistLibrary, moves: Array(repeating: .down, count: 8))
        let mixedRow = app.buttons["catalog.item." + fixture.mixed.id].firstMatch
        choose(mixedRow, moves: [.down, .right, .down, .right, .down])
        choose(play, moves: [.down, .down, .left, .left, .up])
        let mixed = try await observe("Ordinary mixed Play All starts its untouched Audio item.") {
            $0.starts.count == 2 && $0.starts.last?.item == fixture.mixed.occurrences.first?.id
        }
        let mixedSession = try XCTUnwrap(mixed.starts.last?.session)
        XCTAssertTrue(close.waitForExistence(timeout: 8), app.debugDescription)
        remote.press(.menu)
        XCTAssertTrue(play.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.staticTexts[fixture.mixed.title].firstMatch.exists, app.debugDescription)
        XCTAssertFalse(close.exists || nowPlayingTab.exists, app.debugDescription)
        let finished = try await observe("Ordinary mixed Menu still closes and retires its one exact session.") {
            $0.stops.map(\.session) == [session, mixedSession] && $0.stops.last?.status == 204
        }
        XCTAssertTrue(finished.exactReads(for: fixture.mixed).isEmpty)
        XCTAssertEqual(finished.negotiations.count, 2)
        XCTAssertTrue(finished.events.allSatisfy { $0.authorized && (200...299).contains($0.status) })
        XCTAssertTrue(finished.unexpectedWrites.isEmpty)
    }

    func testAppleTVAlbumTransportStepsExactEmbeddedChaptersBeforeOccurrences() async throws {
        struct Receipt: Decodable {
            struct Track: Decodable {
                let id: String
                let title: String
            }

            struct Event: Decodable {
                let path: String
                let status: Int
                let authorized: Bool
                let item: String?
                let session: String?
                let ticks: Int64?
                let method: String?
            }

            struct Chapter: Decodable {
                let title: String
                let start: Double
            }

            let album: String
            let stockChapters: [Chapter]
            let heldChapterStopAttempts: Int
            let tracks: [Track]
            let events: [Event]
            let unexpectedWrites: [String]

            var starts: [Event] { events.filter { $0.path == "/Sessions/Playing" } }
            var stops: [Event] { events.filter { $0.path == "/Sessions/Playing/Stopped" } }
            var acceptedStops: [Event] { stops.filter { $0.status == 204 } }

        }

        let env = ProcessInfo.processInfo.environment
        guard let address = env["MOONFIN_TV_ALBUM_BROWSING_URL"], let url = URL(string: address), url.host() == "127.0.0.1",
              let user = env["MOONFIN_TV_ALBUM_BROWSING_USER"], let key = env["MOONFIN_TV_ALBUM_BROWSING_KEY"] else {
            throw XCTSkip("Run with the disposable stock Jellyfin embedded chapter album fixture.")
        }
        continueAfterFailure = false

        func request(_ path: String, method: String = "GET", status: Int = 200) async throws -> Data {
            var request = URLRequest(url: url.appending(path: "fixture/" + path))
            request.httpMethod = method
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, status)
            return data
        }

        func state() async throws -> Receipt {
            try await JSONDecoder().decode(Receipt.self, from: request("state"))
        }

        func observe(_ description: String, _ ready: (Receipt) -> Bool) async throws -> Receipt {
            let deadline = ContinuousClock.now + .seconds(20)
            var receipt = try await state()
            while !ready(receipt), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(150))
                receipt = try await state()
            }
            XCTAssertTrue(ready(receipt), description)
            return receipt
        }

        let initial = try await state()
        XCTAssertEqual(initial.tracks.count, 3)
        let tracks = initial.tracks
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "useThisProfile",
                               "-preferredStartupAccount", "jellyfin|\(address)|\(user)", "-alwaysAuthenticateSavedProfiles", "NO",
                               "-resumePlayback", "NO"]
        app.launch()
        defer { app.terminate() }

        func focused(_ control: XCUIElement) -> Bool {
            control.exists && (control.hasFocus
                || control.descendants(matching: .any).allElementsBoundByIndex.contains(where: \.hasFocus)
                || app.cells.containing(control.elementType, identifier: control.identifier).allElementsBoundByIndex.contains(where: \.hasFocus))
        }

        func choose(_ control: XCUIElement, moves: [XCUIRemote.Button], file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertTrue(control.waitForExistence(timeout: 10), app.debugDescription, file: file, line: line)
            for move in moves where !focused(control) { remote.press(move) }
            XCTAssertTrue(focused(control), app.debugDescription, file: file, line: line)
            remote.press(.select)
        }

        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 15), app.debugDescription)
        choose(app.buttons["catalog.item." + initial.album].firstMatch, moves: [.down, .down, .down, .right, .left, .up, .down])
        let play = app.buttons["detail.play-container"].firstMatch
        choose(play, moves: [.down, .left, .left, .up])

        let previous = app.buttons["playback.music.previous"].firstMatch
        let next = app.buttons["playback.music.next"].firstMatch
        let repeatButton = app.buttons["playback.music.repeat"].firstMatch
        let queue = app.buttons["playback.queue"].firstMatch
        let close = app.buttons["playback-close"].firstMatch

        func choosePlayerAction(_ target: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertTrue(target.waitForExistence(timeout: 10), app.debugDescription, file: file, line: line)
            let controls = [app.buttons["playback.timeline.open"].firstMatch,
                            app.buttons["playback.information.open"].firstMatch,
                            app.buttons["playback.lyrics"].firstMatch, previous, next, repeatButton, queue, close]
            for move in [XCUIRemote.Button.up, .up, .up, .down, .up] where !controls.contains(where: focused) {
                remote.press(move)
            }
            for _ in 0..<8 where !focused(target) {
                guard let focusedAction = controls.first(where: focused) else { break }
                remote.press(focusedAction.frame.midX < target.frame.midX ? .right : .left)
            }
            choose(target, moves: [], file: file, line: line)
        }

        func waitForFocus(_ target: XCUIElement) async throws {
            let deadline = ContinuousClock.now + .seconds(5)
            while !focused(target), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(80))
            }
            XCTAssertTrue(focused(target), app.debugDescription)
        }

        func waitForTrack(_ index: Int, startCount: Int, file: StaticString = #filePath, line: UInt = #line) async throws -> String {
            let receipt = try await observe("New Start \(startCount) selects only album track \(index + 1).") {
                $0.starts.count >= startCount
            }
            XCTAssertEqual(receipt.starts.count, startCount, file: file, line: line)
            XCTAssertEqual(receipt.starts.last?.item, tracks[index].id, file: file, line: line)
            return try XCTUnwrap(receipt.starts.last?.session, file: file, line: line)
        }

        @discardableResult
        func observeChapter(_ targets: [Double], direction: XCUIElement, session: String) async throws -> Double {
            let before = try await state()
            if focused(direction) {
                remote.press(.select)
            } else {
                choosePlayerAction(direction)
            }

            func matchedChapter(_ receipt: Receipt) -> Double? {
                for event in receipt.events.dropFirst(before.events.count) {
                    guard event.path == "/Sessions/Playing/Progress", event.session == session, event.authorized,
                          event.status == 204, event.method == "DirectPlay", let ticks = event.ticks else { continue }
                    let landed = Double(ticks) / 10_000_000
                    if let chapter = targets.first(where: { abs(landed - $0) < 1.25 }) { return chapter }
                }
                return nil
            }

            let landed = try await observe("The same exact playback seeks to source chapter \(targets).") {
                matchedChapter($0) != nil
            }
            XCTAssertEqual(landed.starts.compactMap(\.session), [session])
            XCTAssertTrue(landed.stops.isEmpty)
            XCTAssertTrue(focused(direction), app.debugDescription)
            return try XCTUnwrap(matchedChapter(landed))
        }

        XCTAssertEqual(initial.stockChapters.map(\.start), [0, 17, 39])
        XCTAssertEqual(initial.stockChapters.map(\.title), ["Opening Signal", "Middle Signal", "Final Signal"])
        let opening = try await waitForTrack(0, startCount: 1)
        XCTAssertTrue(previous.waitForExistence(timeout: 8) && next.exists, app.debugDescription)
        XCTAssertEqual(repeatButton.value as? String, "Off")
        XCTAssertFalse(app.buttons["playback.audio.controls"].exists, app.debugDescription)
        try await observeChapter([17], direction: next, session: opening)
        try await observeChapter([39], direction: next, session: opening)
        _ = try await observe("The exact source clock passes the final chapter's three-second Previous grace.") {
            $0.events.contains { $0.path == "/Sessions/Playing/Progress" && $0.session == opening
                && ($0.ticks ?? 0) > 421_000_000 }
        }
        try await observeChapter([39], direction: previous, session: opening)
        try await observeChapter([17], direction: previous, session: opening)
        try await observeChapter([0], direction: previous, session: opening)

        choosePlayerAction(repeatButton)
        XCTAssertEqual(repeatButton.value as? String, "All")
        choosePlayerAction(repeatButton)
        XCTAssertEqual(repeatButton.value as? String, "One")
        let oneChapter = try await observeChapter([17, 39], direction: next, session: opening)
        if oneChapter == 17 { try await observeChapter([39], direction: next, session: opening) }
        choosePlayerAction(repeatButton)
        XCTAssertEqual(repeatButton.value as? String, "Off")

        choosePlayerAction(next)
        let held = try await observe("Next beyond the last chapter awaits the exact original Stop.") {
            $0.heldChapterStopAttempts == 1
        }
        XCTAssertEqual(held.starts.compactMap(\.session), [opening])
        XCTAssertTrue(held.stops.isEmpty)
        XCTAssertTrue(focused(next), app.debugDescription)
        remote.press(.select)
        let duplicate = try await state()
        XCTAssertEqual(duplicate.heldChapterStopAttempts, 1)
        XCTAssertEqual(duplicate.starts.compactMap(\.session), [opening])
        _ = try await request("release-repeat-stop", method: "POST", status: 204)

        let beta = try await waitForTrack(1, startCount: 2)
        try await waitForFocus(next)
        remote.press(.left)
        XCTAssertTrue(focused(previous), app.debugDescription)
        remote.press(.select)
        let returned = try await waitForTrack(0, startCount: 3)
        try await waitForFocus(previous)
        let returnedState = try await state()
        XCTAssertLessThan(try XCTUnwrap(returnedState.acceptedStops.first(where: { $0.session == beta })?.ticks), 40_000_000)
        XCTAssertGreaterThan(try XCTUnwrap(returnedState.acceptedStops.first(where: { $0.session == opening })?.ticks), 390_000_000)

        remote.press(.menu)
        XCTAssertTrue(play.waitForExistence(timeout: 8), app.debugDescription)
        remote.press(.menu)
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 8), app.debugDescription)
        let tabs = app.tabBars.buttons
        let nowPlayingTab = tabs["Now Playing"].firstMatch
        XCTAssertTrue(nowPlayingTab.waitForExistence(timeout: 10), app.debugDescription)
        for _ in 0..<7 where !tabs.allElementsBoundByIndex.contains(where: focused) { remote.press(.up) }
        for _ in 0..<7 where !focused(nowPlayingTab) {
            guard let prior = tabs.allElementsBoundByIndex.first(where: focused) else { break }
            remote.press(prior.frame.midX < nowPlayingTab.frame.midX ? .right : .left)
        }
        choose(nowPlayingTab, moves: [])
        let reopen = app.buttons["playback.tv.album.reopen"].firstMatch
        XCTAssertTrue(reopen.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(reopen.value as? String, tracks[0].title)
        choose(reopen, moves: [.down, .down, .right, .up])
        XCTAssertTrue(next.waitForExistence(timeout: 8), app.debugDescription)
        let reopened = try await state()
        XCTAssertEqual(reopened.starts.last?.session, returned)
        XCTAssertEqual(reopened.starts.count, 3)
        XCTAssertEqual(reopened.acceptedStops.count, 2)
        try await waitForFocus(previous)

        choosePlayerAction(close)
        XCTAssertTrue(app.tabBars.buttons["Now Playing"].waitForNonExistence(timeout: 8), app.debugDescription)
        let closed = try await observe("Close retires the exact re-opened session without another Start.") {
            $0.acceptedStops.count >= 3
        }
        let sessions = closed.starts.compactMap(\.session)
        XCTAssertEqual(closed.starts.compactMap(\.item), [0, 1, 0].map { tracks[$0].id })
        XCTAssertEqual(Set(sessions).count, 3)
        XCTAssertEqual(closed.acceptedStops.compactMap(\.session), sessions)
        XCTAssertEqual(closed.stops.count, 3)
        XCTAssertEqual(closed.heldChapterStopAttempts, 1)
        XCTAssertTrue((closed.starts + closed.stops).allSatisfy { $0.authorized && $0.method == "DirectPlay" })
        let paired = closed.events.filter {
            $0.status == 204 && ($0.path == "/Sessions/Playing" || $0.path.hasSuffix("/Stopped"))
        }
        XCTAssertEqual(paired.count, 6)
        for (index, session) in sessions.enumerated() {
            XCTAssertEqual(paired[index * 2].path, "/Sessions/Playing")
            XCTAssertEqual(paired[index * 2 + 1].path, "/Sessions/Playing/Stopped")
            XCTAssertEqual(paired[index * 2].session, session)
            XCTAssertEqual(paired[index * 2 + 1].session, session)
        }
        XCTAssertTrue(closed.unexpectedWrites.isEmpty)
    }

    func testAppleTVEncodedAlbumAwaitsBothRetirementReceipts() async throws {
        struct Receipt: Decodable {
            struct Track: Decodable {
                let id: String
                let title: String
            }

            struct Event: Decodable {
                let path: String
                let status: Int
                let authorized: Bool
                let item: String?
                let session: String?
                let ticks: Int64?
                let paused: Bool?
                let muted: Bool?
                let volume: Int?
                let method: String?
            }

            struct EncoderAttempt: Decodable {
                let phase: String
                let session: String?
                let exactDevice: Bool
                let authorized: Bool
            }

            let album: String
            let tracks: [Track]
            let encoderAttempts: [EncoderAttempt]
            let successfulAudioSegments: Int
            let events: [Event]
            let unexpectedWrites: [String]

            var starts: [Event] { events.filter { $0.path == "/Sessions/Playing" } }
            var stops: [Event] { events.filter { $0.path == "/Sessions/Playing/Stopped" } }
            var acceptedStops: [Event] { stops.filter { $0.status == 204 } }
            var releases: [Event] { events.filter { $0.path == "/Videos/ActiveEncodings" } }

        }

        let env = ProcessInfo.processInfo.environment
        guard let address = env["MOONFIN_TV_ALBUM_BROWSING_URL"], let url = URL(string: address), url.host() == "127.0.0.1",
              let user = env["MOONFIN_TV_ALBUM_BROWSING_USER"], let key = env["MOONFIN_TV_ALBUM_BROWSING_KEY"] else {
            throw XCTSkip("Run with the exact stock Jellyfin encoded album fixture.")
        }
        continueAfterFailure = false

        func request(_ path: String, method: String = "GET", status: Int = 200) async throws -> Data {
            var request = URLRequest(url: url.appending(path: "fixture/" + path))
            request.httpMethod = method
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, status)
            return data
        }

        func state() async throws -> Receipt {
            try await JSONDecoder().decode(Receipt.self, from: request("state"))
        }

        func observe(_ description: String, seconds: Int = 20, _ ready: (Receipt) -> Bool) async throws -> Receipt {
            let deadline = ContinuousClock.now + .seconds(seconds)
            var receipt = try await state()
            while !ready(receipt), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(150))
                receipt = try await state()
            }
            XCTAssertTrue(ready(receipt), description)
            return receipt
        }

        let initial = try await state()
        XCTAssertEqual(initial.tracks.count, 3)
        let tracks = initial.tracks
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "useThisProfile",
                               "-preferredStartupAccount", "jellyfin|\(address)|\(user)", "-alwaysAuthenticateSavedProfiles", "NO",
                               "-resumePlayback", "NO"]
        app.launch()
        defer { app.terminate() }

        func focused(_ control: XCUIElement) -> Bool {
            control.exists && (control.hasFocus
                || control.descendants(matching: .any).allElementsBoundByIndex.contains(where: \.hasFocus)
                || app.cells.containing(control.elementType, identifier: control.identifier).allElementsBoundByIndex.contains(where: \.hasFocus))
        }

        func choose(_ control: XCUIElement, moves: [XCUIRemote.Button], file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertTrue(control.waitForExistence(timeout: 10), app.debugDescription, file: file, line: line)
            for move in moves where !focused(control) { remote.press(move) }
            XCTAssertTrue(focused(control), app.debugDescription, file: file, line: line)
            remote.press(.select)
        }

        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 15), app.debugDescription)
        choose(app.buttons["catalog.item." + initial.album].firstMatch, moves: [.down, .down, .down, .right, .left, .up, .down])
        let play = app.buttons["detail.play-container"].firstMatch
        choose(play, moves: [.down, .left, .left, .up])

        let previous = app.buttons["playback.music.previous"].firstMatch
        let next = app.buttons["playback.music.next"].firstMatch
        let repeatButton = app.buttons["playback.music.repeat"].firstMatch
        let queue = app.buttons["playback.queue"].firstMatch
        let close = app.buttons["playback-close"].firstMatch

        func choosePlayerAction(_ target: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertTrue(target.waitForExistence(timeout: 10), app.debugDescription, file: file, line: line)
            let controls = [app.buttons["playback.information.open"].firstMatch,
                            app.buttons["playback.lyrics"].firstMatch, previous, next, repeatButton, queue, close]
            for move in [XCUIRemote.Button.up, .up, .up, .down, .up] where !controls.contains(where: focused) {
                remote.press(move)
            }
            for _ in 0..<8 where !focused(target) {
                guard let focusedAction = controls.first(where: focused) else { break }
                remote.press(focusedAction.frame.midX < target.frame.midX ? .right : .left)
            }
            choose(target, moves: [], file: file, line: line)
        }

        func waitForFocus(_ target: XCUIElement) async throws {
            let deadline = ContinuousClock.now + .seconds(5)
            while !focused(target), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(80))
            }
            XCTAssertTrue(focused(target), app.debugDescription)
        }

        func waitForTrack(_ index: Int, startCount: Int, seconds: Int = 20, file: StaticString = #filePath, line: UInt = #line) async throws -> String {
            let receipt = try await observe("New Start \(startCount) selects only album track \(index + 1).", seconds: seconds) {
                $0.starts.count >= startCount
            }
            XCTAssertEqual(receipt.starts.count, startCount, file: file, line: line)
            XCTAssertEqual(receipt.starts.last?.item, tracks[index].id, file: file, line: line)
            return try XCTUnwrap(receipt.starts.last?.session, file: file, line: line)
        }

        func phase(_ name: String) async throws {
            _ = try await request("encoder/" + name, method: "POST", status: 204)
        }

        let opening = try await waitForTrack(0, startCount: 1)
        XCTAssertEqual(repeatButton.value as? String, "Off")
        let audible = try await observe("Stock serves actual encoder segments and the original exact playback advances.") {
            $0.successfulAudioSegments > 0 && $0.events.contains { event in
                event.path == "/Sessions/Playing/Progress" && event.session == opening && event.method == "Transcode"
                    && event.paused == false && event.muted == false && (event.volume ?? 0) > 0
                    && (event.ticks ?? 0) > 45_000_000
            }
        }
        choosePlayerAction(previous)
        let restarted = try await observe("Late Previous restarts the same native encoded session.") {
            $0.events.dropFirst(audible.events.count).contains {
                $0.path == "/Sessions/Playing/Progress" && $0.session == opening && ($0.ticks ?? 10_000_000) < 10_000_000
            }
        }
        XCTAssertEqual(restarted.starts.compactMap(\.session), [opening])
        XCTAssertTrue(restarted.stops.isEmpty && restarted.encoderAttempts.isEmpty)

        try await phase("deny-stop")
        choosePlayerAction(next)
        let refusal = app.alerts["Playback Unavailable"].firstMatch
        XCTAssertTrue(refusal.waitForExistence(timeout: 8), app.debugDescription)
        let refused = try await state()
        XCTAssertEqual(refused.stops.map(\.status), [403])
        XCTAssertEqual(refused.stops.compactMap(\.session), [opening])
        XCTAssertTrue(refused.encoderAttempts.isEmpty)
        XCTAssertEqual(refused.starts.compactMap(\.session), [opening])
        remote.press(.select)
        XCTAssertTrue(refusal.waitForNonExistence(timeout: 8), app.debugDescription)
        try await waitForFocus(next)

        try await phase("hold-alpha")
        remote.press(.select)
        let heldManual = try await observe("The positive original Stop is followed by its held exact encoder DELETE.") {
            $0.encoderAttempts.count == 1
        }
        XCTAssertEqual(heldManual.acceptedStops.last?.session, opening)
        XCTAssertEqual(heldManual.starts.compactMap(\.session), [opening])
        XCTAssertEqual(heldManual.encoderAttempts.first?.session, opening)
        XCTAssertTrue(heldManual.encoderAttempts.first?.exactDevice == true)
        XCTAssertTrue(heldManual.releases.isEmpty)
        XCTAssertTrue(focused(next), app.debugDescription)
        remote.press(.select)
        let duplicate = try await state()
        XCTAssertEqual(duplicate.encoderAttempts.count, 1)
        XCTAssertEqual(duplicate.stops.count, 2)
        XCTAssertEqual(duplicate.starts.count, 1)
        try await phase("allow")

        _ = try await waitForTrack(1, startCount: 2)
        let gamma = try await waitForTrack(2, startCount: 3, seconds: 32)
        let offNatural = try await state()
        XCTAssertEqual(offNatural.acceptedStops.compactMap(\.item), [tracks[0].id, tracks[1].id])
        XCTAssertEqual(offNatural.releases.compactMap(\.item), [tracks[0].id, tracks[1].id])
        choosePlayerAction(repeatButton)
        XCTAssertEqual(repeatButton.value as? String, "All")
        try await phase("hold-gamma")
        let heldNatural = try await observe("The terminal All wrap waits for the exact natural encoder DELETE.", seconds: 36) {
            $0.encoderAttempts.last?.phase == "hold-gamma"
        }
        XCTAssertEqual(heldNatural.encoderAttempts.last?.session, gamma)
        XCTAssertEqual(heldNatural.acceptedStops.last?.session, gamma)
        XCTAssertEqual(heldNatural.starts.count, 3)
        XCTAssertEqual(heldNatural.releases.count, 2)
        XCTAssertFalse(app.buttons["Play Again"].exists, app.debugDescription)
        try await phase("allow")
        let wrapped = try await waitForTrack(0, startCount: 4)

        remote.press(.menu)
        XCTAssertTrue(play.waitForExistence(timeout: 8), app.debugDescription)
        remote.press(.menu)
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 8), app.debugDescription)
        let tabs = app.tabBars.buttons
        let nowPlayingTab = tabs["Now Playing"].firstMatch
        XCTAssertTrue(nowPlayingTab.waitForExistence(timeout: 10), app.debugDescription)
        for _ in 0..<7 where !tabs.allElementsBoundByIndex.contains(where: focused) { remote.press(.up) }
        for _ in 0..<7 where !focused(nowPlayingTab) {
            guard let prior = tabs.allElementsBoundByIndex.first(where: focused) else { break }
            remote.press(prior.frame.midX < nowPlayingTab.frame.midX ? .right : .left)
        }
        choose(nowPlayingTab, moves: [])
        let reopen = app.buttons["playback.tv.album.reopen"].firstMatch
        XCTAssertTrue(reopen.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(reopen.value as? String, tracks[0].title)
        choose(reopen, moves: [.down, .down, .right, .up])
        XCTAssertTrue(repeatButton.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(repeatButton.value as? String, "All")
        let retained = try await state()
        XCTAssertEqual(retained.starts.last?.session, wrapped)
        XCTAssertEqual(retained.releases.count, 3)
        try await waitForFocus(next)

        choosePlayerAction(repeatButton)
        XCTAssertEqual(repeatButton.value as? String, "One")
        choosePlayerAction(next)
        let repeated = try await waitForTrack(0, startCount: 5)
        try await waitForFocus(next)

        try await phase("deny-release")
        remote.press(.select)
        let encoderRefusal = app.alerts["Playback Unavailable"].firstMatch
        XCTAssertTrue(encoderRefusal.waitForExistence(timeout: 8), app.debugDescription)
        let noAdoption = try await state()
        XCTAssertEqual(noAdoption.starts.count, 5)
        XCTAssertEqual(noAdoption.acceptedStops.last?.session, repeated)
        XCTAssertEqual(noAdoption.releases.last?.session, repeated)
        XCTAssertEqual(noAdoption.releases.last?.status, 403)
        XCTAssertFalse(app.buttons["Play Again"].exists, app.debugDescription)
        remote.press(.select)
        XCTAssertTrue(app.tabBars.buttons["Now Playing"].waitForNonExistence(timeout: 8), app.debugDescription)

        let final = try await state()
        let sessions = final.starts.compactMap(\.session)
        XCTAssertEqual(final.starts.compactMap(\.item), [0, 1, 2, 0, 0].map { tracks[$0].id })
        XCTAssertEqual(Set(sessions).count, 5)
        XCTAssertEqual(final.acceptedStops.compactMap(\.session), sessions)
        XCTAssertEqual(final.stops.count, 6)
        XCTAssertEqual(final.releases.compactMap(\.session), sessions)
        XCTAssertEqual(final.releases.map(\.status), [204, 204, 204, 204, 403])
        XCTAssertTrue(final.encoderAttempts.allSatisfy { $0.authorized && $0.exactDevice })
        XCTAssertTrue((final.starts + final.stops).allSatisfy { $0.authorized && $0.method == "Transcode" })
        let handoffs = final.events.filter {
            $0.status == 204 && ($0.path == "/Sessions/Playing" || $0.path.hasSuffix("/Stopped")
                || $0.path == "/Videos/ActiveEncodings")
        }
        XCTAssertEqual(handoffs.count, 14)
        for (index, session) in sessions.enumerated() {
            XCTAssertEqual(handoffs[index * 3].path, "/Sessions/Playing")
            XCTAssertEqual(handoffs[index * 3 + 1].path, "/Sessions/Playing/Stopped")
            XCTAssertEqual(handoffs[index * 3].session, session)
            XCTAssertEqual(handoffs[index * 3 + 1].session, session)
            if index < 4 {
                XCTAssertEqual(handoffs[index * 3 + 2].path, "/Videos/ActiveEncodings")
                XCTAssertEqual(handoffs[index * 3 + 2].session, session)
            }
        }
        XCTAssertTrue(final.unexpectedWrites.isEmpty)
    }

    func testAppleTVShufflesAndRestoresTheExactPlayingJellyfinAlbum() async throws {
        struct Receipt: Decodable {
            struct Track: Decodable { let id: String; let title: String }
            struct Event: Decodable {
                let path: String
                let status: Int
                let authorized: Bool
                let item: String?
                let session: String?
                let ticks: Int64?
                let paused: Bool?
                let muted: Bool?
                let volume: Int?
                let method: String?
            }
            let album: String
            let tracks: [Track]
            let heldRepeatStop: Bool
            let events: [Event]
            let unexpectedWrites: [String]

            var starts: [Event] { events.filter { $0.path == "/Sessions/Playing" } }
            var stops: [Event] { events.filter { $0.path == "/Sessions/Playing/Stopped" } }

            func positivePosition(for session: String) -> Int64 {
                events.filter {
                    $0.path == "/Sessions/Playing/Progress" && $0.session == session && $0.status == 204
                        && $0.authorized && $0.paused == false && $0.muted == false && ($0.volume ?? 0) > 0
                }.compactMap(\.ticks).max() ?? 0
            }
        }

        let env = ProcessInfo.processInfo.environment
        guard let address = env["MOONFIN_TV_ALBUM_BROWSING_URL"], let url = URL(string: address), url.host() == "127.0.0.1",
              let user = env["MOONFIN_TV_ALBUM_BROWSING_USER"], let key = env["MOONFIN_TV_ALBUM_BROWSING_KEY"] else {
            throw XCTSkip("Run with the disposable Apple TV stock Jellyfin active Album Shuffle fixture.")
        }
        continueAfterFailure = false

        func fixture(_ action: String = "state", method: String = "GET", status: Int = 200) async throws -> Data {
            var request = URLRequest(url: url.appending(path: "fixture/" + action))
            request.httpMethod = method
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, status)
            return data
        }

        func state() async throws -> Receipt {
            try await JSONDecoder().decode(Receipt.self, from: fixture())
        }

        func observe(_ description: String, _ ready: (Receipt) -> Bool) async throws -> Receipt {
            let deadline = ContinuousClock.now + .seconds(22)
            var receipt = try await state()
            while !ready(receipt), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(150))
                receipt = try await state()
            }
            XCTAssertTrue(ready(receipt), description)
            return receipt
        }

        let stock = try await state()
        let tracks = stock.tracks
        XCTAssertEqual(tracks.count, 3)
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "useThisProfile",
                               "-preferredStartupAccount", "jellyfin|\(address)|\(user)", "-alwaysAuthenticateSavedProfiles", "NO",
                               "-resumePlayback", "NO"]
        app.launch()
        defer { app.terminate() }

        func focused(_ control: XCUIElement) -> Bool {
            control.exists && (control.hasFocus
                || control.descendants(matching: .any).allElementsBoundByIndex.contains(where: \.hasFocus)
                || app.cells.containing(control.elementType, identifier: control.identifier).allElementsBoundByIndex.contains(where: \.hasFocus))
        }

        func choose(_ control: XCUIElement, moves: [XCUIRemote.Button], file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertTrue(control.waitForExistence(timeout: 10), app.debugDescription, file: file, line: line)
            for move in moves where !focused(control) { remote.press(move) }
            XCTAssertTrue(focused(control), app.debugDescription, file: file, line: line)
            remote.press(.select)
        }

        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 15), app.debugDescription)
        choose(app.buttons["catalog.item." + stock.album].firstMatch, moves: [.down, .down, .down, .right, .left, .up, .down])
        choose(app.buttons["detail.play-container"].firstMatch, moves: [.down, .left, .left, .up])

        let shuffle = app.buttons["playback.music.shuffle"].firstMatch
        let repeatButton = app.buttons["playback.music.repeat"].firstMatch
        let next = app.buttons["playback.music.next"].firstMatch
        let queueAction = app.buttons["playback.queue"].firstMatch
        let queue = app.navigationBars["Playback Queue"].firstMatch
        let close = app.buttons["playback-close"].firstMatch

        func choosePlayerAction(_ control: XCUIElement) {
            let dock = [app.buttons["playback.music.favorite"].firstMatch, app.buttons["playback.music.playlist"].firstMatch,
                        app.buttons["playback.information.open"].firstMatch, app.buttons["playback.lyrics"].firstMatch,
                        shuffle, app.buttons["playback.music.previous"].firstMatch, next, repeatButton, queueAction, close]
            for direction in [XCUIRemote.Button.up, .up, .up, .down, .up] where !dock.contains(where: focused) {
                remote.press(direction)
            }
            for _ in dock.indices where !focused(control) {
                guard let current = dock.first(where: focused) else { break }
                remote.press(current.frame.midX < control.frame.midX ? .right : .left)
            }
            choose(control, moves: [])
        }

        func openQueue() {
            choosePlayerAction(queueAction)
            XCTAssertTrue(queue.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(app.staticTexts[tracks[1].title].firstMatch.exists, app.debugDescription)
        }

        func closeQueue() {
            remote.press(.menu)
            XCTAssertTrue(queue.waitForNonExistence(timeout: 8) && close.exists, app.debugDescription)
        }

        func upcoming() -> [String] {
            let prefix = "playback.queue.item."
            return app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", prefix))
                .allElementsBoundByIndex.map { String($0.identifier.dropFirst(prefix.count)) }
        }

        let alpha = try await observe("The ordinary album begins with its exact first source.") {
            $0.starts.count == 1 && $0.starts.first?.item == tracks[0].id
        }
        let alphaSession = try XCTUnwrap(alpha.starts.first?.session)
        choosePlayerAction(next)
        let beta = try await observe("Deliberate Next stops Alpha and starts the exact second occurrence.") {
            guard $0.starts.count == 2, let session = $0.starts.last?.session else { return false }
            return $0.starts.last?.item == tracks[1].id && $0.positivePosition(for: session) > 0
        }
        let betaSession = try XCTUnwrap(beta.starts.last?.session)
        XCTAssertEqual(beta.stops.compactMap(\.session), [alphaSession])
        let previous = app.buttons["Previous: " + tracks[0].title].firstMatch

        XCTAssertEqual(shuffle.value as? String, "Off")
        XCTAssertEqual(repeatButton.value as? String, "Off")
        openQueue()
        XCTAssertTrue(previous.exists, app.debugDescription)
        XCTAssertEqual(upcoming(), [tracks[2].id])
        closeQueue()

        choosePlayerAction(shuffle)
        XCTAssertEqual(shuffle.value as? String, "On")
        XCTAssertTrue(focused(shuffle), app.debugDescription)
        XCTAssertEqual(repeatButton.value as? String, "Off")
        openQueue()
        XCTAssertFalse(previous.exists, app.debugDescription)
        XCTAssertEqual(upcoming().sorted(), [tracks[0].id, tracks[2].id].sorted())
        closeQueue()
        let shuffled = try await state()
        XCTAssertEqual(shuffled.starts.map(\.session), beta.starts.map(\.session))
        XCTAssertEqual(shuffled.stops.map(\.session), beta.stops.map(\.session))

        choosePlayerAction(shuffle)
        XCTAssertEqual(shuffle.value as? String, "Off")
        XCTAssertTrue(focused(shuffle), app.debugDescription)
        openQueue()
        XCTAssertTrue(previous.exists, app.debugDescription)
        XCTAssertEqual(upcoming(), [tracks[2].id])
        closeQueue()

        let restored = try await observe("Reversible Shuffle keeps the exact original Beta session playing at positive gain.") {
            $0.positivePosition(for: betaSession) > beta.positivePosition(for: betaSession) + 10_000_000
        }
        XCTAssertEqual(restored.starts.map(\.session), beta.starts.map(\.session))
        XCTAssertEqual(restored.stops.map(\.session), beta.stops.map(\.session))
        XCTAssertTrue(restored.events.filter {
            $0.path == "/Sessions/Playing/Progress" && $0.session == betaSession
        }.allSatisfy { $0.paused == false })

        choosePlayerAction(next)
        let held = try await observe("Deliberate Next holds the exact Beta Stop before adopting restored Gamma.") { $0.heldRepeatStop }
        XCTAssertEqual(held.starts.map(\.session), beta.starts.map(\.session))
        XCTAssertEqual(held.stops.map(\.session), beta.stops.map(\.session))
        XCTAssertEqual(shuffle.value as? String, "Off")
        _ = try await fixture("release-repeat-stop", method: "POST", status: 204)
        let gamma = try await observe("Accepted Beta Stop permits only the restored Gamma occurrence to start.") {
            $0.starts.count == 3 && $0.starts.last?.item == tracks[2].id
        }
        let gammaSession = try XCTUnwrap(gamma.starts.last?.session)
        let successor = try XCTUnwrap(gamma.events.firstIndex { $0.path == "/Sessions/Playing" && $0.session == gammaSession })
        let predecessor = try XCTUnwrap(gamma.events.firstIndex {
            $0.path == "/Sessions/Playing/Stopped" && $0.session == betaSession && $0.status == 204
        })
        XCTAssertLessThan(predecessor, successor)
        choosePlayerAction(close)
        let stopped = try await observe("Explicit Close stops only the exact final Gamma session.") {
            $0.stops.map(\.session) == [alphaSession, betaSession, gammaSession]
        }
        XCTAssertEqual(stopped.starts.compactMap(\.item), tracks.map(\.id))
        XCTAssertTrue(stopped.starts.allSatisfy { $0.method == "DirectPlay" })
        XCTAssertTrue(stopped.events.allSatisfy { $0.authorized && (200..<300).contains($0.status) })
        XCTAssertTrue(stopped.unexpectedWrites.isEmpty)
    }

    func testAppleTVManuallyStepsTheExactOrdinaryAlbumOccurrences() async throws {
        struct Receipt: Decodable {
            struct Track: Decodable {
                let id: String
                let title: String
            }

            struct Event: Decodable {
                let path: String
                let status: Int
                let authorized: Bool
                let item: String?
                let session: String?
                let ticks: Int64?
                let paused: Bool?
                let muted: Bool?
                let volume: Int?
                let method: String?
            }

            let album: String
            let tracks: [Track]
            let manualStopAttempts: Int
            let events: [Event]
            let unexpectedWrites: [String]

            var starts: [Event] { events.filter { $0.path == "/Sessions/Playing" } }
            var stops: [Event] { events.filter { $0.path == "/Sessions/Playing/Stopped" } }
            var acceptedStops: [Event] { stops.filter { $0.status == 204 } }

            func playableProgress(_ session: String) -> [Event] {
                events.filter { $0.path == "/Sessions/Playing/Progress" && $0.session == session && $0.status == 204
                    && $0.authorized && $0.paused == false && $0.muted == false && ($0.volume ?? 0) > 0
                }
            }
        }

        let env = ProcessInfo.processInfo.environment
        guard let address = env["MOONFIN_TV_ALBUM_BROWSING_URL"], let url = URL(string: address), url.host() == "127.0.0.1",
              let user = env["MOONFIN_TV_ALBUM_BROWSING_USER"], let key = env["MOONFIN_TV_ALBUM_BROWSING_KEY"] else {
            throw XCTSkip("Run with the disposable stock Jellyfin album manual transport fixture.")
        }
        continueAfterFailure = false

        func request(_ path: String, method: String = "GET", status: Int = 200) async throws -> Data {
            var request = URLRequest(url: url.appending(path: "fixture/" + path))
            request.httpMethod = method
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, status)
            return data
        }

        func state() async throws -> Receipt {
            try await JSONDecoder().decode(Receipt.self, from: request("state"))
        }

        func observe(_ description: String, _ ready: (Receipt) -> Bool) async throws -> Receipt {
            let deadline = ContinuousClock.now + .seconds(20)
            var receipt = try await state()
            while !ready(receipt), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(150))
                receipt = try await state()
            }
            XCTAssertTrue(ready(receipt), description)
            return receipt
        }

        let initial = try await state()
        XCTAssertEqual(initial.tracks.count, 3)
        let tracks = initial.tracks
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "useThisProfile",
                               "-preferredStartupAccount", "jellyfin|\(address)|\(user)", "-alwaysAuthenticateSavedProfiles", "NO",
                               "-resumePlayback", "NO"]
        app.launch()
        defer { app.terminate() }

        func focused(_ control: XCUIElement) -> Bool {
            control.exists && (control.hasFocus
                || control.descendants(matching: .any).allElementsBoundByIndex.contains(where: \.hasFocus)
                || app.cells.containing(control.elementType, identifier: control.identifier).allElementsBoundByIndex.contains(where: \.hasFocus))
        }

        func choose(_ control: XCUIElement, moves: [XCUIRemote.Button], file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertTrue(control.waitForExistence(timeout: 10), app.debugDescription, file: file, line: line)
            for move in moves where !focused(control) { remote.press(move) }
            XCTAssertTrue(focused(control), app.debugDescription, file: file, line: line)
            remote.press(.select)
        }

        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 15), app.debugDescription)
        choose(app.buttons["catalog.item." + initial.album].firstMatch, moves: [.down, .down, .down, .right, .left, .up, .down])
        let play = app.buttons["detail.play-container"].firstMatch
        choose(play, moves: [.down, .left, .left, .up])

        let previous = app.buttons["playback.music.previous"].firstMatch
        let next = app.buttons["playback.music.next"].firstMatch
        let repeatButton = app.buttons["playback.music.repeat"].firstMatch
        let queue = app.buttons["playback.queue"].firstMatch
        let close = app.buttons["playback-close"].firstMatch

        func choosePlayerAction(_ target: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertTrue(target.waitForExistence(timeout: 10), app.debugDescription, file: file, line: line)
            let controls = [app.buttons["playback.information.open"].firstMatch,
                            app.buttons["playback.lyrics"].firstMatch, previous, next, repeatButton, queue, close]
            for move in [XCUIRemote.Button.up, .up, .up, .down, .up] where !controls.contains(where: focused) {
                remote.press(move)
            }
            for _ in 0..<8 where !focused(target) {
                guard let focusedAction = controls.first(where: focused) else { break }
                remote.press(focusedAction.frame.midX < target.frame.midX ? .right : .left)
            }
            choose(target, moves: [], file: file, line: line)
        }

        func waitForFocus(_ target: XCUIElement) async throws {
            let deadline = ContinuousClock.now + .seconds(5)
            while !focused(target), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(80))
            }
            XCTAssertTrue(focused(target), app.debugDescription)
        }

        func waitForTrack(_ index: Int, startCount: Int, file: StaticString = #filePath, line: UInt = #line) async throws -> String {
            let receipt = try await observe("New Start \(startCount) selects only album track \(index + 1).") {
                $0.starts.count >= startCount
            }
            XCTAssertEqual(receipt.starts.count, startCount, file: file, line: line)
            XCTAssertEqual(receipt.starts.last?.item, tracks[index].id, file: file, line: line)
            return try XCTUnwrap(receipt.starts.last?.session, file: file, line: line)
        }

        let original = try await waitForTrack(0, startCount: 1)
        XCTAssertEqual(repeatButton.value as? String, "Off")
        choosePlayerAction(repeatButton)
        XCTAssertEqual(repeatButton.value as? String, "All")
        let established = try await observe("The opening exact session reaches an audible elapsed position above four seconds.") {
            $0.playableProgress(original).contains { ($0.ticks ?? 0) > 45_000_000 }
        }
        let earlierCount = established.playableProgress(original).count
        choosePlayerAction(previous)
        let restarted = try await observe("Late Previous seeks to zero in the same exact session.") {
            $0.playableProgress(original).dropFirst(earlierCount).contains { ($0.ticks ?? 10_000_000) < 10_000_000 }
        }
        XCTAssertEqual(restarted.starts.compactMap(\.session), [original])
        XCTAssertTrue(restarted.stops.isEmpty)
        XCTAssertTrue(focused(previous), app.debugDescription)

        choosePlayerAction(next)
        let held = try await observe("The exact Alpha Stop is held by the stock fixture.") { $0.manualStopAttempts > 0 }
        XCTAssertEqual(held.starts.compactMap(\.session), [original])
        XCTAssertTrue(held.stops.isEmpty)
        XCTAssertTrue(focused(next), app.debugDescription)
        remote.press(.select)
        let during = try await state()
        XCTAssertEqual(during.manualStopAttempts, 1)
        XCTAssertEqual(during.starts.compactMap(\.session), [original])
        _ = try await request("refuse-manual-stop", method: "POST", status: 204)
        let refusal = app.alerts["Playback Unavailable"].firstMatch
        XCTAssertTrue(refusal.waitForExistence(timeout: 8), app.debugDescription)
        let denied = try await state()
        XCTAssertEqual(denied.stops.map(\.status), [403])
        XCTAssertEqual(denied.stops.compactMap(\.session), [original])
        XCTAssertEqual(denied.starts.compactMap(\.session), [original])
        remote.press(.select)
        XCTAssertTrue(refusal.waitForNonExistence(timeout: 8), app.debugDescription)
        try await waitForFocus(next)
        remote.press(.select)

        let beta = try await waitForTrack(1, startCount: 2)
        try await waitForFocus(next)
        XCTAssertTrue(focused(next), app.debugDescription)
        remote.press(.left)
        XCTAssertTrue(focused(previous), app.debugDescription)
        remote.press(.select)
        _ = try await waitForTrack(0, startCount: 3)
        let early = try await state()
        XCTAssertLessThan(try XCTUnwrap(early.acceptedStops.first(where: { $0.session == beta })?.ticks), 40_000_000)
        try await waitForFocus(previous)
        remote.press(.select)
        _ = try await waitForTrack(2, startCount: 4)
        choosePlayerAction(next)
        _ = try await waitForTrack(0, startCount: 5)

        choosePlayerAction(repeatButton)
        XCTAssertEqual(repeatButton.value as? String, "One")
        choosePlayerAction(next)
        let repeated = try await waitForTrack(0, startCount: 6)
        try await waitForFocus(next)

        remote.press(.menu)
        XCTAssertTrue(play.waitForExistence(timeout: 8), app.debugDescription)
        remote.press(.menu)
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 8), app.debugDescription)
        let tabs = app.tabBars.buttons
        let nowPlayingTab = tabs["Now Playing"].firstMatch
        XCTAssertTrue(nowPlayingTab.waitForExistence(timeout: 10), app.debugDescription)
        for _ in 0..<7 where !tabs.allElementsBoundByIndex.contains(where: focused) { remote.press(.up) }
        for _ in 0..<7 where !focused(nowPlayingTab) {
            guard let prior = tabs.allElementsBoundByIndex.first(where: focused) else { break }
            remote.press(prior.frame.midX < nowPlayingTab.frame.midX ? .right : .left)
        }
        choose(nowPlayingTab, moves: [])
        let reopen = app.buttons["playback.tv.album.reopen"].firstMatch
        XCTAssertTrue(reopen.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(reopen.value as? String, tracks[0].title)
        choose(reopen, moves: [.down, .down, .right, .up])
        XCTAssertTrue(repeatButton.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(repeatButton.value as? String, "One")
        let retained = try await state()
        XCTAssertEqual(retained.starts.last?.session, repeated)
        XCTAssertEqual(retained.starts.count, 6)
        XCTAssertEqual(retained.acceptedStops.count, 5)

        choosePlayerAction(repeatButton)
        XCTAssertEqual(repeatButton.value as? String, "Off")
        choosePlayerAction(next)
        _ = try await waitForTrack(1, startCount: 7)
        try await waitForFocus(next)
        remote.press(.select)
        let last = try await waitForTrack(2, startCount: 8)
        try await waitForFocus(next)
        remote.press(.select)
        let finished = try await observe("Off at the terminal occurrence finishes at duration without a ninth Start.") {
            $0.acceptedStops.count >= 8
        }
        XCTAssertGreaterThan(try XCTUnwrap(finished.acceptedStops.last?.ticks), 1_400_000_000)
        XCTAssertEqual(finished.acceptedStops.last?.session, last)
        XCTAssertTrue(app.buttons["Play Again"].firstMatch.waitForExistence(timeout: 8), app.debugDescription)
        choosePlayerAction(close)
        XCTAssertTrue(app.tabBars.buttons["Now Playing"].waitForNonExistence(timeout: 8), app.debugDescription)

        let closed = try await state()
        let sessions = closed.starts.compactMap(\.session)
        XCTAssertEqual(closed.starts.compactMap(\.item), [0, 1, 0, 2, 0, 0, 1, 2].map { tracks[$0].id })
        XCTAssertEqual(Set(sessions).count, 8)
        XCTAssertEqual(closed.acceptedStops.compactMap(\.session), sessions)
        XCTAssertEqual(closed.manualStopAttempts, 1)
        XCTAssertEqual(closed.stops.count, 9)
        XCTAssertTrue((closed.starts + closed.stops).allSatisfy { $0.authorized && $0.method == "DirectPlay" })
        let paired = closed.events.filter {
            $0.status == 204 && ($0.path == "/Sessions/Playing" || $0.path.hasSuffix("/Stopped"))
        }
        XCTAssertEqual(paired.count, 16)
        for (index, session) in sessions.enumerated() {
            XCTAssertEqual(paired[index * 2].path, "/Sessions/Playing")
            XCTAssertEqual(paired[index * 2 + 1].path, "/Sessions/Playing/Stopped")
            XCTAssertEqual(paired[index * 2].session, session)
            XCTAssertEqual(paired[index * 2 + 1].session, session)
        }
        XCTAssertTrue(closed.unexpectedWrites.isEmpty)
    }

    func testAppleTVRepeatsTheExactPrivateMusicPlaylistOccurrences() async throws {
        struct Receipt: Decodable {
            struct Occurrence: Decodable, Equatable {
                let id: String
                let title: String
                let entry: String
            }
            struct Event: Decodable {
                let path: String
                let status: Int
                let authorized: Bool
                let item: String?
                let session: String?
                let ticks: Int64?
                let method: String?
            }
            struct HeldStop: Decodable {
                let item: String
                let session: String
            }
            let playlist: String
            let playlistLibrary: String
            let original: [Occurrence]
            let events: [Event]
            let heldPlaylistRepeatStop: HeldStop?
            let unexpectedWrites: [String]

            var starts: [Event] { events.filter { $0.path == "/Sessions/Playing" } }
            var stops: [Event] { events.filter { $0.path == "/Sessions/Playing/Stopped" } }
        }

        let env = ProcessInfo.processInfo.environment
        guard env["MOONFIN_TV_PRIVATE_PLAYLIST_REPEAT"] == "1",
              let address = env["MOONFIN_TV_PLAYLIST_ORDINAL_URL"], let url = URL(string: address), url.host() == "127.0.0.1",
              let user = env["MOONFIN_TV_PLAYLIST_ORDINAL_USER"], let key = env["MOONFIN_TV_PLAYLIST_ORDINAL_KEY"] else {
            throw XCTSkip("Run the stock Apple TV private Music Playlist Repeat fixture.")
        }
        continueAfterFailure = false

        func state() async throws -> Receipt {
            var request = URLRequest(url: url.appending(path: "fixture/state"))
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }
        func observe(_ reason: String, seconds: Int = 18, until complete: (Receipt) -> Bool) async throws -> Receipt {
            let deadline = ContinuousClock.now + .seconds(seconds)
            var receipt = try await state()
            while !complete(receipt), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(250))
                receipt = try await state()
            }
            XCTAssertTrue(complete(receipt), reason)
            return receipt
        }
        func releaseStop() async throws {
            var request = URLRequest(url: url.appending(path: "fixture/release-playlist-repeat-stop"))
            request.httpMethod = "POST"
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (_, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 204)
        }
        func verifyNoTransition(from before: Receipt, to after: Receipt, file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertEqual(before.starts.map(\.session), after.starts.map(\.session), file: file, line: line)
            XCTAssertEqual(before.stops.map(\.session), after.stops.map(\.session), file: file, line: line)
        }

        let fixture = try await state()
        XCTAssertEqual(fixture.original.count, 3)
        let head = fixture.original[0]
        let duplicate = fixture.original[2]
        XCTAssertEqual(fixture.original[1], duplicate)
        XCTAssertNotEqual(head.id, duplicate.id)
        let remote = XCUIRemote.shared
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "useThisProfile",
                               "-preferredStartupAccount", "jellyfin|\(address)|\(user)", "-alwaysAuthenticateSavedProfiles", "NO",
                               "-resumePlayback", "NO"]
        app.launch()
        defer { app.terminate() }

        func focused(_ control: XCUIElement) -> Bool {
            guard control.exists else { return false }
            if control.elementType == .cell { return control.hasFocus }
            return control.hasFocus || control.descendants(matching: .any).allElementsBoundByIndex.contains(where: \.hasFocus)
                || app.cells.containing(control.elementType, identifier: control.identifier).allElementsBoundByIndex.contains(where: \.hasFocus)
        }
        func choose(_ control: XCUIElement, moves: [XCUIRemote.Button], file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertTrue(control.waitForExistence(timeout: 10), app.debugDescription, file: file, line: line)
            for move in moves where !focused(control) { remote.press(move) }
            XCTAssertTrue(focused(control), app.debugDescription, file: file, line: line)
            remote.press(.select)
        }
        func chooseLibraries() {
            let tabs = app.tabBars.buttons
            let target = tabs["Libraries"].firstMatch
            XCTAssertTrue(target.waitForExistence(timeout: 10), app.debugDescription)
            for _ in 0..<6 where !tabs.allElementsBoundByIndex.contains(where: focused) { remote.press(.up) }
            for _ in 0..<6 where !focused(target) {
                guard let prior = tabs.allElementsBoundByIndex.first(where: focused) else { break }
                remote.press(prior.frame.midX < target.frame.midX ? .right : .left)
            }
            choose(target, moves: [])
        }

        let repeatButton = app.buttons["playback.music.repeat"].firstMatch
        let queue = app.buttons["playback.queue"].firstMatch
        let close = app.buttons["playback-close"].firstMatch
        let queueBar = app.navigationBars["Playback Queue"].firstMatch
        let details = app.navigationBars["Details"].firstMatch
        let tracks = (0..<3).map { app.buttons["detail.playlist.track.\($0)"].firstMatch }

        func chooseTail() {
            let target = tracks[2]
            XCTAssertTrue(target.exists || tracks[0].waitForExistence(timeout: 8), app.debugDescription)
            for _ in 0..<9 where !focused(target) {
                if let current = tracks.firstIndex(where: focused) {
                    remote.press(current < 2 ? .down : .up)
                } else {
                    remote.press(.down)
                }
            }
            choose(target, moves: [])
        }
        func choosePlayerAction(_ target: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertTrue(target.waitForExistence(timeout: 10), app.debugDescription, file: file, line: line)
            let controls = [app.buttons["playback.information.open"].firstMatch,
                            app.buttons["playback.lyrics"].firstMatch, repeatButton, queue, close]
            for move in [XCUIRemote.Button.up, .up, .up, .down, .up] where !controls.contains(where: focused) {
                remote.press(move)
            }
            for _ in 0..<6 where !focused(target) {
                guard let current = controls.first(where: focused) else { break }
                remote.press(current.frame.midX < target.frame.midX ? .right : .left)
            }
            choose(target, moves: [], file: file, line: line)
        }
        func verifyMode(_ mode: String, file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertTrue(repeatButton.waitForExistence(timeout: 8), app.debugDescription, file: file, line: line)
            XCTAssertEqual(repeatButton.value as? String, mode, app.debugDescription, file: file, line: line)
        }
        func changeMode(to value: String, file: StaticString = #filePath, line: UInt = #line) {
            choosePlayerAction(repeatButton, file: file, line: line)
            verifyMode(value, file: file, line: line)
            XCTAssertTrue(focused(repeatButton), app.debugDescription, file: file, line: line)
        }
        func verifyQueue(atTail: Bool, file: StaticString = #filePath, line: UInt = #line) {
            choosePlayerAction(queue, file: file, line: line)
            XCTAssertTrue(queueBar.waitForExistence(timeout: 8), app.debugDescription, file: file, line: line)
            let rows = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "playback.queue.item."))
            let previousDuplicate = app.buttons["Previous: " + duplicate.title]
            if atTail {
                XCTAssertTrue(previousDuplicate.exists, app.debugDescription, file: file, line: line)
                XCTAssertTrue(app.staticTexts[duplicate.title].firstMatch.exists, app.debugDescription, file: file, line: line)
                XCTAssertTrue(rows.allElementsBoundByIndex.isEmpty, app.debugDescription, file: file, line: line)
            } else {
                XCTAssertFalse(previousDuplicate.exists, app.debugDescription, file: file, line: line)
                XCTAssertTrue(app.staticTexts[head.title].firstMatch.exists, app.debugDescription, file: file, line: line)
                XCTAssertEqual(rows.allElementsBoundByIndex.map(\.identifier),
                               Array(repeating: "playback.queue.item." + duplicate.id, count: 2),
                               app.debugDescription, file: file, line: line)
            }
            remote.press(.menu)
            XCTAssertTrue(queueBar.waitForNonExistence(timeout: 8) && close.exists, app.debugDescription, file: file, line: line)
        }

        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 15), app.debugDescription)
        chooseLibraries()
        choose(app.cells.containing(.button, identifier: "catalog.library." + fixture.playlistLibrary).firstMatch,
               moves: Array(repeating: .down, count: 8))
        choose(app.buttons["catalog.item." + fixture.playlist].firstMatch, moves: [.down, .down, .left, .down, .left, .down])
        XCTAssertTrue(details.waitForExistence(timeout: 8), app.debugDescription)
        chooseTail()

        let initial = try await observe("The selected duplicate starts once via exact Direct Play.") { $0.starts.count == 1 }
        let initialID = try XCTUnwrap(initial.starts.first?.session)
        XCTAssertEqual(initial.starts.first?.item, duplicate.id)
        XCTAssertEqual(initial.starts.first?.ticks, 0)
        XCTAssertEqual(initial.starts.first?.method, "DirectPlay")
        verifyMode("Off")
        changeMode(to: "All")
        changeMode(to: "One")
        verifyNoTransition(from: initial, to: try await state())
        verifyQueue(atTail: true)

        let held = try await observe("The natural finish waits for acknowledgement of the exact predecessor Stop.", seconds: 60) {
            $0.heldPlaylistRepeatStop != nil
        }
        XCTAssertEqual(held.heldPlaylistRepeatStop?.session, initialID)
        XCTAssertEqual(held.heldPlaylistRepeatStop?.item, duplicate.id)
        XCTAssertEqual(held.starts.count, 1)
        XCTAssertTrue(held.stops.isEmpty)
        XCTAssertTrue(repeatButton.waitForNonExistence(timeout: 5), app.debugDescription)
        XCTAssertFalse(app.buttons["Play Again"].exists, app.debugDescription)
        verifyNoTransition(from: held, to: try await state())
        try await releaseStop()

        let repeated = try await observe("Repeat One installs the same duplicate occurrence after the exact Stop receipt.") { $0.starts.count == 2 }
        XCTAssertEqual(repeated.starts.map(\.item), [duplicate.id, duplicate.id])
        XCTAssertEqual(repeated.stops.map(\.session), [initialID])
        verifyMode("One")
        verifyQueue(atTail: true)
        changeMode(to: "Off")
        changeMode(to: "All")
        verifyNoTransition(from: repeated, to: try await state())

        let wrapped = try await observe("Repeat All wraps the selected tail to the original head.", seconds: 60) { $0.starts.count == 3 }
        XCTAssertEqual(wrapped.starts.map(\.item), [duplicate.id, duplicate.id, head.id])
        XCTAssertEqual(wrapped.stops.map(\.session), Array(repeated.starts.map(\.session)))
        verifyMode("All")
        verifyQueue(atTail: false)
        changeMode(to: "One")
        changeMode(to: "Off")
        verifyNoTransition(from: wrapped, to: try await state())
        choosePlayerAction(close)
        _ = try await observe("Explicit Close accepts one Stop for the wrapped head.") { $0.stops.count == 3 }
        XCTAssertTrue(details.waitForExistence(timeout: 8), app.debugDescription)

        chooseTail()
        _ = try await observe("A separate explicit start opens the tail with default Off.") { $0.starts.count == 4 }
        verifyMode("Off")
        let terminal = try await observe("Repeat Off finishes the exact tail without starting a successor.", seconds: 60) { $0.stops.count == 4 }
        XCTAssertTrue(app.buttons["Play Again"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(terminal.starts.map(\.item), [duplicate.id, duplicate.id, head.id, duplicate.id])
        remote.press(.menu)
        XCTAssertTrue(details.waitForExistence(timeout: 8), app.debugDescription)
        let ended = try await state()
        verifyNoTransition(from: terminal, to: ended)
        let sessions = ended.starts.compactMap(\.session)
        XCTAssertEqual(sessions.count, 4)
        XCTAssertEqual(Set(sessions).count, 4)
        let ordered = ended.events.filter { $0.path == "/Sessions/Playing" || $0.path == "/Sessions/Playing/Stopped" }
        XCTAssertEqual(ordered.map(\.path), Array(repeating: ["/Sessions/Playing", "/Sessions/Playing/Stopped"], count: 4).flatMap { $0 })
        XCTAssertEqual(ordered.compactMap(\.session), sessions.flatMap { [$0, $0] })
        XCTAssertTrue(ordered.allSatisfy { $0.authorized && $0.status == 204 && $0.method == "DirectPlay" })
        XCTAssertEqual(ended.stops.map(\.item), ended.starts.map(\.item))
        XCTAssertTrue(ended.unexpectedWrites.isEmpty)
        print("Apple TV private Playlist Repeat verified same duplicate, ordered wrap, terminal Off, and four exact Direct Play Stop receipts.")
    }

    func testAppleTVRepeatsTheExactOrdinaryAlbumOccurrences() async throws {
        struct Receipt: Decodable {
            struct Track: Decodable {
                let id: String
                let title: String
            }

            struct Event: Decodable {
                let path: String
                let status: Int
                let authorized: Bool
                let item: String?
                let session: String?
                let ticks: Int64?
                let paused: Bool?
                let muted: Bool?
                let volume: Int?
                let method: String?
            }

            let album: String
            let tracks: [Track]
            let events: [Event]
            let unexpectedWrites: [String]
            let heldRepeatStop: Bool

            var starts: [Event] { events.filter { $0.path == "/Sessions/Playing" } }
            var stops: [Event] { events.filter { $0.path == "/Sessions/Playing/Stopped" } }

            func activeTime(_ session: String) -> Int64 {
                events.filter { $0.path == "/Sessions/Playing/Progress" && $0.session == session && $0.status == 204
                    && $0.authorized && $0.paused == false && $0.muted == false && ($0.volume ?? 0) > 0
                }.compactMap(\.ticks).max() ?? 0
            }
        }

        let env = ProcessInfo.processInfo.environment
        guard let address = env["MOONFIN_TV_ALBUM_BROWSING_URL"], let url = URL(string: address), url.host() == "127.0.0.1",
              let user = env["MOONFIN_TV_ALBUM_BROWSING_USER"], let key = env["MOONFIN_TV_ALBUM_BROWSING_KEY"] else {
            throw XCTSkip("Run with the disposable stock Jellyfin album repeat fixture.")
        }
        continueAfterFailure = false

        func state() async throws -> Receipt {
            var request = URLRequest(url: url.appending(path: "fixture/state"))
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }

        func releaseRepeatStop() async throws {
            var request = URLRequest(url: url.appending(path: "fixture/release-repeat-stop"))
            request.httpMethod = "POST"
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (_, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 204)
        }

        func observe(_ description: String, seconds: Int = 20, _ ready: (Receipt) -> Bool) async throws -> Receipt {
            let deadline = ContinuousClock.now + .seconds(seconds)
            var receipt = try await state()
            while !ready(receipt), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(250))
                receipt = try await state()
            }
            XCTAssertTrue(ready(receipt), description)
            return receipt
        }

        let initial = try await state()
        XCTAssertEqual(initial.tracks.count, 3)
        let first = try XCTUnwrap(initial.tracks.first)
        let orderedIDs = initial.tracks.map(\.id)
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "useThisProfile",
                               "-preferredStartupAccount", "jellyfin|\(address)|\(user)", "-alwaysAuthenticateSavedProfiles", "NO",
                               "-resumePlayback", "NO"]
        app.launch()
        defer { app.terminate() }

        func focused(_ control: XCUIElement) -> Bool {
            control.exists && (control.hasFocus
                || control.descendants(matching: .any).allElementsBoundByIndex.contains(where: \.hasFocus)
                || app.cells.containing(control.elementType, identifier: control.identifier).allElementsBoundByIndex.contains(where: \.hasFocus))
        }

        func choose(_ control: XCUIElement, moves: [XCUIRemote.Button], file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertTrue(control.waitForExistence(timeout: 10), app.debugDescription, file: file, line: line)
            for move in moves where !focused(control) { remote.press(move) }
            XCTAssertTrue(focused(control), app.debugDescription, file: file, line: line)
            remote.press(.select)
        }

        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 15), app.debugDescription)
        let album = app.buttons["catalog.item." + initial.album].firstMatch
        choose(album, moves: [.down, .down, .down, .right, .left, .up, .down])
        let play = app.buttons["detail.play-container"].firstMatch
        choose(play, moves: [.down, .left, .left, .up])

        let repeatButton = app.buttons["playback.music.repeat"].firstMatch
        let queue = app.buttons["playback.queue"].firstMatch
        let close = app.buttons["playback-close"].firstMatch
        let queueSheet = app.navigationBars["Playback Queue"].firstMatch

        func choosePlayerAction(_ target: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertTrue(target.waitForExistence(timeout: 10), app.debugDescription, file: file, line: line)
            let controls = [app.buttons["playback.information.open"].firstMatch,
                            app.buttons["playback.lyrics"].firstMatch, repeatButton, queue, close]
            for move in [XCUIRemote.Button.up, .up, .up, .down, .up] where !controls.contains(where: focused) {
                remote.press(move)
            }
            for _ in 0..<6 where !focused(target) {
                guard let focusedAction = controls.first(where: focused) else { break }
                remote.press(focusedAction.frame.midX < target.frame.midX ? .right : .left)
            }
            choose(target, moves: [], file: file, line: line)
        }

        func assertRepeat(_ mode: String, file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertTrue(repeatButton.waitForExistence(timeout: 10), app.debugDescription, file: file, line: line)
            XCTAssertEqual(repeatButton.value as? String, mode, app.debugDescription, file: file, line: line)
        }

        func checkOrder(file: StaticString = #filePath, line: UInt = #line) {
            choosePlayerAction(queue, file: file, line: line)
            XCTAssertTrue(queueSheet.waitForExistence(timeout: 8), app.debugDescription, file: file, line: line)
            XCTAssertTrue(app.staticTexts[first.title].firstMatch.exists, app.debugDescription, file: file, line: line)
            let upcoming = initial.tracks.dropFirst().map { app.buttons["playback.queue.item." + $0.id].firstMatch }
            XCTAssertTrue(upcoming.allSatisfy(\.exists), app.debugDescription, file: file, line: line)
            XCTAssertLessThan(upcoming[0].frame.minY, upcoming[1].frame.minY, app.debugDescription, file: file, line: line)
            remote.press(.menu)
            XCTAssertTrue(queueSheet.waitForNonExistence(timeout: 8), app.debugDescription, file: file, line: line)
        }

        assertRepeat("Off")
        let started = try await observe("The exact first album track produces authorized positive-gain progress.") {
            $0.starts.count == 1 && $0.starts.first?.item == first.id
                && $0.activeTime($0.starts[0].session ?? "") > 0
        }
        let initialSession = try XCTUnwrap(started.starts.first?.session)
        choosePlayerAction(repeatButton)
        assertRepeat("All")
        XCTAssertTrue(focused(repeatButton), app.debugDescription)
        checkOrder()

        remote.press(.menu)
        XCTAssertTrue(play.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(close.exists)
        remote.press(.menu)
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 8), app.debugDescription)
        let tabs = app.tabBars.buttons
        let nowPlayingTab = tabs["Now Playing"].firstMatch
        XCTAssertTrue(nowPlayingTab.waitForExistence(timeout: 10), app.debugDescription)
        for _ in 0..<7 where !tabs.allElementsBoundByIndex.contains(where: focused) {
            remote.press(.up)
        }
        for _ in 0..<7 where !focused(nowPlayingTab) {
            guard let prior = tabs.allElementsBoundByIndex.first(where: focused) else { break }
            remote.press(prior.frame.midX < nowPlayingTab.frame.midX ? .right : .left)
        }
        choose(nowPlayingTab, moves: [])
        let reopen = app.buttons["playback.tv.album.reopen"].firstMatch
        XCTAssertTrue(reopen.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(reopen.value as? String, first.title)
        choose(reopen, moves: [.down, .down, .right, .up])
        assertRepeat("All")
        let same = try await observe("The same exact active album session progresses through browse and reopen.") {
            $0.activeTime(initialSession) > started.activeTime(initialSession)
        }
        XCTAssertEqual(same.starts.compactMap(\.session), [initialSession])
        XCTAssertTrue(same.stops.isEmpty)

        let held = try await observe("The last exact album occurrence requests Stop before repeat wraps.", seconds: 85) {
            $0.heldRepeatStop
        }
        XCTAssertEqual(held.starts.compactMap(\.item), orderedIDs)
        XCTAssertEqual(held.stops.compactMap(\.item), Array(orderedIDs.dropLast()))
        XCTAssertTrue(repeatButton.waitForNonExistence(timeout: 5), app.debugDescription)
        XCTAssertFalse(app.buttons["Play Again"].exists, app.debugDescription)
        let stillHeld = try await state()
        XCTAssertEqual(stillHeld.starts.compactMap(\.session), held.starts.compactMap(\.session))
        XCTAssertEqual(stillHeld.stops.compactMap(\.session), held.stops.compactMap(\.session))
        try await releaseRepeatStop()
        let wrapped = try await observe("Repeat All wraps the last track to the first after Jellyfin accepts Stop.") {
            $0.starts.count >= 4
        }
        XCTAssertEqual(wrapped.starts.compactMap(\.item), orderedIDs + [first.id])
        XCTAssertEqual(wrapped.stops.compactMap(\.item), orderedIDs)
        let wrappedSession = try XCTUnwrap(wrapped.starts.last?.session)
        choosePlayerAction(repeatButton)
        assertRepeat("One")
        XCTAssertTrue(focused(repeatButton), app.debugDescription)
        let unchanged = try await state()
        XCTAssertEqual(unchanged.starts.compactMap(\.session), wrapped.starts.compactMap(\.session))
        XCTAssertEqual(unchanged.stops.compactMap(\.session), wrapped.stops.compactMap(\.session))
        checkOrder()

        let sameTrack = try await observe("Repeat One restarts the first occurrence while later tracks remain.",
                                          seconds: 75) {
            guard $0.starts.count >= 5, let last = $0.starts.last?.session else { return false }
            return $0.activeTime(last) > 0
        }
        XCTAssertEqual(sameTrack.starts.compactMap(\.item), orderedIDs + [first.id, first.id])
        XCTAssertEqual(sameTrack.stops.compactMap(\.session).last, wrappedSession)
        assertRepeat("One")
        checkOrder()

        choosePlayerAction(repeatButton)
        assertRepeat("Off")
        XCTAssertTrue(focused(repeatButton), app.debugDescription)
        let off = try await state()
        XCTAssertEqual(off.starts.compactMap(\.session), sameTrack.starts.compactMap(\.session))
        XCTAssertEqual(off.stops.compactMap(\.session), sameTrack.stops.compactMap(\.session))
        choosePlayerAction(close)
        let finished = try await observe("Close sends one authorized Stop for every exact session in start order.") {
            $0.stops.count >= 5
        }
        let sessions = finished.starts.compactMap(\.session)
        XCTAssertEqual(sessions.count, 5)
        XCTAssertEqual(Set(sessions).count, 5)
        XCTAssertEqual(finished.stops.compactMap(\.session), sessions)
        XCTAssertEqual(finished.stops.compactMap(\.item), orderedIDs + [first.id, first.id])
        XCTAssertTrue((finished.starts + finished.stops).allSatisfy {
            $0.authorized && $0.status == 204 && $0.method == "DirectPlay"
        })
        let transitions = finished.events.filter { $0.path == "/Sessions/Playing" || $0.path.hasSuffix("/Stopped") }
        for (index, session) in sessions.enumerated() {
            XCTAssertEqual(transitions[2 * index].path, "/Sessions/Playing")
            XCTAssertEqual(transitions[2 * index + 1].path, "/Sessions/Playing/Stopped")
            XCTAssertEqual(transitions[2 * index].session, session)
            XCTAssertEqual(transitions[2 * index + 1].session, session)
        }
        XCTAssertTrue(finished.unexpectedWrites.isEmpty)
        XCTAssertTrue(app.tabBars.buttons["Now Playing"].waitForNonExistence(timeout: 8), app.debugDescription)
    }

    func testAppleTVReturnsToTheSamePlayingAlbumFromNowPlaying() async throws {
        struct Receipt: Decodable {
            struct Track: Decodable {
                let id: String
                let title: String
            }

            struct Event: Decodable {
                let path: String
                let status: Int
                let authorized: Bool
                let item: String?
                let session: String?
                let ticks: Int64?
                let paused: Bool?
                let muted: Bool?
                let volume: Int?
            }

            let album: String
            let albumTitle: String
            let library: String
            let stockToneHz: Int
            let tracks: [Track]
            let events: [Event]
            let unexpectedWrites: [String]

            var starts: [Event] { events.filter { $0.path == "/Sessions/Playing" } }
            var stops: [Event] { events.filter { $0.path == "/Sessions/Playing/Stopped" } }

            func playingProgress(_ session: String) -> [Event] {
                events.filter { $0.path == "/Sessions/Playing/Progress" && $0.session == session
                    && $0.authorized && $0.status == 204 && $0.paused == false && $0.muted == false && ($0.volume ?? 0) > 0 }
            }
        }

        let env = ProcessInfo.processInfo.environment
        guard let address = env["MOONFIN_TV_ALBUM_BROWSING_URL"], let url = URL(string: address), url.host() == "127.0.0.1",
              let user = env["MOONFIN_TV_ALBUM_BROWSING_USER"], let key = env["MOONFIN_TV_ALBUM_BROWSING_KEY"] else {
            throw XCTSkip("Run with the disposable stock Jellyfin album playback fixture.")
        }
        continueAfterFailure = false

        func state() async throws -> Receipt {
            var request = URLRequest(url: url.appending(path: "fixture/state"))
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }

        func observe(_ description: String, _ predicate: (Receipt) -> Bool) async throws -> Receipt {
            let deadline = ContinuousClock.now + .seconds(20)
            var receipt = try await state()
            while !predicate(receipt), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(200))
                receipt = try await state()
            }
            XCTAssertTrue(predicate(receipt), description)
            return receipt
        }

        let initial = try await state()
        XCTAssertEqual(initial.tracks.count, 3)
        XCTAssertLessThanOrEqual(abs(initial.stockToneHz - 433), 2)
        let current = initial.tracks[0]
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "useThisProfile",
                               "-preferredStartupAccount", "jellyfin|\(address)|\(user)", "-alwaysAuthenticateSavedProfiles", "NO",
                               "-resumePlayback", "NO"]
        app.launch()
        defer { app.terminate() }

        func focused(_ control: XCUIElement) -> Bool {
            control.exists && (control.hasFocus || control.descendants(matching: .any).allElementsBoundByIndex.contains(where: \.hasFocus)
                || app.cells.containing(control.elementType, identifier: control.identifier).allElementsBoundByIndex.contains(where: \.hasFocus))
        }

        func choose(_ control: XCUIElement, moves: [XCUIRemote.Button], file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertTrue(control.waitForExistence(timeout: 10), app.debugDescription, file: file, line: line)
            for move in moves where !focused(control) { remote.press(move) }
            XCTAssertTrue(focused(control), app.debugDescription, file: file, line: line)
            remote.press(.select)
        }

        func chooseTab(_ label: String, file: StaticString = #filePath, line: UInt = #line) {
            let tabs = app.tabBars.buttons
            let goal = tabs[label].firstMatch
            XCTAssertTrue(goal.waitForExistence(timeout: 10), app.debugDescription, file: file, line: line)
            for _ in 0..<6 where !tabs.allElementsBoundByIndex.contains(where: focused) { remote.press(.up) }
            for _ in 0..<6 where !focused(goal) {
                guard let prior = tabs.allElementsBoundByIndex.first(where: focused) else { break }
                remote.press(prior.frame.midX < goal.frame.midX ? .right : .left)
            }
            XCTAssertTrue(focused(goal), app.debugDescription, file: file, line: line)
            remote.press(.select)
        }

        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertFalse(app.tabBars.buttons["Now Playing"].exists, app.debugDescription)
        let album = app.buttons["catalog.item." + initial.album].firstMatch
        choose(album, moves: [.down, .down, .down, .right, .left, .up, .down])
        let play = app.buttons["detail.play-container"].firstMatch
        choose(play, moves: [.down, .left, .left, .up])

        let queue = app.buttons["playback.queue"].firstMatch
        let close = app.buttons["playback-close"].firstMatch
        let nowPlaying = app.buttons["playback.tv.album.reopen"].firstMatch
        let fullQueue = app.navigationBars["Playback Queue"].firstMatch
        let watchTogether = app.cells["Watch Together"].firstMatch

        func choosePlayerAction(_ target: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
            let controls = [app.buttons["playback.information.open"].firstMatch,
                            app.buttons["playback.lyrics"].firstMatch, queue, close]
            for move in [XCUIRemote.Button.up, .up, .up, .down, .up] where !controls.contains(where: focused) {
                remote.press(move)
            }
            for _ in 0..<4 where !focused(target) {
                guard let focusedAction = controls.first(where: focused) else { break }
                remote.press(focusedAction.frame.midX < target.frame.midX ? .right : .left)
            }
            choose(target, moves: [], file: file, line: line)
        }

        func checkQueue(file: StaticString = #filePath, line: UInt = #line) async throws {
            choosePlayerAction(queue, file: file, line: line)
            XCTAssertTrue(fullQueue.waitForExistence(timeout: 8), app.debugDescription, file: file, line: line)
            XCTAssertTrue(app.staticTexts[current.title].firstMatch.exists, app.debugDescription, file: file, line: line)
            let second = app.buttons["playback.queue.item." + initial.tracks[1].id].firstMatch
            let third = app.buttons["playback.queue.item." + initial.tracks[2].id].firstMatch
            XCTAssertTrue(second.exists && third.exists, app.debugDescription, file: file, line: line)
            XCTAssertLessThan(second.frame.minY, third.frame.minY, app.debugDescription, file: file, line: line)
            remote.press(.menu)
            XCTAssertTrue(fullQueue.waitForNonExistence(timeout: 8), app.debugDescription, file: file, line: line)
            XCTAssertTrue(close.exists && !nowPlaying.exists, app.debugDescription, file: file, line: line)
            let returned = try await state()
            XCTAssertTrue(returned.stops.isEmpty, file: file, line: line)
        }

        let started = try await observe("The original unmuted audio session starts once for the exact stock track.") {
            guard let session = $0.starts.first?.session else { return false }
            return $0.starts.count == 1 && $0.starts.first?.item == current.id && !$0.playingProgress(session).isEmpty
        }
        let session = try XCTUnwrap(started.starts.first?.session)
        XCTAssertTrue(watchTogether.exists, app.debugDescription)
        try await checkQueue()

        remote.press(.menu)
        XCTAssertTrue(play.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(close.exists, app.debugDescription)
        XCTAssertTrue(app.staticTexts[initial.albumTitle].firstMatch.exists, app.debugDescription)
        let browsed = try await state()
        let position = browsed.playingProgress(session).compactMap(\.ticks).max() ?? 0
        XCTAssertTrue(browsed.stops.isEmpty)

        remote.press(.menu)
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 8), app.debugDescription)
        chooseTab("Libraries")
        let libraries = app.navigationBars["Libraries"].firstMatch
        XCTAssertTrue(libraries.waitForExistence(timeout: 8), app.debugDescription)
        let musicLibrary = app.buttons["catalog.library." + initial.library].firstMatch
        XCTAssertTrue(musicLibrary.waitForExistence(timeout: 8), app.debugDescription)
        for move in [XCUIRemote.Button.down, .down, .left, .right, .down] where !focused(musicLibrary) {
            remote.press(move)
        }
        XCTAssertTrue(focused(musicLibrary), app.debugDescription)
        let continuing = try await observe("The same exact stock song progresses at positive gain while browsing.") {
            $0.playingProgress(session).contains { $0.item == current.id && ($0.ticks ?? 0) > position + 5_000_000 }
        }
        XCTAssertEqual(continuing.starts.count, 1)
        XCTAssertTrue(continuing.stops.isEmpty)

        func reopenAlbum(file: StaticString = #filePath, line: UInt = #line) {
            chooseTab("Now Playing", file: file, line: line)
            XCTAssertTrue(nowPlaying.waitForExistence(timeout: 8), app.debugDescription, file: file, line: line)
            XCTAssertEqual(nowPlaying.value as? String, current.title, app.debugDescription, file: file, line: line)
            XCTAssertFalse(close.exists, app.debugDescription, file: file, line: line)
            choose(nowPlaying, moves: [.down, .down, .right, .up], file: file, line: line)
            XCTAssertTrue(close.waitForExistence(timeout: 8), app.debugDescription, file: file, line: line)
        }

        reopenAlbum()
        XCTAssertTrue(watchTogether.exists, app.debugDescription)
        try await checkQueue()
        let reopened = try await state()
        XCTAssertEqual(reopened.starts.count, 1)
        XCTAssertEqual(reopened.events.filter { $0.path == "/Items/" + current.id + "/PlaybackInfo" }.count, 1)
        XCTAssertTrue(reopened.stops.isEmpty)

        remote.press(.menu)
        XCTAssertTrue(libraries.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(close.exists, app.debugDescription)
        reopenAlbum()
        choosePlayerAction(close)
        let stopped = try await observe("Explicit Close produces one authorized Stop for the original playback session.") {
            $0.stops.count == 1 && $0.stops.first?.session == session && $0.stops.first?.status == 204
        }
        XCTAssertEqual(stopped.stops.first?.item, current.id)
        XCTAssertTrue(stopped.stops.first?.authorized == true)
        XCTAssertGreaterThan(stopped.stops.first?.ticks ?? 0, position)
        XCTAssertEqual(stopped.starts.count, 1)
        XCTAssertTrue(stopped.unexpectedWrites.isEmpty)
        XCTAssertTrue(libraries.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.tabBars.buttons["Now Playing"].waitForNonExistence(timeout: 8), app.debugDescription)
    }
}

@MainActor
final class TVSyncPlayAlbumCreationUITests: XCTestCase {
    func testAppleTVCreatesSyncPlayFromTheExactPlayingAlbum() async throws {
        struct Receipt: Decodable {
            struct Track: Decodable {
                let id: String
                let title: String
            }

            struct Group: Decodable {
                let participants: [String]
                let name: String
                let state: String
            }

            struct Creation: Decodable {
                let group: String
                let phase: String
            }

            struct Queue: Decodable {
                let group: String
                let ids: [String]
                let items: [String]
                let index: Int
                let position: Int64
                let reason: String
            }

            struct Event: Decodable {
                let path: String
                let status: Int
                let authorized: Bool
                let phase: String
                let group: String?
                let item: String?
                let ticks: Int64?
                let session: String?
                let paused: Bool?
                let occurrence: String?
                let items: [String]?
                let index: Int?
                let position: Int64?
            }

            let viewer: String
            let other: String
            let album: String
            let albumTitle: String
            let artist: String
            let library: String
            let libraryTitle: String
            let tracks: [Track]
            let newGroup: String
            let created: [Creation]
            let events: [Event]
            let heldQueue: Queue?
            let stock: [String: Group]
            let otherWrites: [String]

            var membership: [Event] {
                events.filter { ["/SyncPlay/New", "/SyncPlay/SetNewQueue", "/SyncPlay/Leave"].contains($0.path) }
            }

            func starts(for item: String) -> [Event] { events.filter { $0.path == "/Sessions/Playing" && $0.item == item } }
            func stops(for session: String) -> [Event] {
                events.filter { $0.path == "/Sessions/Playing/Stopped" && $0.session == session }
            }
        }

        let env = ProcessInfo.processInfo.environment
        guard let address = env["MOONFIN_SYNCPLAY_ALBUM_URL"], let url = URL(string: address), url.host() == "127.0.0.1",
              let userID = env["MOONFIN_SYNCPLAY_ALBUM_USER"], let key = env["MOONFIN_SYNCPLAY_ALBUM_KEY"] else {
            throw XCTSkip("Run with the disposable stock Jellyfin album and ordinary CreateAndJoinGroups viewer.")
        }
        continueAfterFailure = false

        func state(_ action: String = "state") async throws -> Receipt {
            var request = URLRequest(url: url.appending(path: "fixture/" + action))
            request.httpMethod = action == "state" ? "GET" : "POST"
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }

        func observed(_ description: String, _ predicate: (Receipt) -> Bool) async throws -> Receipt {
            let deadline = ContinuousClock.now + .seconds(15)
            var receipt = try await state()
            while !predicate(receipt) && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(150))
                receipt = try await state()
            }
            XCTAssertTrue(predicate(receipt), description)
            return receipt
        }

        let initial = try await state()
        let tracks = initial.tracks
        XCTAssertEqual(tracks.count, 3)
        let current = tracks[1]
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "useThisProfile",
                               "-preferredStartupAccount", "jellyfin|\(address)|\(userID)",
                               "-alwaysAuthenticateSavedProfiles", "NO"]
        app.launch()
        defer { app.terminate() }

        func focused(_ control: XCUIElement) -> Bool {
            guard control.exists else { return false }
            return control.hasFocus || control.descendants(matching: .any).allElementsBoundByIndex.contains(where: \.hasFocus)
                || app.cells.containing(control.elementType, identifier: control.identifier)
                    .allElementsBoundByIndex.contains(where: \.hasFocus)
        }

        func expectFocus(_ control: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
            let match = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in focused(control) }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [match], timeout: 6), .completed, app.debugDescription, file: file, line: line)
        }

        func select(_ control: XCUIElement, moving directions: [XCUIRemote.Button],
                    file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertTrue(control.waitForExistence(timeout: 10), app.debugDescription, file: file, line: line)
            for direction in directions where !focused(control) { remote.press(direction) }
            expectFocus(control, file: file, line: line)
            remote.press(.select)
        }

        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 15), app.debugDescription)
        let album = app.buttons["catalog.item." + initial.album].firstMatch
        select(album, moving: [.down, .down, .down, .right, .left, .up, .down])
        let play = app.buttons["detail.play-container"].firstMatch
        select(play, moving: [.down, .left, .left, .up])

        func expectTitle(_ title: String) {
            let text = app.staticTexts.matching(NSPredicate(format: "label == %@", title)).firstMatch
            XCTAssertTrue(text.waitForExistence(timeout: 12), app.debugDescription)
        }

        _ = try await observed("Play All reached the next exact track through the normal native album queue.") {
            $0.starts(for: tracks[0].id).count == 1 && $0.starts(for: current.id).count == 1
        }
        expectTitle(current.title)
        _ = try await observed("The active local track advances in its authorized Jellyfin session.") {
            $0.events.contains { $0.path == "/Sessions/Playing/Progress" && $0.authorized && $0.item == current.id
                && $0.paused == false && ($0.ticks ?? 0) >= 100_000_000 }
        }
        remote.press(.down)
        remote.press(.playPause)
        let baseline = try await observed("The exact original middle track is paused at a nonzero clock.") {
            $0.starts(for: current.id).count == 1 && $0.events.contains {
                $0.path == "/Sessions/Playing/Progress" && $0.authorized && $0.item == current.id
                    && $0.paused == true && ($0.ticks ?? 0) >= 100_000_000
            }
        }
        let localSession = try XCTUnwrap(baseline.starts(for: current.id).first?.session)
        let position = try XCTUnwrap(baseline.events.last {
            $0.path == "/Sessions/Playing/Progress" && $0.session == localSession
                && $0.paused == true && ($0.ticks ?? 0) >= 100_000_000
        }?.ticks)
        let watch = app.cells["Watch Together"].firstMatch
        let name = app.textFields["syncPlay.album.name"].firstMatch
        let create = app.buttons["syncPlay.album.create"].firstMatch
        let cancel = app.buttons["syncPlay.album.cancel"].firstMatch
        let error = app.staticTexts["syncPlay.album.error"].firstMatch
        let pending = app.descendants(matching: .any)["syncPlay.album.pending"].firstMatch

        func focusWatchTogether() {
            let info = app.buttons["playback.information.open"].firstMatch
            if focused(info) { remote.press(.down) }
            if !watch.exists { remote.press(.up) }
            XCTAssertTrue(watch.waitForExistence(timeout: 8), app.debugDescription)
            let transport = [watch, app.cells["Playback Speed"].firstMatch,
                             app.cells["AVAudibleSettings"].firstMatch]
            for direction in [XCUIRemote.Button.up, .up, .down, .up, .up]
                where !transport.contains(where: focused) {
                remote.press(direction)
            }
            for _ in 0..<4 where !focused(watch) {
                guard let selected = transport.first(where: focused) else { break }
                remote.press(selected.frame.midX > watch.frame.midX ? .left : .right)
            }
            expectFocus(watch)
        }

        func openCreate() {
            focusWatchTogether()
            remote.press(.select)
            XCTAssertTrue(name.waitForExistence(timeout: 8) && cancel.exists, app.debugDescription)
            XCTAssertFalse(create.isEnabled, app.debugDescription)
            expectFocus(name)
        }

        func enterName() {
            select(name, moving: [.up, .up])
            let keyboard = app.keyboards.firstMatch
            XCTAssertTrue(keyboard.waitForExistence(timeout: 8), app.debugDescription)
            name.typeText(initial.newGroup)
            remote.press(.menu)
            XCTAssertTrue(keyboard.waitForNonExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(create.exists && create.isEnabled, app.debugDescription)
        }

        func submit() {
            openCreate()
            enterName()
            select(create, moving: [.down, .down, .up, .left])
        }

        func expectOriginal(_ receipt: Receipt, afterRefusal: Bool = false) {
            XCTAssertTrue(name.waitForNonExistence(timeout: 8), app.debugDescription)
            if afterRefusal {
                let restored = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in focused(watch) }, object: nil)
                if XCTWaiter.wait(for: [restored], timeout: 2) != .completed {
                    XCTContext.runActivity(named: "Recover Siri focus from the native player after a refusal") { _ in
                        focusWatchTogether()
                    }
                }
            } else {
                expectFocus(watch)
            }
            expectTitle(current.title)
            XCTAssertEqual(receipt.starts(for: current.id).count, 1)
            XCTAssertTrue(receipt.stops(for: localSession).isEmpty)
            for event in receipt.events.dropFirst(baseline.events.count)
                where event.path == "/Sessions/Playing/Progress" && event.session == localSession {
                XCTAssertEqual(event.paused, true)
                XCTAssertLessThan(abs((event.ticks ?? 0) - position), 2_500_000)
            }
            XCTAssertEqual(receipt.stock.keys.sorted(), [initial.other])
            XCTAssertEqual(receipt.stock[initial.other]?.participants, initial.stock[initial.other]?.participants)
            XCTAssertTrue(receipt.otherWrites.isEmpty)
        }

        func returnToOriginal(_ receipt: Receipt) {
            select(cancel, moving: [.down, .down, .up])
            expectOriginal(receipt, afterRefusal: true)
        }

        openCreate()
        enterName()
        remote.press(.menu)
        let menuCancel = try await state()
        XCTAssertTrue(menuCancel.membership.isEmpty)
        expectOriginal(menuCancel)

        openCreate()
        select(cancel, moving: [.down, .down])
        let buttonCancel = try await state()
        XCTAssertTrue(buttonCancel.membership.isEmpty)
        expectOriginal(buttonCancel)

        _ = try await state("deny-new")
        submit()
        XCTAssertTrue(error.waitForExistence(timeout: 8), app.debugDescription)
        let deniedNew = try await state()
        XCTAssertEqual(deniedNew.membership.map(\.path), ["/SyncPlay/New"])
        XCTAssertEqual(deniedNew.membership.map(\.status), [403])
        XCTAssertTrue(deniedNew.membership.allSatisfy(\.authorized))
        returnToOriginal(deniedNew)

        _ = try await state("deny-queue")
        submit()
        XCTAssertTrue(error.waitForExistence(timeout: 8), app.debugDescription)
        let deniedQueue = try await observed("Only the group created by this failed handoff was cleaned up.") {
            $0.membership.count == 4 && $0.stock.keys.sorted() == [initial.other]
        }
        let canceledGroup = try XCTUnwrap(deniedQueue.created.first?.group)
        XCTAssertEqual(deniedQueue.created.first?.phase, "deny-queue")
        XCTAssertEqual(deniedQueue.membership.map(\.path),
                       ["/SyncPlay/New", "/SyncPlay/New", "/SyncPlay/SetNewQueue", "/SyncPlay/Leave"])
        XCTAssertEqual(deniedQueue.membership.map(\.status), [403, 200, 403, 204])
        XCTAssertTrue(deniedQueue.membership.allSatisfy(\.authorized))
        XCTAssertEqual(deniedQueue.membership[2].group, canceledGroup)
        XCTAssertEqual(deniedQueue.membership[2].items, tracks.map(\.id))
        XCTAssertEqual(deniedQueue.membership[2].index, 1)
        XCTAssertEqual(deniedQueue.membership[3].group, canceledGroup)
        XCTAssertNotEqual(canceledGroup, initial.other)
        returnToOriginal(deniedQueue)

        _ = try await state("hold-queue")
        submit()
        let held = try await observed("Stock has accepted the new group and queue while the exact PlayQueue is held.") {
            $0.membership.count == 6 && $0.heldQueue != nil
        }
        let acceptedGroup = try XCTUnwrap(held.created.last?.group)
        let published = try XCTUnwrap(held.heldQueue)
        XCTAssertNotEqual(acceptedGroup, canceledGroup)
        XCTAssertEqual(published.group, acceptedGroup)
        XCTAssertEqual(published.items, tracks.map(\.id))
        XCTAssertEqual(published.index, 1)
        XCTAssertEqual(published.reason, "NewPlaylist")
        XCTAssertEqual(Set(published.ids).count, 3)
        XCTAssertLessThan(abs(published.position - position), 2_500_000)
        XCTAssertTrue(pending.exists && !cancel.isEnabled, app.debugDescription)
        XCTAssertEqual(held.starts(for: current.id).count, 1)
        XCTAssertTrue(held.stops(for: localSession).isEmpty)

        _ = try await state("release")
        let started = try await observed("The original stopped before one synchronized start and Ready on the exact occurrence.") {
            $0.starts(for: current.id).count == 2 && $0.stops(for: localSession).count == 1
                && $0.events.contains { $0.path == "/SyncPlay/Ready" && $0.authorized && $0.occurrence == published.ids[1] }
        }
        let oldStop = try XCTUnwrap(started.stops(for: localSession).first)
        XCTAssertTrue(oldStop.authorized && oldStop.status == 204)
        XCTAssertEqual(oldStop.item, current.id)
        XCTAssertLessThan(abs((oldStop.ticks ?? 0) - published.position), 2_500_000)
        let synchronized = try XCTUnwrap(started.starts(for: current.id).last)
        XCTAssertTrue(synchronized.authorized)
        XCTAssertNotEqual(synchronized.session, localSession)
        XCTAssertLessThan(abs((synchronized.ticks ?? 0) - published.position), 5_000_000)
        let oldStopIndex = try XCTUnwrap(started.events.firstIndex { $0.path == oldStop.path && $0.session == localSession })
        let newStartIndex = try XCTUnwrap(started.events.firstIndex { $0.path == synchronized.path && $0.session == synchronized.session })
        XCTAssertLessThan(oldStopIndex, newStartIndex)
        XCTAssertTrue(name.waitForNonExistence(timeout: 8), app.debugDescription)
        let groupQueue = app.buttons["syncPlay.transport.queue"]
        XCTAssertTrue(groupQueue.waitForExistence(timeout: 8), app.debugDescription)
        let synchronizedTitle = app.staticTexts.matching(NSPredicate(format: "label == %@", current.title))
        XCTAssertTrue(synchronizedTitle.allElementsBoundByIndex.contains(where: \.isEnabled), app.debugDescription)

        let final = try await state("finish")
        XCTAssertEqual(final.membership.map(\.path),
                       ["/SyncPlay/New", "/SyncPlay/New", "/SyncPlay/SetNewQueue", "/SyncPlay/Leave", "/SyncPlay/New", "/SyncPlay/SetNewQueue"])
        XCTAssertEqual(final.membership.map(\.status), [403, 200, 403, 204, 200, 204])
        XCTAssertTrue(final.membership.allSatisfy(\.authorized))
        XCTAssertEqual(final.stock[acceptedGroup]?.participants, [initial.viewer])
        XCTAssertEqual(final.stock[initial.other]?.participants, initial.stock[initial.other]?.participants)
        XCTAssertNil(final.stock[canceledGroup])
        XCTAssertTrue(final.otherWrites.isEmpty)
    }
}

@MainActor
final class TVSyncPlayAlbumQueueUITests: XCTestCase {
    func testAppleTVReadsTheExactSynchronizedAlbumQueue() async throws {
        struct Receipt: Decodable {
            struct Group: Decodable, Equatable {
                let participants: [String]
                let state: String
            }

            struct Queue: Decodable, Equatable {
                let group: String
                let ids: [String]
                let items: [String]
                let index: Int
                let position: Int64
            }

            struct Event: Decodable {
                let path: String
                let status: Int
                let authorized: Bool
                let item: String?
                let session: String?
                let ticks: Int64?
                let paused: Bool?
                let occurrence: String?
            }

            let target: String
            let other: String
            let host: String
            let guest: String
            let title: String
            let upcomingTitle: String
            let original: Queue
            let ownerQueue: Queue
            let stock: [String: Group]
            let events: [Event]
            let companion: [String]
            let unexpectedWrites: [String]

            var starts: [Event] { events.filter { $0.path == "/Sessions/Playing" } }
            var stops: [Event] { events.filter { $0.path == "/Sessions/Playing/Stopped" } }
        }

        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_SYNCPLAY_ALBUM_QUEUE_URL"],
              let url = URL(string: address), url.host() == "127.0.0.1",
              let userID = environment["MOONFIN_SYNCPLAY_ALBUM_QUEUE_USER"],
              let key = environment["MOONFIN_SYNCPLAY_ALBUM_QUEUE_KEY"] else {
            throw XCTSkip("Run with the signed Apple TV stock album guest and companion.")
        }
        continueAfterFailure = false

        func state(_ action: String = "state") async throws -> Receipt {
            var request = URLRequest(url: url.appending(path: "fixture/" + action))
            request.httpMethod = action == "state" ? "GET" : "POST"
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }

        func observed(_ description: String, _ predicate: (Receipt) -> Bool) async throws -> Receipt {
            let deadline = ContinuousClock.now + .seconds(18)
            var snapshot = try await state()
            while !predicate(snapshot), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(150))
                snapshot = try await state()
            }
            XCTAssertTrue(predicate(snapshot), description)
            return snapshot
        }

        let initial = try await state()
        let stockQueue = initial.original
        XCTAssertEqual(stockQueue.index, 2)
        XCTAssertEqual(stockQueue.ids.count, 4)
        XCTAssertEqual(stockQueue.items[0], stockQueue.items[2])
        XCTAssertNotEqual(stockQueue.ids[0], stockQueue.ids[2])
        let selectedID = stockQueue.ids[2]
        let selectedItem = stockQueue.items[2]
        let viewers = Set([initial.host, initial.guest])

        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "useThisProfile",
                               "-preferredStartupAccount", "jellyfin|\(address)|\(userID)",
                               "-alwaysAuthenticateSavedProfiles", "NO"]
        app.launch()
        defer { app.terminate() }

        func focused(_ control: XCUIElement) -> Bool {
            guard control.exists else { return false }
            return control.hasFocus || control.descendants(matching: .any).allElementsBoundByIndex.contains(where: \.hasFocus)
                || app.cells.containing(control.elementType, identifier: control.identifier)
                    .allElementsBoundByIndex.contains(where: \.hasFocus)
        }

        func moveFocus(to control: XCUIElement, directions: [XCUIRemote.Button],
                       file: StaticString = #filePath, line: UInt = #line) {
            for direction in directions where !focused(control) { remote.press(direction) }
            let match = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in focused(control) }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [match], timeout: 8), .completed, app.debugDescription, file: file, line: line)
        }

        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 15), app.debugDescription)
        let homeGroup = app.navigationBars["Home"].buttons["Watch Together"].firstMatch
        moveFocus(to: homeGroup, directions: [.down, .up, .right, .right, .down, .up, .right, .right])
        remote.press(.select)
        XCTAssertTrue(app.navigationBars["SyncPlay"].waitForExistence(timeout: 8), app.debugDescription)
        let join = app.buttons["syncPlay.join." + initial.target]
        XCTAssertTrue(join.waitForExistence(timeout: 8), app.debugDescription)
        moveFocus(to: join, directions: [.down, .down, .down, .up])
        remote.press(.select)

        let ready = try await observed("The one authorized guest session is ready on the exact second Gamma occurrence.") {
            Set($0.stock[initial.target]?.participants ?? []) == viewers && $0.stock[initial.target]?.state == "Paused"
                && $0.starts.count == 1 && $0.starts.first?.item == selectedItem
                && $0.events.contains { $0.path == "/SyncPlay/Ready" && $0.occurrence == selectedID
                    && $0.authorized && $0.status == 204 }
        }
        let start = try XCTUnwrap(ready.starts.first)
        XCTAssertTrue(start.authorized && start.status == 204)
        let activeSession = try XCTUnwrap(start.session)
        func progress(_ event: Receipt.Event, paused: Bool) -> Bool {
            event.path == "/Sessions/Playing/Progress" && event.authorized && event.status == 204
                && event.item == selectedItem && event.session == activeSession && event.paused == paused
        }

        _ = try await state("play")
        _ = try await observed("A real owner command advances the same local audio stream beyond its group start clock.") {
            $0.events.dropFirst(ready.events.count).contains { progress($0, paused: false) && ($0.ticks ?? 0) > stockQueue.position + 5_000_000 }
        }
        let pausing = try await state("pause")
        let paused = try await observed("The real owner also pauses that same guest audio session.") {
            $0.stock[initial.target]?.state == "Paused"
                && $0.events.contains { progress($0, paused: true) && ($0.ticks ?? 0) > stockQueue.position + 5_000_000 }
        }
        let pause = try XCTUnwrap(paused.events.last { progress($0, paused: true) && ($0.ticks ?? 0) > stockQueue.position + 5_000_000 })
        let pauseTicks = try XCTUnwrap(pause.ticks)
        XCTAssertEqual(pausing.companion, ["play", "pause"])

        let queueButton = app.buttons["syncPlay.transport.queue"]
        let playGroup = app.buttons["syncPlay.transport.toggle"]
        XCTAssertTrue(queueButton.waitForExistence(timeout: 8), app.debugDescription)
        let groupControls = [
            app.buttons["Back 15 Seconds"].firstMatch, app.buttons["Previous Item"].firstMatch,
            playGroup, app.buttons["Next Item"].firstMatch, queueButton,
            app.buttons["syncPlay.player.group"], app.buttons["Forward 15 Seconds"].firstMatch,
        ]
        for direction in [XCUIRemote.Button.down, .down, .up, .down] where !groupControls.contains(where: focused) {
            remote.press(direction)
        }
        for _ in 0..<7 where !focused(queueButton) {
            guard let selected = groupControls.first(where: focused) else { break }
            remote.press(selected.frame.midX < queueButton.frame.midX ? .right : .left)
        }
        moveFocus(to: queueButton, directions: [])
        remote.press(.select)
        let queue = app.navigationBars["Group Queue"]
        XCTAssertTrue(queue.waitForExistence(timeout: 8), app.debugDescription)

        let firstDuplicate = app.buttons["syncPlay.queue.item." + stockQueue.ids[0]]
        let current = app.buttons["syncPlay.queue.item." + selectedID]
        let upcoming = app.buttons["syncPlay.queue.item." + stockQueue.ids[3]]
        moveFocus(to: current, directions: [])
        XCTAssertTrue(firstDuplicate.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(firstDuplicate.label, initial.title)
        XCTAssertEqual(firstDuplicate.value as? String, "1")
        XCTAssertEqual(current.label, initial.title)
        XCTAssertEqual(current.value as? String, "Now Playing")
        moveFocus(to: upcoming, directions: [.down, .down])
        XCTAssertEqual(upcoming.label, initial.upcomingTitle)
        XCTAssertEqual(upcoming.value as? String, "4")

        remote.press(.menu)
        XCTAssertTrue(queue.waitForNonExistence(timeout: 8), app.debugDescription)
        moveFocus(to: queueButton, directions: [])
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label == %@", initial.title)).firstMatch.exists,
                      app.debugDescription)
        moveFocus(to: playGroup, directions: [.left, .left])
        XCTAssertEqual(playGroup.label, "Play Group")
        moveFocus(to: queueButton, directions: [.right, .right])

        let final = try await state("finish")
        XCTAssertEqual(final.starts.count, 1)
        XCTAssertEqual(final.starts.first?.session, activeSession)
        XCTAssertTrue(final.stops.isEmpty)
        XCTAssertEqual(final.events.filter { $0.path == "/SyncPlay/Join" }.map(\.status), [204])
        XCTAssertEqual(final.events.filter { $0.path == "/SyncPlay/Join" }.first?.authorized, true)
        for event in final.events.dropFirst(paused.events.count) where progress(event, paused: true) {
            XCTAssertLessThan(abs((event.ticks ?? 0) - pauseTicks), 2_500_000)
        }
        XCTAssertFalse(final.events.dropFirst(paused.events.count).contains { progress($0, paused: false) })
        XCTAssertTrue(final.unexpectedWrites.isEmpty)
        XCTAssertEqual(final.companion, ["play", "pause"])
        XCTAssertEqual(final.ownerQueue, stockQueue)
        XCTAssertEqual(final.stock[initial.other], initial.stock[initial.other])
        XCTAssertEqual(final.stock[initial.target]?.state, "Paused")
        XCTAssertEqual(Set(final.stock[initial.target]?.participants ?? []), viewers)
    }
}


@MainActor
final class TVSyncPlayAlbumJoinUITests: XCTestCase {
    func testAppleTVJoinsTheExactGroupFromABegunAlbum() async throws {
        struct Receipt: Decodable {
            struct Track: Decodable {
                let id: String
                let title: String
            }

            struct Group: Decodable {
                let participants: [String]
                let state: String
            }

            struct Queue: Decodable {
                let group: String
                let ids: [String]
                let items: [String]
                let index: Int
                let position: Int64
            }

            struct Event: Decodable {
                let path: String
                let status: Int
                let authorized: Bool
                let group: String?
                let item: String?
                let ticks: Int64?
                let session: String?
                let paused: Bool?
                let occurrence: String?
            }

            struct ItemRead: Decodable {
                let phase: String
                let item: String
                let status: Int
                let authorized: Bool
            }

            let viewer: String
            let host: String
            let other: String
            let target: String
            let targetName: String
            let album: String
            let tracks: [Track]
            let original: Queue
            let heldQueue: Queue?
            let ownerQueue: Queue?
            let itemReads: [ItemRead]
            let events: [Event]
            let stock: [String: Group]
            let otherWrites: [String]

            var membership: [Event] { events.filter { ["/SyncPlay/Join", "/SyncPlay/Leave"].contains($0.path) } }

            func starts(for item: String) -> [Event] { events.filter { $0.path == "/Sessions/Playing" && $0.item == item } }
            func stops(for session: String) -> [Event] {
                events.filter { $0.path == "/Sessions/Playing/Stopped" && $0.session == session }
            }
        }

        let env = ProcessInfo.processInfo.environment
        guard let address = env["MOONFIN_SYNCPLAY_ALBUM_JOIN_URL"], let url = URL(string: address), url.host() == "127.0.0.1",
              let userID = env["MOONFIN_SYNCPLAY_ALBUM_JOIN_USER"], let key = env["MOONFIN_SYNCPLAY_ALBUM_JOIN_KEY"] else {
            throw XCTSkip("Run with the signed Apple TV local album and ordinary stock Jellyfin JoinGroups seed.")
        }
        continueAfterFailure = false

        func state(_ action: String = "state") async throws -> Receipt {
            var request = URLRequest(url: url.appending(path: "fixture/" + action))
            request.httpMethod = action == "state" ? "GET" : "POST"
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }

        func observed(_ description: String, _ predicate: (Receipt) -> Bool) async throws -> Receipt {
            let deadline = ContinuousClock.now + .seconds(15)
            var receipt = try await state()
            while !predicate(receipt) && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(150))
                receipt = try await state()
            }
            XCTAssertTrue(predicate(receipt), description)
            return receipt
        }

        let initial = try await state()
        let tracks = initial.tracks
        XCTAssertEqual(tracks.count, 3)
        let current = tracks[1]
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "useThisProfile",
                               "-preferredStartupAccount", "jellyfin|\(address)|\(userID)",
                               "-alwaysAuthenticateSavedProfiles", "NO"]
        app.launch()
        defer { app.terminate() }

        func focused(_ control: XCUIElement) -> Bool {
            guard control.exists else { return false }
            return control.hasFocus || control.descendants(matching: .any).allElementsBoundByIndex.contains(where: \.hasFocus)
                || app.cells.containing(control.elementType, identifier: control.identifier)
                    .allElementsBoundByIndex.contains(where: \.hasFocus)
        }

        func moveFocus(to control: XCUIElement, directions: [XCUIRemote.Button],
                       file: StaticString = #filePath, line: UInt = #line) {
            for direction in directions where !focused(control) { remote.press(direction) }
            let match = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in focused(control) }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [match], timeout: 8), .completed, app.debugDescription, file: file, line: line)
        }

        func select(_ control: XCUIElement, moving directions: [XCUIRemote.Button],
                    file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertTrue(control.waitForExistence(timeout: 10), app.debugDescription, file: file, line: line)
            moveFocus(to: control, directions: directions, file: file, line: line)
            remote.press(.select)
        }

        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 15), app.debugDescription)
        let album = app.buttons["catalog.item." + initial.album].firstMatch
        select(album, moving: [.down, .down, .down, .right, .left, .up, .down])
        let middle = app.buttons.matching(NSPredicate(format: "label == %@", "2, " + current.title)).firstMatch
        select(middle, moving: [.down, .down, .down, .down, .up])

        func expectTitle(_ title: String) {
            let text = app.staticTexts.matching(NSPredicate(format: "label == %@", title)).firstMatch
            XCTAssertTrue(text.waitForExistence(timeout: 12), app.debugDescription)
        }

        expectTitle(current.title)
        _ = try await observed("The authorized local album song advances in its original Jellyfin session.") {
            $0.events.contains { $0.path == "/Sessions/Playing/Progress" && $0.authorized && $0.item == current.id
                && $0.paused == false && ($0.ticks ?? 0) >= 100_000_000 }
        }
        remote.press(.down)
        remote.press(.playPause)
        let baseline = try await observed("The exact original middle track is paused at a nonzero clock.") {
            $0.starts(for: current.id).count == 1 && $0.events.contains {
                $0.path == "/Sessions/Playing/Progress" && $0.authorized && $0.item == current.id
                    && $0.paused == true && ($0.ticks ?? 0) >= 100_000_000
            }
        }
        let localSession = try XCTUnwrap(baseline.starts(for: current.id).first?.session)
        let position = try XCTUnwrap(baseline.events.last {
            $0.path == "/Sessions/Playing/Progress" && $0.session == localSession
                && $0.paused == true && ($0.ticks ?? 0) >= 100_000_000
        }?.ticks)
        let target = tracks[2]
        let watch = app.cells["Watch Together"].firstMatch
        let openJoin = app.buttons["syncPlay.album.join.open"].firstMatch
        let selectedGroup = app.buttons["syncPlay.album.join." + initial.target].firstMatch
        let chooser = app.navigationBars["Join Group"]
        let joinBack = chooser.buttons["Back"].firstMatch
        let name = app.textFields["syncPlay.album.name"].firstMatch
        let create = app.buttons["syncPlay.album.create"].firstMatch
        let error = app.staticTexts["syncPlay.album.join.error"].firstMatch
        let pending = app.descendants(matching: .any)["syncPlay.album.join.pending"].firstMatch
        let confirmation = app.alerts["Join SyncPlay group?"]

        func focusWatchTogether() {
            let info = app.buttons["playback.information.open"].firstMatch
            if focused(info) { remote.press(.down) }
            if !watch.exists { remote.press(.up) }
            XCTAssertTrue(watch.waitForExistence(timeout: 8), app.debugDescription)
            let transport = [watch, app.cells["Playback Speed"].firstMatch,
                             app.cells["AVAudibleSettings"].firstMatch]
            for direction in [XCUIRemote.Button.up, .up, .down, .up, .up] where !transport.contains(where: focused) {
                remote.press(direction)
            }
            for _ in 0..<4 where !focused(watch) {
                guard let selected = transport.first(where: focused) else { break }
                remote.press(selected.frame.midX > watch.frame.midX ? .left : .right)
            }
            moveFocus(to: watch, directions: [])
        }

        func offerJoin(checkCreate: Bool = false) {
            focusWatchTogether()
            remote.press(.select)
            XCTAssertTrue(name.waitForExistence(timeout: 8) && openJoin.exists && create.exists, app.debugDescription)
            if checkCreate {
                select(name, moving: [.up, .up])
                let keyboard = app.keyboards.firstMatch
                XCTAssertTrue(keyboard.waitForExistence(timeout: 8), app.debugDescription)
                name.typeText("Keep Create Reachable")
                remote.press(.menu)
                XCTAssertTrue(keyboard.waitForNonExistence(timeout: 8), app.debugDescription)
                XCTAssertTrue(create.isEnabled, app.debugDescription)
                moveFocus(to: create, directions: [.down, .down, .up])
            }
            select(openJoin, moving: [.down, .down, .down, .up])
            XCTAssertTrue(chooser.waitForExistence(timeout: 8), app.debugDescription)
            let allowed = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                selectedGroup.exists && selectedGroup.isEnabled && selectedGroup.label.contains(initial.targetName)
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [allowed], timeout: 8), .completed, app.debugDescription)
            XCTAssertFalse(app.buttons["syncPlay.album.join." + initial.other].exists, app.debugDescription)
            select(selectedGroup, moving: [.down, .down, .up])
            XCTAssertTrue(confirmation.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(confirmation.staticTexts["Joining a SyncPlay group may replace your current playback queue. Continue?"].exists,
                          app.debugDescription)
        }

        func selectConfirmationAction(_ label: String, moving directions: [XCUIRemote.Button]) {
            let buttons = confirmation.buttons.matching(identifier: label)
            func actionFocused() -> Bool {
                buttons.allElementsBoundByIndex.contains { button in
                    button.hasFocus || button.descendants(matching: .any).allElementsBoundByIndex.contains(where: \.hasFocus)
                }
            }
            XCTAssertTrue(buttons.firstMatch.waitForExistence(timeout: 8), app.debugDescription)
            for direction in directions where !actionFocused() { remote.press(direction) }
            let match = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in actionFocused() }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [match], timeout: 8), .completed, app.debugDescription)
            remote.press(.select)
        }

        func confirmJoin() {
            offerJoin()
            selectConfirmationAction("Join", moving: [.right, .down, .right, .left])
        }

        func closeChooser() {
            XCTAssertTrue(joinBack.waitForExistence(timeout: 8) && joinBack.isEnabled, app.debugDescription)
            remote.press(.menu)
            XCTAssertTrue(chooser.waitForNonExistence(timeout: 8) && openJoin.exists, app.debugDescription)
            moveFocus(to: openJoin, directions: [])
            remote.press(.menu)
            XCTAssertTrue(name.waitForNonExistence(timeout: 8), app.debugDescription)
            focusWatchTogether()
        }

        func expectUnmodifiedHost(_ receipt: Receipt) {
            XCTAssertEqual(receipt.ownerQueue?.group, initial.target)
            XCTAssertEqual(receipt.ownerQueue?.ids, initial.original.ids)
            XCTAssertEqual(receipt.ownerQueue?.items, initial.original.items)
            XCTAssertEqual(receipt.ownerQueue?.index, initial.original.index)
            XCTAssertEqual(receipt.ownerQueue?.position, initial.original.position)
            XCTAssertEqual(receipt.stock[initial.other]?.participants, initial.stock[initial.other]?.participants)
            XCTAssertTrue(receipt.otherWrites.isEmpty)
        }

        func expectOriginalPlayer(_ receipt: Receipt) {
            expectTitle(current.title)
            for event in receipt.events.dropFirst(baseline.events.count)
                where event.path == "/Sessions/Playing/Progress" && event.session == localSession {
                XCTAssertEqual(event.paused, true)
                XCTAssertLessThan(abs((event.ticks ?? 0) - position), 2_500_000)
            }
            XCTAssertEqual(receipt.starts(for: current.id).count, 1)
            XCTAssertTrue(receipt.stops(for: localSession).isEmpty)
            XCTAssertTrue(receipt.starts(for: target.id).isEmpty)
            XCTAssertEqual(receipt.stock[initial.target]?.participants, [initial.host])
            XCTAssertEqual(receipt.stock[initial.target]?.state, "Paused")
            expectUnmodifiedHost(receipt)
        }

        offerJoin(checkCreate: true)
        selectConfirmationAction("Cancel", moving: [.left, .up, .left, .right])
        XCTAssertTrue(confirmation.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(chooser.exists, app.debugDescription)
        closeChooser()
        let canceled = try await state()
        XCTAssertTrue(canceled.membership.isEmpty)
        expectOriginalPlayer(canceled)

        _ = try await state("deny-join")
        confirmJoin()
        XCTAssertTrue(error.waitForExistence(timeout: 8), app.debugDescription)
        let refused = try await state()
        XCTAssertEqual(refused.membership.map(\.path), ["/SyncPlay/Join"])
        XCTAssertEqual(refused.membership.map(\.group), [initial.target])
        XCTAssertEqual(refused.membership.map(\.status), [403])
        XCTAssertTrue(refused.membership.allSatisfy(\.authorized))
        XCTAssertTrue(refused.itemReads.isEmpty)
        closeChooser()
        expectOriginalPlayer(refused)

        _ = try await state("deny-item")
        confirmJoin()
        XCTAssertTrue(error.waitForExistence(timeout: 8), app.debugDescription)
        let compensated = try await observed("Only the exact membership accepted for this attempt was left after the selected Audio read was refused.") {
            $0.membership.count == 3 && $0.stock[initial.target]?.participants == [initial.host]
        }
        XCTAssertEqual(compensated.membership.map(\.path), ["/SyncPlay/Join", "/SyncPlay/Join", "/SyncPlay/Leave"])
        XCTAssertEqual(compensated.membership.map(\.status), [403, 204, 204])
        XCTAssertTrue(compensated.membership.allSatisfy { $0.authorized && $0.group == initial.target })
        XCTAssertEqual(compensated.itemReads.count, 1)
        XCTAssertEqual(compensated.itemReads.first?.item, target.id)
        XCTAssertEqual(compensated.itemReads.first?.status, 403)
        XCTAssertEqual(compensated.itemReads.first?.authorized, true)
        XCTAssertFalse(app.alerts["SyncPlay"].exists, app.debugDescription)
        closeChooser()
        expectOriginalPlayer(compensated)

        _ = try await state("hold-join")
        confirmJoin()
        let held = try await observed("Stock accepted the exact Join and sent its authoritative existing queue.") {
            $0.membership.count == 4 && $0.heldQueue != nil
        }
        let stockQueue = try XCTUnwrap(held.heldQueue)
        XCTAssertEqual(stockQueue.group, initial.target)
        XCTAssertEqual(stockQueue.ids, initial.original.ids)
        XCTAssertEqual(stockQueue.items, [target.id, tracks[0].id, target.id, current.id])
        XCTAssertEqual(stockQueue.index, 2)
        XCTAssertEqual(stockQueue.position, initial.original.position)
        XCTAssertNotEqual(stockQueue.ids[0], stockQueue.ids[2])
        XCTAssertNotEqual(stockQueue.position, position)
        XCTAssertTrue(pending.exists && !joinBack.isEnabled, app.debugDescription)
        XCTAssertTrue(held.stops(for: localSession).isEmpty)
        XCTAssertTrue(held.starts(for: target.id).isEmpty)
        XCTAssertTrue(held.itemReads.allSatisfy { $0.phase == "deny-item" })
        XCTAssertEqual(Set(held.stock[initial.target]?.participants ?? []), Set([initial.host, initial.viewer]))
        expectUnmodifiedHost(held)

        _ = try await state("release")
        let started = try await observed("The authorized selected item was read, the original stopped, and the new group started its exact occurrence.") {
            $0.starts(for: target.id).count == 1 && $0.stops(for: localSession).count == 1
                && $0.events.contains { $0.path == "/SyncPlay/Ready" && $0.authorized && $0.occurrence == stockQueue.ids[2] }
        }
        let read = try XCTUnwrap(started.itemReads.last)
        XCTAssertEqual(read.item, target.id)
        XCTAssertEqual(read.status, 200)
        XCTAssertTrue(read.authorized)
        let oldStop = try XCTUnwrap(started.stops(for: localSession).first)
        XCTAssertTrue(oldStop.authorized && oldStop.status == 204)
        XCTAssertEqual(oldStop.item, current.id)
        XCTAssertLessThan(abs((oldStop.ticks ?? 0) - position), 2_500_000)
        let synchronized = try XCTUnwrap(started.starts(for: target.id).first)
        XCTAssertTrue(synchronized.authorized)
        XCTAssertNotEqual(synchronized.session, localSession)
        XCTAssertLessThan(abs((synchronized.ticks ?? 0) - stockQueue.position), 5_000_000)
        let oldStopIndex = try XCTUnwrap(started.events.firstIndex { $0.path == oldStop.path && $0.session == localSession })
        let newStartIndex = try XCTUnwrap(started.events.firstIndex { $0.path == synchronized.path && $0.session == synchronized.session })
        XCTAssertLessThan(oldStopIndex, newStartIndex)
        XCTAssertTrue(selectedGroup.waitForNonExistence(timeout: 8), app.debugDescription)

        let groupQueue = app.buttons["syncPlay.transport.queue"]
        XCTAssertTrue(groupQueue.waitForExistence(timeout: 8), app.debugDescription)
        let synchronizedTitle = app.staticTexts.matching(NSPredicate(format: "label == %@", target.title))
        XCTAssertTrue(synchronizedTitle.allElementsBoundByIndex.contains(where: \.isEnabled), app.debugDescription)
        let groupControls = [
            app.buttons["Back 15 Seconds"].firstMatch, app.buttons["Previous Item"].firstMatch,
            app.buttons["syncPlay.transport.toggle"], app.buttons["Next Item"].firstMatch, groupQueue,
            app.buttons["syncPlay.player.group"], app.buttons["Forward 15 Seconds"].firstMatch,
        ]
        for direction in [XCUIRemote.Button.down, .down, .up, .down] where !groupControls.contains(where: focused) {
            remote.press(direction)
        }
        for _ in 0..<7 where !focused(groupQueue) {
            guard let selected = groupControls.first(where: focused) else { break }
            remote.press(selected.frame.midX < groupQueue.frame.midX ? .right : .left)
        }
        select(groupQueue, moving: [])
        XCTAssertTrue(app.navigationBars["Group Queue"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(app.buttons["syncPlay.queue.item." + stockQueue.ids[0]].value as? String, "1")
        let selectedOccurrence = app.buttons["syncPlay.queue.item." + stockQueue.ids[2]]
        moveFocus(to: selectedOccurrence, directions: [])
        XCTAssertEqual(selectedOccurrence.value as? String, "Now Playing")

        let final = try await state("finish")
        XCTAssertEqual(final.membership.map(\.path), ["/SyncPlay/Join", "/SyncPlay/Join", "/SyncPlay/Leave", "/SyncPlay/Join"])
        XCTAssertEqual(final.membership.map(\.status), [403, 204, 204, 204])
        XCTAssertTrue(final.membership.allSatisfy { $0.authorized && $0.group == initial.target })
        XCTAssertEqual(Set(final.stock[initial.target]?.participants ?? []), Set([initial.host, initial.viewer]))
        XCTAssertEqual(final.stock[initial.target]?.state, "Paused")
        expectUnmodifiedHost(final)
    }
}

@MainActor
final class TVSyncPlayMusicTransportUITests: XCTestCase {
    func testAppleTVBarePlayPauseUsesTheExactMusicGroupTransport() async throws {
        struct Receipt: Decodable {
            struct Group: Decodable, Equatable {
                let participants: [String]
                let state: String
            }

            struct Queue: Decodable, Equatable {
                let group: String
                let ids: [String]
                let items: [String]
                let index: Int
                let position: Int64
            }

            struct Command: Decodable {
                let group: String
                let kind: String
                let occurrence: String?
                let position: Int64
            }

            struct Event: Decodable {
                let path: String
                let status: Int
                let authorized: Bool
                let phase: String
                let item: String?
                let session: String?
                let ticks: Int64?
                let paused: Bool?
                let occurrence: String?
            }

            let target: String
            let other: String
            let host: String
            let guest: String
            let title: String
            let original: Queue
            let ownerQueue: Queue
            let stock: [String: Group]
            let events: [Event]
            let heldCommand: Command?
            let otherWrites: [String]

            var starts: [Event] { events.filter { $0.path == "/Sessions/Playing" } }
            var stops: [Event] { events.filter { $0.path == "/Sessions/Playing/Stopped" } }
            var presses: [Event] { events.filter { ["/SyncPlay/Unpause", "/SyncPlay/Pause"].contains($0.path) } }
        }

        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_SYNCPLAY_MUSIC_TRANSPORT_URL"],
              let url = URL(string: address), url.host() == "127.0.0.1",
              let userID = environment["MOONFIN_SYNCPLAY_MUSIC_TRANSPORT_USER"],
              let key = environment["MOONFIN_SYNCPLAY_MUSIC_TRANSPORT_KEY"] else {
            throw XCTSkip("Run with the signed Apple TV stock music guest and matching companion.")
        }
        continueAfterFailure = false

        func state(_ action: String = "state") async throws -> Receipt {
            var request = URLRequest(url: url.appending(path: "fixture/" + action))
            request.httpMethod = action == "state" ? "GET" : "POST"
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }

        func observed(_ description: String, _ predicate: (Receipt) -> Bool) async throws -> Receipt {
            let deadline = ContinuousClock.now + .seconds(18)
            var snapshot = try await state()
            while !predicate(snapshot), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(150))
                snapshot = try await state()
            }
            XCTAssertTrue(predicate(snapshot), description)
            return snapshot
        }

        let initial = try await state()
        let queue = initial.original
        XCTAssertEqual(queue.index, 2)
        XCTAssertEqual(queue.ids.count, 4)
        XCTAssertEqual(queue.items[0], queue.items[2])
        XCTAssertNotEqual(queue.ids[0], queue.ids[2])
        let occurrence = queue.ids[2]
        let item = queue.items[2]
        let members = Set([initial.host, initial.guest])

        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "useThisProfile",
                               "-preferredStartupAccount", "jellyfin|\(address)|\(userID)",
                               "-alwaysAuthenticateSavedProfiles", "NO"]
        app.launch()
        defer { app.terminate() }

        func focused(_ control: XCUIElement) -> Bool {
            guard control.exists else { return false }
            return control.hasFocus || control.descendants(matching: .any).allElementsBoundByIndex.contains(where: \.hasFocus)
                || app.cells.containing(control.elementType, identifier: control.identifier)
                    .allElementsBoundByIndex.contains(where: \.hasFocus)
        }

        func moveFocus(to control: XCUIElement, directions: [XCUIRemote.Button],
                       file: StaticString = #filePath, line: UInt = #line) {
            for direction in directions where !focused(control) { remote.press(direction) }
            let match = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in focused(control) }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [match], timeout: 8), .completed, app.debugDescription, file: file, line: line)
        }

        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 15), app.debugDescription)
        let homeGroup = app.navigationBars["Home"].buttons["Watch Together"].firstMatch
        moveFocus(to: homeGroup, directions: [.down, .up, .right, .right, .down, .up, .right, .right])
        remote.press(.select)
        XCTAssertTrue(app.navigationBars["SyncPlay"].waitForExistence(timeout: 8), app.debugDescription)
        let join = app.buttons["syncPlay.join." + initial.target]
        XCTAssertTrue(join.waitForExistence(timeout: 8), app.debugDescription)
        moveFocus(to: join, directions: [.down, .down, .down, .up])
        remote.press(.select)

        let ready = try await observed("The exact ordinary guest is ready and still paused at the duplicate occurrence.") {
            Set($0.stock[initial.target]?.participants ?? []) == members && $0.stock[initial.target]?.state == "Paused"
                && $0.starts.count == 1 && $0.starts.first?.item == item
                && $0.events.contains {
                    $0.path == "/SyncPlay/Ready" && $0.occurrence == occurrence && $0.authorized && $0.status == 204
                }
        }
        let start = try XCTUnwrap(ready.starts.first)
        let session = try XCTUnwrap(start.session)
        XCTAssertTrue(start.authorized && start.status == 204 && start.paused == true)
        XCTAssertEqual(start.ticks, queue.position)
        let queueButton = app.buttons["syncPlay.transport.queue"]
        let playGroup = app.buttons["syncPlay.transport.toggle"]
        let transport = [
            app.buttons["Back 15 Seconds"].firstMatch, app.buttons["Previous Item"].firstMatch,
            playGroup, app.buttons["Next Item"].firstMatch, queueButton,
            app.buttons["syncPlay.player.group"], app.buttons["Forward 15 Seconds"].firstMatch,
        ]
        func focusQueue() {
            XCTAssertTrue(queueButton.waitForExistence(timeout: 8), app.debugDescription)
            for direction in [XCUIRemote.Button.down, .down, .up, .down] where !transport.contains(where: focused) {
                remote.press(direction)
            }
            for _ in 0..<7 where !focused(queueButton) {
                guard let selected = transport.first(where: focused) else { break }
                remote.press(selected.frame.midX < queueButton.frame.midX ? .right : .left)
            }
            moveFocus(to: queueButton, directions: [])
        }
        focusQueue()

        func progress(_ event: Receipt.Event, paused: Bool) -> Bool {
            event.path == "/Sessions/Playing/Progress" && event.authorized && event.status == 204
                && event.item == item && event.session == session && event.paused == paused
        }

        func expectSameQueueAndSession(_ receipt: Receipt) {
            XCTAssertEqual(receipt.starts.count, 1)
            XCTAssertEqual(receipt.starts.first?.session, session)
            XCTAssertTrue(receipt.stops.isEmpty)
            XCTAssertEqual(receipt.ownerQueue, queue)
            XCTAssertEqual(receipt.stock[initial.other], initial.stock[initial.other])
            XCTAssertEqual(Set(receipt.stock[initial.target]?.participants ?? []), members)
            XCTAssertTrue(receipt.otherWrites.isEmpty)
        }

        _ = try await state("deny-play")
        remote.press(.playPause)
        let refused = try await observed("One bare press yields exactly one authorized refused group Unpause.") {
            $0.presses.count == 1
        }
        XCTAssertEqual(refused.presses.map(\.path), ["/SyncPlay/Unpause"])
        XCTAssertEqual(refused.presses.map(\.status), [403])
        XCTAssertTrue(refused.presses.allSatisfy(\.authorized))
        XCTAssertEqual(refused.stock[initial.target]?.state, "Paused")
        XCTAssertFalse(refused.events.dropFirst(ready.events.count).contains { progress($0, paused: false) })
        expectSameQueueAndSession(refused)
        let alert = app.alerts["SyncPlay"]
        XCTAssertTrue(alert.waitForExistence(timeout: 8), app.debugDescription)
        let buttons = alert.buttons.matching(identifier: "OK")
        XCTAssertTrue(buttons.allElementsBoundByIndex.contains { button in
            button.hasFocus || button.descendants(matching: .any).allElementsBoundByIndex.contains(where: \.hasFocus)
        }, app.debugDescription)
        remote.press(.select)
        XCTAssertTrue(alert.waitForNonExistence(timeout: 8), app.debugDescription)
        focusQueue()

        _ = try await state("hold-play")
        remote.press(.playPause)
        let held = try await observed("One bare press reaches stock Unpause while its actual response frame is held.") {
            $0.presses.count == 2 && $0.heldCommand != nil && $0.stock[initial.target]?.state == "Playing"
        }
        let acknowledgment = try XCTUnwrap(held.heldCommand)
        XCTAssertEqual(acknowledgment.group, initial.target)
        XCTAssertEqual(acknowledgment.kind, "Unpause")
        if let selected = acknowledgment.occurrence {
            XCTAssertEqual(selected, occurrence)
        }
        XCTAssertLessThan(abs(acknowledgment.position - queue.position), 2_500_000)
        XCTAssertEqual(held.presses.map(\.status), [403, 204])
        XCTAssertFalse(held.events.dropFirst(ready.events.count).contains { progress($0, paused: false) })
        moveFocus(to: queueButton, directions: [])
        remote.press(.playPause)
        let stillHeld = try await state()
        XCTAssertEqual(stillHeld.presses.count, 2)
        XCTAssertFalse(stillHeld.events.dropFirst(ready.events.count).contains { progress($0, paused: false) })
        expectSameQueueAndSession(stillHeld)

        _ = try await state("release")
        let resumed = try await observed("Only the real released stock command advances the existing guest stream.") {
            $0.events.dropFirst(stillHeld.events.count).contains { progress($0, paused: false) && ($0.ticks ?? 0) >= queue.position }
        }
        XCTAssertEqual(resumed.stock[initial.target]?.state, "Playing")
        expectSameQueueAndSession(resumed)

        _ = try await state("pause")
        remote.press(.playPause)
        let paused = try await observed("One subsequent press pauses the actual group and the same local session.") {
            $0.presses.count == 3 && $0.stock[initial.target]?.state == "Paused"
                && $0.events.dropFirst(resumed.events.count).contains { progress($0, paused: true) }
        }
        let pause = try XCTUnwrap(paused.events.dropFirst(resumed.events.count).last { progress($0, paused: true) })
        XCTAssertGreaterThanOrEqual(pause.ticks ?? 0, queue.position)
        XCTAssertEqual(paused.presses.map(\.path), ["/SyncPlay/Unpause", "/SyncPlay/Unpause", "/SyncPlay/Pause"])
        XCTAssertEqual(paused.presses.map(\.status), [403, 204, 204])
        XCTAssertTrue(paused.presses.allSatisfy(\.authorized))
        expectSameQueueAndSession(paused)
        moveFocus(to: playGroup, directions: [.left, .left])
        XCTAssertEqual(playGroup.label, "Play Group")
        moveFocus(to: queueButton, directions: [.right, .right])

        let final = try await state("finish")
        XCTAssertEqual(final.presses.count, 3)
        XCTAssertEqual(final.events.filter { $0.path == "/SyncPlay/Join" }.map(\.status), [204])
        expectSameQueueAndSession(final)
    }
}

#endif
