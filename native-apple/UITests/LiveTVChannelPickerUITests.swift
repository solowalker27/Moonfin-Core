import CoreGraphics
import Foundation
import XCTest
#if os(tvOS)
import Vision
#endif

@MainActor
private func livePreviewSample(_ screenshot: XCUIScreenshot) throws -> (rgb: [UInt8], colored: Int) {
    let image = try XCTUnwrap(screenshot.image.cgImage)
    let clip = CGRect(x: CGFloat(image.width) * 0.18, y: CGFloat(image.height) * 0.18,
                      width: CGFloat(image.width) * 0.64, height: CGFloat(image.height) * 0.64).integral
    let picture = try XCTUnwrap(image.cropping(to: clip))
    let width = 24
    let height = 14
    var bytes = [UInt8](repeating: 0, count: width * height * 4)
    try bytes.withUnsafeMutableBytes { storage in
        let context = try XCTUnwrap(CGContext(data: storage.baseAddress, width: width, height: height,
                                              bitsPerComponent: 8, bytesPerRow: width * 4,
                                              space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(picture, in: CGRect(x: 0, y: 0, width: width, height: height))
    }
    let samples = stride(from: 0, to: bytes.count, by: 4).map { Array(bytes[$0..<$0 + 3]) }
    let colored = samples.filter { ($0.max() ?? 0) - ($0.min() ?? 0) > 24 }.count
    return (samples.flatMap { $0 }, colored)
}

private struct MovieGuideReceipt: Decodable {
    struct Read: Decodable, Equatable {
        let method: String
        let channels: [String]
        let moviesOnly: Bool
        let filter: String?
        let start: String
        let end: String
    }

    let guideReads: [Read]
    let tuneAttempts: [String]
    let invalidRequests: Int
    let heldMovieFragment: String?
}

#if os(iOS)
final class LiveTVChannelPickerUITests: XCTestCase {
    private enum PhoneLiveScenario: String {
        case transient, retry
        case portraitControls = "portrait-controls"
        case retryAfterRetune = "retry-after-retune"
    }

    @MainActor
    func testStockJellyfinIPhoneLiveKeepsRewindAfterOnePlaylistFailure() async throws {
        try await verifyStockPhoneLive(.transient)
    }

    @MainActor
    func testStockJellyfinIPhoneLiveRetriesOnlyTheNamedChannel() async throws {
        try await verifyStockPhoneLive(.retry)
    }

    @MainActor
    func testStockJellyfinIPhoneLiveRetriesOnlyTheRetunedNamedChannel() async throws {
        try await verifyStockPhoneLive(.retryAfterRetune)
    }

    @MainActor
    func testStockJellyfinIPhoneAutomaticallyRetunesOnlyAfterExactTunerRetirement() async throws {
        let fixture = ProcessInfo.processInfo.environment
        guard fixture["MOONFIN_STOCK_LIVE_RECOVERY"] == "auto-retune",
              let address = fixture["MOONFIN_STOCK_LIVE_REWIND_URL"], let url = URL(string: address),
              url.host() == "127.0.0.1", let item = fixture["MOONFIN_STOCK_LIVE_REWIND_ITEM"],
              let title = fixture["MOONFIN_STOCK_LIVE_FAILURE_NAME"],
              let password = fixture["MOONFIN_STOCK_LIVE_INFO_PASSWORD"],
              let key = fixture["MOONFIN_STOCK_LIVE_REWIND_KEY"], !key.isEmpty else {
            throw XCTSkip("Run with the disposable stock Jellyfin iPhone automatic retune fixture.")
        }
        struct Event: Decodable {
            let phase: String
            let status: Int
            let item: String?
            let session: String?
            let source: String?
            let tuner: String?
            let ticks: Int64?
            let paused: Bool?
            let authorized: Bool?
        }
        struct Receipt: Decodable {
            let events: [Event]
            let recovery: [Event]
            let recordingWrites: Int
        }
        let app = launchHome(provider: "Jellyfin", address: address, username: "dvr-viewer", password: password)
        defer { app.terminate() }
        continueAfterFailure = false

        func request(_ route: String, method: String) async throws -> Data {
            var request = URLRequest(url: url.appending(path: "fixture/" + route))
            request.httpMethod = method
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, method == "GET" ? 200 : 204)
            return data
        }
        func command(_ action: String) async throws { _ = try await request(action, method: "POST") }
        func state() async throws -> Receipt {
            try JSONDecoder().decode(Receipt.self, from: await request("state", method: "GET"))
        }
        func waitFor(_ reason: String, until condition: (Receipt) -> Bool) async throws -> Receipt {
            let deadline = ContinuousClock.now + .seconds(45)
            var receipt = try await state()
            while !condition(receipt), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(150))
                receipt = try await state()
            }
            XCTAssertTrue(condition(receipt), reason)
            return receipt
        }
        func exact(_ event: Event, _ tune: Event, requireTuner: Bool = true) -> Bool {
            event.item == tune.item && event.session == tune.session && event.source == tune.source
                && (!requireTuner || event.tuner == tune.tuner)
        }
        func verifySameOriginal(_ receipt: Receipt, through trace: Event, using tune: Event, requests: Int) {
            XCTAssertTrue(exact(trace, tune))
            XCTAssertEqual(receipt.recovery.filter { $0.phase == "negotiateRequest" }.count, requests)
            XCTAssertEqual(receipt.events.filter { $0.phase == "start" }.count, requests)
        }

        let libraries = app.navigationBars["Libraries"]
        let tab = app.tabBars.buttons["Libraries"].firstMatch
        let window = app.windows.firstMatch
        XCTAssertTrue(tab.waitForExistence(timeout: 8), app.debugDescription)
        for _ in 0..<4 where !libraries.exists {
            let frame = tab.frame
            window.coordinate(withNormalizedOffset: .zero).withOffset(
                CGVector(dx: frame.midX - window.frame.minX, dy: frame.midY - window.frame.minY)
            ).tap()
            if libraries.waitForExistence(timeout: 2) { break }
        }
        XCTAssertTrue(libraries.exists, app.debugDescription)
        tap(libraries.buttons["Live TV"])
        let channelLabel = try XCTUnwrap(fixture["MOONFIN_STOCK_LIVE_INFO_CHANNEL"])
        let number = try XCTUnwrap(channelLabel.split(separator: " ").first)
        tap(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@ AND label CONTAINS %@",
                                             String(number), title)).firstMatch)

        func play(sessions: Int) async throws -> Event {
            tap(app.buttons["Watch Live"])
            let opened = try await waitFor("The exact new viewer tune must actually advance in stock Jellyfin.") { receipt in
                let starts = receipt.events.filter { $0.phase == "start" }
                guard starts.count == sessions, let start = starts.last, start.item == item,
                      start.status == 204, start.authorized == true else { return false }
                return receipt.events.contains { $0.phase == "progress" && exact($0, start)
                    && $0.paused == false && ($0.ticks ?? 0) >= 10_000_000 }
            }
            return try XCTUnwrap(opened.events.last { $0.phase == "start" })
        }
        func trace(_ phase: String, status: Int? = nil, tune: Event) async throws -> (Receipt, Event) {
            let match = { (event: Event) in event.phase == phase && exact(event, tune)
                && (status == nil || event.status == status) }
            let receipt = try await waitFor("The exact tuner must reach \(phase).") { $0.recovery.contains(where: match) }
            return (receipt, try XCTUnwrap(receipt.recovery.first(where: match)))
        }
        func closePlayer() {
            tap(app.revealPlayerCloseControl())
            XCTAssertTrue(app.navigationBars[title].waitForExistence(timeout: 8), app.debugDescription)
        }

        let original = try await play(sessions: 1)
        try await command("arm-accepted")
        try await command("interrupt-live")
        _ = try await trace("mediaFailure", status: 410, tune: original)
        let (heldStop, stop) = try await trace("stopPending", tune: original)
        verifySameOriginal(heldStop, through: stop, using: original, requests: 1)
        XCTAssertFalse(heldStop.recovery.contains { $0.phase == "closePending" })
        try await command("release-stop")
        let (heldClose, close) = try await trace("closePending", tune: original)
        verifySameOriginal(heldClose, through: close, using: original, requests: 1)
        XCTAssertTrue(heldClose.recovery.contains { $0.phase == "terminalStop" && $0.status == 204 && exact($0, original) })
        try await command("release-close")
        let recovering = try await waitFor("The successor must continue real decoded stock playback without viewer Retry.") { receipt in
            guard let new = receipt.events.last(where: { $0.phase == "start" && $0.session != original.session }) else { return false }
            return receipt.events.contains { $0.phase == "progress" && exact($0, new)
                && $0.paused == false && ($0.ticks ?? 0) >= 10_000_000 }
        }
        let adopted = try XCTUnwrap(recovering.events.last { $0.phase == "start" })
        XCTAssertEqual(adopted.item, item)
        XCTAssertEqual(adopted.source, original.source)
        XCTAssertNotEqual(adopted.session, original.session)
        XCTAssertEqual(recovering.events.filter { $0.phase == "start" }.count, 2)
        let acceptedClose = try XCTUnwrap(recovering.recovery.firstIndex { $0.phase == "terminalClose" && $0.status == 204 })
        let nextPlan = try XCTUnwrap(recovering.recovery.lastIndex { $0.phase == "negotiateRequest" })
        XCTAssertLessThan(acceptedClose, nextPlan)
        tapVisibleLivePlaybackButton("playback.liveGuide", in: app)
        let preview = app.buttons["playback.guide.preview"].firstMatch
        XCTAssertTrue(preview.waitForExistence(timeout: 10))
        let selectedChannel = app.scrollViews["liveGuide.schedule"].buttons["liveGuide.channel." + item].firstMatch
        XCTAssertTrue(selectedChannel.waitForExistence(timeout: 8) && selectedChannel.isSelected)
        let first = try livePreviewSample(preview.screenshot())
        try await Task.sleep(for: .milliseconds(600))
        let second = try livePreviewSample(preview.screenshot())
        XCTAssertGreaterThan(first.colored, 10)
        XCTAssertGreaterThan(second.colored, 10)
        XCTAssertTrue(zip(first.rgb, second.rgb).contains { abs(Int($0.0) - Int($0.1)) > 25 })
        tap(app.buttons["playback.guide.close"])
        try await command("finish-retune")
        closePlayer()
        _ = try await waitFor("Closing the adopted stock session must release its logical tuner.") {
            $0.events.filter { $0.phase == "close" && $0.status == 204 }.count == 2
        }

        let refused = try await play(sessions: 3)
        try await command("arm-refused")
        try await command("interrupt-live")
        _ = try await trace("mediaFailure", status: 410, tune: refused)
        let (denied, deniedStop) = try await trace("terminalStop", status: 503, tune: refused)
        verifySameOriginal(denied, through: deniedStop, using: refused, requests: 3)
        let alert = app.alerts["Playback Unavailable"].firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 9), app.debugDescription)
        let refusedFinal = try await state()
        XCTAssertEqual(refusedFinal.recovery.filter { $0.phase == "negotiateRequest" }.count, 3)
        XCTAssertFalse(refusedFinal.recovery.contains { $0.phase == "closePending" && exact($0, refused) })
        try await command("finish-retune")
        tap(alert.buttons["Close Player"])
        XCTAssertTrue(app.navigationBars[title].waitForExistence(timeout: 8), app.debugDescription)
        _ = try await waitFor("A deliberate close still releases the refused original tuner.") {
            $0.events.filter { $0.phase == "close" && $0.status == 204 }.count == 3
        }

        let cancelled = try await play(sessions: 4)
        try await command("arm-cancelled")
        try await command("interrupt-live")
        _ = try await trace("mediaFailure", status: 410, tune: cancelled)
        _ = try await trace("stopPending", tune: cancelled)
        try await command("release-stop")
        let (cancelling, awaitingClose) = try await trace("closePending", tune: cancelled)
        verifySameOriginal(cancelling, through: awaitingClose, using: cancelled, requests: 4)
        closePlayer()
        try await command("release-close")
        _ = try await trace("terminalClose", status: 204, tune: cancelled)
        try await Task.sleep(for: .seconds(2))
        let final = try await state()
        let starts = final.events.filter { $0.phase == "start" }
        let stops = final.events.filter { $0.phase == "stop" && $0.status == 204 }
        let closes = final.events.filter { $0.phase == "close" }
        XCTAssertEqual(starts.map(\.session), [original, adopted, refused, cancelled].map(\.session))
        XCTAssertEqual(stops.map(\.session), starts.map(\.session))
        for (stop, start) in zip(stops, starts) {
            XCTAssertTrue(exact(stop, start, requireTuner: false) && stop.tuner == nil && stop.authorized == true)
        }
        XCTAssertEqual(closes.map(\.tuner), starts.map(\.tuner))
        XCTAssertTrue(closes.allSatisfy { $0.status == 204 && $0.authorized == true })
        XCTAssertEqual(final.recovery.filter { $0.phase == "negotiateRequest" }.count, 4)
        XCTAssertEqual(final.recordingWrites, 0)
    }

    @MainActor
    func testStockJellyfinIPhoneLivePortraitControlsStayReachable() async throws {
        try await verifyStockPhoneLive(.portraitControls)
    }

    // playback_manager_live_completion_test.dart covers bounded reconnect and a failed channel held behind Retry.
    @MainActor
    private func verifyStockPhoneLive(_ scenario: PhoneLiveScenario) async throws {
        let fixture = ProcessInfo.processInfo.environment
        let portraitControls = scenario == .portraitControls
        let selectedScenario = portraitControls ? fixture["MOONFIN_STOCK_LIVE_PORTRAIT"] == "1"
            : fixture["MOONFIN_STOCK_LIVE_RECOVERY"] == scenario.rawValue
        guard selectedScenario,
              let address = fixture["MOONFIN_STOCK_LIVE_REWIND_URL"], let url = URL(string: address), url.host == "127.0.0.1",
              let firstItem = fixture["MOONFIN_STOCK_LIVE_REWIND_ITEM"],
              let firstLabel = fixture["MOONFIN_STOCK_LIVE_INFO_CHANNEL"],
              let failedItem = portraitControls ? firstItem : fixture["MOONFIN_STOCK_LIVE_FAILURE_ITEM"],
              let failedName = portraitControls ? firstLabel : fixture["MOONFIN_STOCK_LIVE_FAILURE_NAME"],
              let password = fixture["MOONFIN_STOCK_LIVE_INFO_PASSWORD"],
              let key = fixture["MOONFIN_STOCK_LIVE_REWIND_KEY"], !key.isEmpty else {
            throw XCTSkip("Run the matching disposable stock Jellyfin iPhone Live TV fixture.")
        }
        continueAfterFailure = false

        struct Report: Decodable {
            let phase: String
            let status: Int
            let item: String?
            let session: String?
            let source: String?
            let tuner: String?
            let ticks: Int64?
            let paused: Bool?
            let canSeek: Bool?
            let authorized: Bool
        }
        struct Trace: Decodable {
            let phase: String
            let status: Int
            let item: String
            let session: String?
            let source: String?
            let tuner: String?
            let seconds: Double
        }
        struct Receipt: Decodable {
            let windowSeconds: Double
            let sawShortWindow: Bool
            let events: [Report]
            let recovery: [Trace]
            let recordingWrites: Int
        }
        struct Tune: Equatable {
            let item: String
            let session: String
            let source: String
            let tuner: String

            init(_ report: Report) throws {
                XCTAssertEqual(report.status, 204)
                XCTAssertTrue(report.authorized)
                item = try XCTUnwrap(report.item)
                session = try XCTUnwrap(report.session)
                source = try XCTUnwrap(report.source)
                tuner = try XCTUnwrap(report.tuner)
            }

            func matches(_ report: Report) -> Bool {
                report.item == item && report.session == session && report.source == source && report.tuner == tuner
            }

            func matchesStop(_ report: Report) -> Bool {
                // Jellyfin releases the tuner on a Stop that carries its ID. Moonfin sends a separate Close instead.
                report.phase == "stop" && report.item == item && report.session == session && report.source == source
                    && report.tuner == nil && report.status == 204 && report.authorized
            }

            func matches(_ trace: Trace) -> Bool {
                trace.item == item && trace.session == session && trace.source == source && trace.tuner == tuner
            }
        }

        func request(_ route: String, method: String = "GET") -> URLRequest {
            var request = URLRequest(url: url.appending(path: "fixture/" + route))
            request.httpMethod = method
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            return request
        }

        func control(_ action: String) async throws {
            let (_, response) = try await URLSession.shared.data(for: request(action, method: "POST"))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 204, "The exact authorized stock stream must accept \(action).")
        }

        func receipt() async throws -> Receipt {
            let (data, response) = try await URLSession.shared.data(for: request("state"))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }

        func until(_ message: String, timeout: Duration = .seconds(20),
                   _ predicate: (Receipt) -> Bool) async throws -> Receipt {
            let deadline = ContinuousClock.now + timeout
            var value = try await receipt()
            while !predicate(value), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(200))
                value = try await receipt()
            }
            XCTAssertTrue(predicate(value), message)
            return value
        }

        if portraitControls { XCUIDevice.shared.orientation = .portrait }
        let app = launchHome(provider: "Jellyfin", address: address, extraArguments: ["-playback.skipBackSeconds", "30"],
                             username: "dvr-viewer", password: password)
        defer { app.terminate() }
        let libraries = app.navigationBars["Libraries"]
        let tab = app.tabBars.buttons["Libraries"].firstMatch
        let window = app.windows.firstMatch
        XCTAssertTrue(tab.waitForExistence(timeout: 8), app.debugDescription)
        for _ in 0..<4 where !libraries.exists {
            let frame = tab.frame
            window.coordinate(withNormalizedOffset: .zero).withOffset(
                CGVector(dx: frame.midX - window.frame.minX, dy: frame.midY - window.frame.minY)
            ).tap()
            if libraries.waitForExistence(timeout: 2) { break }
        }
        XCTAssertTrue(libraries.exists, app.debugDescription)
        tap(libraries.buttons["Live TV"])
        let firstName = "DVR Channel"
        let firstNumber = try XCTUnwrap(firstLabel.split(separator: " ").first)
        tap(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@ AND label CONTAINS %@",
                                             String(firstNumber), firstName)).firstMatch)
        tap(app.buttons["Watch Live"])

        let opened = try await until("Stock must open the initial channel and its genuine short HLS window.") {
            $0.sawShortWindow && $0.events.contains { $0.phase == "start" && $0.item == firstItem }
        }
        let initial = try Tune(XCTUnwrap(opened.events.first { $0.phase == "start" }))
        XCTAssertEqual(initial.item, firstItem)
        XCTAssertLessThan(opened.windowSeconds, 60)

        func assertStops(_ stops: [Report], for tunes: [Tune]) {
            XCTAssertEqual(stops.count, tunes.count)
            for (stop, tune) in zip(stops, tunes) {
                XCTAssertTrue(tune.matchesStop(stop))
            }
        }

        func finish(_ tunes: [Tune]) async throws {
            if portraitControls {
                let close = app.buttons["playback-close"]
                if !close.isHittable {
                    app.coordinate(withNormalizedOffset: CGVector(dx: 0.53, dy: 0.41)).tap()
                }
                XCTAssertTrue(close.wait(for: \.isHittable, toEqual: true, timeout: 4), app.debugDescription)
                close.tap()
            } else {
                tap(app.revealPlayerCloseControl())
            }
            XCTAssertTrue(app.navigationBars[firstName].waitForExistence(timeout: 8), app.debugDescription)
            let ended = try await until("Closing must release every exact logical tuner once.") {
                $0.events.filter { $0.phase == "close" }.count >= tunes.count
            }
            let starts = ended.events.filter { $0.phase == "start" }
            let stops = ended.events.filter { $0.phase == "stop" }
            let closes = ended.events.filter { $0.phase == "close" }
            XCTAssertEqual(try starts.map(Tune.init), tunes)
            assertStops(stops, for: tunes)
            XCTAssertEqual(closes.map(\.tuner), tunes.map(\.tuner))
            // Jellyfin may reuse the same LiveStreamId on later opens of one channel.
            let lifecycle = ended.events.filter { ["start", "stop", "close"].contains($0.phase) }
            XCTAssertEqual(lifecycle.map(\.phase), tunes.flatMap { _ in ["start", "stop", "close"] })
            XCTAssertTrue(ended.events.allSatisfy { $0.authorized && (200..<300).contains($0.status) })
            XCTAssertEqual(ended.recordingWrites, 0)
        }

        func verifyGuide(_ current: Tune, previous: [Tune]) async throws {
            tapVisibleLivePlaybackButton("playback.liveGuide", in: app)
            let preview = app.buttons["playback.guide.preview"].firstMatch
            let live = app.buttons.matching(NSPredicate(format: "identifier == %@ AND value == %@",
                                                        "playback.guide.preview", "Live video")).firstMatch
            XCTAssertTrue(live.waitForExistence(timeout: 10), app.debugDescription)
            let row = app.scrollViews["liveGuide.schedule"].buttons["liveGuide.channel." + current.item].firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 8) && row.isSelected, app.debugDescription)
            let firstFrame = try livePreviewSample(preview.screenshot())
            XCTAssertGreaterThan(firstFrame.colored, 10)
            try await Task.sleep(for: .milliseconds(600))
            let nextFrame = try livePreviewSample(preview.screenshot())
            XCTAssertGreaterThan(nextFrame.colored, 10)
            XCTAssertTrue(zip(firstFrame.rgb, nextFrame.rgb).contains { abs(Int($0.0) - Int($0.1)) > 25 },
                          "Guide must display moving pixels from the still-playing current tuner.")
            tap(app.buttons["playback.guide.close"])
            XCTAssertTrue(preview.waitForNonExistence(timeout: 8), app.debugDescription)
            let returned = try await receipt()
            XCTAssertEqual(try returned.events.filter { $0.phase == "start" }.map(Tune.init), previous + [current])
            assertStops(returned.events.filter { $0.phase == "stop" }, for: previous)
            XCTAssertEqual(returned.events.filter { $0.phase == "close" }.map(\.tuner), previous.map(\.tuner))
        }

        if scenario == .transient || portraitControls {
            if !portraitControls { XCTAssertEqual(failedItem, firstItem) }
            XCTAssertFalse(app.buttons["playback.liveTVTimeline"].exists, "The short stock live buffer must omit rewind.")
            _ = try await until("Stock must grow enough seekable live HLS for Timeline.", timeout: .seconds(105)) {
                $0.windowSeconds >= 62 && $0.events.contains { initial.matches($0) && $0.canSeek == true }
            }
            let pause = app.buttons["Pause"].firstMatch
            let play = app.buttons["Play"].firstMatch
            if portraitControls { try verifyStockPhonePortraitActions(in: app, nativePause: pause) }
            let beforePause = try await receipt().events.count
            PlaybackChromeUITests.tapNativeTransport(pause, until: play, in: app)
            let paused = try await until("Native Pause must hold the exact original channel.") {
                $0.events.dropFirst(beforePause).contains { initial.matches($0) && $0.phase == "progress" && $0.paused == true }
            }
            let liveTicks = try XCTUnwrap(paused.events.last { initial.matches($0) && $0.paused == true }?.ticks)
            let timeline = app.popovers.containing(.button, identifier: "playback.liveTVRewind").firstMatch
            let status = timeline.staticTexts["playback.liveTVStatus"].firstMatch
            func openTimeline() {
                let button = app.buttons["playback.liveTVTimeline"]
                let picture = app.coordinate(withNormalizedOffset: CGVector(dx: 0.53, dy: 0.41))
                for _ in 0..<4 {
                    if timeline.exists { return }
                    if button.exists && button.isHittable {
                        tapVisibleLivePlaybackButton("playback.liveTVTimeline", in: app)
                        if timeline.waitForExistence(timeout: 2) { return }
                    }
                    picture.tap()
                }
                XCTFail("Live TV Timeline did not open after revealing playback controls. " + app.debugDescription)
            }
            func dismissTimeline() {
                if portraitControls {
                    let bounds = app.frame
                    let belowPopover = (timeline.frame.maxY + bounds.maxY) / 2 - bounds.minY
                    app.coordinate(withNormalizedOffset: .zero)
                        .withOffset(CGVector(dx: bounds.width / 4, dy: belowPopover)).tap()
                } else {
                    app.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.42)).tap()
                }
                XCTAssertTrue(timeline.waitForNonExistence(timeout: 8), app.debugDescription)
            }
            func delay() throws -> Int {
                let behind = NSPredicate(format: "label ENDSWITH %@", " behind live")
                XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: behind, object: status)], timeout: 8),
                               .completed, timeline.debugDescription)
                let clock = try XCTUnwrap(status.label.split(whereSeparator: { !$0.isNumber && $0 != ":" })
                    .first { $0.contains(":") })
                return clock.split(separator: ":").compactMap { Int($0) }.reduce(0) { $0 * 60 + $1 }
            }

            func goLive() async throws {
                let beforeGoLive = try await receipt().events.count
                tap(timeline.buttons["playback.liveTVGoLive"])
                _ = try await until("Go Live must catch up on the exact original tuner.") {
                    $0.events.dropFirst(beforeGoLive).contains {
                        initial.matches($0) && $0.phase == "progress" && $0.paused == false && ($0.ticks ?? 0) >= liveTicks - 30_000_000
                    }
                }
                XCTAssertTrue(status.wait(for: \.label, toEqual: "Live", timeout: 8), timeline.debugDescription)
                dismissTimeline()
            }

            openTimeline()
            tap(app.buttons["playback.liveTVRewind"])
            let rewound = try await until("The native thirty-second rewind must hold the original paused tuner behind live.") {
                $0.events.dropFirst(paused.events.count).contains {
                    initial.matches($0) && $0.paused == true && ($0.ticks ?? .max) < liveTicks - 150_000_000
                }
            }
            let rewoundTicks = try XCTUnwrap(rewound.events.last { initial.matches($0) && $0.paused == true }?.ticks)
            let originalDelay = try delay()
            XCTAssertGreaterThan(originalDelay, 20)
            if portraitControls {
                XCTAssertEqual(Double(liveTicks - rewoundTicks) / 10_000_000, 30, accuracy: 0.5)
                try await goLive()
                try await verifyGuide(initial, previous: [])
                try await finish([initial])
                return
            }
            try await control("interrupt-live")
            dismissTimeline()
            PlaybackChromeUITests.tapNativeTransport(play, until: pause, in: app)
            let interrupted = try await until("The relay must interrupt one authorized playlist for the exact rewound tuner.", timeout: .seconds(28)) {
                $0.recovery.contains { $0.phase == "mediaFailure" }
            }
            let fault = try XCTUnwrap(interrupted.recovery.first { $0.phase == "mediaFailure" })
            XCTAssertEqual(fault.status, 503)
            XCTAssertTrue(initial.matches(fault))
            try await control("restore-live")
            let restored = try await until("The exact original playlist must be served again after the temporary failure.") {
                $0.recovery.contains { $0.phase == "mediaRestored" && initial.matches($0) }
            }
            let moving = try await until("Playback must advance again behind live on the same original HLS session.") {
                $0.events.dropFirst(restored.events.count).contains {
                    initial.matches($0) && $0.phase == "progress" && $0.paused == false && ($0.ticks ?? 0) > rewoundTicks + 10_000_000
                }
            }
            XCTAssertEqual(moving.recovery.filter { $0.phase == "negotiate" }.map(\.session), [initial.session])
            XCTAssertTrue(moving.events.allSatisfy { $0.phase != "stop" && $0.phase != "close" })
            XCTAssertFalse(app.alerts["Playback Unavailable"].exists)
            openTimeline()
            XCTAssertEqual(try delay(), originalDelay, accuracy: 12)
            let recoveryPicture = XCTAttachment(screenshot: app.screenshot())
            recoveryPicture.name = "iPhone behind live after one stock playlist retry"
            recoveryPicture.lifetime = .keepAlways
            add(recoveryPicture)
            try await goLive()
            try await verifyGuide(initial, previous: [])
            try await finish([initial])
            return
        }

        let retuned = scenario == .retryAfterRetune
        if retuned {
            XCTAssertNotEqual(failedItem, firstItem)
            tapVisibleLivePlaybackButton("playback.liveChannels", in: app)
            tapAvailableChannelPicker(app.buttons["playback.channel." + failedItem])
        } else {
            XCTAssertEqual(failedItem, firstItem)
        }
        let running = try await until("The real channel must move before a sustained failure is injected.", timeout: .seconds(35)) {
            $0.events.contains { $0.phase == "progress" && $0.item == failedItem && $0.paused == false && ($0.ticks ?? 0) > 20_000_000 }
        }
        let interrupted = try Tune(XCTUnwrap(running.events.last { $0.phase == "start" && $0.item == failedItem }))
        let prior = retuned ? [initial] : []
        if retuned {
            let begin = try XCTUnwrap(running.events.firstIndex { interrupted.matches($0) && $0.phase == "start" })
            let stop = try XCTUnwrap(running.events.firstIndex { initial.matchesStop($0) })
            let release = try XCTUnwrap(running.events.firstIndex { $0.phase == "close" && $0.tuner == initial.tuner })
            XCTAssertLessThan(stop, begin)
            XCTAssertLessThan(release, begin)
        }
        try await control("interrupt-live")
        _ = try await until("The sustained failure must interrupt the exact selected native HLS stream.", timeout: .seconds(35)) {
            $0.recovery.contains { $0.phase == "mediaFailure" && interrupted.matches($0) }
        }
        let alert = app.alerts["Playback Unavailable"].firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 95), "The bounded recovery must end with native Retry.")
        let failed = try await until("Exhausted recovery must close the failed live tuner.") {
            $0.events.contains { $0.phase == "close" && $0.tuner == interrupted.tuner }
        }
        let fault = try XCTUnwrap(failed.recovery.first { $0.phase == "mediaFailure" })
        XCTAssertTrue(interrupted.matches(fault))
        XCTAssertEqual(fault.status, 410)
        let refused = failed.recovery.filter { $0.phase == "refusedRecovery" }
        XCTAssertTrue((2...3).contains(refused.count))
        XCTAssertTrue(refused.allSatisfy { $0.item == failedItem && $0.status == 503 })
        for (previous, later) in zip(refused, refused.dropFirst()) {
            XCTAssertGreaterThanOrEqual(later.seconds - previous.seconds, 9.5)
        }
        XCTAssertEqual(try failed.events.filter { $0.phase == "start" }.map(Tune.init), prior + [interrupted])
        assertStops(failed.events.filter { $0.phase == "stop" }, for: prior + [interrupted])
        XCTAssertEqual(failed.events.filter { $0.phase == "close" }.map(\.tuner), (prior + [interrupted]).map(\.tuner))
        let retry = alert.buttons["Retry"].firstMatch
        XCTAssertTrue(retry.exists && retry.isHittable)
        XCTAssertTrue(alert.buttons["Close Player"].exists)
        XCTAssertTrue(alert.staticTexts["Failed to play \(failedName)"].exists,
                      "The iPhone failure must name the actual tuned channel. \(alert.debugDescription)")
        if retuned { XCTAssertFalse(alert.staticTexts["Failed to play \(firstName)"].exists) }
        let capture = XCTAttachment(screenshot: app.screenshot())
        capture.name = "Native iPhone Retry names the failed stock channel"
        capture.lifetime = .keepAlways
        add(capture)

        try await control("restore-live")
        try await Task.sleep(for: .milliseconds(800))
        let beforeRetry = try await receipt()
        XCTAssertTrue(alert.exists)
        XCTAssertEqual(beforeRetry.recovery.filter { $0.phase == "negotiate" }.map(\.session), [interrupted.session])
        XCTAssertEqual(try beforeRetry.events.filter { $0.phase == "start" }.map(Tune.init), prior + [interrupted])
        retry.tap()
        XCTAssertTrue(alert.waitForNonExistence(timeout: 8), app.debugDescription)
        let recovered = try await until("One deliberate Retry must play the exact same named channel.", timeout: .seconds(35)) {
            $0.events.dropFirst(beforeRetry.events.count).contains { $0.phase == "progress" && $0.item == failedItem
                && $0.session != interrupted.session && $0.paused == false && ($0.ticks ?? 0) > 10_000_000 }
        }
        let replacement = try Tune(XCTUnwrap(recovered.events.last { $0.phase == "start" && $0.item == failedItem
            && $0.session != interrupted.session }))
        XCTAssertEqual(recovered.recovery.filter { $0.phase == "negotiate" }.map(\.session), [interrupted.session, replacement.session])
        let restored = try XCTUnwrap(recovered.recovery.first { $0.phase == "mediaRestored" })
        XCTAssertTrue(replacement.matches(restored))
        try await verifyGuide(replacement, previous: prior + [interrupted])
        try await finish(prior + [interrupted, replacement])
    }

    @MainActor
    private func verifyStockPhonePortraitActions(in app: XCUIApplication, nativePause: XCUIElement) throws {
        let airPlay = "playback.airPlay"
        let identifiers = [
            "playback.liveTVTimeline", "playback.liveGuide", "playback.liveChannels", "playback.liveRecording",
            "playback.externalSubtitles", "playback.streamingQuality", "playback.information.open",
            airPlay, "playback-close",
        ]
        let expected = Set(identifiers)
        let controls = identifiers.map { id in
            id == airPlay ? app.descendants(matching: .any)[id].firstMatch : app.buttons[id]
        }
        let bounds = app.frame
        XCTAssertLessThan(bounds.width, bounds.height, "The playback window must stay in actual portrait.")
        let picture = app.coordinate(withNormalizedOffset: CGVector(dx: 0.53, dy: 0.42))
        let close = app.buttons["playback-close"]
        func capture(_ name: String, screenshot: XCUIScreenshot? = nil) {
            let attachment = XCTAttachment(screenshot: screenshot ?? app.screenshot())
            attachment.name = name
            attachment.lifetime = .keepAlways
            add(attachment)
        }

        func showsClose() -> Bool {
            close.exists && app.showsPlaybackControl(in: close.frame)
        }

        func waitForIdle(over sampleFrames: [CGRect]) {
            let hidden = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                // The live AVKit surface may retain hit reports for optically hidden accessory elements.
                guard !nativePause.exists, let pixels = app.screenshot().image.cgImage else { return false }
                return sampleFrames.allSatisfy { !app.showsPlaybackControl(in: $0, screenshot: pixels, appBounds: bounds) }
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [hidden], timeout: 10), .completed, app.debugDescription)
        }

        func revealFromIdle() {
            picture.tap()
            let visible = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                nativePause.exists && controls.allSatisfy(\.isHittable) && showsClose()
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [visible], timeout: 4), .completed,
                           "One picture tap must reveal native transport and the live actions. " + app.debugDescription)
        }

        if showsClose() {
            let presented = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in controls.allSatisfy(\.isHittable) },
                                                     object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [presented], timeout: 4), .completed, app.debugDescription)
        } else {
            revealFromIdle()
        }
        func measuredActions() throws -> [any XCUIElementSnapshot] {
            // Read the whole tree at once so the system bars cannot move between individual frame queries.
            var unvisited = [try app.snapshot()]
            var actions: [String: any XCUIElementSnapshot] = [:]
            while let node = unvisited.popLast() {
                let id = node.identifier
                if expected.contains(id), node.elementType == .button || (id == airPlay && node.elementType == .other) {
                    actions[id] = actions[id] ?? node
                }
                unvisited.append(contentsOf: node.children.reversed())
            }
            return identifiers.compactMap { actions[$0] }
        }

        func framesAreSeparate(_ frames: [CGRect]) -> Bool {
            !frames.enumerated().contains { index, frame in
                frames.dropFirst(index + 1).contains { frame.intersects($0) }
            }
        }

        var samples = try measuredActions()
        if samples.count != identifiers.count || !framesAreSeparate(samples.map(\.frame)) {
            let settled = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                guard let layout = try? measuredActions(), layout.count == identifiers.count,
                      framesAreSeparate(layout.map(\.frame)) else { return false }
                samples = layout
                return true
            }, object: nil)
            _ = XCTWaiter.wait(for: [settled], timeout: 3)
        }
        let screenshot = app.screenshot()
        capture("Stock Jellyfin live portrait before validating accessory bounds", screenshot: screenshot)
        XCTAssertEqual(samples.count, identifiers.count, app.debugDescription)
        let frames = samples.map(\.frame)
        print("Signed stock live portrait \(bounds) actions: \(samples.map { "\($0.identifier)=\($0.frame)" })")
        for (index, control) in samples.enumerated() {
            let frame = control.frame
            let id = control.identifier
            XCTAssertTrue(bounds.contains(frame), "\(id) extends outside the portrait viewport: \(frame).")
            XCTAssertGreaterThanOrEqual(frame.width, 44, id)
            XCTAssertGreaterThanOrEqual(frame.height, 44, id)
            XCTAssertTrue(control.isEnabled, id)
            XCTAssertFalse(control.label.isEmpty && id != airPlay, id)
            for later in frames.dropFirst(index + 1) {
                XCTAssertFalse(frame.intersects(later), "Portrait controls overlap at \(frame) and \(later).")
            }
        }
        // The synthetic station is 4:3. Sample action cells over its stationary black letterbox.
        let pictureTop = bounds.midY - bounds.width * 3 / 8
        let letterboxed = frames.filter { $0.maxY < pictureTop }
        XCTAssertGreaterThanOrEqual(letterboxed.count, 3, "The top controls must have stable optical samples above the picture.")
        let shown = try XCTUnwrap(screenshot.image.cgImage)
        XCTAssertTrue(letterboxed.allSatisfy { app.showsPlaybackControl(in: $0, screenshot: shown, appBounds: bounds) })

        waitForIdle(over: letterboxed)
        capture("Stock Jellyfin live portrait after native chrome idles")
        revealFromIdle()
        capture("Stock Jellyfin live portrait after one picture tap")
    }

    // The pinned live player lists six caps and Automatic, and a fresh live
    // re-plan starts at its own zero while keeping the viewer's play or pause intent.
    @MainActor
    func testStockJellyfinIPhoneLiveQualityKeepsTheTunerAndPlaybackIntent() async throws {
        let fixture = ProcessInfo.processInfo.environment
        guard let address = fixture["MOONFIN_STOCK_LIVE_REWIND_URL"], let url = URL(string: address),
              url.host == "127.0.0.1", let channel = fixture["MOONFIN_STOCK_LIVE_REWIND_ITEM"],
              let label = fixture["MOONFIN_STOCK_LIVE_INFO_CHANNEL"], let viewer = fixture["MOONFIN_STOCK_LIVE_REWIND_USER"],
              let password = fixture["MOONFIN_STOCK_LIVE_INFO_PASSWORD"],
              let key = fixture["MOONFIN_STOCK_LIVE_REWIND_KEY"], !key.isEmpty,
              let mode = fixture["MOONFIN_STOCK_LIVE_QUALITY"],
              ["accepted", "refused", "stop-refused", "stop-held-close", "stop-held-refused-close"].contains(mode) else {
            throw XCTSkip("Run the disposable stock Jellyfin iPhone Live TV quality fixture.")
        }
        continueAfterFailure = false

        struct Source: Decodable {
            let source: String?
            let tuner: String?
        }
        struct Event: Decodable {
            let phase: String
            let status: Int
            let item: String?
            let viewer: String?
            let session: String?
            let source: String?
            let tuner: String?
            let sources: [Source]?
            let ticks: Int64?
            let paused: Bool?
            let canSeek: Bool?
            let method: String?
            let cap: Int?
            let queryCap: String?
            let profileCap: Int?
            let videoCopy: Bool?
            let openTuner: Bool?
            let device: String?
            let authorized: Bool
        }
        struct Manifest: Decodable {
            let session: String?
            let source: String?
            let tuner: String?
            let videoBitrate: String?
            let allowVideoCopy: String?
            let status: Int
            let variants: [String]
        }
        struct Receipt: Decodable {
            let events: [Event]
            let qualityManifests: [Manifest]
            let windowSeconds: Double
            let recordingWrites: Int
        }

        func receipt(releasingStop: Bool = false) async throws -> Receipt {
            let action = releasingStop ? "release" : "state"
            var request = URLRequest(url: url.appending(path: "fixture/" + action))
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            if releasingStop { request.httpMethod = "POST" }
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }

        func until(_ message: String, timeout: Duration = .seconds(25),
                   _ predicate: (Receipt) -> Bool) async throws -> Receipt {
            let deadline = ContinuousClock.now + timeout
            var value = try await receipt()
            while !predicate(value), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(200))
                value = try await receipt()
            }
            XCTAssertTrue(predicate(value), message)
            return value
        }

        XCUIDevice.shared.orientation = .portrait
        let app = launchHome(provider: "Jellyfin", address: address,
                             extraArguments: ["-maximumBitrate", "0", "-playback.skipBackSeconds", "30"],
                             username: "dvr-viewer", password: password)
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let libraries = app.navigationBars["Libraries"]
        let tab = app.tabBars.buttons["Libraries"].firstMatch
        XCTAssertTrue(tab.waitForExistence(timeout: 8))
        for _ in 0..<4 where !libraries.exists {
            let frame = tab.frame
            window.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: frame.midX - window.frame.minX, dy: frame.midY - window.frame.minY)).tap()
            if libraries.waitForExistence(timeout: 2) { break }
        }
        tap(libraries.buttons["Live TV"])
        let number = try XCTUnwrap(label.split(separator: " ").first)
        let channelName = "DVR Channel"
        tap(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@ AND label CONTAINS %@",
                                             String(number), channelName)).firstMatch)
        tap(app.buttons["Watch Live"])

        let started = try await until("The open stock channel must report its original logical playback.") {
            $0.events.contains { $0.phase == "start" && $0.item == channel }
        }
        let original = try XCTUnwrap(started.events.first { $0.phase == "start" })
        XCTAssertTrue(original.authorized)
        XCTAssertEqual(original.status, 204)
        let originalSession = try XCTUnwrap(original.session)
        let mediaSource = try XCTUnwrap(original.source)
        let originalTuner = try XCTUnwrap(original.tuner)

        let picture = app.coordinate(withNormalizedOffset: CGVector(dx: 0.53, dy: 0.41))
        func show(_ identifier: String, reveals element: XCUIElement) {
            let button = app.buttons[identifier].firstMatch
            for _ in 0..<4 {
                if element.exists { return }
                if button.exists, button.isHittable, app.showsPlaybackControl(in: button.frame) {
                    button.tap()
                    if element.waitForExistence(timeout: 5) { return }
                }
                picture.tap()
            }
            XCTFail("The native live control did not open: \(identifier). " + app.debugDescription)
        }
        func capture(_ name: String) {
            let attachment = XCTAttachment(screenshot: app.screenshot())
            attachment.name = name
            attachment.lifetime = .keepAlways
            add(attachment)
        }

        let quality = app.buttons["playback.streamingQuality"].firstMatch
        let limited = app.buttons["2 Mbps"].firstMatch
        let automatic = app.buttons["Automatic"].firstMatch
        func assertQuality(_ title: String) {
            let value = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", title), object: quality)
            XCTAssertEqual(XCTWaiter.wait(for: [value], timeout: 8), .completed, app.debugDescription)
        }
        assertQuality("Automatic")
        show("playback.streamingQuality", reveals: limited)
        for mbps in [40, 20, 12, 8, 4, 2] { XCTAssertTrue(app.buttons["\(mbps) Mbps"].exists) }
        XCTAssertTrue(automatic.exists)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.08, dy: 0.20)).tap()
        XCTAssertTrue(limited.waitForNonExistence(timeout: 8), "Dismissing the native menu must cancel the quality choice.")
        let cancelled = try await receipt()
        XCTAssertEqual(cancelled.events.filter { $0.phase == "prepare" }.count, 1)
        XCTAssertFalse(cancelled.events.contains { ["stop", "close", "encoderStop"].contains($0.phase) })

        let held = mode.hasPrefix("stop-held")
        let pause = app.buttons["Pause"].firstMatch
        let play = app.buttons["Play"].firstMatch
        var rewound: Int64?
        if !held {
            _ = try await until("The original stock channel must build a real seekable window.", timeout: .seconds(105)) {
                $0.windowSeconds >= 62 && $0.events.contains { $0.session == originalSession && $0.canSeek == true }
            }
            let beforePause = try await receipt().events.count
            PlaybackChromeUITests.tapNativeTransport(pause, until: play, in: app)
            let paused = try await until("Pause must belong to the original authorized stream.") {
                $0.events.dropFirst(beforePause).contains { $0.phase == "progress" && $0.session == originalSession && $0.paused == true }
            }
            let anchor = try XCTUnwrap(paused.events.last { $0.session == originalSession && $0.paused == true }?.ticks)
            let rewind = app.buttons["playback.liveTVRewind"].firstMatch
            show("playback.liveTVTimeline", reveals: rewind)
            tap(rewind)
            let sought = try await until("The selected stock channel must be paused thirty seconds behind live.") {
                $0.events.dropFirst(paused.events.count).contains {
                    $0.session == originalSession && $0.paused == true && ($0.ticks ?? .max) < anchor - 150_000_000
                }
            }
            let position = try XCTUnwrap(sought.events.last { $0.session == originalSession && $0.paused == true }?.ticks)
            XCTAssertEqual(Double(anchor - position) / 10_000_000, 30, accuracy: 0.5)
            rewound = position
            let panel = app.popovers.containing(.button, identifier: "playback.liveTVRewind").firstMatch
            let behind = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label ENDSWITH %@", " behind live"),
                                                     object: panel.staticTexts["playback.liveTVStatus"].firstMatch)
            XCTAssertEqual(XCTWaiter.wait(for: [behind], timeout: 8), .completed, panel.debugDescription)
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.42)).tap()
            XCTAssertTrue(panel.waitForNonExistence(timeout: 8))
        }

        show("playback.streamingQuality", reveals: limited)
        limited.tap()
        let planned = try await until("Stock Jellyfin must issue a 2 Mbps replacement PlaybackInfo response.") {
            $0.events.contains { $0.phase == "candidate" && $0.queryCap == "2000000" }
        }
        let candidate = try XCTUnwrap(planned.events.first { $0.phase == "candidate" && $0.queryCap == "2000000" })
        let replacementSession = try XCTUnwrap(candidate.session)
        let plan = try XCTUnwrap(planned.events.last { $0.phase == "prepare" })
        XCTAssertEqual(plan.item, channel)
        XCTAssertEqual(plan.viewer, viewer)
        XCTAssertTrue(plan.authorized && candidate.authorized)
        XCTAssertEqual(plan.cap, 2_000_000)
        XCTAssertEqual(plan.profileCap, 2_000_000)
        XCTAssertEqual(plan.videoCopy, false)
        XCTAssertEqual(plan.openTuner, true)
        XCTAssertEqual(candidate.status, 200)
        XCTAssertNotEqual(replacementSession, originalSession)
        let candidateTuner = try XCTUnwrap(candidate.sources?.first { $0.source == mediaSource }?.tuner)
        XCTAssertEqual(candidateTuner, originalTuner)

        let manifestStatus = mode == "refused" ? 409 : 200
        let delivered = try await until("The stock relay must observe the authorized replacement encoder manifest.", timeout: .seconds(35)) {
            $0.events.contains { $0.phase == "manifest" && $0.session == replacementSession && $0.status == manifestStatus }
        }
        let manifest = try XCTUnwrap(delivered.qualityManifests.first { $0.session == replacementSession && $0.status == manifestStatus })
        XCTAssertEqual(manifest.source, mediaSource)
        XCTAssertEqual(manifest.tuner, originalTuner)
        let manifests = delivered.events
        let offered = try XCTUnwrap(manifests.firstIndex { $0.phase == "candidate" && $0.session == replacementSession })
        let verified = try XCTUnwrap(manifests.firstIndex {
            $0.phase == "manifest" && $0.session == replacementSession && $0.status == manifestStatus
        })
        XCTAssertLessThan(offered, verified)
        XCTAssertFalse(manifests[..<verified].contains { $0.phase == "stop" && $0.session == originalSession },
                       "The iPhone must validate the replacement manifest before touching the original tuner reference.")

        func closePlayer() {
            let close = app.buttons["playback-close"].firstMatch
            if !close.isHittable { picture.tap() }
            XCTAssertTrue(close.wait(for: \.isHittable, toEqual: true, timeout: 5), app.debugDescription)
            close.tap()
            XCTAssertTrue(app.navigationBars[channelName].waitForExistence(timeout: 8), app.debugDescription)
        }

        var activeSession = originalSession
        if held {
            let pending = try await until("Only the original Stop can be held after the candidate playlist was accepted.") {
                $0.events.contains { $0.phase == "stopPending" && $0.session == originalSession }
            }
            XCTAssertEqual(pending.events.filter { $0.phase == "start" }.map(\.session), [originalSession])
            capture("iPhone can close while Jellyfin holds the original live quality Stop")
            closePlayer()
            let leaving = try await receipt()
            XCTAssertEqual(leaving.events.filter { $0.phase == "start" }.map(\.session), [originalSession])
            XCTAssertFalse(leaving.events.contains { ["close", "encoderStop"].contains($0.phase) })
            _ = try await receipt(releasingStop: true)
        } else if mode == "accepted" {
            XCTAssertEqual(manifest.allowVideoCopy?.lowercased(), "false")
            XCTAssertLessThanOrEqual(try XCTUnwrap(manifest.videoBitrate.flatMap(Int.init)), 2_000_000)
            XCTAssertFalse(manifest.variants.isEmpty)
            let changed = try await until("The validated capped stream must start on the same channel after retiring the old reference.",
                                          timeout: .seconds(40)) {
                $0.events.contains { $0.phase == "start" && $0.session == replacementSession }
            }
            let replacement = try XCTUnwrap(changed.events.last { $0.phase == "start" && $0.session == replacementSession })
            XCTAssertEqual(replacement.item, channel)
            XCTAssertEqual(replacement.source, mediaSource)
            XCTAssertEqual(replacement.tuner, originalTuner)
            XCTAssertEqual(replacement.method, "Transcode")
            XCTAssertEqual(replacement.paused, true)
            XCTAssertLessThan(try XCTUnwrap(replacement.ticks), 100_000_000, "A fresh live manifest starts on its own clock.")
            let stop = try XCTUnwrap(changed.events.firstIndex {
                $0.phase == "stop" && $0.session == originalSession && $0.status == 204
            })
            let closed = try XCTUnwrap(changed.events.firstIndex { $0.phase == "close" && $0.tuner == originalTuner })
            let began = try XCTUnwrap(changed.events.firstIndex { $0.phase == "start" && $0.session == replacementSession })
            XCTAssertLessThan(verified, stop)
            XCTAssertLessThan(stop, closed)
            XCTAssertLessThan(closed, began)
            XCTAssertEqual(Double(try XCTUnwrap(changed.events[stop].ticks)), Double(try XCTUnwrap(rewound)), accuracy: 5_000_000)
            assertQuality("2 Mbps")
            capture("iPhone stock Jellyfin live quality 2 Mbps retains paused playback")
            activeSession = replacementSession
        } else {
            let failed = try await until("Only the rejected capped reference may be released while the original remains in playback.") {
                $0.events.contains { $0.phase == "encoderStop" && $0.session == replacementSession }
            }
            XCTAssertEqual(failed.events.filter { $0.phase == "start" }.map(\.session), [originalSession])
            XCTAssertFalse(failed.events.contains { $0.phase == "stop" && $0.session == originalSession && $0.status == 204 })
            XCTAssertFalse(failed.events.contains { $0.phase == "encoderStop" && $0.session == originalSession })
            XCTAssertEqual(failed.events.filter { $0.phase == "close" }.map(\.tuner), [candidateTuner])
            if mode == "stop-refused" {
                XCTAssertEqual(failed.events.filter { $0.phase == "stop" && $0.session == originalSession }.map(\.status), [409])
            }
            let alert = app.alerts["Streaming Quality Unavailable"].firstMatch
            XCTAssertTrue(alert.waitForExistence(timeout: 8), app.debugDescription)
            capture("iPhone retains the original stock channel when quality is refused")
            tap(alert.buttons["OK"])
            XCTAssertTrue(alert.waitForNonExistence(timeout: 6))
            assertQuality("Automatic")
        }

        if !held {
            let beforeResume = try await receipt().events.count
            PlaybackChromeUITests.tapNativeTransport(play, until: pause, in: app)
            let moving = try await until("The confirmed stock session must advance after native Play.") {
                $0.events.dropFirst(beforeResume).contains {
                    $0.phase == "progress" && $0.session == activeSession && $0.paused == false
                }
            }
            let progress = try XCTUnwrap(moving.events.dropFirst(beforeResume).first {
                $0.phase == "progress" && $0.session == activeSession && $0.paused == false
            })
            XCTAssertEqual(progress.item, channel)
            XCTAssertEqual(progress.tuner, originalTuner)
            if activeSession == originalSession {
                let resumed = try XCTUnwrap(progress.ticks)
                XCTAssertGreaterThanOrEqual(resumed, try XCTUnwrap(rewound) - 5_000_000)
                XCTAssertLessThan(resumed, try XCTUnwrap(rewound) + 150_000_000)
            }

            let preview = app.buttons["playback.guide.preview"].firstMatch
            show("playback.liveGuide", reveals: preview)
            let selected = app.scrollViews["liveGuide.schedule"].buttons["liveGuide.channel." + channel].firstMatch
            XCTAssertTrue(selected.waitForExistence(timeout: 8) && selected.isSelected, app.debugDescription)
            let firstFrame = try livePreviewSample(preview.screenshot())
            try await Task.sleep(for: .milliseconds(600))
            let secondFrame = try livePreviewSample(preview.screenshot())
            XCTAssertGreaterThan(firstFrame.colored, 10)
            XCTAssertGreaterThan(secondFrame.colored, 10)
            XCTAssertTrue(zip(firstFrame.rgb, secondFrame.rgb).contains { abs(Int($0.0) - Int($0.1)) > 25 })
            tap(app.buttons["playback.guide.close"])
            XCTAssertTrue(preview.waitForNonExistence(timeout: 8))
            closePlayer()
        }

        let ended = try await until("Both exact logical tuner references and encoders must be released once.") {
            $0.events.filter { $0.phase == "encoderStop" }.count == 2
                && $0.events.filter { $0.phase == "close" }.count == 2
        }
        let starts = ended.events.filter { $0.phase == "start" }
        let expected = mode == "accepted" ? [originalSession, replacementSession] : [originalSession]
        XCTAssertEqual(starts.map(\.session), expected)
        XCTAssertEqual(ended.events.filter { $0.phase == "stop" && $0.status == 204 }.map(\.session), expected)
        let rejectedStops = ended.events.filter { $0.phase == "stop" && $0.status != 204 }
        XCTAssertEqual(rejectedStops.map(\.session), mode.contains("refused") && mode != "refused" ? [originalSession] : [])
        XCTAssertTrue(rejectedStops.allSatisfy { $0.status == 409 })
        XCTAssertEqual(ended.events.filter { $0.phase == "close" }.map(\.tuner), [originalTuner, originalTuner])
        let encoders = ended.events.filter { $0.phase == "encoderStop" }
        XCTAssertEqual(Set(encoders.compactMap(\.session)), Set([originalSession, replacementSession]))
        let device = try XCTUnwrap(encoders.first?.device)
        XCTAssertFalse(device.isEmpty)
        XCTAssertTrue(encoders.allSatisfy { $0.device == device && $0.authorized })
        XCTAssertTrue(ended.events.allSatisfy { $0.authorized && ($0.item == nil || $0.item == channel) })
        XCTAssertEqual(ended.recordingWrites, 0)
    }

    @MainActor
    func testStockJellyfinIPhoneLiveOnNowTracksProgrammeRolloverAndRetune() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_STOCK_LIVE_REWIND_URL"], let url = URL(string: address), url.host() == "127.0.0.1",
              let firstItem = environment["MOONFIN_STOCK_LIVE_REWIND_ITEM"], let key = environment["MOONFIN_STOCK_LIVE_REWIND_KEY"],
              let firstLabel = environment["MOONFIN_STOCK_LIVE_INFO_CHANNEL"],
              let firstProgramme = environment["MOONFIN_STOCK_LIVE_INFO_PROGRAM"],
              let password = environment["MOONFIN_STOCK_LIVE_INFO_PASSWORD"],
              let retuneData = environment["MOONFIN_STOCK_LIVE_INFO_RETUNE"],
              let scheduleData = environment["MOONFIN_STOCK_LIVE_ON_NOW"], !scheduleData.isEmpty else {
            throw XCTSkip("Run the disposable stock iPhone Live TV On Now fixture.")
        }
        continueAfterFailure = false
        executionTimeAllowance = 300

        struct Retune: Decodable {
            let empty: String
            let emptyLabel: String
            let viewer: String
        }
        struct Schedule: Decodable {
            let firstID: String
            let rolloverID: String
            let lateID: String
            let rolloverAt: TimeInterval
            let rolloverProgramme: String
            let lateProgramme: String
        }
        struct Report: Decodable {
            let phase: String
            let status: Int
            let item: String?
            let session: String?
            let source: String?
            let tuner: String?
            let ticks: Int64?
            let paused: Bool?
            let authorized: Bool
        }
        struct Receipt: Decodable {
            struct Read: Decodable {
                let viewer: String?
                let status: Int
                let authorized: Bool
            }
            struct Lineup: Decodable {
                let current: String?
                let currentID: String?
                let currentChannel: String?
                let gap: String?
                let held: Bool
            }
            let events: [Report]
            let onNowLineups: [Lineup]
            let contextReads: [Read]
            let heldContextReads: Int
            let recordingWrites: Int
        }

        let retune = try JSONDecoder().decode(Retune.self, from: Data(retuneData.utf8))
        let schedule = try JSONDecoder().decode(Schedule.self, from: Data(scheduleData.utf8))
        func request(_ route: String, method: String = "GET") -> URLRequest {
            var request = URLRequest(url: url.appending(path: "fixture/" + route))
            request.httpMethod = method
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            return request
        }
        func receipt() async throws -> Receipt {
            let (data, response) = try await URLSession.shared.data(for: request("state"))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }
        func control(_ route: String) async throws {
            let (_, response) = try await URLSession.shared.data(for: request(route, method: "POST"))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 204)
        }
        func until(_ message: String, timeout: Duration = .seconds(20), _ predicate: (Receipt) -> Bool) async throws -> Receipt {
            let deadline = ContinuousClock.now + timeout
            var latest = try await receipt()
            while !predicate(latest) && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(200))
                latest = try await receipt()
            }
            XCTAssertTrue(predicate(latest), message)
            return latest
        }

        XCUIDevice.shared.orientation = .portrait
        let app = launchHome(provider: "Jellyfin", address: address, username: "dvr-viewer", password: password)
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let libraries = app.navigationBars["Libraries"]
        let tab = app.tabBars.buttons["Libraries"].firstMatch
        XCTAssertTrue(tab.waitForExistence(timeout: 8), app.debugDescription)
        for _ in 0..<4 where !libraries.exists {
            let frame = tab.frame
            window.coordinate(withNormalizedOffset: .zero).withOffset(
                CGVector(dx: frame.midX - window.frame.minX, dy: frame.midY - window.frame.minY)
            ).tap()
            if libraries.waitForExistence(timeout: 2) { break }
        }
        XCTAssertTrue(libraries.exists, app.debugDescription)
        tap(libraries.buttons["Live TV"])
        let number = try XCTUnwrap(firstLabel.split(separator: " ").first)
        let channel = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@ AND label CONTAINS %@",
                                                       String(number), "DVR Channel")).firstMatch
        tap(channel)
        tap(app.buttons["Watch Live"])

        let original = try await until("The exact Live TV channel must open once.") {
            $0.events.contains { $0.phase == "start" && $0.item == firstItem && $0.authorized && $0.status == 204 }
        }
        let first = try XCTUnwrap(original.events.first { $0.phase == "start" })
        XCTAssertLessThan(Date().timeIntervalSince1970, schedule.rolloverAt)
        let headerChannel = app.staticTexts["playback.liveOnNow.channel"]
        let headerProgramme = app.staticTexts["playback.liveOnNow.programme"]
        let info = app.buttons["playback.information.open"]
        let guide = app.buttons["playback.liveGuide"]
        let channels = app.buttons["playback.liveChannels"]
        let close = app.buttons["playback-close"]
        let picture = app.coordinate(withNormalizedOffset: CGVector(dx: 0.53, dy: 0.41))

        func assertHeader(channel name: String, programme: String?) {
            let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                headerChannel.exists && headerChannel.label == name &&
                    (programme.map { headerProgramme.exists && headerProgramme.label == $0 } ?? !headerProgramme.exists)
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 5), .completed, app.debugDescription)
            XCTAssertFalse(app.navigationBars["Playback Info"].exists)
            XCTAssertFalse(app.buttons["playback.guide.preview"].exists)
        }

        func visibleLiveControls() -> Bool {
            let frames = [guide.frame, close.frame]
            let bounds = app.frame
            guard frames.allSatisfy({ !$0.isEmpty && bounds.contains($0) }),
                  let pixels = app.screenshot().image.cgImage else { return false }
            return frames.allSatisfy { app.showsPlaybackControl(in: $0, screenshot: pixels, appBounds: bounds) }
        }

        func waitForVisibleLiveControls() {
            let shown = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                visibleLiveControls()
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [shown], timeout: 4), .completed,
                           "One picture tap must reveal the actual live controls with the On Now header.")
        }

        func revealHeader() {
            if !visibleLiveControls() { picture.tap() }
            waitForVisibleLiveControls()
        }

        _ = try await until("The installed player must request the exact original on-now lineup.", timeout: .seconds(14)) {
            $0.onNowLineups.contains { $0.currentID == schedule.firstID && $0.currentChannel == firstItem }
        }
        revealHeader()
        assertHeader(channel: firstLabel, programme: firstProgramme)
        let visibleControls = [info, guide, channels, close]
        for control in visibleControls {
            XCTAssertTrue(control.exists && control.isHittable, app.debugDescription)
            XCTAssertGreaterThanOrEqual(control.frame.width, 43.5)
            XCTAssertGreaterThanOrEqual(control.frame.height, 43.5)
            XCTAssertFalse(control.frame.intersects(headerChannel.frame))
            XCTAssertFalse(control.frame.intersects(headerProgramme.frame))
        }
        XCTAssertTrue(app.showsPlaybackControl(in: headerChannel.frame))
        let initial = XCTAttachment(screenshot: app.screenshot())
        initial.name = "Exact on-now programme beside the visible iPhone Live TV actions"
        initial.lifetime = .keepAlways
        add(initial)

        let idleControlFrames = [guide.frame, close.frame]
        let viewport = app.frame
        let idle = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            guard !headerChannel.exists, !headerProgramme.exists, !app.buttons["Pause"].firstMatch.exists,
                  let pixels = app.screenshot().image.cgImage else { return false }
            return idleControlFrames.allSatisfy { !app.showsPlaybackControl(in: $0, screenshot: pixels, appBounds: viewport) }
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [idle], timeout: 14), .completed, app.debugDescription)
        let hidden = XCTAttachment(screenshot: app.screenshot())
        hidden.name = "On Now and native player controls after idle"
        hidden.lifetime = .keepAlways
        add(hidden)
        picture.tap()
        waitForVisibleLiveControls()
        assertHeader(channel: firstLabel, programme: firstProgramme)
        let revealed = XCTAttachment(screenshot: app.screenshot())
        revealed.name = "On Now and native player controls after one picture tap"
        revealed.lifetime = .keepAlways
        add(revealed)

        let rolled = try await until("The same tuner must read the new genuine stock programme at its scheduled boundary.",
                                     timeout: .seconds(120)) {
            $0.onNowLineups.contains {
                $0.currentChannel == firstItem && $0.currentID == schedule.rolloverID && $0.current == schedule.rolloverProgramme
            } && $0.events.contains { $0.phase == "progress" && $0.session == first.session
                && $0.source == first.source && $0.tuner == first.tuner && $0.paused == false
                && ($0.ticks ?? 0) > (first.ticks ?? 0) + 10_000_000 }
        }
        XCTAssertTrue(rolled.onNowLineups.contains { $0.currentID == schedule.firstID && $0.currentChannel == firstItem })
        XCTAssertEqual(rolled.events.filter { ["start", "stop", "close"].contains($0.phase) }.map(\.phase), ["start"])
        let known = try await receipt().heldContextReads
        try await control("hold-context")
        revealHeader()
        assertHeader(channel: firstLabel, programme: schedule.rolloverProgramme)
        let rollover = XCTAttachment(screenshot: app.screenshot())
        rollover.name = "New stock programme on the same running iPhone tuner"
        rollover.lifetime = .keepAlways
        add(rollover)

        _ = try await until("The following old-channel context request must remain held.", timeout: .seconds(55)) {
            $0.heldContextReads == known + 1
        }
        revealHeader()
        tapVisibleLivePlaybackButton("playback.liveChannels", in: app)
        tapAvailableChannelPicker(app.buttons["playback.channel." + retune.empty])
        let tuned = try await until("The schedule-gap channel starts only after exact original retirement.", timeout: .seconds(25)) {
            $0.events.contains { $0.phase == "start" && $0.item == retune.empty && $0.authorized && $0.status == 204 }
        }
        let gap = try XCTUnwrap(tuned.events.first { $0.phase == "start" && $0.item == retune.empty })
        let retirement = tuned.events.filter { ["start", "stop", "close"].contains($0.phase) }
        XCTAssertEqual(retirement.map(\.phase), ["start", "stop", "close", "start"])
        XCTAssertEqual(retirement[1].item, firstItem)
        XCTAssertEqual(retirement[1].source, first.source)
        XCTAssertEqual(retirement[1].session, first.session)
        XCTAssertEqual(retirement[2].tuner, first.tuner)
        XCTAssertNotEqual(first.session, gap.session)
        XCTAssertNotEqual(first.tuner, gap.tuner)
        revealHeader()
        assertHeader(channel: retune.emptyLabel, programme: nil)
        XCTAssertTrue(app.showsPlaybackControl(in: headerChannel.frame))
        let beforeRelease = try await receipt().onNowLineups.count
        try await control("release-context")
        let released = try await until("Stock must deliver the delayed old channel lineup response.") {
            $0.onNowLineups.dropFirst(beforeRelease).contains {
                $0.held && $0.currentChannel == firstItem && $0.currentID == schedule.lateID
                    && $0.current == schedule.lateProgramme && $0.gap == nil
            }
        }
        XCTAssertEqual(released.heldContextReads, known + 1)
        revealHeader()
        // The underlying Live TV library may retain the old channel’s programme in its accessibility tree.
        // Verify the exact installed player header and its visible channel label.
        assertHeader(channel: retune.emptyLabel, programme: nil)
        XCTAssertTrue(app.showsPlaybackControl(in: headerChannel.frame))
        let channelOnly = XCTAttachment(screenshot: app.screenshot())
        channelOnly.name = "Current channel only after the held old-channel programme response"
        channelOnly.lifetime = .keepAlways
        add(channelOnly)

        revealHeader()
        tapVisibleLivePlaybackButton("playback.liveGuide", in: app)
        let livePreview = app.buttons.matching(NSPredicate(format: "identifier == %@ AND value == %@",
                                                           "playback.guide.preview", "Live video")).firstMatch
        XCTAssertTrue(livePreview.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertGreaterThan(try livePreviewSample(livePreview.screenshot()).colored, 10)
        tap(app.buttons["playback.guide.close"])
        XCTAssertTrue(livePreview.waitForNonExistence(timeout: 8), app.debugDescription)
        revealHeader()
        tapVisibleLivePlaybackButton("playback-close", in: app)

        let final = try await until("Native Close must confirm the second exact Stop and tuner release.") {
            $0.events.contains { $0.phase == "close" && $0.tuner == gap.tuner }
        }
        let lifecycle = final.events.filter { ["start", "stop", "close"].contains($0.phase) }
        XCTAssertEqual(lifecycle.map(\.phase), ["start", "stop", "close", "start", "stop", "close"])
        XCTAssertEqual(lifecycle.filter { $0.phase == "start" }.map(\.item), [firstItem, retune.empty])
        XCTAssertEqual(lifecycle.filter { $0.phase == "stop" }.map(\.session), [first.session, gap.session])
        XCTAssertEqual(lifecycle.filter { $0.phase == "close" }.map(\.tuner), [first.tuner, gap.tuner])
        XCTAssertEqual(lifecycle.filter { $0.phase == "stop" }.map(\.source), [first.source, gap.source])
        XCTAssertTrue(final.events.allSatisfy { $0.authorized && (200..<300).contains($0.status) })
        XCTAssertTrue(final.contextReads.allSatisfy { $0.viewer == retune.viewer && $0.authorized && $0.status == 200 })
        XCTAssertEqual(final.recordingWrites, 0)
    }


    @MainActor
    func testStockJellyfinIPhoneLivePlaybackInfoTracksOnlyTheTunedChannel() async throws {
        let fixture = ProcessInfo.processInfo.environment
        guard let address = fixture["MOONFIN_STOCK_LIVE_REWIND_URL"], let url = URL(string: address),
              url.host == "127.0.0.1", let firstItem = fixture["MOONFIN_STOCK_LIVE_REWIND_ITEM"],
              let key = fixture["MOONFIN_STOCK_LIVE_REWIND_KEY"], !key.isEmpty,
              let firstLabel = fixture["MOONFIN_STOCK_LIVE_INFO_CHANNEL"],
              let firstProgram = fixture["MOONFIN_STOCK_LIVE_INFO_PROGRAM"],
              let password = fixture["MOONFIN_STOCK_LIVE_INFO_PASSWORD"],
              let targetData = fixture["MOONFIN_STOCK_LIVE_INFO_RETUNE"] else {
            throw XCTSkip("Run the signed stock iPhone Live Playback Info fixture.")
        }
        continueAfterFailure = false

        struct Target: Decodable {
            let second: String
            let secondLabel: String
            let secondProgram: String
            let empty: String
            let emptyLabel: String
            let futureProgram: String
            let viewer: String
        }

        struct Receipt: Decodable {
            struct Event: Decodable {
                let phase: String
                let status: Int
                let item: String?
                let session: String?
                let source: String?
                let tuner: String?
                let ticks: Int64?
                let paused: Bool?
                let authorized: Bool
            }

            struct Read: Decodable {
                let viewer: String?
                let status: Int
                let authorized: Bool
            }

            let events: [Event]
            let requests: [[String: String]]
            let contextReads: [Read]
            let heldContextReads: Int
            let recordingWrites: Int
        }

        let target = try JSONDecoder().decode(Target.self, from: Data(targetData.utf8))
        func request(_ route: String, method: String = "GET") -> URLRequest {
            var request = URLRequest(url: url.appending(path: "fixture/" + route))
            request.httpMethod = method
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            return request
        }

        func receipt() async throws -> Receipt {
            let (data, response) = try await URLSession.shared.data(for: request("state"))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }

        func control(_ action: String) async throws {
            let (_, response) = try await URLSession.shared.data(for: request(action, method: "POST"))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 204)
        }

        func until(timeout: Duration = .seconds(20), file: StaticString = #filePath, line: UInt = #line,
                   _ predicate: (Receipt) -> Bool) async throws -> Receipt {
            let deadline = ContinuousClock.now + timeout
            var value = try await receipt()
            while !predicate(value), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(200))
                value = try await receipt()
            }
            XCTAssertTrue(predicate(value), "Stock Jellyfin did not report the expected Live Playback Info state.", file: file, line: line)
            return value
        }

        let app = launchHome(provider: "Jellyfin", address: address, username: "dvr-viewer", password: password)
        defer { app.terminate() }
        let librariesTab = app.tabBars.buttons["Libraries"].firstMatch
        XCTAssertTrue(librariesTab.waitForExistence(timeout: 8))
        let window = app.windows.firstMatch
        let libraries = app.navigationBars["Libraries"]
        for _ in 0..<4 {
            if libraries.exists { break }
            let frame = librariesTab.frame
            window.coordinate(withNormalizedOffset: .zero).withOffset(
                CGVector(dx: frame.midX - window.frame.minX, dy: frame.midY - window.frame.minY)
            ).tap()
            if libraries.waitForExistence(timeout: 2) { break }
        }
        XCTAssertTrue(libraries.exists, app.debugDescription)
        tap(app.navigationBars["Libraries"].buttons["Live TV"])
        let channelNumber = try XCTUnwrap(firstLabel.split(separator: " ").first)
        let channel = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@ AND label CONTAINS %@",
                                                     String(channelNumber), "DVR Channel")).firstMatch
        tap(channel)
        tap(app.buttons["Watch Live"])

        let starting = try await until {
            $0.events.contains { $0.phase == "start" && $0.item == firstItem } && !$0.requests.isEmpty
        }
        let first = try XCTUnwrap(starting.events.first { $0.phase == "start" && $0.item == firstItem })
        let firstSession = try XCTUnwrap(first.session)
        let firstSource = try XCTUnwrap(first.source)
        let firstTuner = try XCTUnwrap(first.tuner)
        XCTAssertTrue(first.authorized)
        XCTAssertEqual(first.status, 204)
        XCTAssertTrue(starting.requests.contains { $0["mediasourceid"] == firstSource && $0["playsessionid"] == firstSession })

        let sheet = app.navigationBars["Playback Info"]
        func row(_ identifier: String) -> XCUIElement {
            app.descendants(matching: .any).matching(identifier: "playback.information." + identifier).firstMatch
        }
        let method = row("method")
        let channelRow = row("channel")
        let program = row("program")
        func openInfo() {
            tapVisibleLivePlaybackButton("playback.information.open", in: app)
            XCTAssertTrue(sheet.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(method.waitForExistence(timeout: 8), app.debugDescription)
        }

        func closeInfo() {
            tap(sheet.buttons["Done"])
            XCTAssertTrue(sheet.waitForNonExistence(timeout: 8), app.debugDescription)
        }

        func assertContext(_ label: String, _ airing: String) {
            XCTAssertTrue(channelRow.waitForExistence(timeout: 8), "Playback Info should show the tuned iPhone channel number and name.")
            XCTAssertEqual(channelRow.value as? String, label)
            XCTAssertTrue(program.waitForExistence(timeout: 8), "Playback Info should show the exact airing on the tuned iPhone channel.")
            XCTAssertEqual(program.value as? String, airing)
        }

        openInfo()
        assertContext(firstLabel, firstProgram)
        XCTAssertEqual(method.value as? String, "Server Stream")
        XCTAssertEqual(row("container").value as? String, "TS")
        let capture = XCTAttachment(screenshot: app.screenshot())
        capture.name = "iPhone Live Playback Info with the tuned stock channel and programme"
        capture.lifetime = .keepAlways
        add(capture)
        let offered = row("outputVideoCodec")
        for _ in 0..<4 where !offered.isHittable { app.swipeUp() }
        XCTAssertTrue(offered.isHittable, app.debugDescription)
        XCTAssertTrue((offered.value as? String)?.contains("H.264") == true)
        XCTAssertFalse(row("observedVideoCodec").exists)
        XCTAssertFalse(row("observedAudioCodec").exists)
        closeInfo()

        tapVisibleLivePlaybackButton("playback.liveGuide", in: app)
        let preview = app.buttons["playback.guide.preview"]
        let livePreview = app.buttons.matching(NSPredicate(format: "identifier == %@ AND value == %@",
                                                           "playback.guide.preview", "Live video")).firstMatch
        XCTAssertTrue(livePreview.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertGreaterThan(try livePreviewSample(preview.screenshot()).colored, 10)
        tap(app.buttons["playback.guide.close"])
        XCTAssertTrue(preview.waitForNonExistence(timeout: 8), app.debugDescription)

        let pause = app.buttons["Pause"].firstMatch
        let play = app.buttons["Play"].firstMatch
        let beforePause = try await receipt().events.count
        PlaybackChromeUITests.tapNativeTransport(pause, until: play, in: app)
        let paused = try await until {
            $0.events.dropFirst(beforePause).contains { $0.session == firstSession && $0.phase == "progress" && $0.paused == true }
        }
        openInfo()
        assertContext(firstLabel, firstProgram)
        closeInfo()
        XCTAssertTrue(play.exists, "Closing Playback Info must keep the originally paused live transport.")
        let stillPaused = try await receipt()
        XCTAssertFalse(stillPaused.events.dropFirst(paused.events.count).contains { $0.session == firstSession && $0.paused == false })
        XCTAssertFalse(stillPaused.events.contains { $0.phase == "stop" || $0.phase == "close" })
        PlaybackChromeUITests.tapNativeTransport(play, until: pause, in: app)
        _ = try await until {
            $0.events.dropFirst(stillPaused.events.count).contains {
                $0.phase == "progress" && $0.session == firstSession && $0.source == firstSource
                    && $0.tuner == firstTuner && $0.paused == false
            }
        }

        func tune(_ change: String, from original: Receipt.Event) async throws -> Receipt.Event {
            tapVisibleLivePlaybackButton("playback.liveChannels", in: app)
            let candidate = app.buttons["playback.channel." + change]
            tapAvailableChannelPicker(candidate)
            let ready = try await until(timeout: .seconds(26)) {
                $0.events.contains { $0.phase == "start" && $0.item == change && $0.status == 204 }
            }
            let begin = try XCTUnwrap(ready.events.firstIndex { $0.phase == "start" && $0.item == change })
            let stop = try XCTUnwrap(ready.events.firstIndex { $0.phase == "stop" && $0.session == original.session })
            let close = try XCTUnwrap(ready.events.firstIndex { $0.phase == "close" && $0.tuner == original.tuner })
            XCTAssertLessThan(stop, begin)
            XCTAssertLessThan(close, begin)
            XCTAssertNotEqual(ready.events[begin].session, original.session)
            XCTAssertNotEqual(ready.events[begin].tuner, original.tuner)
            return ready.events[begin]
        }

        try await control("hold-context")
        openInfo()
        _ = try await until { $0.heldContextReads == 1 }
        XCTAssertFalse(channelRow.exists)
        XCTAssertFalse(program.exists)
        closeInfo()

        let second = try await tune(target.second, from: first)
        openInfo()
        assertContext(target.secondLabel, target.secondProgram)
        let readsBeforeRelease = try await receipt().contextReads.count
        try await control("release-context")
        _ = try await until { $0.contextReads.count == readsBeforeRelease + 1 }
        assertContext(target.secondLabel, target.secondProgram)
        closeInfo()

        let priorReads = try await receipt().contextReads.count
        try await control("refuse-context")
        openInfo()
        let refused = try await until {
            $0.contextReads.dropFirst(priorReads).contains { $0.status == 401 || $0.status == 403 }
        }
        XCTAssertEqual(refused.contextReads.dropFirst(priorReads).count, 1)
        XCTAssertEqual(refused.contextReads.last?.viewer, target.viewer)
        XCTAssertEqual(refused.contextReads.last?.authorized, true)
        XCTAssertFalse(channelRow.exists)
        XCTAssertFalse(program.exists)
        XCTAssertEqual(method.value as? String, "Server Stream")
        closeInfo()

        let empty = try await tune(target.empty, from: second)
        openInfo()
        XCTAssertTrue(channelRow.waitForExistence(timeout: 8))
        XCTAssertEqual(channelRow.value as? String, target.emptyLabel)
        XCTAssertFalse(program.exists)
        XCTAssertFalse(app.staticTexts[target.futureProgram].exists)
        closeInfo()
        let stillLive = try await receipt()
        XCTAssertFalse(stillLive.events.contains { $0.phase == "stop" && $0.session == empty.session })
        tap(app.revealPlayerCloseControl())
        let ended = try await until { $0.events.contains { $0.phase == "close" && $0.tuner == empty.tuner } }
        XCTAssertEqual(ended.events.filter { $0.phase == "start" }.map(\.item), [firstItem, target.second, target.empty])
        XCTAssertEqual(ended.events.filter { $0.phase == "stop" }.map(\.session), [first.session, second.session, empty.session])
        XCTAssertEqual(ended.events.filter { $0.phase == "close" }.map(\.tuner), [first.tuner, second.tuner, empty.tuner])
        XCTAssertTrue(ended.events.allSatisfy { $0.authorized && (200..<300).contains($0.status) })
        XCTAssertTrue(ended.contextReads.allSatisfy { $0.viewer == target.viewer && $0.authorized })
        XCTAssertEqual(ended.recordingWrites, 0)
    }

    private struct PhoneGuideRecordingsReceipt: Decodable {
        struct Event: Decodable, Equatable {
            let phase: String
            let item: String?
            let session: String?
            let source: String?
            let tuner: String?
            let paused: Bool?
            let ticks: Int64?
            let status: Int?
            let authorized: Bool?
            let viewer: String?
            let recordings: [String]?
            let sources: [String]?
        }

        let version: String
        let channel: String
        let recording: String
        let recordingTitle: String
        let recordingBytes: Int
        let viewer: String
        let runtime: Int64
        let recordedTunerOpens: Int
        let tunerOpens: Int
        let events: [Event]
    }

    @MainActor
    func testStockIPhoneGuideOpensSavedRecordings() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_ACTIVE_DVR_URL"],
              let url = URL(string: address), url.host() == "127.0.0.1",
              let password = environment["MOONFIN_IPHONE_GUIDE_RECORDINGS_PASSWORD"],
              let key = environment["MOONFIN_STOCK_GUIDE_WATCH_KEY"],
              let scenario = environment["MOONFIN_STOCK_GUIDE_WATCH_CASE"] else {
            throw XCTSkip("Run the completed stock iPhone Guide Recordings fixture.")
        }
        continueAfterFailure = false
        func load(path: String = "fixture/state", post: Bool = false) async throws -> PhoneGuideRecordingsReceipt {
            var request = URLRequest(url: url.appending(path: path))
            if post { request.httpMethod = "POST" }
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(PhoneGuideRecordingsReceipt.self, from: data)
        }

        func until(timeout: Duration = .seconds(18), file: StaticString = #filePath, line: UInt = #line,
                   _ predicate: (PhoneGuideRecordingsReceipt) -> Bool) async throws -> PhoneGuideRecordingsReceipt {
            let deadline = ContinuousClock.now + timeout
            var value = try await load()
            while !predicate(value), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(150))
                value = try await load()
            }
            XCTAssertTrue(predicate(value), "The stock server did not observe the expected Guide handoff.",
                          file: file, line: line)
            return value
        }

        let stock = try await load()
        XCTAssertTrue(stock.version.hasPrefix("12.4"))
        XCTAssertGreaterThan(stock.runtime, 120_000_000)
        XCTAssertGreaterThan(stock.recordingBytes, 100_000)
        XCTAssertGreaterThanOrEqual(stock.recordedTunerOpens, 1)

        let app = launchHome(provider: "Jellyfin", address: address, username: "dvr-viewer", password: password)
        defer { app.terminate() }
        let librariesTab = app.tabBars.buttons["Libraries"].firstMatch
        XCTAssertTrue(librariesTab.waitForExistence(timeout: 8))
        let window = app.windows.firstMatch
        window.coordinate(withNormalizedOffset: .zero).withOffset(
            CGVector(dx: librariesTab.frame.midX - window.frame.minX,
                     dy: librariesTab.frame.midY - window.frame.minY)
        ).tap()
        XCTAssertTrue(app.navigationBars["Libraries"].waitForExistence(timeout: 8), app.debugDescription)
        tap(app.navigationBars["Libraries"].buttons["Live TV"])
        tap(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "DVR Channel")).firstMatch)
        let channelDetails = app.navigationBars["DVR Channel"]
        let watchLive = app.buttons["Watch Live"]
        XCTAssertTrue(channelDetails.exists)
        tap(watchLive)

        let starting = try await until { $0.events.contains { $0.phase == "start" && $0.item == stock.channel } }
        let original = try XCTUnwrap(starting.events.first { $0.phase == "start" && $0.item == stock.channel })
        let oldSession = try XCTUnwrap(original.session)
        let oldSource = try XCTUnwrap(original.source)
        let tuner = try XCTUnwrap(original.tuner)
        XCTAssertTrue(original.authorized == true)
        XCTAssertEqual(original.status, 204)
        XCTAssertEqual(starting.tunerOpens, stock.recordedTunerOpens + 1)

        let preview = app.buttons["playback.guide.preview"]
        let livePreview = app.buttons.matching(NSPredicate(format: "identifier == %@ AND value == %@",
                                                           "playback.guide.preview", "Live video")).firstMatch
        let shortcut = app.buttons["liveGuide.player.recordings"]
        let closeGuide = app.buttons["playback.guide.close"]
        let recordings = app.navigationBars["Recordings"]
        func openGuide() {
            tapVisibleLivePlaybackButton("playback.liveGuide", in: app)
            XCTAssertTrue(preview.waitForExistence(timeout: 10), app.debugDescription)
            XCTAssertTrue(shortcut.waitForExistence(timeout: 6),
                          "The iPhone in-player Guide should offer Recordings for a stock Jellyfin viewer.")
        }

        openGuide()
        XCTAssertTrue(livePreview.waitForExistence(timeout: 8), app.debugDescription)
        let browseFrame = try livePreviewSample(preview.screenshot())
        XCTAssertGreaterThan(browseFrame.colored, 10)
        let duringGuide = try await load()
        XCTAssertFalse(duringGuide.events.contains { ["stopPending", "stop", "close"].contains($0.phase) })
        XCTAssertEqual(duringGuide.tunerOpens, starting.tunerOpens)
        tap(closeGuide)
        XCTAssertTrue(preview.waitForNonExistence(timeout: 6), app.debugDescription)
        XCTAssertFalse(channelDetails.isHittable, "Closing the Guide should return to the original live player.")
        openGuide()
        XCTAssertTrue(livePreview.waitForExistence(timeout: 8), app.debugDescription)
        let beforeIntent = try await load()
        XCTAssertFalse(beforeIntent.events.contains { ["stopPending", "stop", "close"].contains($0.phase) })
        XCTAssertEqual(beforeIntent.events.filter { $0.phase == "start" }.map(\.session), [oldSession])
        XCTAssertEqual(beforeIntent.tunerOpens, starting.tunerOpens)

        tap(shortcut)
        let pending = try await until { $0.events.contains { $0.phase == "stopPending" && $0.item == stock.channel } }
        let held = try XCTUnwrap(pending.events.last { $0.phase == "stopPending" })
        XCTAssertEqual(held.session, oldSession)
        XCTAssertEqual(held.source, oldSource)
        XCTAssertTrue(held.authorized == true)
        XCTAssertFalse(pending.events.contains { ["stop", "close", "recordingMedia"].contains($0.phase) })
        XCTAssertFalse(pending.events.dropFirst(beforeIntent.events.count).contains { $0.phase == "recordingsList" })
        XCTAssertFalse(recordings.exists)
        XCTAssertTrue(preview.exists)
        try await Task.sleep(for: .milliseconds(350))
        XCTAssertFalse(recordings.exists, "The held Stop must keep Saved Recordings off the screen.")

        if scenario == "close" {
            tap(closeGuide)
            XCTAssertTrue(preview.waitForNonExistence(timeout: 6), app.debugDescription)
            tap(app.revealPlayerCloseControl())
            XCTAssertTrue(channelDetails.waitForExistence(timeout: 8), app.debugDescription)
            let closing = try await load()
            XCTAssertFalse(closing.events.contains { $0.phase == "close" })
            XCTAssertEqual(closing.events.filter { $0.phase == "stopPending" }.map(\.session), [oldSession])
            _ = try await load(path: "fixture/release", post: true)
            let retired = try await until { $0.events.contains { $0.phase == "close" && $0.tuner == tuner } }
            XCTAssertEqual(retired.events.filter { $0.phase == "stop" }.map(\.session), [oldSession])
            XCTAssertEqual(retired.events.filter { $0.phase == "close" }.map(\.tuner), [tuner])
            XCTAssertEqual(retired.events.filter { $0.phase == "start" }.map(\.session), [oldSession])
            XCTAssertFalse(retired.events.contains { $0.phase == "recordingMedia" || ($0.phase == "negotiate" && $0.item == stock.recording) })
            XCTAssertFalse(retired.events.dropFirst(beforeIntent.events.count).contains { $0.phase == "recordingsList" })
            XCTAssertFalse(recordings.exists)
            XCTAssertEqual(retired.tunerOpens, starting.tunerOpens)
            return
        }

        _ = try await load(path: "fixture/release", post: true)
        if scenario == "refuse" {
            let alert = app.alerts["Recordings"]
            XCTAssertTrue(alert.waitForExistence(timeout: 8), app.debugDescription)
            let refused = try await until { $0.events.contains { $0.phase == "stop" && $0.session == oldSession && $0.status == 401 } }
            XCTAssertFalse(refused.events.contains { $0.phase == "close" || $0.phase == "recordingMedia" })
            XCTAssertFalse(refused.events.dropFirst(beforeIntent.events.count).contains { $0.phase == "recordingsList" })
            XCTAssertFalse(recordings.exists)
            tap(alert.buttons["OK"])
            XCTAssertTrue(preview.exists)
            XCTAssertTrue(shortcut.isEnabled)
            tap(closeGuide)
            XCTAssertTrue(preview.waitForNonExistence(timeout: 6))
            openGuide()
            XCTAssertTrue(livePreview.waitForExistence(timeout: 8), app.debugDescription)
            let resumed = try await until { result in
                result.events.dropFirst(refused.events.count).contains {
                    $0.phase == "progress" && $0.session == oldSession && $0.source == oldSource && $0.paused == false
                }
            }
            XCTAssertEqual(resumed.events.filter { $0.phase == "start" }.map(\.session), [oldSession])
            XCTAssertEqual(resumed.tunerOpens, starting.tunerOpens)
            XCTAssertFalse(resumed.events.contains { $0.phase == "close" })
            return
        }

        XCTAssertTrue(recordings.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertFalse(preview.exists)
        let opened = try await until { result in
            result.events.dropFirst(beforeIntent.events.count).contains {
                $0.phase == "recordingsList" && $0.viewer == stock.viewer && $0.status == 200
                    && $0.authorized == true && $0.recordings?.contains(stock.recording) == true
            }
        }
        let exactStop = try XCTUnwrap(opened.events.firstIndex { $0.phase == "stop" && $0.session == oldSession && $0.status == 204 })
        let exactClose = try XCTUnwrap(opened.events.firstIndex { $0.phase == "close" && $0.tuner == tuner && $0.status == 204 })
        let list = try XCTUnwrap(opened.events.indices.dropFirst(beforeIntent.events.count).first {
            opened.events[$0].phase == "recordingsList" && opened.events[$0].recordings?.contains(stock.recording) == true
        })
        XCTAssertLessThan(exactStop, exactClose)
        XCTAssertLessThan(exactClose, list)
        XCTAssertEqual(opened.events.filter { $0.phase == "stop" }.map(\.session), [oldSession])
        XCTAssertEqual(opened.events.filter { $0.phase == "close" }.map(\.tuner), [tuner])
        XCTAssertEqual(opened.tunerOpens, starting.tunerOpens)
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "Saved Recordings after retiring the stock live tuner"
        attachment.lifetime = .keepAlways
        add(attachment)

        let recording = app.buttons[stock.recordingTitle].firstMatch
        tap(recording)
        let details = app.navigationBars[stock.recordingTitle]
        XCTAssertTrue(details.waitForExistence(timeout: 8), app.debugDescription)
        let recordingRead = try await until {
            $0.events.contains { $0.phase == "recording" && $0.item == stock.recording
                && $0.viewer == stock.viewer && $0.authorized == true && $0.status == 200 }
        }
        XCTAssertFalse(recordingRead.events.contains { $0.phase == "negotiate" && $0.item == stock.recording })
        tap(app.buttons["dvr.recording.play"].firstMatch)
        let playing = try await until {
            $0.events.contains { $0.phase == "start" && $0.item == stock.recording && $0.status == 204 }
                && $0.events.contains { $0.phase == "recordingMedia" && $0.item == stock.recording && $0.authorized == true }
        }
        let archive = try XCTUnwrap(playing.events.last { $0.phase == "start" && $0.item == stock.recording })
        XCTAssertNotEqual(archive.session, oldSession)
        let exactSource = try XCTUnwrap(archive.source)
        XCTAssertTrue(playing.events.contains { $0.phase == "negotiate" && $0.item == stock.recording
            && $0.session == archive.session && $0.authorized == true && $0.sources?.contains(exactSource) == true })
        XCTAssertEqual(archive.authorized, true)
        XCTAssertEqual(playing.tunerOpens, starting.tunerOpens)
        tap(app.revealPlayerCloseControl())
        XCTAssertTrue(details.waitForExistence(timeout: 8), app.debugDescription)
        tap(details.buttons.firstMatch)
        XCTAssertTrue(recordings.waitForExistence(timeout: 8), app.debugDescription)
        tap(recordings.buttons["liveGuide.recordings.back"])
        XCTAssertTrue(channelDetails.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(watchLive.isHittable)
        XCTAssertFalse(preview.exists)
        let returned = try await until {
            $0.events.contains { $0.phase == "stop" && $0.item == stock.recording && $0.session == archive.session }
        }
        XCTAssertEqual(returned.events.filter { $0.phase == "start" && $0.item == stock.recording }.map(\.session), [archive.session])
        XCTAssertEqual(returned.events.filter { $0.phase == "stop" && $0.item == stock.recording }.map(\.session), [archive.session])
        XCTAssertEqual(returned.events.filter { $0.phase == "start" && $0.item == stock.channel }.map(\.session), [oldSession])
        XCTAssertEqual(returned.events.filter { $0.phase == "stop" && $0.item == stock.channel }.map(\.session), [oldSession])
        XCTAssertEqual(returned.events.filter { $0.phase == "close" }.map(\.tuner), [tuner])
        XCTAssertEqual(returned.tunerOpens, starting.tunerOpens)
    }

    @MainActor
    func testJellyfinFavoritesAndRetuneReleaseTheOldTunerFirst() async throws {
        try await exercise(provider: "Jellyfin", variable: "MOONFIN_JELLYFIN_CHANNEL_FIXTURE_URL")
    }

    @MainActor
    func testEmbyFavoritesAndRetuneReleaseTheOldTunerFirst() async throws {
        try await exercise(provider: "Emby", variable: "MOONFIN_EMBY_CHANNEL_FIXTURE_URL")
    }

    @MainActor
    private func exercise(provider: String, variable: String) async throws {
        guard let address = ProcessInfo.processInfo.environment[variable],
              let url = URL(string: address), url.host() == "127.0.0.1" else {
            throw XCTSkip("Run with the authorized HLS channel switching fixture.")
        }
        continueAfterFailure = false
        let app = launchChannel(provider: provider, address: address)

        let channels = app.buttons["playback.liveChannels"]
        tapAvailableChannelPicker(channels)
        let alpha = app.buttons["playback.channel.alpha"]
        let beta = app.buttons["playback.channel.beta"]
        XCTAssertTrue(alpha.waitForExistence(timeout: 12))
        XCTAssertTrue(alpha.isSelected)
        setFavoritesOnly(true, in: app)
        XCTAssertFalse(beta.exists)
        setFavoritesOnly(false, in: app)
        let favorite = app.buttons["playback.channel.favorite.beta"]
        tap(favorite)
        waitForFavorite(favorite, expected: "Favorite")
        setFavoritesOnly(true, in: app)
        XCTAssertTrue(beta.exists)
        tap(favorite)
        XCTAssertTrue(beta.waitForNonExistence(timeout: 12))
        setFavoritesOnly(false, in: app)
        tap(favorite)
        waitForFavorite(favorite, expected: "Favorite")

        tap(beta)
        XCTAssertTrue(app.navigationBars["Channels"].waitForNonExistence(timeout: 12))
        tapAvailableChannelPicker(channels)
        XCTAssertTrue(beta.waitForExistence(timeout: 12))
        XCTAssertTrue(beta.isSelected)
        waitForFavorite(favorite, expected: "Favorite")
        tap(app.buttons["playback.channels.close"])
        XCTAssertTrue(app.buttons["playback.liveRecording"].waitForExistence(timeout: 12))

        let during = try await state(url)
        XCTAssertEqual(during.favoriteChanges, ["+beta", "-beta", "+beta"])
        XCTAssertEqual(during.lifecycle, ["prepare:alpha", "start:alpha", "stop:alpha", "close:alpha", "prepare:beta", "start:beta"])
        XCTAssertGreaterThan(during.media["alpha"] ?? 0, 0)
        XCTAssertGreaterThan(during.media["beta"] ?? 0, 0)
        XCTAssertEqual(during.invalidRequests, 0)
        tap(app.buttons["playback-close"])
        var final = try await state(url)
        for _ in 0..<50 where final.lifecycle.last != "close:beta" {
            try await Task.sleep(for: .milliseconds(100))
            final = try await state(url)
        }
        XCTAssertEqual(final.lifecycle, during.lifecycle + ["stop:beta", "close:beta"])
        XCTAssertEqual(final.invalidRequests, 0)
    }

    @MainActor
    func testPlayerPickerReordersConfirmedFavoritesAndKeepsTheCurrentChannel() async throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_LIVE_TV_PLAYER_ORDER_IPHONE_URL"],
              let url = URL(string: address), url.host == "127.0.0.1" else {
            throw XCTSkip("Run with the authenticated player order HLS fixture.")
        }
        continueAfterFailure = false
        let app = launchHome(provider: "Jellyfin", address: address)
        openLiveTV(in: app)
        tap(app.buttons["Program Guide"])
        XCTAssertTrue(app.navigationBars["Program Guide"].waitForExistence(timeout: 12), app.debugDescription)
        tap(app.buttons["liveGuide.sort"])
        tap(app.buttons["Favorites First"])
        tap(app.navigationBars["Program Guide"].buttons["BackButton"])
        watchAlpha(in: app)

        tapVisibleLivePlaybackButton("playback.liveChannels", in: app)
        let alpha = app.buttons["playback.channel.alpha"]
        let beta = app.buttons["playback.channel.beta"]
        let favorite = app.buttons["playback.channel.favorite.beta"]
        XCTAssertTrue(alpha.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertTrue(beta.exists)
        XCTAssertTrue(alpha.isSelected)
        XCTAssertFalse(beta.isSelected)
        XCTAssertLessThan(alpha.frame.minY, beta.frame.minY)
        waitForFavorite(favorite, expected: "Not a favorite")

        tap(favorite)
        waitForFavorite(favorite, expected: "Favorite")
        XCTAssertLessThan(beta.frame.minY, alpha.frame.minY,
                          "The newly favored lower channel number moves ahead of the playing channel.")
        XCTAssertTrue(alpha.isSelected)
        XCTAssertFalse(beta.isSelected)
        let reordered = try await state(url)
        XCTAssertEqual(reordered.lifecycle, ["prepare:alpha", "start:alpha"])
        XCTAssertEqual(reordered.favoriteChanges, ["+beta"])
        XCTAssertEqual(reordered.media["beta"], 0)

        tap(favorite)
        waitForFavorite(favorite, expected: "Not a favorite")
        XCTAssertLessThan(alpha.frame.minY, beta.frame.minY)
        XCTAssertTrue(alpha.isSelected)
        tap(app.buttons["playback.channels.close"])
        tapVisibleLivePlaybackButton("playback-close", in: app)

        var final = try await state(url)
        for _ in 0..<50 where final.lifecycle.last != "close:alpha" {
            try await Task.sleep(for: .milliseconds(100))
            final = try await state(url)
        }
        XCTAssertEqual(final.favoriteChanges, ["+beta", "-beta"])
        XCTAssertEqual(final.lifecycle, ["prepare:alpha", "start:alpha", "stop:alpha", "close:alpha"])
        XCTAssertGreaterThan(final.media["alpha"] ?? 0, 0)
        XCTAssertEqual(final.media["beta"], 0)
        XCTAssertEqual(final.invalidRequests, 0)
    }

    @MainActor
    func testRefusedTunerCloseDoesNotOpenTheNextChannel() async throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_FAILED_CHANNEL_CLOSE_URL"],
              let url = URL(string: address), url.host() == "127.0.0.1" else {
            throw XCTSkip("Run with the HLS fixture configured to refuse tuner closure.")
        }
        continueAfterFailure = false
        let app = launchChannel(provider: "Jellyfin", address: address)
        tapAvailableChannelPicker(app.buttons["playback.liveChannels"])
        tap(app.buttons["playback.channel.beta"])
        XCTAssertTrue(app.alerts.staticTexts["The server didn’t confirm that the old channel closed."].waitForExistence(timeout: 12))
        tap(app.alerts.buttons["OK"])
        tap(app.buttons["playback-close"])
        let final = try await state(url)
        XCTAssertEqual(final.lifecycle, ["prepare:alpha", "start:alpha", "stop:alpha", "close-failed:alpha"])
        XCTAssertEqual(final.invalidRequests, 0)
    }

    @MainActor
    func testPlayerGuideShowsCurrentAndNextRejectsAChangedAiringAndRetunes() async throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_LIVE_PLAYER_GUIDE_URL"],
              let url = URL(string: address), url.host() == "127.0.0.1" else {
            throw XCTSkip("Run with the authenticated rolling HLS guide fixture.")
        }
        continueAfterFailure = false
        let app = launchChannel(provider: "Jellyfin", address: address)
        let guide = app.buttons["playback.liveGuide"]
        XCTAssertTrue(guide.waitForExistence(timeout: 12))
        let beforeGuide = try await state(url)
        tapAvailableChannelPicker(guide)

        let preview = app.buttons["playback.guide.preview"]
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "Live video"), object: preview)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 10), .completed, app.debugDescription)
        let firstFrame = try livePreviewSample(preview.screenshot())
        XCTAssertGreaterThan(firstFrame.colored, 10)
        var changedFrame = false
        for _ in 0..<14 {
            try await Task.sleep(for: .milliseconds(220))
            let frame = try livePreviewSample(preview.screenshot())
            if zip(firstFrame.rgb, frame.rgb).contains(where: { abs(Int($0.0) - Int($0.1)) > 25 }) {
                changedFrame = true
                break
            }
        }
        XCTAssertTrue(changedFrame, "The preview should show changing HLS frames from the existing tuner.")
        let whilePreviewing = try await state(url)
        XCTAssertEqual(whilePreviewing.lifecycle, ["prepare:alpha", "start:alpha"])
        tap(preview)
        XCTAssertTrue(app.navigationBars["Program Guide"].waitForNonExistence(timeout: 8))
        tapAvailableChannelPicker(guide)

        let current = app.buttons["playback.guide.current"]
        let next = app.buttons["playback.guide.next"]
        XCTAssertTrue(current.waitForExistence(timeout: 12))
        XCTAssertTrue(next.waitForExistence(timeout: 12))
        XCTAssertTrue(current.label.contains("Alpha Program"))
        XCTAssertTrue(next.label.contains("Alpha Upcoming"))

        tap(current)
        XCTAssertTrue(app.navigationBars["Alpha Program"].waitForExistence(timeout: 12))
        var changed = URLRequest(url: url.appending(path: "fixture/change-airing"))
        changed.httpMethod = "POST"
        let (_, response) = try await URLSession.shared.data(for: changed)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 204)
        tap(app.collectionViews.buttons["Record"])
        XCTAssertTrue(app.alerts.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "program or recording changed")).firstMatch
            .waitForExistence(timeout: 12))
        tap(app.alerts.buttons["OK"])
        tap(app.navigationBars["Alpha Program"].buttons["BackButton"])

        let beforeTune = try await state(url)
        XCTAssertEqual(beforeTune.lifecycle, ["prepare:alpha", "start:alpha"])
        XCTAssertEqual(beforeTune.recordingWrites, 0)
        XCTAssertGreaterThan(beforeTune.media["alpha"] ?? 0, beforeGuide.media["alpha"] ?? 0)

        tap(app.buttons["playback.guide.close"])
        tapAvailableChannelPicker(guide)
        XCTAssertTrue(current.waitForExistence(timeout: 12))
        XCTAssertTrue(current.label.contains("Alpha Replacement"))
        tap(app.buttons["liveGuide.channel.beta"])
        XCTAssertTrue(app.navigationBars["Program Guide"].waitForNonExistence(timeout: 12))
        tapAvailableChannelPicker(guide)
        XCTAssertTrue(current.waitForExistence(timeout: 12))
        XCTAssertTrue(current.label.contains("Beta Program"))
        let tunedPreview = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "Live video"), object: preview)
        XCTAssertEqual(XCTWaiter.wait(for: [tunedPreview], timeout: 10), .completed, app.debugDescription)
        XCTAssertGreaterThan(try livePreviewSample(preview.screenshot()).colored, 10)
        tap(app.buttons["playback.guide.close"])
        tap(app.buttons["playback-close"])

        var final = try await state(url)
        for _ in 0..<50 where final.lifecycle.last != "close:beta" {
            try await Task.sleep(for: .milliseconds(100))
            final = try await state(url)
        }
        XCTAssertEqual(final.lifecycle, [
            "prepare:alpha", "start:alpha", "stop:alpha", "close:alpha",
            "prepare:beta", "start:beta", "stop:beta", "close:beta",
        ])
        XCTAssertGreaterThan(final.media["beta"] ?? 0, 0)
        XCTAssertEqual(final.recordingWrites, 0)
        XCTAssertEqual(final.invalidRequests, 0)
    }

    @MainActor
    func testPlayerGuideUpcomingAiringWatchesTheExactAuthorizedLiveChannel() async throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_LIVE_PLAYER_GUIDE_WATCH_URL"],
              let url = URL(string: address), url.host() == "127.0.0.1" else {
            throw XCTSkip("Run with the authenticated rolling program guide HLS fixture.")
        }
        continueAfterFailure = false
        let app = launchChannel(provider: "Jellyfin", address: address)
        let liveGuide = "playback.liveGuide"
        let watch = app.buttons["Watch Channel Live"]
        let alphaTuner = ["prepare:alpha", "start:alpha"]

        tapVisibleLivePlaybackButton(liveGuide, in: app)
        tap(app.buttons["playback.guide.current"])
        XCTAssertTrue(app.buttons["Watch Live"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(watch.exists)
        tap(app.navigationBars["Alpha Program"].buttons["BackButton"])

        tap(app.buttons["playback.guide.next"])
        XCTAssertTrue(app.navigationBars["Alpha Upcoming"].waitForExistence(timeout: 8))
        XCTAssertTrue(watch.waitForExistence(timeout: 6), "An upcoming program should offer its channel live. \(app.debugDescription)")
        tap(watch)
        XCTAssertTrue(app.navigationBars["Program Guide"].waitForNonExistence(timeout: 8))
        var receipt = try await state(url)
        XCTAssertEqual(receipt.lifecycle, alphaTuner)
        XCTAssertGreaterThan(receipt.media["alpha"] ?? 0, 0)
        XCTAssertEqual(receipt.media["beta"], 0)

        tapVisibleLivePlaybackButton(liveGuide, in: app)
        openBetaUpcoming(in: app)
        XCTAssertTrue(watch.exists)

        func setBetaLineup(_ action: String) async throws {
            var request = URLRequest(url: url.appending(path: "fixture/" + action))
            request.httpMethod = "POST"
            let (_, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 204)
        }

        try await setBetaLineup("revoke-beta")
        tap(watch)
        let alert = app.alerts["Live TV Channel"]
        XCTAssertTrue(alert.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(alert.staticTexts["This channel is no longer available."].exists)
        XCTAssertTrue(app.navigationBars["Beta Upcoming"].exists)
        receipt = try await state(url)
        XCTAssertEqual(receipt.lifecycle, alphaTuner)
        XCTAssertEqual(receipt.media["beta"], 0)
        XCTAssertEqual(receipt.invalidRequests, 0)
        tap(alert.buttons["OK"])

        try await setBetaLineup("restore-beta")
        tap(watch)
        XCTAssertTrue(app.navigationBars["Program Guide"].waitForNonExistence(timeout: 8))
        let retuned = alphaTuner + ["stop:alpha", "close:alpha", "prepare:beta", "start:beta"]
        receipt = try await state(url)
        for _ in 0..<60 where receipt.lifecycle != retuned || (receipt.media["beta"] ?? 0) == 0 {
            try await Task.sleep(for: .milliseconds(100))
            receipt = try await state(url)
        }
        XCTAssertEqual(receipt.lifecycle, retuned)
        XCTAssertGreaterThan(receipt.media["beta"] ?? 0, 0)
        tapVisibleLivePlaybackButton("playback-close", in: app)
        for _ in 0..<50 where receipt.lifecycle.last != "close:beta" {
            try await Task.sleep(for: .milliseconds(100))
            receipt = try await state(url)
        }
        XCTAssertEqual(receipt.lifecycle, retuned + ["stop:beta", "close:beta"])
        XCTAssertEqual(receipt.recordingWrites, 0)
        XCTAssertEqual(receipt.favoriteChanges, [])
        XCTAssertEqual(receipt.invalidRequests, 0)
    }

    @MainActor
    func testGuideCancelsOnlyTheExactAuthorizedFutureAiringTimer() async throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_LIVE_GUIDE_CANCEL_URL"],
              let url = URL(string: address), url.host() == "127.0.0.1" else {
            throw XCTSkip("Run with the authorized future guide timer and rolling HLS fixture.")
        }
        continueAfterFailure = false
        let app = launchChannel(provider: "Jellyfin", address: address)
        tapVisibleLivePlaybackButton("playback.liveGuide", in: app)
        openBetaUpcoming(in: app)

        let cancel = app.buttons["playback.guide.cancelRecording"]
        let confirm = app.sheets["Cancel Recording?"].buttons["playback.guide.confirmCancelRecording"].firstMatch
        let alert = app.alerts["Recording"]
        let record = app.collectionViews.buttons["Record"]
        XCTAssertTrue(cancel.waitForExistence(timeout: 8), "A scheduled future airing should offer cancellation. \(app.debugDescription)")
        XCTAssertTrue(app.staticTexts["Series Recording Scheduled"].exists)

        let alphaTuner = ["prepare:alpha", "start:alpha"]
        let exactTimer = "beta-upcoming-once"
        let otherTimer = "unrelated-upcoming-once"
        let expectedSeries = ["beta-series-rule"]

        func changeFixture(_ action: String) async throws {
            var request = URLRequest(url: url.appending(path: "fixture/" + action))
            request.httpMethod = "POST"
            let (_, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 204)
        }

        func assertNoCancellation(timerIDs: [String]) async throws {
            let receipt = try await state(url)
            let recording = try XCTUnwrap(receipt.guideCancellation)
            XCTAssertEqual(recording.timerIDs, timerIDs)
            XCTAssertEqual(recording.seriesIDs, expectedSeries)
            XCTAssertEqual(recording.deleteAttempts, [])
            XCTAssertEqual(receipt.recordingWrites, 0)
            XCTAssertEqual(receipt.invalidRequests, 0)
            XCTAssertEqual(receipt.lifecycle, alphaTuner)
            XCTAssertEqual(receipt.media["beta"], 0)
        }

        tap(cancel)
        XCTAssertTrue(confirm.waitForExistence(timeout: 8), app.debugDescription)
        try await assertNoCancellation(timerIDs: [exactTimer, otherTimer])
        try await changeFixture("replace-guide-timer")
        tap(confirm)
        XCTAssertTrue(alert.waitForExistence(timeout: 8), app.debugDescription)
        try await assertNoCancellation(timerIDs: ["beta-upcoming-replacement", otherTimer])
        tap(alert.buttons["OK"])

        try await changeFixture("restore-guide-timer")
        tap(cancel)
        XCTAssertTrue(confirm.waitForExistence(timeout: 8), app.debugDescription)
        try await changeFixture("revoke-beta")
        tap(confirm)
        XCTAssertTrue(alert.waitForExistence(timeout: 8), app.debugDescription)
        try await assertNoCancellation(timerIDs: [exactTimer, otherTimer])
        tap(alert.buttons["OK"])

        try await changeFixture("restore-beta")
        tap(cancel)
        XCTAssertTrue(confirm.waitForExistence(timeout: 8), app.debugDescription)
        tap(confirm)
        XCTAssertTrue(record.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(cancel.exists)
        XCTAssertTrue(app.staticTexts["Series Recording Scheduled"].exists)
        let completed = try await state(url)
        let recording = try XCTUnwrap(completed.guideCancellation)
        XCTAssertEqual(recording.deleteAttempts, [exactTimer])
        XCTAssertEqual(recording.timerIDs, [otherTimer])
        XCTAssertEqual(recording.seriesIDs, expectedSeries)
        XCTAssertEqual(completed.recordingWrites, 1)
        XCTAssertEqual(completed.invalidRequests, 0)
        XCTAssertEqual(completed.lifecycle, alphaTuner)
        XCTAssertEqual(completed.media["beta"], 0)

        tap(app.navigationBars["Beta Upcoming"].buttons["BackButton"])
        openBetaUpcoming(in: app)
        XCTAssertTrue(record.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(cancel.exists)
        XCTAssertTrue(app.staticTexts["Series Recording Scheduled"].exists)
        tap(app.navigationBars["Beta Upcoming"].buttons["BackButton"])
        XCTAssertTrue(app.buttons["playback.guide.preview"].waitForExistence(timeout: 8), app.debugDescription)
        tap(app.buttons["playback.guide.close"])
        tapVisibleLivePlaybackButton("playback-close", in: app)

        var final = try await state(url)
        for _ in 0..<50 where final.lifecycle.last != "close:alpha" {
            try await Task.sleep(for: .milliseconds(100))
            final = try await state(url)
        }
        XCTAssertEqual(final.lifecycle, alphaTuner + ["stop:alpha", "close:alpha"])
        XCTAssertEqual(final.guideCancellation?.deleteAttempts, [exactTimer])
        XCTAssertGreaterThan(final.media["alpha"] ?? 0, 0)
        XCTAssertEqual(final.media["beta"], 0)
    }


    @MainActor
    func testGuideFavoriteConfirmsItsExactChannelWithoutTuningOrReplaying() async throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_LIVE_GUIDE_FAVORITE_URL"],
              let url = URL(string: address), url.host() == "127.0.0.1" else {
            throw XCTSkip("Run with the authenticated channel favorite and rolling HLS fixture.")
        }
        continueAfterFailure = false
        let app = launchHome(provider: "Jellyfin", address: address)
        openLiveTV(in: app)
        tap(app.buttons["Program Guide"])
        tap(app.buttons["liveGuide.sort"])
        tap(app.buttons["Favorites First"])
        tap(app.navigationBars["Program Guide"].buttons["BackButton"])
        watchAlpha(in: app)
        let alphaTuner = ["prepare:alpha", "start:alpha"]
        let favorite = app.buttons["playback.guide.favoriteChannel"]
        let refresh = app.buttons["playback.guide.refreshFavorite"]
        let pickerFavorite = app.buttons["playback.channel.favorite.beta"]

        func changeFixture(_ action: String) async throws {
            var request = URLRequest(url: url.appending(path: "fixture/" + action))
            request.httpMethod = "POST"
            let (_, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 204)
        }

        func assertGuideOrder(betaFirst: Bool) {
            let alpha = app.buttons["liveGuide.channel.alpha"]
            let beta = app.buttons["liveGuide.channel.beta"]
            let grid = app.scrollViews.containing(.button, identifier: "liveGuide.channel.beta").firstMatch
            XCTAssertTrue(grid.waitForExistence(timeout: 8), app.debugDescription)
            for _ in 0..<4 where !alpha.isHittable || !beta.isHittable { grid.swipeRight() }
            let order = NSPredicate { _, _ in
                guard alpha.isHittable, beta.isHittable else { return false }
                return betaFirst ? beta.frame.minY < alpha.frame.minY : alpha.frame.minY < beta.frame.minY
            }
            let updated = XCTNSPredicateExpectation(predicate: order, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [updated], timeout: 8), .completed, app.debugDescription)
        }

        tapVisibleLivePlaybackButton("playback.liveGuide", in: app)
        assertGuideOrder(betaFirst: false)
        openBetaUpcoming(in: app)
        XCTAssertTrue(favorite.waitForExistence(timeout: 8), "Program details should offer to favorite their channel. \(app.debugDescription)")
        XCTAssertEqual(favorite.label, "Favorite Channel")

        try await changeFixture("hold-favorite-readback")
        tap(favorite)
        XCTAssertTrue(refresh.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(favorite.exists, "An unconfirmed write must expose only a readback.")
        var receipt = try await state(url)
        for _ in 0..<40 where (receipt.favoriteReadbackFailures ?? 0) == 0 {
            try await Task.sleep(for: .milliseconds(100))
            receipt = try await state(url)
        }
        XCTAssertEqual(receipt.favoriteChanges, ["+beta"])
        let failedReadbacks = try XCTUnwrap(receipt.favoriteReadbackFailures)
        XCTAssertGreaterThan(failedReadbacks, 0)
        XCTAssertTrue(refresh.wait(for: \.isEnabled, toEqual: true, timeout: 8), app.debugDescription)

        tap(refresh)
        for _ in 0..<40 where (receipt.favoriteReadbackFailures ?? 0) <= failedReadbacks {
            try await Task.sleep(for: .milliseconds(100))
            receipt = try await state(url)
        }
        XCTAssertGreaterThan(receipt.favoriteReadbackFailures ?? 0, failedReadbacks)
        XCTAssertEqual(receipt.favoriteChanges, ["+beta"])
        XCTAssertTrue(refresh.wait(for: \.isEnabled, toEqual: true, timeout: 8), app.debugDescription)
        XCTAssertFalse(favorite.exists)

        try await changeFixture("release-favorite-readback")
        tap(refresh)
        XCTAssertTrue(favorite.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(favorite.label, "Unfavorite Channel")
        receipt = try await state(url)
        XCTAssertEqual(receipt.favoriteChanges, ["+beta"])
        XCTAssertEqual(receipt.lifecycle, alphaTuner)

        tap(app.navigationBars["Beta Upcoming"].buttons["BackButton"])
        assertGuideOrder(betaFirst: true)
        tap(app.buttons["playback.guide.close"])
        tapVisibleLivePlaybackButton("playback.liveChannels", in: app)
        waitForFavorite(pickerFavorite, expected: "Favorite")
        XCTAssertTrue(app.buttons["playback.channel.alpha"].isSelected)
        tap(app.buttons["playback.channels.close"])

        tapVisibleLivePlaybackButton("playback.liveGuide", in: app)
        openBetaUpcoming(in: app)
        XCTAssertTrue(favorite.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(favorite.label, "Unfavorite Channel")
        try await changeFixture("revoke-beta")
        tap(favorite)
        let alert = app.alerts["Favorite Channel"]
        XCTAssertTrue(alert.waitForExistence(timeout: 8), app.debugDescription)
        receipt = try await state(url)
        XCTAssertEqual(receipt.favoriteChanges, ["+beta"])
        XCTAssertEqual(receipt.invalidRequests, 0)
        XCTAssertEqual(receipt.lifecycle, alphaTuner)
        tap(alert.buttons["OK"])

        try await changeFixture("restore-beta")
        tap(favorite)
        XCTAssertTrue(favorite.wait(for: \.label, toEqual: "Favorite Channel", timeout: 8), app.debugDescription)
        tap(app.navigationBars["Beta Upcoming"].buttons["BackButton"])
        assertGuideOrder(betaFirst: false)
        tap(app.buttons["playback.guide.close"])
        tapVisibleLivePlaybackButton("playback.liveChannels", in: app)
        waitForFavorite(pickerFavorite, expected: "Not a favorite")
        XCTAssertTrue(app.buttons["playback.channel.alpha"].isSelected)
        tap(app.buttons["playback.channels.close"])
        tapVisibleLivePlaybackButton("playback-close", in: app)

        receipt = try await state(url)
        for _ in 0..<50 where receipt.lifecycle.last != "close:alpha" {
            try await Task.sleep(for: .milliseconds(100))
            receipt = try await state(url)
        }
        XCTAssertEqual(receipt.favoriteChanges, ["+beta", "-beta"])
        XCTAssertEqual(receipt.lifecycle, alphaTuner + ["stop:alpha", "close:alpha"])
        XCTAssertGreaterThan(receipt.media["alpha"] ?? 0, 0)
        XCTAssertEqual(receipt.media["beta"], 0)
        XCTAssertEqual(receipt.recordingWrites, 0)
        XCTAssertEqual(receipt.invalidRequests, 0)
    }

    @MainActor
    func testGuideFiltersConfirmedFavoritesAndKeepsThePlayingChannel() async throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_LIVE_GUIDE_FILTER_URL"],
              let url = URL(string: address), url.host() == "127.0.0.1" else {
            throw XCTSkip("Run with the scoped favorite filter and rolling HLS fixture.")
        }
        continueAfterFailure = false
        let app = launchChannel(provider: "Jellyfin", address: address)
        let filterID = "liveGuide.filter"
        let filter = guideFilterControl(filterID, in: app)
        let alpha = app.buttons["liveGuide.channel.alpha"]
        let beta = app.buttons["liveGuide.channel.beta"]
        let current = app.buttons["playback.guide.current"]
        let favorite = app.buttons["playback.guide.favoriteChannel"]
        let refresh = app.buttons["playback.guide.refreshFavorite"]
        let alphaTuner = ["prepare:alpha", "start:alpha"]

        func changeFixture(_ action: String) async throws {
            var request = URLRequest(url: url.appending(path: "fixture/" + action))
            request.httpMethod = "POST"
            let (_, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 204)
        }

        func checkAlphaGuide() {
            XCTAssertTrue(alpha.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(alpha.isSelected)
            XCTAssertTrue(current.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(current.label.contains("Alpha Program"))
        }

        func returnToGuide() {
            tap(app.navigationBars["Beta Upcoming"].buttons["BackButton"])
            XCTAssertTrue(filter.waitForExistence(timeout: 8), app.debugDescription)
        }

        tapVisibleLivePlaybackButton("playback.liveGuide", in: app)
        checkAlphaGuide()
        XCTAssertTrue(beta.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(filter.waitForExistence(timeout: 6),
                      "The program guide should show All and Favorites as separate filters. \(app.debugDescription)")
        XCTAssertTrue(guideFilterIsSelected("All", identifier: filterID, in: app), app.debugDescription)
        let initial = try await state(url)
        let initialWindows = try XCTUnwrap(initial.guideWindows)
        XCTAssertEqual(initialWindows.map(\.channels), [["alpha", "beta"]])

        selectGuideFilter("Favorites", identifier: filterID, in: app)
        XCTAssertTrue(guideFilterIsSelected("Favorites", identifier: filterID, in: app), app.debugDescription)
        XCTAssertTrue(beta.waitForNonExistence(timeout: 6), app.debugDescription)
        checkAlphaGuide()
        selectGuideFilter("All", identifier: filterID, in: app)
        XCTAssertTrue(beta.waitForExistence(timeout: 6), app.debugDescription)
        let afterFilters = try await state(url)
        XCTAssertEqual(afterFilters.guideWindows, initialWindows)
        XCTAssertEqual(afterFilters.lifecycle, alphaTuner)
        XCTAssertTrue(afterFilters.favoriteChanges.isEmpty)

        openBetaUpcoming(in: app)
        XCTAssertTrue(app.staticTexts["Description for the next program."].exists)
        XCTAssertTrue(favorite.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(favorite.label, "Favorite Channel")
        try await changeFixture("hold-favorite-readback")
        tap(favorite)
        XCTAssertTrue(refresh.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(favorite.exists)
        var pending = try await state(url)
        for _ in 0..<40 where (pending.favoriteReadbackFailures ?? 0) == 0 {
            try await Task.sleep(for: .milliseconds(100))
            pending = try await state(url)
        }
        XCTAssertEqual(pending.favoriteChanges, ["+beta"])
        XCTAssertGreaterThan(pending.favoriteReadbackFailures ?? 0, 0)
        XCTAssertEqual(pending.guideWindows, initialWindows)
        XCTAssertEqual(pending.lifecycle, alphaTuner)
        XCTAssertTrue(refresh.wait(for: \.isEnabled, toEqual: true, timeout: 8), app.debugDescription)

        try await changeFixture("release-favorite-readback")
        tap(refresh)
        XCTAssertTrue(favorite.wait(for: \.label, toEqual: "Unfavorite Channel", timeout: 8), app.debugDescription)
        returnToGuide()
        selectGuideFilter("Favorites", identifier: filterID, in: app)
        XCTAssertTrue(guideFilterIsSelected("Favorites", identifier: filterID, in: app), app.debugDescription)
        XCTAssertTrue(beta.waitForExistence(timeout: 8), app.debugDescription)
        checkAlphaGuide()
        let confirmed = try await state(url)
        let confirmedWindows = try XCTUnwrap(confirmed.guideWindows)
        XCTAssertGreaterThan(confirmedWindows.count, initialWindows.count)
        XCTAssertTrue(confirmedWindows.allSatisfy { $0 == initialWindows[0] })
        XCTAssertEqual(confirmed.favoriteChanges, ["+beta"])
        let filteredGuide = XCTAttachment(screenshot: app.screenshot())
        filteredGuide.name = "Confirmed favorites while Alpha plays"
        filteredGuide.lifetime = .keepAlways
        add(filteredGuide)

        openBetaUpcoming(in: app)
        XCTAssertTrue(app.staticTexts["Description for the next program."].exists)
        returnToGuide()
        XCTAssertTrue(guideFilterIsSelected("Favorites", identifier: filterID, in: app), app.debugDescription)
        let grid = app.scrollViews.containing(.button, identifier: "liveGuide.channel.beta").firstMatch
        for _ in 0..<4 where !beta.isHittable { grid.swipeRight() }
        XCTAssertTrue(beta.isHittable, app.debugDescription)
        try await changeFixture("revoke-beta")
        tap(beta)
        let revoked = app.alerts["Live TV Channel"]
        XCTAssertTrue(revoked.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(revoked.staticTexts["This channel is no longer available."].exists)
        tap(revoked.buttons["OK"])
        XCTAssertTrue(guideFilterIsSelected("Favorites", identifier: filterID, in: app), app.debugDescription)
        XCTAssertTrue(beta.waitForNonExistence(timeout: 8), app.debugDescription)
        let refreshed = try await state(url)
        XCTAssertEqual(refreshed.guideWindows?.last?.channels, ["alpha"])
        XCTAssertEqual(refreshed.guideWindows?.last?.start, initialWindows[0].start)
        XCTAssertEqual(refreshed.guideWindows?.last?.end, initialWindows[0].end)
        XCTAssertEqual(refreshed.lifecycle, alphaTuner)
        tap(app.buttons["playback.guide.close"])
        tapVisibleLivePlaybackButton("playback.liveGuide", in: app)
        checkAlphaGuide()
        XCTAssertTrue(guideFilterIsSelected("All", identifier: filterID, in: app), app.debugDescription)
        XCTAssertTrue(beta.waitForNonExistence(timeout: 6), app.debugDescription)
        selectGuideFilter("Favorites", identifier: filterID, in: app)
        XCTAssertTrue(beta.waitForNonExistence(timeout: 6), app.debugDescription)
        let afterRevocation = try await state(url)
        let reopenedWindow = try XCTUnwrap(afterRevocation.guideWindows?.last)
        XCTAssertEqual(reopenedWindow.channels, ["alpha"])
        let start = try Date.ISO8601FormatStyle().parse(reopenedWindow.start)
        let end = try Date.ISO8601FormatStyle().parse(reopenedWindow.end)
        XCTAssertEqual(end.timeIntervalSince(start), 3 * 3600)
        XCTAssertEqual(afterRevocation.favoriteChanges, ["+beta"])
        XCTAssertEqual(afterRevocation.lifecycle, alphaTuner)

        try await changeFixture("restore-beta")
        tap(app.buttons["playback.guide.close"])
        tapVisibleLivePlaybackButton("playback.liveGuide", in: app)
        checkAlphaGuide()
        selectGuideFilter("Favorites", identifier: filterID, in: app)
        XCTAssertTrue(beta.waitForExistence(timeout: 8), app.debugDescription)
        openBetaUpcoming(in: app)
        XCTAssertTrue(favorite.wait(for: \.label, toEqual: "Unfavorite Channel", timeout: 8), app.debugDescription)
        tap(favorite)
        XCTAssertTrue(favorite.wait(for: \.label, toEqual: "Favorite Channel", timeout: 8), app.debugDescription)
        returnToGuide()
        XCTAssertTrue(guideFilterIsSelected("Favorites", identifier: filterID, in: app), app.debugDescription)
        XCTAssertTrue(beta.waitForNonExistence(timeout: 8), app.debugDescription)
        selectGuideFilter("All", identifier: filterID, in: app)
        XCTAssertTrue(beta.waitForExistence(timeout: 8), app.debugDescription)
        checkAlphaGuide()

        tap(app.buttons["playback.guide.close"])
        tapVisibleLivePlaybackButton("playback-close", in: app)
        var final = try await state(url)
        for _ in 0..<50 where final.lifecycle.last != "close:alpha" {
            try await Task.sleep(for: .milliseconds(100))
            final = try await state(url)
        }
        XCTAssertEqual(final.lifecycle, alphaTuner + ["stop:alpha", "close:alpha"])
        XCTAssertEqual(final.favoriteChanges, ["+beta", "-beta"])
        XCTAssertGreaterThan(final.media["alpha"] ?? 0, 0)
        XCTAssertEqual(final.media["beta"], 0)
        XCTAssertEqual(final.recordingWrites, 0)
        XCTAssertEqual(final.invalidRequests, 0)
    }

    @MainActor
    func testGuideMoviesAndSeriesKeepFilteredCellsDistinctFromEmptySlots() async throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_LIVE_GUIDE_CATEGORIES_URL"],
              let url = URL(string: address), url.host() == "127.0.0.1" else {
            throw XCTSkip("Run with the annotated schedule and rolling HLS fixture.")
        }
        continueAfterFailure = false
        let app = launchHome(provider: "Jellyfin", address: address)
        openLiveTV(in: app)
        tap(app.buttons["Program Guide"])
        chooseStandaloneGuideGrid(in: app)

        let filterID = "liveGuide.standalone.filter"
        let grid = app.scrollViews["liveGuide.standalone.schedule"]
        let alpha = grid.buttons["liveGuide.channel.alpha"]
        let beta = grid.buttons["liveGuide.channel.beta"]
        let movie = grid.buttons["Alpha Program, Alpha Channel"]
        let namedMovieWithoutFlag = grid.buttons["Beta Movie Marathon, Beta Channel"]
        let alphaFiltered = grid.buttons["liveGuide.filtered.alpha.alpha-program"]
        let alphaTuner = ["prepare:alpha", "start:alpha"]

        func revealSlot(_ slot: XCUIElement, in grid: XCUIElement) {
            XCTAssertTrue(grid.waitForExistence(timeout: 8), app.debugDescription)
            for _ in 0..<4 where !slot.isHittable { grid.swipeRight() }
            XCTAssertTrue(slot.isHittable, app.debugDescription)
        }

        XCTAssertTrue(alpha.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(beta.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(guideFilterIsSelected("All", identifier: filterID, in: app), app.debugDescription)
        XCTAssertTrue(namedMovieWithoutFlag.exists)
        let initial = try await state(url)
        let initialWindows = try XCTUnwrap(initial.guideWindows)
        XCTAssertEqual(initialWindows.map(\.channels), [["alpha", "beta"]])

        selectGuideFilter("Movies", identifier: filterID, in: app)
        XCTAssertTrue(movie.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(beta.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(namedMovieWithoutFlag.exists, "A name does not identify a Movie category.")
        selectGuideFilter("Series", identifier: filterID, in: app)
        XCTAssertTrue(beta.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(movie.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(alphaFiltered.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertNotEqual(alphaFiltered.value as? String, "No Program")
        let browsed = try await state(url)
        XCTAssertEqual(browsed.guideWindows, initialWindows)
        XCTAssertTrue(browsed.lifecycle.isEmpty)
        XCTAssertTrue(browsed.favoriteChanges.isEmpty)

        openBetaUpcoming(in: app)
        XCTAssertTrue(app.staticTexts["Description for the next program."].exists)
        tap(app.navigationBars["Beta Upcoming"].buttons["BackButton"])
        XCTAssertTrue(guideFilterIsSelected("Series", identifier: filterID, in: app), app.debugDescription)
        let afterDetails = try await state(url)
        XCTAssertTrue(afterDetails.lifecycle.isEmpty)
        XCTAssertEqual(afterDetails.guideWindows?.last, initialWindows[0])

        revealSlot(alphaFiltered, in: grid)
        tap(alphaFiltered)
        var started = try await state(url)
        for _ in 0..<60 where started.lifecycle != alphaTuner || (started.media["alpha"] ?? 0) == 0 {
            try await Task.sleep(for: .milliseconds(100))
            started = try await state(url)
        }
        XCTAssertEqual(started.lifecycle, alphaTuner)
        XCTAssertGreaterThan(started.media["alpha"] ?? 0, 0)

        tapVisibleLivePlaybackButton("playback.liveGuide", in: app)
        let current = app.buttons["playback.guide.current"]
        let playerFilterID = "liveGuide.filter"
        let playerGrid = app.scrollViews["liveGuide.schedule"]
        let playingChannel = playerGrid.buttons["liveGuide.channel.alpha"]
        let betaFiltered = playerGrid.buttons["liveGuide.filtered.beta.beta-program"]
        let betaGap = playerGrid.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "liveGuide.gap.beta.")).firstMatch
        XCTAssertTrue(current.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(current.label.contains("Alpha Program"))
        XCTAssertTrue(playerGrid.buttons["liveGuide.channel.beta"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(guideFilterIsSelected("All", identifier: playerFilterID, in: app), app.debugDescription)
        let playerBeforeFiltering = try await state(url)
        let playerWindows = try XCTUnwrap(playerBeforeFiltering.guideWindows)
        XCTAssertEqual(playerWindows.last?.channels, ["alpha", "beta"])
        selectGuideFilter("Movies", identifier: playerFilterID, in: app)
        XCTAssertTrue(playerGrid.buttons["liveGuide.channel.beta"].waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(playingChannel.isSelected)
        selectGuideFilter("Series", identifier: playerFilterID, in: app)
        XCTAssertTrue(playingChannel.isSelected)
        XCTAssertTrue(betaFiltered.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertNotEqual(betaFiltered.value as? String, "No Program")
        XCTAssertTrue(betaGap.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(betaGap.value as? String, "No Program")
        XCTAssertTrue(current.label.contains("Alpha Program"))
        let watching = try await state(url)
        XCTAssertEqual(watching.lifecycle, alphaTuner)
        XCTAssertEqual(watching.media["beta"], 0)
        XCTAssertEqual(watching.guideWindows, playerWindows)

        let categoryGuide = XCTAttachment(screenshot: app.screenshot())
        categoryGuide.name = "Series guide with filtered airings and Alpha still playing"
        categoryGuide.lifetime = .keepAlways
        add(categoryGuide)
        revealSlot(betaFiltered, in: playerGrid)
        tap(betaFiltered)
        let retuned = alphaTuner + ["stop:alpha", "close:alpha", "prepare:beta", "start:beta"]
        var tuned = try await state(url)
        for _ in 0..<60 where tuned.lifecycle != retuned || (tuned.media["beta"] ?? 0) == 0 {
            try await Task.sleep(for: .milliseconds(100))
            tuned = try await state(url)
        }
        XCTAssertEqual(tuned.lifecycle, retuned)
        XCTAssertGreaterThan(tuned.media["beta"] ?? 0, 0)
        XCTAssertTrue(current.waitForNonExistence(timeout: 8), app.debugDescription)

        tapVisibleLivePlaybackButton("playback-close", in: app)
        var closed = try await state(url)
        for _ in 0..<50 where closed.lifecycle.last != "close:beta" {
            try await Task.sleep(for: .milliseconds(100))
            closed = try await state(url)
        }
        XCTAssertEqual(closed.lifecycle, retuned + ["stop:beta", "close:beta"])
        XCTAssertTrue(closed.favoriteChanges.isEmpty)
        XCTAssertEqual(closed.recordingWrites, 0)
        XCTAssertEqual(closed.invalidRequests, 0)
    }

    @MainActor
    func testPlayerGuideProviderCategoriesKeepTheCurrentChannelPlaying() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_LIVE_GUIDE_EXTRA_CATEGORIES_URL"],
              let url = URL(string: address), url.host() == "127.0.0.1" else {
            throw XCTSkip("Run with the provider-marked rolling HLS guide fixture.")
        }
        let provider = environment["MOONFIN_LIVE_GUIDE_EXTRA_CATEGORIES_PROVIDER"] == "emby" ? "Emby" : "Jellyfin"
        continueAfterFailure = false
        let app = launchHome(provider: provider, address: address)
        openLiveTV(in: app)
        tap(app.buttons["Program Guide"])
        chooseStandaloneGuideGrid(in: app)
        let filterID = "liveGuide.standalone.filter"
        let grid = app.scrollViews["liveGuide.standalone.schedule"]
        let alpha = grid.buttons["liveGuide.channel.alpha"]
        let beta = grid.buttons["liveGuide.channel.beta"]

        XCTAssertTrue(alpha.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(beta.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(guideFilterIsSelected("All", identifier: filterID, in: app), app.debugDescription)
        XCTAssertTrue(grid.buttons["Beta Sports News Kids Premiere, Beta Channel"].exists)

        let initial = try await state(url)
        let windows = try XCTUnwrap(initial.guideWindows)
        XCTAssertEqual(windows.map(\.channels), [["alpha", "beta"]])
        XCTAssertTrue(initial.lifecycle.isEmpty)

        selectGuideFilter("Premiere", identifier: filterID, in: app)
        XCTAssertTrue(alpha.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(beta.waitForNonExistence(timeout: 8), "A title or IsNew must not imply Premiere. \(app.debugDescription)")
        XCTAssertTrue(grid.buttons["Alpha Program, Alpha Channel"].exists)
        if app.frame.width < 500 {
            let segments = app.segmentedControls[filterID]
            XCTAssertFalse(segments.exists && segments.isHittable,
                           "The complete category picker should fit on a compact iPhone as a native menu.")
        }

        selectGuideFilter("Sports", identifier: filterID, in: app)
        XCTAssertTrue(alpha.exists)
        XCTAssertTrue(beta.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(grid.buttons["Alpha Program, Alpha Channel"].exists)

        selectGuideFilter("News", identifier: filterID, in: app)
        XCTAssertTrue(alpha.exists)
        XCTAssertTrue(beta.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(grid.buttons["Alpha Upcoming, Alpha Channel"].exists)
        XCTAssertTrue(grid.buttons["liveGuide.filtered.alpha.alpha-program"].exists)

        selectGuideFilter("Kids", identifier: filterID, in: app)
        XCTAssertTrue(beta.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(alpha.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(grid.buttons["Beta Upcoming, Beta Channel"].exists)
        XCTAssertTrue(grid.buttons["liveGuide.filtered.beta.beta-program"].exists)

        selectGuideFilter("All", identifier: filterID, in: app)
        XCTAssertTrue(alpha.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(beta.waitForExistence(timeout: 8), app.debugDescription)
        let browsed = try await state(url)
        XCTAssertEqual(browsed.guideWindows, windows)
        XCTAssertTrue(browsed.lifecycle.isEmpty)
        XCTAssertTrue(browsed.favoriteChanges.isEmpty)
        XCTAssertEqual(browsed.recordingWrites, 0)
        XCTAssertEqual(browsed.invalidRequests, 0)

        tap(app.navigationBars["Program Guide"].buttons["BackButton"])
        watchAlpha(in: app)
        tapVisibleLivePlaybackButton("playback.liveGuide", in: app)
        let playerFilterID = "liveGuide.filter"
        let playerGrid = app.scrollViews["liveGuide.schedule"]
        let current = app.buttons["playback.guide.current"]
        let alphaTuner = ["prepare:alpha", "start:alpha"]
        XCTAssertTrue(current.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(current.label.contains("Alpha Program"))
        XCTAssertTrue(playerGrid.buttons["liveGuide.channel.beta"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(guideFilterIsSelected("All", identifier: playerFilterID, in: app), app.debugDescription)

        var playing = try await state(url)
        for _ in 0..<50 where playing.lifecycle != alphaTuner || (playing.media["alpha"] ?? 0) == 0 {
            try await Task.sleep(for: .milliseconds(100))
            playing = try await state(url)
        }
        XCTAssertEqual(playing.lifecycle, alphaTuner)
        XCTAssertGreaterThan(playing.media["alpha"] ?? 0, 0)
        XCTAssertEqual(playing.guideWindows?.last?.channels, ["alpha", "beta"])

        selectGuideFilter("Kids", identifier: playerFilterID, in: app)
        XCTAssertTrue(playerGrid.buttons["liveGuide.channel.beta"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(playerGrid.buttons["liveGuide.channel.alpha"].waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(playerGrid.buttons["Beta Upcoming, Beta Channel"].exists)
        XCTAssertTrue(current.label.contains("Alpha Program"))

        let kidsGuide = XCTAttachment(screenshot: app.screenshot())
        kidsGuide.name = "Kids guide with Alpha still playing"
        kidsGuide.lifetime = .keepAlways
        add(kidsGuide)

        let filteredWhilePlaying = try await state(url)
        XCTAssertEqual(filteredWhilePlaying.guideWindows, playing.guideWindows)
        XCTAssertEqual(filteredWhilePlaying.lifecycle, alphaTuner)
        XCTAssertGreaterThan(filteredWhilePlaying.media["alpha"] ?? 0, playing.media["alpha"] ?? 0)
        XCTAssertEqual(filteredWhilePlaying.media["beta"], 0)
        XCTAssertTrue(filteredWhilePlaying.favoriteChanges.isEmpty)
        XCTAssertEqual(filteredWhilePlaying.recordingWrites, 0)
        XCTAssertEqual(filteredWhilePlaying.invalidRequests, 0)

        tap(app.buttons["playback.guide.close"])
        tapVisibleLivePlaybackButton("playback-close", in: app)
        var closed = try await state(url)
        for _ in 0..<50 where closed.lifecycle.last != "close:alpha" {
            try await Task.sleep(for: .milliseconds(100))
            closed = try await state(url)
        }
        XCTAssertEqual(closed.lifecycle, alphaTuner + ["stop:alpha", "close:alpha"])
        XCTAssertEqual(closed.media["beta"], 0)
        XCTAssertTrue(closed.favoriteChanges.isEmpty)
        XCTAssertEqual(closed.recordingWrites, 0)
        XCTAssertEqual(closed.invalidRequests, 0)
    }

    @MainActor
    func testStandalonePortraitGuideDefaultsToNowAndNextAndRemembersGridPerProfile() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let firstAddress = environment["MOONFIN_GUIDE_NOW_NEXT_FIRST_URL"],
              let secondAddress = environment["MOONFIN_GUIDE_NOW_NEXT_SECOND_URL"],
              let firstURL = URL(string: firstAddress), firstURL.host() == "127.0.0.1", let firstPort = firstURL.port,
              let secondURL = URL(string: secondAddress), secondURL.host() == "127.0.0.1", firstURL != secondURL else {
            throw XCTSkip("Run with separate authorized first and second guide fixtures.")
        }
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = launchHome(provider: "Jellyfin", address: firstAddress)
        openLiveTV(in: app)
        tap(app.buttons["Program Guide"])
        let layout = app.buttons["liveGuide.standalone.layout"]
        let alpha = app.buttons["liveGuide.nowNext.alpha"]
        let beta = app.buttons["liveGuide.nowNext.beta"]
        let grid = app.scrollViews["liveGuide.standalone.schedule"]
        XCTAssertTrue(layout.waitForExistence(timeout: 8),
                      "The portrait guide should offer the saved Grid / Now & Next choice. \(app.debugDescription)")
        XCTAssertEqual(layout.value as? String, "Now and Next")
        XCTAssertFalse(grid.exists)
        XCTAssertTrue(alpha.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(beta.waitForExistence(timeout: 8), app.debugDescription)
        let digest = beta.label + " " + (beta.value as? String ?? "")
        XCTAssertTrue(digest.contains("101.2"))
        XCTAssertTrue(digest.contains("Beta Channel"))
        XCTAssertTrue(digest.contains("Beta Program · Evening News from the Local Studio (S2:E3)"))
        XCTAssertTrue(digest.contains("Beta Upcoming · Night Edition (S2:E4)"))
        XCTAssertFalse(digest.contains("Expired"))

        let initial = try await state(firstURL)
        let windows = try XCTUnwrap(initial.guideWindows)
        XCTAssertEqual(windows.map(\.channels), [["alpha", "beta"]])
        XCTAssertTrue(initial.lifecycle.isEmpty)
        let cardList = XCTAttachment(screenshot: app.screenshot())
        cardList.name = "Portrait guide with channel numbers, current and upcoming schedule"
        cardList.lifetime = .keepAlways
        add(cardList)

        tap(layout)
        XCTAssertTrue(grid.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(layout.value as? String, "Guide Timeline")
        XCTAssertFalse(beta.exists)
        XCTAssertTrue(grid.buttons["liveGuide.channel.beta"].exists)
        XCTAssertTrue(grid.buttons["Beta Program · Evening News from the Local Studio (S2:E3), Beta Channel"].exists)

        tap(layout)
        XCTAssertTrue(beta.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(layout.value as? String, "Now and Next")
        let browsed = try await state(firstURL)
        XCTAssertEqual(browsed.guideWindows, windows)
        XCTAssertTrue(browsed.lifecycle.isEmpty)

        var revoke = URLRequest(url: firstURL.appending(path: "fixture/revoke-beta"))
        revoke.httpMethod = "POST"
        let (_, revocation) = try await URLSession.shared.data(for: revoke)
        XCTAssertEqual((revocation as? HTTPURLResponse)?.statusCode, 204)
        tap(beta)
        let denied = app.alerts["Live TV Channel"]
        XCTAssertTrue(denied.waitForExistence(timeout: 8), app.debugDescription)
        tap(denied.buttons["OK"])
        XCTAssertTrue(beta.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(alpha.exists)
        let refused = try await state(firstURL)
        XCTAssertTrue(refused.lifecycle.isEmpty)
        XCTAssertEqual(refused.guideWindows?.last?.channels, ["alpha"])

        tap(alpha)
        tapVisibleLivePlaybackButton("playback.liveGuide", in: app)
        let playerGrid = app.scrollViews["liveGuide.schedule"]
        let preview = app.buttons["playback.guide.current"]
        XCTAssertTrue(playerGrid.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(preview.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(preview.label.contains("Alpha Program"))
        let playerGuide = XCTAttachment(screenshot: app.screenshot())
        playerGuide.name = "The live player keeps its grid while the underlying guide uses Now and Next"
        playerGuide.lifetime = .keepAlways
        add(playerGuide)
        XCTAssertFalse(layout.isHittable, "A playback guide must not offer the standalone layout control. \(app.debugDescription)")
        XCTAssertFalse(alpha.isHittable, "A playback guide must not expose standalone cards for tuning. \(app.debugDescription)")
        var playing = try await state(firstURL)
        for _ in 0..<50 where playing.lifecycle.last != "start:alpha" || (playing.media["alpha"] ?? 0) == 0 {
            try await Task.sleep(for: .milliseconds(100))
            playing = try await state(firstURL)
        }
        let tuner = ["prepare:alpha", "start:alpha"]
        XCTAssertEqual(playing.lifecycle, tuner)
        XCTAssertGreaterThan(playing.media["alpha"] ?? 0, 0)
        XCTAssertEqual(playing.media["beta"], 0)
        tap(app.buttons["playback.guide.close"])
        tapVisibleLivePlaybackButton("playback-close", in: app)
        XCTAssertTrue(alpha.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(layout.value as? String, "Now and Next")
        tap(layout)
        XCTAssertTrue(grid.waitForExistence(timeout: 8), app.debugDescription)

        app.terminate()
        let second = launchHome(provider: "Jellyfin", address: secondAddress)
        openLiveTV(in: second)
        tap(second.buttons["Program Guide"])
        let independent = second.buttons["liveGuide.nowNext.beta"]
        XCTAssertTrue(independent.waitForExistence(timeout: 8), second.debugDescription)
        XCTAssertTrue(independent.label.contains("Independent Beta Channel"))
        XCTAssertEqual(second.buttons["liveGuide.standalone.layout"].value as? String, "Now and Next")
        let secondState = try await state(secondURL)
        XCTAssertTrue(secondState.lifecycle.isEmpty)
        XCTAssertEqual(secondState.guideWindows?.map(\.channels), [["alpha", "beta"]])
        XCTAssertEqual(secondState.invalidRequests, 0)

        second.terminate()
        app.launch()
        let firstProfile = "Guide First Fixture \(firstPort)"
        tap(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", firstProfile)).firstMatch)
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 15), app.debugDescription)
        openLiveTV(in: app)
        tap(app.buttons["Program Guide"])
        XCTAssertTrue(grid.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(layout.value as? String, "Guide Timeline")
        XCTAssertFalse(alpha.exists)
        XCTAssertFalse(grid.buttons["liveGuide.channel.beta"].exists)

        let finished = try await state(firstURL)
        XCTAssertEqual(finished.lifecycle, tuner + ["stop:alpha", "close:alpha"])
        XCTAssertEqual(finished.guideWindows?.map(\.channels), [["alpha", "beta"], ["alpha"], ["alpha"], ["alpha"]])
        XCTAssertEqual(finished.invalidRequests, 0)
        XCTAssertEqual(finished.recordingWrites, 0)
        XCTAssertTrue(finished.favoriteChanges.isEmpty)
    }

    // test/livetv/guide_dialog_test.dart allows the exact existing rule to be canceled from its airing.
    @MainActor
    func testStockJellyfinStandaloneGuideCancelsTheExactSeriesRuleAndRefreshesItsAirings() async throws {
        try await runStandaloneGuideSeriesFixture(.cancel)
    }

    // test/livetv/guide_dialog_test.dart opens the selected rule's Series Settings from the Guide.
    @MainActor
    func testStockJellyfinStandaloneGuideSeriesSaveRefreshesTheExactAiringAndGuide() async throws {
        try await runStandaloneGuideSeriesFixture(.edit)
    }

    // test/livetv/guide_dialog_test.dart keeps a one-time Record action on an unfinished skipped airing.
    @MainActor
    func testStockJellyfinStandaloneGuideRecordsOnlyTheExactSkippedFutureAiring() async throws {
        try await runStandaloneGuideSeriesFixture(.recordSkipped)
    }

    // The pinned Guide View Model creates the selected Program's timer and refreshes the current Guide.
    @MainActor
    func testStockJellyfinStandaloneGuideRecordsOnlyTheExactOrdinaryFutureAiring() async throws {
        try await runStandaloneGuideSeriesFixture(.recordOrdinary)
    }

    // The pinned Guide's Record Series chooser creates one rule for the exact selected airing.
    @MainActor
    func testStockJellyfinStandaloneGuideCreatesOnlyTheChosenFutureSeriesRules() async throws {
        try await runStandaloneGuideSeriesFixture(.createSeries)
    }

    // The same pinned chooser also creates a rule while the selected episode is airing.
    @MainActor
    func testStockJellyfinStandaloneGuideCreatesOnlyTheChosenCurrentSeriesRules() async throws {
        try await runStandaloneGuideSeriesFixture(.createSeries, forCurrentAiring: true)
    }

    private enum StandaloneGuideSeriesScenario {
        case cancel, edit, recordSkipped, recordOrdinary, createSeries
    }

    @MainActor
    private func runStandaloneGuideSeriesFixture(_ scenario: StandaloneGuideSeriesScenario, forCurrentAiring: Bool = false) async throws {
        struct Stock: Decodable {
            struct Airing: Decodable {
                let title: String
                let episode: String?
                let program: String
                let excludedTimer: String?
            }

            let selected: Airing
            let sibling: Airing
            let other: Airing
            let single: Airing
            let ordinary: Airing?
            let createNew: Airing?
            let createAll: Airing?
            let createNotRecorded: Airing?
            let rule: String
            let skipped: Bool?
            let edits: Bool?
            let recordsSkipped: Bool?
            let recordsOrdinary: Bool?
            let createsSeries: Bool?
            let createsCurrentSeries: Bool?
        }
        struct Receipt: Decodable {
            struct Event: Decodable {
                let method: String
                let path: String
                let status: Int
                let authorized: Bool
            }

            let reads: [Event]
            let writes: [Event]
            struct Edit: Decodable {
                let path: String
                let status: Int
                let authorized: Bool
                let newOnly: Bool
            }

            struct GuideRead: Decodable {
                let path: String
                let status: Int
                let authorized: Bool
                let afterEdits: Int
            }

            let playback: [Event]
            let edits: [Edit]?
            let guideReads: [GuideRead]?

            struct RecordingRead: Decodable {
                let path: String
                let status: Int
                let authorized: Bool
                let afterWrites: Int
            }

            struct Reactivation: Decodable {
                let program: String
                let status: Int
                let authorized: Bool
            }

            let recordingReads: [RecordingRead]?
            let reactivations: [Reactivation]?

            struct Creation: Decodable {
                let program: String
                let status: Int
                let authorized: Bool
                let newOnly: Bool
                let skipRecorded: Bool
            }

            let creations: [Creation]?
        }

        let env = ProcessInfo.processInfo.environment
        guard let address = env["MOONFIN_GUIDE_SERIES_CANCEL_URL"].flatMap(URL.init(string:)), address.host == "127.0.0.1",
              let key = env["MOONFIN_GUIDE_SERIES_CANCEL_KEY"], let password = env["MOONFIN_GUIDE_SERIES_CANCEL_PASSWORD"],
              let raw = env["MOONFIN_GUIDE_SERIES_CANCEL_STOCK"] else {
            throw XCTSkip("Run with the stock Jellyfin standalone Guide series-rule cancellation fixture.")
        }
        let stock = try JSONDecoder().decode(Stock.self, from: Data(raw.utf8))
        guard (stock.edits == true) == (scenario == .edit),
              (stock.recordsSkipped == true) == (scenario == .recordSkipped),
              (stock.recordsOrdinary == true) == (scenario == .recordOrdinary),
              (stock.createsSeries == true) == (scenario == .createSeries),
              (stock.createsCurrentSeries == true) == forCurrentAiring else {
            throw XCTSkip("Run with the matching standalone Jellyfin Guide series fixture scenario.")
        }
        let rulePath = "/LiveTv/SeriesTimers/" + stock.rule
        let programPath = "/LiveTv/Programs/" + stock.selected.program

        func receipt(_ phase: String = "state", method: String = "GET") async throws -> Receipt {
            var request = URLRequest(url: address.appending(path: "fixture/" + phase))
            request.httpMethod = method
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }

        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = launchHome(provider: "Jellyfin", address: address.absoluteString,
                             username: "dvr-viewer", password: password)
        defer { app.terminate() }
        let libraries = app.navigationBars["Libraries"]
        let libraryTab = app.tabBars.buttons["Libraries"].firstMatch
        XCTAssertTrue(libraryTab.waitForExistence(timeout: 8), app.debugDescription)
        for _ in 0..<3 where !libraries.exists {
            let window = app.windows.firstMatch
            let frame = libraryTab.frame
            window.coordinate(withNormalizedOffset: .zero).withOffset(
                CGVector(dx: frame.midX - window.frame.minX, dy: frame.midY - window.frame.minY)
            ).tap()
            if libraries.waitForExistence(timeout: 2) { break }
        }
        XCTAssertTrue(libraries.exists, app.debugDescription)
        tap(app.buttons["Live TV"].firstMatch)
        tap(app.buttons["Program Guide"])
        chooseStandaloneGuideGrid(in: app)

        let guide = app.scrollViews["liveGuide.standalone.schedule"]
        let cancelSeries = app.buttons["liveGuide.standalone.cancelSeriesRecording"].firstMatch
        let confirm = app.buttons["liveGuide.standalone.confirmCancelSeriesRecording"].firstMatch
        let cancelSingle = app.buttons["liveGuide.standalone.cancelRecording"].firstMatch
        let settings = app.buttons["Series Settings"].firstMatch
        let skipped = stock.skipped == true
        let skipStatus = app.staticTexts["liveGuide.standalone.seriesSkippedAiring"].firstMatch
        let record = app.buttons["Record"].firstMatch

        func open(_ airing: Stock.Airing) -> XCUIElement {
            let predicate = NSPredicate(format: "label BEGINSWITH %@", airing.title)
            let airingPredicate = airing.episode.map {
                NSCompoundPredicate(andPredicateWithSubpredicates: [predicate, NSPredicate(format: "label CONTAINS %@", $0)])
            } ?? predicate
            let card = guide.buttons.matching(airingPredicate).firstMatch
            XCTAssertTrue(card.waitForExistence(timeout: 8), app.debugDescription)
            // Exclude the Guide's pinned channel rail before tapping a partially visible airing.
            var viewport = guide.frame
            viewport.origin.x += 122
            viewport.size.width -= 130
            let window = app.windows.firstMatch
            func point(_ x: CGFloat, _ y: CGFloat) -> XCUICoordinate {
                window.coordinate(withNormalizedOffset: .zero).withOffset(
                    CGVector(dx: x - window.frame.minX, dy: y - window.frame.minY)
                )
            }
            let visibleWidth = scenario == .createSeries ? min(22, max(8, card.frame.width - 1)) : 22
            var visible = card.frame.intersection(viewport)
            for _ in 0..<5 where visible.isNull || visible.width < visibleWidth {
                let center = card.frame.midX
                let delta = min(150, max(-150, center - viewport.midX))
                let start = point(viewport.midX + delta / 2, card.frame.midY)
                let end = point(viewport.midX - delta / 2, card.frame.midY)
                start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.2)
                visible = card.frame.intersection(viewport)
            }
            XCTAssertFalse(visible.isNull, app.debugDescription)
            XCTAssertGreaterThanOrEqual(visible.width, visibleWidth, app.debugDescription)
            point(visible.midX, visible.midY).tap()
            let navigation = app.navigationBars[airing.title].firstMatch
            XCTAssertTrue(navigation.waitForExistence(timeout: 8), app.debugDescription)
            return navigation
        }

        func back(_ details: XCUIElement) {
            let button = details.buttons["BackButton"].firstMatch
            tap(button.exists ? button : details.buttons.firstMatch)
            XCTAssertTrue(guide.waitForExistence(timeout: 8), app.debugDescription)
        }

        if scenario == .edit {
            let seriesSettings = app.navigationBars["Series Settings"].firstMatch
            let episodes = app.buttons["dvr.series.episodes"].firstMatch
            let save = app.buttons["dvr.series.save"].firstMatch

            func changeEpisodes(from original: String, to desired: String) {
                tap(settings)
                XCTAssertTrue(seriesSettings.waitForExistence(timeout: 8), app.debugDescription)
                XCTAssertTrue(episodes.waitForExistence(timeout: 8), app.debugDescription)
                XCTAssertEqual(episodes.value as? String, original, app.debugDescription)
                XCTAssertFalse(save.isEnabled, app.debugDescription)
                tap(episodes)
                tap(app.buttons[desired].firstMatch)
                XCTAssertTrue(save.waitForExistence(timeout: 8), app.debugDescription)
                XCTAssertTrue(save.isEnabled, app.debugDescription)
            }

            func expectSchedule(_ scheduled: Bool) {
                if scheduled {
                    XCTAssertTrue(cancelSingle.waitForExistence(timeout: 10), app.debugDescription)
                    XCTAssertFalse(skipStatus.exists || record.exists, app.debugDescription)
                } else {
                    XCTAssertTrue(skipStatus.waitForExistence(timeout: 10), app.debugDescription)
                    XCTAssertTrue(record.exists, app.debugDescription)
                    XCTAssertFalse(cancelSingle.exists, app.debugDescription)
                }
                XCTAssertTrue(settings.exists && cancelSeries.exists, app.debugDescription)
            }

            func expectVerified(_ count: Int, newOnly: Bool) async throws {
                var state = try await receipt()
                func sawGuideRefresh(_ receipt: Receipt) -> Bool {
                    receipt.guideReads?.contains {
                        $0.path == "/LiveTv/Programs" && $0.afterEdits == count
                            && $0.authorized && $0.status == 200
                    } == true
                }
                for _ in 0..<30 where !sawGuideRefresh(state) {
                    try await Task.sleep(for: .milliseconds(200))
                    state = try await receipt()
                }
                XCTAssertTrue(sawGuideRefresh(state))
                let edits = try XCTUnwrap(state.edits)
                XCTAssertEqual(edits.count, count)
                let edit = try XCTUnwrap(edits.last)
                XCTAssertEqual(edit.path, rulePath)
                XCTAssertEqual(edit.status, 204)
                XCTAssertTrue(edit.authorized)
                XCTAssertEqual(edit.newOnly, newOnly)
                XCTAssertEqual(state.writes.count, count)
                XCTAssertTrue(state.playback.isEmpty)
                let reads = try XCTUnwrap(state.guideReads).filter {
                    $0.afterEdits == count && $0.authorized && $0.status == 200
                }
                XCTAssertTrue(reads.contains { $0.path == rulePath })
                XCTAssertTrue(reads.contains { $0.path == programPath })
            }

            let selected = open(stock.selected)
            expectSchedule(false)
            changeEpisodes(from: "New Episodes Only", to: "All Episodes")
            let settingsBack = seriesSettings.buttons["BackButton"].firstMatch
            tap(settingsBack.exists ? settingsBack : seriesSettings.buttons.firstMatch)
            XCTAssertTrue(selected.waitForExistence(timeout: 8), app.debugDescription)
            expectSchedule(false)
            let abandoned = try await receipt()
            XCTAssertTrue(abandoned.writes.isEmpty && abandoned.playback.isEmpty)

            changeEpisodes(from: "New Episodes Only", to: "All Episodes")
            _ = try await receipt("deny-program", method: "POST")
            tap(save)
            let refused = app.alerts["Series Recording"]
            XCTAssertTrue(refused.waitForExistence(timeout: 8), app.debugDescription)
            tap(refused.buttons["OK"])
            XCTAssertTrue(seriesSettings.exists && save.isEnabled, app.debugDescription)
            let denied = try await receipt()
            XCTAssertTrue(denied.writes.isEmpty && denied.playback.isEmpty)
            XCTAssertTrue(denied.reads.contains { $0.path == programPath && $0.status == 403 && $0.authorized })

            _ = try await receipt("allow-program", method: "POST")
            tap(save)
            XCTAssertTrue(seriesSettings.waitForNonExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(selected.exists, app.debugDescription)
            expectSchedule(true)
            back(selected)
            try await expectVerified(1, newOnly: false)

            let refreshed = open(stock.selected)
            expectSchedule(true)
            changeEpisodes(from: "All Episodes", to: "New Episodes Only")
            tap(save)
            XCTAssertTrue(seriesSettings.waitForNonExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(refreshed.exists, app.debugDescription)
            expectSchedule(false)
            back(refreshed)
            try await expectVerified(2, newOnly: true)

            let reopened = open(stock.selected)
            expectSchedule(false)
            back(reopened)
            let premiere = open(stock.sibling)
            expectSchedule(true)
            back(premiere)
            let related = open(stock.other)
            expectSchedule(true)
            back(related)
            _ = open(stock.single)
            XCTAssertTrue(cancelSingle.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertFalse(cancelSeries.exists || skipStatus.exists, app.debugDescription)
            let final = try await receipt()
            XCTAssertEqual(final.writes.count, 2)
            XCTAssertTrue(final.playback.isEmpty)
            return
        }

        if scenario == .createSeries {
            let createNew = try XCTUnwrap(stock.createNew)
            let createAll = try XCTUnwrap(stock.createAll)
            let createNotRecorded = try XCTUnwrap(stock.createNotRecorded)
            let recordSeries = app.buttons["Record Series"].firstMatch
            let newOnlyChoice = app.buttons["New Episodes Only"].firstMatch
            let allChoice = app.buttons["All Episodes"].firstMatch
            let notRecordedChoice = app.buttons["Episodes Not Already Recorded"].firstMatch

            func openChoices() {
                tap(recordSeries)
                XCTAssertTrue(newOnlyChoice.waitForExistence(timeout: 8), app.debugDescription)
                XCTAssertTrue(allChoice.exists && notRecordedChoice.exists, app.debugDescription)
            }

            func expectSeries(scheduled: Bool) {
                XCTAssertTrue(cancelSeries.waitForExistence(timeout: 10), app.debugDescription)
                XCTAssertFalse(recordSeries.exists, app.debugDescription)
                XCTAssertTrue(settings.exists, app.debugDescription)
                if scheduled {
                    XCTAssertTrue(cancelSingle.exists, app.debugDescription)
                    XCTAssertFalse(skipStatus.exists, app.debugDescription)
                    if forCurrentAiring {
                        XCTAssertTrue(app.staticTexts["Recording in Progress"].waitForExistence(timeout: 10),
                                      app.debugDescription)
                    }
                } else {
                    XCTAssertTrue(skipStatus.waitForExistence(timeout: 8), app.debugDescription)
                    XCTAssertTrue(record.exists, app.debugDescription)
                    XCTAssertFalse(cancelSingle.exists, app.debugDescription)
                }
            }

            func verifyCreation(_ airing: Stock.Airing, count: Int, newOnly: Bool, skipRecorded: Bool,
                                scheduled: Bool, details: XCUIElement) async throws {
                expectSeries(scheduled: scheduled)
                XCTAssertTrue(details.exists, app.debugDescription)
                back(details)
                var state = try await receipt()
                func sawGuideRefresh(_ snapshot: Receipt) -> Bool {
                    snapshot.recordingReads?.contains {
                        $0.path == "/LiveTv/Programs" && $0.afterWrites == count && $0.authorized && $0.status == 200
                    } == true
                }
                for _ in 0..<30 where !sawGuideRefresh(state) {
                    try await Task.sleep(for: .milliseconds(200))
                    state = try await receipt()
                }
                XCTAssertTrue(sawGuideRefresh(state))
                XCTAssertEqual(state.writes.count, count)
                XCTAssertEqual(state.creations?.count, count)
                let write = try XCTUnwrap(state.creations?.last)
                XCTAssertEqual(write.program, airing.program)
                XCTAssertTrue(write.status == 204 && write.authorized)
                XCTAssertEqual(write.newOnly, newOnly)
                XCTAssertEqual(write.skipRecorded, skipRecorded)
                XCTAssertTrue(state.playback.isEmpty)
                let path = "/LiveTv/Programs/" + airing.program
                let reads = try XCTUnwrap(state.recordingReads).filter { $0.authorized && $0.status == 200 }
                let beforeReadPaths = Set(reads.filter { $0.afterWrites == count - 1 }.map(\.path))
                XCTAssertTrue(Set(["/Users/Me", "/LiveTv/Timers/Defaults", path]).isSubset(of: beforeReadPaths))
                let afterReadPaths = reads.filter { $0.afterWrites == count }.map(\.path)
                XCTAssertTrue(afterReadPaths.contains(path))
                XCTAssertTrue(afterReadPaths.contains { $0.hasPrefix("/LiveTv/SeriesTimers/") })
                let reopened = open(airing)
                expectSeries(scheduled: scheduled)
                back(reopened)
            }

            let initial = open(createNew)
            XCTAssertTrue(recordSeries.exists && record.exists, app.debugDescription)
            XCTAssertFalse(cancelSeries.exists || cancelSingle.exists || settings.exists, app.debugDescription)
            openChoices()
            let cancelChoice = app.buttons["Cancel"].firstMatch
            if cancelChoice.exists {
                tap(cancelChoice)
            } else {
                app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.67)).tap()
            }
            XCTAssertTrue(newOnlyChoice.waitForNonExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(initial.exists && recordSeries.exists, app.debugDescription)
            back(initial)
            let passive = try await receipt()
            XCTAssertTrue(passive.writes.isEmpty && passive.playback.isEmpty)
            XCTAssertFalse(try XCTUnwrap(passive.recordingReads).contains { $0.path == "/LiveTv/Timers/Defaults" })

            let newDetails = open(createNew)
            _ = try await receipt("deny-program", method: "POST")
            openChoices()
            tap(newOnlyChoice)
            let refused = app.alerts["Recording"]
            XCTAssertTrue(refused.waitForExistence(timeout: 8), app.debugDescription)
            tap(refused.buttons["OK"])
            XCTAssertTrue(refused.waitForNonExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(newDetails.exists && recordSeries.exists, app.debugDescription)
            XCTAssertFalse(cancelSeries.exists, app.debugDescription)
            let denied = try await receipt()
            XCTAssertTrue(denied.writes.isEmpty && denied.playback.isEmpty)
            XCTAssertTrue(try XCTUnwrap(denied.recordingReads).contains {
                $0.path == "/LiveTv/Programs/" + createNew.program && $0.status == 403 && $0.authorized
            })

            _ = try await receipt("allow-program", method: "POST")
            openChoices()
            tap(newOnlyChoice)
            try await verifyCreation(createNew, count: 1, newOnly: true, skipRecorded: true, scheduled: false, details: newDetails)

            let allDetails = open(createAll)
            XCTAssertFalse(cancelSingle.exists, app.debugDescription)
            openChoices()
            tap(allChoice)
            try await verifyCreation(createAll, count: 2, newOnly: false, skipRecorded: false, scheduled: true, details: allDetails)

            let notRecordedDetails = open(createNotRecorded)
            XCTAssertTrue(cancelSingle.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertFalse(cancelSeries.exists, app.debugDescription)
            openChoices()
            tap(notRecordedChoice)
            try await verifyCreation(createNotRecorded, count: 3, newOnly: false, skipRecorded: true, scheduled: true,
                                     details: notRecordedDetails)
            let unrelated = open(stock.single)
            XCTAssertTrue(cancelSingle.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertFalse(cancelSeries.exists, app.debugDescription)
            back(unrelated)
            _ = open(stock.other)
            XCTAssertTrue(cancelSeries.waitForExistence(timeout: 8), app.debugDescription)
            let final = try await receipt()
            XCTAssertEqual(final.writes.count, 3)
            XCTAssertTrue(final.playback.isEmpty)
            return
        }

        if scenario == .recordOrdinary {
            let ordinary = try XCTUnwrap(stock.ordinary)
            let exactProgramPath = "/LiveTv/Programs/" + ordinary.program
            let defaultsPath = "/LiveTv/Timers/Defaults"

            func expectOrdinaryAiring(scheduled: Bool) {
                if scheduled {
                    XCTAssertTrue(cancelSingle.waitForExistence(timeout: 10), app.debugDescription)
                    XCTAssertFalse(record.exists, app.debugDescription)
                } else {
                    XCTAssertTrue(record.waitForExistence(timeout: 8), app.debugDescription)
                    XCTAssertFalse(cancelSingle.exists, app.debugDescription)
                }
                XCTAssertFalse(skipStatus.exists || settings.exists || cancelSeries.exists, app.debugDescription)
            }

            let initial = open(ordinary)
            expectOrdinaryAiring(scheduled: false)
            back(initial)
            let passive = try await receipt()
            XCTAssertTrue(passive.writes.isEmpty && passive.playback.isEmpty)
            XCTAssertFalse(try XCTUnwrap(passive.recordingReads).contains { $0.path == defaultsPath })

            let details = open(ordinary)
            expectOrdinaryAiring(scheduled: false)
            _ = try await receipt("deny-program", method: "POST")
            tap(record)
            let refused = app.alerts["Recording"]
            XCTAssertTrue(refused.waitForExistence(timeout: 8), app.debugDescription)
            tap(refused.buttons["OK"])
            XCTAssertTrue(refused.waitForNonExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(details.exists, app.debugDescription)
            expectOrdinaryAiring(scheduled: false)
            let denied = try await receipt()
            XCTAssertTrue(denied.writes.isEmpty && denied.playback.isEmpty)
            XCTAssertTrue(try XCTUnwrap(denied.recordingReads).contains {
                $0.path == exactProgramPath && $0.status == 403 && $0.authorized
            })

            _ = try await receipt("allow-program", method: "POST")
            tap(record)
            expectOrdinaryAiring(scheduled: true)
            XCTAssertTrue(details.exists, app.debugDescription)
            let scheduled = try await receipt()
            XCTAssertEqual(scheduled.writes.count, 1)
            XCTAssertTrue(scheduled.playback.isEmpty)
            let write = try XCTUnwrap(scheduled.reactivations?.first)
            XCTAssertEqual(scheduled.reactivations?.count, 1)
            XCTAssertEqual(write.program, ordinary.program)
            XCTAssertTrue(write.status == 204 && write.authorized)
            let actionReads = try XCTUnwrap(scheduled.recordingReads)
                .dropFirst(try XCTUnwrap(denied.recordingReads).count).filter { $0.authorized && $0.status == 200 }
            let beforePaths = Set(actionReads.filter { $0.afterWrites == 0 }.map(\.path))
            XCTAssertTrue(Set(["/Users/Me", defaultsPath, exactProgramPath]).isSubset(of: beforePaths))
            let afterPaths = actionReads.filter { $0.afterWrites == 1 }.map(\.path)
            XCTAssertTrue(afterPaths.contains(exactProgramPath))
            XCTAssertEqual(afterPaths.filter { $0.hasPrefix("/LiveTv/Timers/") && $0 != defaultsPath }.count, 1)
            XCTAssertFalse(actionReads.contains { $0.path.hasPrefix("/LiveTv/SeriesTimers/") })
            back(details)

            var refreshed = try await receipt()
            func sawGuideRefresh(_ snapshot: Receipt) -> Bool {
                snapshot.recordingReads?.contains {
                    $0.path == "/LiveTv/Programs" && $0.afterWrites == 1 && $0.authorized && $0.status == 200
                } == true
            }
            for _ in 0..<30 where !sawGuideRefresh(refreshed) {
                try await Task.sleep(for: .milliseconds(200))
                refreshed = try await receipt()
            }
            XCTAssertTrue(sawGuideRefresh(refreshed))
            let reopened = open(ordinary)
            expectOrdinaryAiring(scheduled: true)
            back(reopened)

            let unrelated = open(stock.single)
            expectOrdinaryAiring(scheduled: true)
            back(unrelated)
            let sibling = open(stock.sibling)
            XCTAssertTrue(cancelSingle.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(cancelSeries.exists, app.debugDescription)
            back(sibling)
            let other = open(stock.other)
            XCTAssertTrue(cancelSingle.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(cancelSeries.exists, app.debugDescription)
            let final = try await receipt()
            XCTAssertEqual(final.writes.count, 1)
            XCTAssertTrue(final.playback.isEmpty)
            return
        }

        if scenario == .recordSkipped {
            let timerID = try XCTUnwrap(stock.selected.excludedTimer)
            let timerPath = "/LiveTv/Timers/" + timerID
            let defaultsPath = "/LiveTv/Timers/Defaults"
            let selected = open(stock.selected)
            XCTAssertTrue(skipStatus.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(record.exists && settings.exists && cancelSeries.exists, app.debugDescription)
            XCTAssertFalse(cancelSingle.exists, app.debugDescription)
            let before = try await receipt()
            XCTAssertTrue(before.writes.isEmpty && before.playback.isEmpty)
            XCTAssertFalse(try XCTUnwrap(before.recordingReads).contains { $0.path == defaultsPath })
            back(selected)

            let details = open(stock.selected)
            XCTAssertTrue(skipStatus.waitForExistence(timeout: 8), app.debugDescription)
            _ = try await receipt("deny-program", method: "POST")
            tap(record)
            let refused = app.alerts["Recording"]
            XCTAssertTrue(refused.waitForExistence(timeout: 8), app.debugDescription)
            tap(refused.buttons["OK"])
            XCTAssertTrue(refused.waitForNonExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(details.exists && record.exists && !cancelSingle.exists, app.debugDescription)
            let denied = try await receipt()
            XCTAssertTrue(denied.writes.isEmpty && denied.playback.isEmpty)
            XCTAssertTrue(try XCTUnwrap(denied.recordingReads).contains {
                $0.path == programPath && $0.status == 403 && $0.authorized
            })

            _ = try await receipt("allow-program", method: "POST")
            tap(record)
            XCTAssertTrue(cancelSingle.waitForExistence(timeout: 10), app.debugDescription)
            XCTAssertTrue(details.exists && settings.exists && cancelSeries.exists, app.debugDescription)
            XCTAssertFalse(skipStatus.exists || record.exists, app.debugDescription)
            let scheduled = try await receipt()
            let reactivations = try XCTUnwrap(scheduled.reactivations)
            XCTAssertEqual(reactivations.count, 1)
            let write = try XCTUnwrap(reactivations.first)
            XCTAssertEqual(write.program, stock.selected.program)
            XCTAssertTrue(write.status == 204 && write.authorized)
            XCTAssertEqual(scheduled.writes.count, 1)
            XCTAssertTrue(scheduled.playback.isEmpty)
            let actionReads = try XCTUnwrap(scheduled.recordingReads).dropFirst(try XCTUnwrap(denied.recordingReads).count)
            let authorizedReads = actionReads.filter { $0.authorized && $0.status == 200 }
            let prewritePaths = Set(authorizedReads.filter { $0.afterWrites == 0 }.map(\.path))
            XCTAssertTrue(Set(["/Users/Me", defaultsPath, programPath, rulePath]).isSubset(of: prewritePaths))
            let postwritePaths = Set(authorizedReads.filter { $0.afterWrites == 1 }.map(\.path))
            XCTAssertTrue(Set([programPath, rulePath, timerPath]).isSubset(of: postwritePaths))

            back(details)
            var refreshed = try await receipt()
            func sawGuideRefresh(_ snapshot: Receipt) -> Bool {
                snapshot.recordingReads?.contains {
                    $0.path == "/LiveTv/Programs" && $0.afterWrites == 1 && $0.authorized && $0.status == 200
                } == true
            }
            for _ in 0..<30 where !sawGuideRefresh(refreshed) {
                try await Task.sleep(for: .milliseconds(200))
                refreshed = try await receipt()
            }
            XCTAssertTrue(sawGuideRefresh(refreshed))
            let reopened = open(stock.selected)
            XCTAssertTrue(cancelSingle.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertFalse(record.exists || skipStatus.exists, app.debugDescription)
            back(reopened)
            let sibling = open(stock.sibling)
            XCTAssertTrue(cancelSingle.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertFalse(skipStatus.exists, app.debugDescription)
            back(sibling)
            let other = open(stock.other)
            XCTAssertTrue(cancelSingle.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(cancelSeries.exists, app.debugDescription)
            back(other)
            _ = open(stock.single)
            XCTAssertTrue(cancelSingle.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertFalse(cancelSeries.exists, app.debugDescription)
            let final = try await receipt()
            XCTAssertEqual(final.writes.count, 1)
            XCTAssertTrue(final.playback.isEmpty)
            return
        }

        if skipped {
            let sibling = open(stock.sibling)
            XCTAssertTrue(cancelSingle.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(cancelSeries.exists && settings.exists, app.debugDescription)
            XCTAssertFalse(skipStatus.exists, app.debugDescription)
            back(sibling)

            _ = try await receipt("deny-current", method: "POST")
            let unavailable = open(stock.selected)
            var rejected = try await receipt()
            for _ in 0..<20 where !rejected.reads.contains(where: {
                $0.path == rulePath && $0.status == 403 && $0.authorized
            }) {
                try await Task.sleep(for: .milliseconds(200))
                rejected = try await receipt()
            }
            XCTAssertTrue(rejected.reads.contains { $0.path == rulePath && $0.status == 403 && $0.authorized })
            XCTAssertFalse(skipStatus.exists, app.debugDescription)
            XCTAssertTrue(record.exists && !cancelSingle.exists, app.debugDescription)
            XCTAssertTrue(rejected.writes.isEmpty && rejected.playback.isEmpty)
            back(unavailable)
            _ = try await receipt("allow-current", method: "POST")
        }

        let selected = open(stock.selected)
        XCTAssertTrue(cancelSeries.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(cancelSingle.exists, !skipped, app.debugDescription)
        XCTAssertTrue(settings.exists, app.debugDescription)
        if skipped {
            XCTAssertTrue(skipStatus.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertEqual(skipStatus.label, "The series recording will skip this airing")
            XCTAssertTrue(record.exists, app.debugDescription)
            tap(settings)
            let settingsBar = app.navigationBars["Series Settings"].firstMatch
            XCTAssertTrue(settingsBar.waitForExistence(timeout: 8), app.debugDescription)
            let episodes = app.buttons["dvr.series.episodes"].firstMatch
            XCTAssertTrue(episodes.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertEqual(episodes.value as? String, "New Episodes Only", app.debugDescription)
            let backFromSettings = settingsBar.buttons["BackButton"].firstMatch
            tap(backFromSettings.exists ? backFromSettings : settingsBar.buttons.firstMatch)
            XCTAssertTrue(selected.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(skipStatus.waitForExistence(timeout: 8), app.debugDescription)
        }
        let initial = try await receipt()
        if skipped {
            XCTAssertTrue(initial.reads.contains { $0.path == rulePath && $0.status == 200 && $0.authorized })
            XCTAssertTrue(initial.reads.contains { $0.path == programPath && $0.status == 200 && $0.authorized })
        }
        tap(cancelSeries)
        XCTAssertTrue(confirm.waitForExistence(timeout: 8), app.debugDescription)
        let keep = app.buttons["Keep Series Recording"].firstMatch
        if keep.exists {
            tap(keep)
        } else {
            app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.67)).tap()
        }
        XCTAssertTrue(confirm.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(cancelSeries.exists && selected.exists, app.debugDescription)
        let dismissed = try await receipt()
        XCTAssertEqual(dismissed.reads.count, initial.reads.count)
        XCTAssertTrue(dismissed.writes.isEmpty && dismissed.playback.isEmpty)

        _ = try await receipt("deny-current", method: "POST")
        tap(cancelSeries)
        tap(confirm)
        let alert = app.alerts["Recording"]
        XCTAssertTrue(alert.waitForExistence(timeout: 8), app.debugDescription)
        tap(alert.buttons["OK"])
        XCTAssertTrue(cancelSeries.exists, app.debugDescription)
        XCTAssertEqual(cancelSingle.exists, !skipped, app.debugDescription)
        let denied = try await receipt()
        XCTAssertTrue(denied.reads.dropFirst(dismissed.reads.count).contains {
            $0.path == rulePath && $0.status == 403 && $0.authorized
        })
        XCTAssertTrue(denied.writes.isEmpty && denied.playback.isEmpty)

        _ = try await receipt("allow-current", method: "POST")
        tap(cancelSeries)
        tap(confirm)
        XCTAssertTrue(cancelSeries.waitForNonExistence(timeout: 12), app.debugDescription)
        XCTAssertTrue(selected.exists, app.debugDescription)
        XCTAssertFalse(settings.exists || skipStatus.exists, app.debugDescription)
        XCTAssertFalse(cancelSingle.exists, app.debugDescription)
        XCTAssertTrue(app.buttons["Record Series"].firstMatch.exists, app.debugDescription)
        let saved = try await receipt()
        XCTAssertEqual(saved.writes.count, 1)
        let write = try XCTUnwrap(saved.writes.first)
        XCTAssertEqual(write.method, "DELETE")
        XCTAssertEqual(write.path, rulePath)
        XCTAssertEqual(write.status, 204)
        XCTAssertTrue(write.authorized && saved.playback.isEmpty)
        let reads = Array(saved.reads.dropFirst(denied.reads.count))
        XCTAssertTrue(reads.contains { $0.path == "/Users/Me" && $0.authorized && $0.status == 200 })
        XCTAssertEqual(reads.filter { $0.path == rulePath && $0.authorized }.count, 2)
        XCTAssertEqual(reads.filter { $0.path == programPath && $0.authorized && $0.status == 200 }.count, 2)
        back(selected)

        let sibling = open(stock.sibling)
        XCTAssertFalse(cancelSeries.exists, app.debugDescription)
        XCTAssertFalse(cancelSingle.exists, app.debugDescription)
        back(sibling)
        let other = open(stock.other)
        XCTAssertTrue(cancelSeries.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(cancelSingle.exists, app.debugDescription)
        back(other)
        _ = open(stock.single)
        XCTAssertTrue(cancelSingle.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(cancelSeries.exists, app.debugDescription)

        let final = try await receipt()
        XCTAssertEqual(final.writes.count, 1)
        XCTAssertTrue(final.playback.isEmpty)
    }

    // Flutter's standalone landscape Guide shows the active programme between its filters and grid controls.
    @MainActor
    func testStockJellyfinIPadStandaloneGuidePreviewsTheExactAiringAcrossWidths() async throws {
        struct Fixture: Decodable {
            let selected: String
            let neighbor: String
            let viewer: String
            let channel: String
            let current: String
            let future: String
            let futureOverview: String
        }
        struct Receipt: Decodable {
            struct Read: Decodable, Equatable {
                let channels: [String]
                let start: String
                let end: String
                let viewer: String?
                let authorized: Bool
                let status: Int
            }
            struct Activity: Decodable { let status: Int }
            let ipadGuideReads: [Read]
            let ipadPreviewReads: [String]
            let ipadFavoriteWrites: [String]
            let prepares: [Activity]
            let events: [Activity]
            let segments: Int
            let recordingWrites: Int
        }

        let env = ProcessInfo.processInfo.environment
        guard UIDevice.current.userInterfaceIdiom == .pad, env["MOONFIN_IPAD_GUIDE_PREVIEW"] == "1",
              let url = env["MOONFIN_STANDALONE_GUIDE_WATCH_URL"].flatMap(URL.init(string:)), url.host == "127.0.0.1",
              let key = env["MOONFIN_STANDALONE_GUIDE_WATCH_KEY"], let password = env["MOONFIN_STANDALONE_GUIDE_WATCH_PASSWORD"],
              let raw = env["MOONFIN_STANDALONE_GUIDE_WATCH_AIRINGS"] else {
            throw XCTSkip("Run the dedicated stock Jellyfin iPad Guide preview fixture.")
        }
        let stock = try JSONDecoder().decode(Fixture.self, from: Data(raw.utf8))
        let device = XCUIDevice.shared
        continueAfterFailure = false
        device.orientation = .portrait
        let app = launchHome(provider: "Jellyfin", address: url.absoluteString,
                             username: "dvr-viewer", password: password)
        defer {
            app.terminate()
            device.orientation = .portrait
        }

        func until(_ predicate: @escaping () -> Bool, file: StaticString = #filePath, line: UInt = #line) {
            let waiting = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in predicate() }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [waiting], timeout: 10), .completed, app.debugDescription, file: file, line: line)
        }
        func receipt() async throws -> Receipt {
            var request = URLRequest(url: url.appending(path: "fixture/state"))
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }
        func record(_ label: String, guide: XCUIElement, preview: XCUIElement? = nil) {
            let text = "\(label) app: \(app.frame), guide: \(guide.frame), preview: \(preview.map { String(describing: $0.frame) } ?? "hidden")"
            print(text)
            let attachment = XCTAttachment(string: text)
            attachment.name = label
            attachment.lifetime = .keepAlways
            add(attachment)
        }

        device.orientation = .landscapeLeft
        until { app.frame.width > app.frame.height }
        let librariesTab = app.cells["rectangle.stack"].firstMatch
        XCTAssertTrue(librariesTab.waitForExistence(timeout: 10), app.debugDescription)
        librariesTab.tap()
        tap(app.buttons["Live TV"].firstMatch)
        tap(app.buttons["Program Guide"].firstMatch)

        let timeline = app.scrollViews["liveGuide.standalone.schedule"]
        let nowNext = app.scrollViews["liveGuide.standalone.nowNext"]
        let calendar = app.buttons["liveGuide.standalone.date"].firstMatch
        let filterID = "liveGuide.standalone.filter"
        let filter = guideFilterControl(filterID, in: app)
        let preview = app.descendants(matching: .any)["liveGuide.standalone.preview"].firstMatch
        let title = preview.staticTexts["liveGuide.standalone.preview.title"]
        let channel = preview.staticTexts["liveGuide.standalone.preview.channel"]
        let overview = preview.staticTexts["liveGuide.standalone.preview.overview"]
        let neighbor = timeline.buttons["liveGuide.channel." + stock.neighbor]
        let future = timeline.buttons[stock.future + ", " + stock.channel].firstMatch
        XCTAssertTrue(timeline.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(neighbor.waitForExistence(timeout: 8), app.debugDescription)
        selectGuideFilter("Favorites", identifier: filterID, in: app)
        until { preview.exists && title.label == stock.current && channel.exists && future.exists && !neighbor.exists }
        XCTAssertLessThanOrEqual(filter.frame.maxY, preview.frame.minY)
        XCTAssertLessThanOrEqual(preview.frame.maxY, calendar.frame.minY)
        XCTAssertLessThanOrEqual(calendar.frame.maxY, timeline.frame.minY)
        let window = calendar.value as? String
        XCTAssertNotNil(window)
        let initial = try await receipt()
        XCTAssertFalse(initial.ipadGuideReads.isEmpty)
        XCTAssertTrue(initial.ipadGuideReads.allSatisfy {
            $0.authorized && $0.viewer == stock.viewer && $0.status == 200
        })
        record("IPad Guide landscape", guide: timeline, preview: preview)

        tap(future)
        let details = app.navigationBars[stock.future]
        XCTAssertTrue(details.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.staticTexts[stock.futureOverview].exists)
        device.orientation = .portrait
        until { app.frame.width < app.frame.height && details.exists && app.staticTexts[stock.futureOverview].exists }
        tap(details.buttons["BackButton"].firstMatch)
        let favorite = nowNext.buttons["liveGuide.nowNext." + stock.selected]
        until { nowNext.exists && favorite.exists && !timeline.exists && !preview.exists }
        XCTAssertTrue(guideFilterIsSelected("Favorites", identifier: filterID, in: app))
        XCTAssertEqual(calendar.value as? String, window)
        XCTAssertFalse(nowNext.buttons["liveGuide.nowNext." + stock.neighbor].exists)
        record("IPad Guide portrait", guide: nowNext)

        device.orientation = .landscapeLeft
        until { app.frame.width > app.frame.height && timeline.exists && future.isSelected
            && title.label == stock.future && overview.label == stock.futureOverview }
        XCTAssertTrue(guideFilterIsSelected("Favorites", identifier: filterID, in: app))
        XCTAssertEqual(calendar.value as? String, window)
        XCTAssertFalse(neighbor.exists)
        let rotated = try await receipt()
        XCTAssertEqual(rotated.ipadGuideReads, initial.ipadGuideReads)
        record("IPad Guide landscape after Details Back", guide: timeline, preview: preview)

        selectGuideFilter("All", identifier: filterID, in: app)
        until { neighbor.exists && preview.exists && title.label != stock.future && !future.isSelected }
        XCTAssertEqual(calendar.value as? String, window)
        let final = try await receipt()
        XCTAssertEqual(final.ipadGuideReads, initial.ipadGuideReads)
        XCTAssertTrue(final.ipadPreviewReads.isEmpty && final.ipadFavoriteWrites.isEmpty)
        XCTAssertTrue(final.prepares.isEmpty && final.events.isEmpty && final.segments == 0 && final.recordingWrites == 0)
    }

    // Flutter's guide_layout_profile_test.dart grows the row, time header and bounded channel rail with text.
    @MainActor
    func testStockJellyfinIPadStandaloneTimelineUsesLiveAccessibilityTextSize() async throws {
        struct Fixture: Decodable {
            let selected: String
            let neighbor: String
            let viewer: String
            let channel: String
            let current: String
            let future: String
            let futureOverview: String
        }
        struct Receipt: Decodable {
            struct Read: Decodable, Equatable {
                let channels: [String]
                let start: String
                let end: String
                let viewer: String?
                let authorized: Bool
                let status: Int
            }
            let ipadGuideReads: [Read]
            let ipadContentSizes: [String]
        }
        struct TextSize: Decodable { let size: String }
        let environment = ProcessInfo.processInfo.environment
        guard UIDevice.current.userInterfaceIdiom == .pad, environment["MOONFIN_IPAD_GUIDE_LARGE_TEXT"] == "1",
              let url = environment["MOONFIN_STANDALONE_GUIDE_WATCH_URL"].flatMap(URL.init(string:)), url.host == "127.0.0.1",
              let key = environment["MOONFIN_STANDALONE_GUIDE_WATCH_KEY"],
              let password = environment["MOONFIN_STANDALONE_GUIDE_WATCH_PASSWORD"],
              let raw = environment["MOONFIN_STANDALONE_GUIDE_WATCH_AIRINGS"] else {
            throw XCTSkip("Run the stock Jellyfin Guide fixture with --platform ipad-large-text.")
        }
        let stock = try JSONDecoder().decode(Fixture.self, from: Data(raw.utf8))
        continueAfterFailure = false

        func control<T: Decodable>(_ path: String, method: String = "GET") async throws -> T {
            var request = URLRequest(url: url.appending(path: "fixture/" + path))
            request.httpMethod = method
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(T.self, from: data)
        }
        func setTextSize(_ mode: String, expected: String) async throws {
            let reply: TextSize = try await control("content-size/" + mode, method: "POST")
            XCTAssertTrue(reply.size.contains(expected), reply.size)
        }

        try await setTextSize("standard", expected: "large")
        let device = XCUIDevice.shared
        device.orientation = .portrait
        let app = launchHome(provider: "Jellyfin", address: url.absoluteString,
                             username: "dvr-viewer", password: password)
        defer {
            app.terminate()
            device.orientation = .portrait
        }

        func until(_ predicate: @escaping () -> Bool, file: StaticString = #filePath, line: UInt = #line) {
            let waiting = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in predicate() }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [waiting], timeout: 10), .completed, app.debugDescription, file: file, line: line)
        }
        device.orientation = .landscapeLeft
        until { app.frame.width > app.frame.height }
        let canvas = app.frame
        tap(app.cells["rectangle.stack"].firstMatch)
        tap(app.buttons["Live TV"].firstMatch)
        tap(app.buttons["Program Guide"].firstMatch)

        let guide = app.navigationBars["Program Guide"]
        let timeline = app.scrollViews["liveGuide.standalone.schedule"]
        let calendar = app.buttons["liveGuide.standalone.date"].firstMatch
        let filterID = "liveGuide.standalone.filter"
        let channel = timeline.buttons["liveGuide.channel." + stock.selected].firstMatch
        let neighbor = timeline.buttons["liveGuide.channel." + stock.neighbor].firstMatch
        let heading = timeline.staticTexts["Channel"].firstMatch
        let current = timeline.buttons[stock.current + ", " + stock.channel].firstMatch
        let future = timeline.buttons[stock.future + ", " + stock.channel].firstMatch
        let preview = app.descendants(matching: .any)["liveGuide.standalone.preview"].firstMatch
        let title = preview.staticTexts["liveGuide.standalone.preview.title"].firstMatch
        let details = app.navigationBars[stock.future].firstMatch
        let description = app.staticTexts[stock.futureOverview].firstMatch

        XCTAssertTrue(neighbor.waitForExistence(timeout: 8), app.debugDescription)
        selectGuideFilter("Favorites", identifier: filterID, in: app)
        until { headerAndAiringsAreVisible() && !neighbor.exists }
        let window = try XCTUnwrap(calendar.value as? String)
        let slot = try XCTUnwrap(future.value as? String)
        let initial: Receipt = try await control("state")
        XCTAssertFalse(initial.ipadGuideReads.isEmpty)
        XCTAssertTrue(initial.ipadGuideReads.allSatisfy {
            $0.authorized && $0.viewer == stock.viewer && $0.status == 200
        })
        let firstWindow = try XCTUnwrap(initial.ipadGuideReads.first)
        let start = try XCTUnwrap(ISO8601DateFormatter().date(from: firstWindow.start))
        let timeStyle = Date.FormatStyle().hour().minute().locale(Locale(identifier: "en_US"))
        let firstHour = timeline.staticTexts[start.formatted(timeStyle)].firstMatch
        let nextHour = timeline.staticTexts[start.addingTimeInterval(1_800).formatted(timeStyle)].firstMatch

        func headerAndAiringsAreVisible() -> Bool {
            timeline.exists && channel.isHittable && heading.exists && current.exists && future.isHittable
        }
        func expectSelection() {
            until { guide.exists && !details.exists && future.isSelected && title.label == stock.future }
            XCTAssertEqual(app.frame, canvas)
            XCTAssertEqual(calendar.value as? String, window)
            XCTAssertEqual(future.value as? String, slot)
            XCTAssertTrue(guideFilterIsSelected("Favorites", identifier: filterID, in: app))
            XCTAssertFalse(neighbor.exists)
        }
        func openAndReturn() {
            tap(future)
            until { details.exists && description.exists }
            tap(details.buttons["BackButton"].firstMatch)
            expectSelection()
        }
        func measure(_ label: String) {
            let text = "\(label) viewport \(canvas) rail \(channel.frame) header \(heading.frame) airing \(future.frame)"
            print(text)
            let attachment = XCTAttachment(string: text)
            attachment.name = label
            attachment.lifetime = .keepAlways
            add(attachment)
        }

        openAndReturn()
        XCTAssertTrue(firstHour.exists && nextHour.exists && headerAndAiringsAreVisible(), app.debugDescription)
        let regularRail = channel.frame
        let regularHeader = heading.frame
        let regularAiring = future.frame
        let regularHalfHour = nextHour.frame.minX - firstHour.frame.minX
        XCTAssertGreaterThan(regularHalfHour, 0)
        let futureCoordinate = (regularAiring.minX - firstHour.frame.minX) / regularHalfHour
        measure("Standard text")

        try await setTextSize("larger", expected: "accessibility-extra-extra-extra-large")
        until {
            headerAndAiringsAreVisible() && firstHour.exists && nextHour.exists
                && channel.frame.height > regularRail.height + 16
                && channel.frame.width > regularRail.width + 16
                && heading.frame.height > regularHeader.height + 12
        }
        expectSelection()
        XCTAssertLessThanOrEqual(channel.frame.width, 220)
        XCTAssertGreaterThan(future.frame.height, regularAiring.height + 16)
        XCTAssertLessThan(heading.frame.midY, channel.frame.midY)
        XCTAssertEqual(heading.frame.midY, firstHour.frame.midY, accuracy: 5)
        XCTAssertEqual(channel.frame.midY, future.frame.midY, accuracy: 5)
        let enlargedHalfHour = nextHour.frame.minX - firstHour.frame.minX
        XCTAssertGreaterThan(enlargedHalfHour, regularHalfHour + 16)
        XCTAssertEqual((future.frame.minX - firstHour.frame.minX) / enlargedHalfHour, futureCoordinate, accuracy: 0.04)
        measure("Largest accessibility text")
        openAndReturn()

        try await setTextSize("standard", expected: "large")
        until {
            headerAndAiringsAreVisible() && abs(channel.frame.height - regularRail.height) <= 2
                && abs(channel.frame.width - regularRail.width) <= 2
                && abs(heading.frame.height - regularHeader.height) <= 2
        }
        expectSelection()
        measure("Standard text restored")
        let final: Receipt = try await control("state")
        XCTAssertEqual(final.ipadGuideReads, initial.ipadGuideReads)
        XCTAssertEqual(final.ipadContentSizes.count, 3)
        XCTAssertTrue(final.ipadContentSizes[1].contains("accessibility-extra-extra-extra-large"))
    }

    // The pinned Guide's Watch action opens the channel, including from an upcoming or ended airing.
    @MainActor
    func testStockJellyfinStandaloneGuideDistinguishesAiringsAndWatchesTheirExactLiveChannel() async throws {
        struct Fixture: Decodable {
            let selected: String
            let neighbor: String
            let viewer: String
            let channel: String
            let current: String
            let future: String
            let past: String
        }

        struct Receipt: Decodable {
            struct ChannelRead: Decodable {
                let path: String
                let viewer: String?
                let status: Int
                let authorized: Bool
            }

            struct Prepare: Decodable {
                let item: String
                let status: Int
                let authorized: Bool
            }

            struct Event: Decodable {
                let phase: String
                let status: Int
                let item: String?
                let session: String?
                let source: String?
                let tuner: String?
                let authorized: Bool
            }

            struct Window: Decodable, Equatable {
                let start: String
                let end: String
            }

            let reads: [ChannelRead]
            let prepares: [Prepare]
            let guide: [Window]
            let events: [Event]
            let segments: Int
            let recordingWrites: Int
        }

        let env = ProcessInfo.processInfo.environment
        guard let url = env["MOONFIN_STANDALONE_GUIDE_WATCH_URL"].flatMap(URL.init(string:)), url.host == "127.0.0.1",
              let key = env["MOONFIN_STANDALONE_GUIDE_WATCH_KEY"], let password = env["MOONFIN_STANDALONE_GUIDE_WATCH_PASSWORD"],
              let raw = env["MOONFIN_STANDALONE_GUIDE_WATCH_AIRINGS"] else {
            throw XCTSkip("Run with the disposable stock Jellyfin standalone Guide Watch Channel fixture.")
        }
        let stock = try JSONDecoder().decode(Fixture.self, from: Data(raw.utf8))
        let channelPath = "/LiveTv/Channels/" + stock.selected

        func receipt(_ phase: String = "state", method: String = "GET") async throws -> Receipt {
            var request = URLRequest(url: url.appending(path: "fixture/" + phase))
            request.httpMethod = method
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }

        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = launchHome(provider: "Jellyfin", address: url.absoluteString,
                             username: "dvr-viewer", password: password)
        defer { app.terminate() }
        let libraries = app.navigationBars["Libraries"]
        let tab = app.tabBars.buttons["Libraries"].firstMatch
        XCTAssertTrue(tab.waitForExistence(timeout: 8), app.debugDescription)
        for _ in 0..<3 where !libraries.exists {
            let window = app.windows.firstMatch
            let frame = tab.frame
            window.coordinate(withNormalizedOffset: .zero).withOffset(
                CGVector(dx: frame.midX - window.frame.minX, dy: frame.midY - window.frame.minY)
            ).tap()
            if libraries.waitForExistence(timeout: 2) { break }
        }
        XCTAssertTrue(libraries.exists, app.debugDescription)
        tap(app.buttons["Live TV"].firstMatch)
        tap(app.buttons["Program Guide"])
        chooseStandaloneGuideGrid(in: app)

        let guide = app.scrollViews["liveGuide.standalone.schedule"]
        let calendar = app.buttons["liveGuide.standalone.date"].firstMatch
        let watch = app.buttons["liveGuide.standalone.watchChannel"].firstMatch
        let neighbor = guide.buttons["liveGuide.channel." + stock.neighbor].firstMatch
        let close = app.buttons["playback-close"].firstMatch

        func card(_ name: String) -> XCUIElement { guide.buttons[name + ", " + stock.channel].firstMatch }
        func open(_ name: String, watchLabel: String) -> XCUIElement {
            let airing = card(name)
            func visibleCard() -> CGRect {
                var viewport = guide.frame
                viewport.origin.x += 122
                viewport.size.width -= 130
                return viewport.intersection(airing.frame)
            }

            XCTAssertTrue(airing.waitForExistence(timeout: 8), app.debugDescription)
            for _ in 0..<8 where visibleCard().width < 12 || !airing.isHittable { guide.swipeLeft() }
            let hit = visibleCard()
            XCTAssertTrue(hit.width >= 12 && hit.height >= 12 && airing.isHittable, app.debugDescription)
            let window = app.windows.firstMatch
            window.coordinate(withNormalizedOffset: .zero).withOffset(
                CGVector(dx: hit.midX - window.frame.minX, dy: hit.midY - window.frame.minY)
            ).tap()
            let title = app.navigationBars[name].firstMatch
            XCTAssertTrue(title.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(watch.wait(for: \.label, toEqual: watchLabel, timeout: 8), app.debugDescription)
            return title
        }

        func back(_ detail: XCUIElement) {
            let button = detail.buttons["BackButton"].firstMatch
            tap(button.exists ? button : detail.buttons.firstMatch)
            XCTAssertTrue(guide.waitForExistence(timeout: 8), app.debugDescription)
        }

        XCTAssertTrue(guide.waitForExistence(timeout: 8) && neighbor.exists, app.debugDescription)
        let current = open(stock.current, watchLabel: "Watch Live")
        back(current)

        tap(app.buttons["Earlier"].firstMatch)
        let ended = open(stock.past, watchLabel: "Watch Channel Live")
        back(ended)
        tap(app.buttons["Now"].firstMatch)
        let date = try XCTUnwrap(calendar.value as? String)
        let future = open(stock.future, watchLabel: "Watch Channel Live")
        let initial = try await receipt()
        XCTAssertTrue(initial.prepares.isEmpty && initial.events.isEmpty && initial.recordingWrites == 0)
        let window = try XCTUnwrap(initial.guide.last)

        _ = try await receipt("deny-channel", method: "POST")
        tap(watch)
        let refused = app.alerts["Live TV Channel"]
        XCTAssertTrue(refused.waitForExistence(timeout: 8), app.debugDescription)
        tap(refused.buttons["OK"])
        XCTAssertTrue(future.exists && watch.exists && !close.exists, app.debugDescription)
        let denied = try await receipt()
        XCTAssertTrue(denied.prepares.isEmpty && denied.events.isEmpty && denied.segments == 0)
        XCTAssertTrue(denied.reads.dropFirst(initial.reads.count).contains {
            $0.path == channelPath && $0.viewer == stock.viewer && $0.status == 403 && $0.authorized
        })

        _ = try await receipt("allow-channel", method: "POST")
        tap(watch)
        XCTAssertTrue(close.waitForExistence(timeout: 25), app.debugDescription)
        var playing = try await receipt()
        for _ in 0..<75 where playing.segments == 0 || !playing.events.contains(where: { $0.phase == "start" }) {
            try await Task.sleep(for: .milliseconds(250))
            playing = try await receipt()
        }
        XCTAssertGreaterThan(playing.segments, 0)
        let start = try XCTUnwrap(playing.events.first { $0.phase == "start" })
        XCTAssertEqual(start.item, stock.selected)
        XCTAssertTrue(start.authorized && (200..<300).contains(start.status))
        XCTAssertNotNil(start.session)
        XCTAssertNotNil(start.source)
        XCTAssertNotNil(start.tuner)
        XCTAssertTrue(playing.reads.dropFirst(denied.reads.count).contains {
            $0.path == channelPath && $0.viewer == stock.viewer && $0.status == 200 && $0.authorized
        })
        XCTAssertTrue(playing.prepares.contains {
            $0.item.replacingOccurrences(of: "-", with: "").lowercased() == stock.selected
                && (200..<300).contains($0.status) && $0.authorized
        })

        tapVisibleLivePlaybackButton("playback-close", in: app)
        XCTAssertTrue(future.waitForExistence(timeout: 12) && watch.exists, app.debugDescription)
        XCTAssertEqual(watch.label, "Watch Channel Live")
        var finished = try await receipt()
        for _ in 0..<50 where !finished.events.contains(where: { $0.phase == "close" }) {
            try await Task.sleep(for: .milliseconds(200))
            finished = try await receipt()
        }
        let lifecycle = finished.events.filter { $0.phase != "progress" }
        XCTAssertEqual(lifecycle.map(\.phase), ["start", "stop", "close"])
        let stop = try XCTUnwrap(lifecycle.first { $0.phase == "stop" })
        let release = try XCTUnwrap(lifecycle.first { $0.phase == "close" })
        XCTAssertEqual(stop.item, start.item)
        XCTAssertEqual(stop.session, start.session)
        XCTAssertEqual(stop.source, start.source)
        if let tuner = stop.tuner { XCTAssertEqual(tuner, start.tuner) }
        XCTAssertEqual(release.tuner, start.tuner)
        XCTAssertTrue(lifecycle.allSatisfy { $0.authorized && (200..<300).contains($0.status) })
        XCTAssertEqual(finished.recordingWrites, 0)

        back(future)
        XCTAssertEqual(calendar.value as? String, date)
        XCTAssertTrue(card(stock.future).exists && neighbor.exists, app.debugDescription)
        let reopened = open(stock.future, watchLabel: "Watch Channel Live")
        back(reopened)
        let final = try await receipt()
        XCTAssertTrue(final.guide.dropFirst(initial.guide.count).allSatisfy { $0 == window })
        XCTAssertEqual(final.events.filter { $0.phase != "progress" }.map(\.phase), ["start", "stop", "close"])
    }

    // test/livetv/guide_dialog_test.dart and test/livetv/incomplete_recording_test.dart
    @MainActor
    func testStockJellyfinStandaloneGuideRecordsAndRefreshesOnlyTheCurrentAiring() async throws {
        struct Fixture: Decodable {
            let title: String
            let channel: String
            let program: String
        }

        struct Receipt: Decodable {
            struct Event: Decodable {
                let method: String
                let path: String
                let status: Int
                let authorized: Bool
                let program: String?
                let timer: String?
            }

            let reads: [Event]
            let writes: [Event]
            let laterRequests: [Event]
            let guide: [Event]
            let playback: [Event]
        }

        let env = ProcessInfo.processInfo.environment
        guard let address = env["MOONFIN_CURRENT_GUIDE_URL"].flatMap(URL.init(string:)), address.host == "127.0.0.1",
              let key = env["MOONFIN_CURRENT_GUIDE_KEY"], let password = env["MOONFIN_CURRENT_GUIDE_PASSWORD"],
              let raw = env["MOONFIN_CURRENT_GUIDE_AIRING"] else {
            throw XCTSkip("Run with the stock Jellyfin current-airing Guide fixture.")
        }
        let airing = try JSONDecoder().decode(Fixture.self, from: Data(raw.utf8))
        let programPath = "/LiveTv/Programs/" + airing.program

        func receipt(_ phase: String = "state", method: String = "GET") async throws -> Receipt {
            var request = URLRequest(url: address.appending(path: "fixture/" + phase))
            request.httpMethod = method
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }

        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = launchHome(provider: "Jellyfin", address: address.absoluteString, username: "dvr-viewer", password: password)
        defer { app.terminate() }
        let libraries = app.navigationBars["Libraries"]
        let tab = app.tabBars.buttons["Libraries"].firstMatch
        XCTAssertTrue(tab.waitForExistence(timeout: 8), app.debugDescription)
        for _ in 0..<3 where !libraries.exists {
            tap(tab)
            if libraries.waitForExistence(timeout: 2) { break }
        }
        XCTAssertTrue(libraries.exists, app.debugDescription)
        tap(app.buttons["Live TV"].firstMatch)
        tap(app.buttons["Program Guide"])
        chooseStandaloneGuideGrid(in: app)
        let guide = app.scrollViews["liveGuide.standalone.schedule"]
        let card = guide.buttons[airing.title + ", " + airing.channel].firstMatch
        let selected = app.navigationBars[airing.title].firstMatch
        let record = app.buttons["Record"].firstMatch
        let watch = app.buttons["Watch Live"].firstMatch
        let cancelRecording = app.buttons["liveGuide.standalone.cancelRecording"].firstMatch
        let active = app.staticTexts["Recording in Progress"].firstMatch
        let nowOnly = app.buttons["Record Now Only"].firstMatch
        let laterOnly = app.buttons["Record Future Showing Only"].firstMatch
        let both = app.buttons["Record Now and Future Showing"].firstMatch
        let recording = app.alerts["Recording"]

        func openOptions() {
            tap(record)
            XCTAssertTrue(nowOnly.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(laterOnly.exists && both.exists, app.debugDescription)
        }

        XCTAssertTrue(card.waitForExistence(timeout: 8) && card.isHittable, app.debugDescription)
        tap(card)
        XCTAssertTrue(selected.waitForExistence(timeout: 8) && watch.exists, app.debugDescription)
        XCTAssertFalse(cancelRecording.exists || active.exists, app.debugDescription)

        openOptions()
        let dismiss = app.buttons["Cancel"].firstMatch
        if dismiss.exists {
            tap(dismiss)
        } else {
            app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.15)).tap()
        }
        XCTAssertTrue(nowOnly.waitForNonExistence(timeout: 8), app.debugDescription)
        let dismissed = try await receipt()
        XCTAssertTrue(dismissed.writes.isEmpty && dismissed.laterRequests.isEmpty && dismissed.playback.isEmpty)

        openOptions()
        tap(laterOnly)
        XCTAssertTrue(recording.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(recording.staticTexts["Later showing requested."].exists)
        tap(recording.buttons["OK"])
        XCTAssertTrue(record.exists && watch.exists && !cancelRecording.exists, app.debugDescription)
        let later = try await receipt()
        XCTAssertTrue(later.writes.isEmpty && later.playback.isEmpty)
        XCTAssertEqual(later.laterRequests.count, 1)
        let request = try XCTUnwrap(later.laterRequests.first)
        XCTAssertEqual(request.program, airing.program)
        XCTAssertTrue(request.authorized && request.status == 204)

        openOptions()
        _ = try await receipt("deny-current", method: "POST")
        tap(nowOnly)
        XCTAssertTrue(recording.waitForExistence(timeout: 8), app.debugDescription)
        tap(recording.buttons["OK"])
        XCTAssertTrue(record.exists && !cancelRecording.exists && !active.exists, app.debugDescription)
        let denied = try await receipt()
        XCTAssertTrue(denied.writes.isEmpty && denied.playback.isEmpty)
        XCTAssertEqual(denied.laterRequests.count, 1)
        XCTAssertTrue(denied.reads.dropFirst(later.reads.count).contains {
            $0.path == programPath && $0.status == 403 && $0.authorized
        })

        _ = try await receipt("allow-current", method: "POST")
        openOptions()
        tap(nowOnly)
        XCTAssertTrue(active.waitForExistence(timeout: 15), app.debugDescription)
        if recording.exists { tap(recording.buttons["OK"]) }
        XCTAssertTrue(watch.exists && cancelRecording.exists && !record.exists, app.debugDescription)
        let saved = try await receipt()
        XCTAssertEqual(saved.writes.count, 1)
        let write = try XCTUnwrap(saved.writes.first)
        XCTAssertEqual(write.method, "POST")
        XCTAssertEqual(write.path, "/LiveTv/Timers")
        XCTAssertEqual(write.program, airing.program)
        XCTAssertTrue(write.authorized && write.status == 204)
        let reads = saved.reads.dropFirst(denied.reads.count)
        XCTAssertTrue(reads.contains { $0.path == "/Users/Me" && $0.authorized && $0.status == 200 })
        XCTAssertTrue(reads.contains { $0.path == programPath && $0.authorized && $0.status == 200 && $0.timer != nil })
        XCTAssertTrue(reads.contains {
            $0.path.hasPrefix("/LiveTv/Timers/") && $0.path != "/LiveTv/Timers/Defaults"
                && $0.authorized && $0.status == 200
        })
        XCTAssertEqual(saved.laterRequests.count, 1)
        XCTAssertTrue(saved.playback.isEmpty)

        let back = selected.buttons["BackButton"].firstMatch
        tap(back.exists ? back : selected.buttons.firstMatch)
        XCTAssertTrue(card.waitForExistence(timeout: 8) && card.isHittable, app.debugDescription)
        tap(card)
        XCTAssertTrue(selected.waitForExistence(timeout: 8) && cancelRecording.exists && watch.exists, app.debugDescription)
        let final = try await receipt()
        XCTAssertEqual(final.guide.count, denied.guide.count + 1)
        XCTAssertEqual(final.writes.count, 1)
        XCTAssertTrue(final.playback.isEmpty)
    }

    // test/livetv/guide_dialog_test.dart and test/livetv/schedule_timer_test.dart
    @MainActor
    func testStockJellyfinStandaloneGuideCancelsOnlyTheSelectedActiveAndFutureTimer() async throws {
        struct Fixture: Decodable {
            struct Airing: Decodable {
                let title: String
                let channel: String
                let timer: String
                let program: String
            }

            let active: Airing
            let future: Airing
            let neighbor: Airing
        }

        struct Receipt: Decodable {
            struct Event: Decodable {
                let method: String
                let path: String
                let status: Int
                let authorized: Bool
            }

            let reads: [Event]
            let writes: [Event]
            let playback: [Event]
        }

        let env = ProcessInfo.processInfo.environment
        guard let address = env["MOONFIN_STANDALONE_DVR_URL"].flatMap(URL.init(string:)), address.host == "127.0.0.1",
              let key = env["MOONFIN_STANDALONE_DVR_KEY"], let password = env["MOONFIN_STANDALONE_DVR_PASSWORD"],
              let raw = env["MOONFIN_STANDALONE_DVR_STOCK"] else {
            throw XCTSkip("Run with the stock Jellyfin standalone Guide cancellation fixture.")
        }
        let stock = try JSONDecoder().decode(Fixture.self, from: Data(raw.utf8))

        func receipt(_ phase: String = "state", method: String = "GET") async throws -> Receipt {
            var request = URLRequest(url: address.appending(path: "fixture/" + phase))
            request.httpMethod = method
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }

        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = launchHome(provider: "Jellyfin", address: address.absoluteString,
                             username: "dvr-viewer", password: password)
        defer { app.terminate() }
        let libraries = app.navigationBars["Libraries"]
        let libraryTab = app.tabBars.buttons["Libraries"].firstMatch
        XCTAssertTrue(libraryTab.waitForExistence(timeout: 8), app.debugDescription)
        for _ in 0..<3 where !libraries.exists {
            let window = app.windows.firstMatch
            let frame = libraryTab.frame
            window.coordinate(withNormalizedOffset: .zero).withOffset(
                CGVector(dx: frame.midX - window.frame.minX, dy: frame.midY - window.frame.minY)
            ).tap()
            if libraries.waitForExistence(timeout: 2) { break }
        }
        XCTAssertTrue(libraries.exists, app.debugDescription)
        tap(app.buttons["Live TV"].firstMatch)
        tap(app.buttons["Program Guide"])
        chooseStandaloneGuideGrid(in: app)
        let guide = app.scrollViews["liveGuide.standalone.schedule"]
        let cancel = app.buttons["liveGuide.standalone.cancelRecording"].firstMatch
        let confirm = app.buttons["liveGuide.standalone.confirmCancelRecording"].firstMatch
        let keep = app.buttons["Keep Recording"].firstMatch

        func open(_ airing: Fixture.Airing) -> XCUIElement {
            let card = guide.buttons[airing.title + ", " + airing.channel].firstMatch
            for _ in 0..<4 where !card.isHittable { guide.swipeLeft() }
            XCTAssertTrue(card.isHittable, app.debugDescription)
            tap(card)
            let navigation = app.navigationBars[airing.title].firstMatch
            XCTAssertTrue(navigation.waitForExistence(timeout: 8), app.debugDescription)
            return navigation
        }

        func back(_ bar: XCUIElement) {
            let button = bar.buttons["BackButton"].firstMatch
            tap(button.exists ? button : bar.buttons.firstMatch)
            XCTAssertTrue(guide.waitForExistence(timeout: 8), app.debugDescription)
        }

        func confirmCancellation(of airing: Fixture.Airing, previous: Receipt) async throws -> Receipt {
            tap(cancel)
            tap(confirm)
            XCTAssertTrue(cancel.waitForNonExistence(timeout: 10), app.debugDescription)
            let state = try await receipt()
            XCTAssertEqual(state.writes.count, previous.writes.count + 1)
            let write = try XCTUnwrap(state.writes.last)
            XCTAssertEqual(write.method, "DELETE")
            XCTAssertEqual(write.path, "/LiveTv/Timers/" + airing.timer)
            XCTAssertTrue(write.authorized)
            XCTAssertEqual(write.status, 204)
            let reads = state.reads.dropFirst(previous.reads.count)
            XCTAssertTrue(reads.contains { $0.path == "/Users/Me" && $0.authorized && $0.status == 200 })
            XCTAssertTrue(reads.contains { $0.path == "/LiveTv/Programs/" + airing.program && $0.authorized && $0.status == 200 })
            XCTAssertEqual(reads.filter { $0.path == write.path && $0.authorized }.count, 2)
            XCTAssertTrue(state.playback.isEmpty)
            return state
        }

        let active = open(stock.active)
        XCTAssertTrue(cancel.waitForExistence(timeout: 8), app.debugDescription)
        let before = try await receipt()
        tap(cancel)
        XCTAssertTrue(confirm.waitForExistence(timeout: 8), app.debugDescription)
        if keep.exists {
            tap(keep)
        } else {
            app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.55)).tap()
        }
        XCTAssertTrue(confirm.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(cancel.exists)
        let dismissed = try await receipt()
        XCTAssertEqual(dismissed.reads.count, before.reads.count)
        XCTAssertTrue(dismissed.writes.isEmpty)

        _ = try await receipt("deny-current", method: "POST")
        tap(cancel)
        tap(confirm)
        let refused = app.alerts["Recording"]
        XCTAssertTrue(refused.waitForExistence(timeout: 8), app.debugDescription)
        tap(refused.buttons["OK"])
        XCTAssertTrue(cancel.exists, app.debugDescription)
        let denied = try await receipt()
        XCTAssertTrue(denied.writes.isEmpty && denied.playback.isEmpty)
        XCTAssertTrue(denied.reads.dropFirst(dismissed.reads.count).contains {
            $0.path == "/LiveTv/Timers/" + stock.active.timer && $0.status == 403 && $0.authorized
        })

        _ = try await receipt("allow-current", method: "POST")
        let activeSaved = try await confirmCancellation(of: stock.active, previous: denied)
        back(active)
        let activeAgain = open(stock.active)
        XCTAssertFalse(cancel.exists, app.debugDescription)
        back(activeAgain)

        let future = open(stock.future)
        let futureSaved = try await confirmCancellation(of: stock.future, previous: activeSaved)
        XCTAssertEqual(futureSaved.writes.map(\.path), [stock.active, stock.future].map { "/LiveTv/Timers/" + $0.timer })
        back(future)
        let futureAgain = open(stock.future)
        XCTAssertFalse(cancel.exists, app.debugDescription)
        back(futureAgain)

        _ = open(stock.neighbor)
        XCTAssertTrue(cancel.waitForExistence(timeout: 8), app.debugDescription)
        let finished = try await receipt()
        XCTAssertEqual(finished.writes.count, 2)
        XCTAssertTrue(finished.playback.isEmpty)
    }

    @MainActor
    func testStandaloneGuideCalendarConfirmsOneExactWindowAndCancellationDoesNotTune() async throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_LIVE_GUIDE_DATE_URL"],
              let url = URL(string: address), url.host() == "127.0.0.1" else {
            throw XCTSkip("Run with the authorized date-selectable HLS guide fixture.")
        }
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = launchHome(provider: "Jellyfin", address: address)
        openLiveTV(in: app)
        tap(app.buttons["Program Guide"])
        chooseStandaloneGuideGrid(in: app)
        let dateButton = app.buttons["liveGuide.standalone.date"]
        let grid = app.scrollViews["liveGuide.standalone.schedule"]
        XCTAssertTrue(dateButton.waitForExistence(timeout: 8),
                      "The full guide should offer direct calendar date selection. \(app.debugDescription)")
        XCTAssertTrue(grid.buttons["Alpha Program, Alpha Channel"].exists, app.debugDescription)
        let initial = try await state(url)
        let windows = try XCTUnwrap(initial.guideWindows)
        XCTAssertEqual(windows.map(\.channels), [["alpha", "beta"]])
        XCTAssertTrue(initial.lifecycle.isEmpty)
        let format = ISO8601DateFormatter()
        let initialStart = try XCTUnwrap(format.date(from: XCTUnwrap(windows.first).start))
        let calendar = Calendar.current
        let tomorrow = try XCTUnwrap(calendar.date(byAdding: .day, value: 1, to: initialStart))
        let tomorrowStart = try XCTUnwrap(calendar.date(bySettingHour: calendar.component(.hour, from: initialStart),
                                                        minute: 0, second: 0, of: tomorrow))
        let affirm = app.buttons["liveGuide.date.done"]
        let cancel = app.buttons["liveGuide.date.cancel"]

        func chooseTomorrow() {
            tap(dateButton)
            XCTAssertTrue(affirm.waitForExistence(timeout: 8), app.debugDescription)
            let style = Date.FormatStyle().weekday(.wide).month(.wide).day().locale(Locale(identifier: "en_US"))
            let label = tomorrow.formatted(style)
            let day = app.buttons.matching(NSPredicate(format: "label CONTAINS[cd] %@", label)).firstMatch
            if calendar.component(.month, from: tomorrow) != calendar.component(.month, from: initialStart) {
                tap(app.buttons["Next Month"])
            }
            XCTAssertTrue(day.waitForExistence(timeout: 8), "Could not find \(label). \(app.debugDescription)")
            tap(day)
        }

        chooseTomorrow()
        tap(cancel)
        XCTAssertTrue(affirm.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(grid.buttons["Alpha Program, Alpha Channel"].exists)
        let canceled = try await state(url)
        XCTAssertEqual(canceled.guideWindows, windows)
        XCTAssertTrue(canceled.lifecycle.isEmpty)

        chooseTomorrow()
        let calendarCapture = XCTAttachment(screenshot: app.screenshot())
        calendarCapture.name = "Native guide calendar before confirming the selected day"
        calendarCapture.lifetime = .keepAlways
        add(calendarCapture)
        tap(affirm)
        XCTAssertTrue(grid.buttons["Alpha Calendar Program, Alpha Channel"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(grid.buttons["Alpha Program, Alpha Channel"].exists)
        let confirmed = try await state(url)
        XCTAssertEqual(confirmed.guideWindows?.count, 2)
        let selected = try XCTUnwrap(confirmed.guideWindows?.last)
        XCTAssertEqual(selected.channels, ["alpha", "beta"])
        XCTAssertEqual(format.date(from: selected.start), tomorrowStart)
        XCTAssertEqual(format.date(from: selected.end), tomorrowStart.addingTimeInterval(3 * 60 * 60))
        XCTAssertTrue(confirmed.lifecycle.isEmpty)
        XCTAssertTrue(confirmed.favoriteChanges.isEmpty)
        XCTAssertEqual(confirmed.recordingWrites, 0)
        XCTAssertEqual(confirmed.invalidRequests, 0)

        tap(app.buttons["Now"])
        XCTAssertTrue(grid.buttons["Alpha Program, Alpha Channel"].waitForExistence(timeout: 8), app.debugDescription)
        let restored = try await state(url)
        XCTAssertEqual(restored.guideWindows?.count, 3)
        XCTAssertEqual(restored.guideWindows?.last?.channels, ["alpha", "beta"])
        XCTAssertTrue(restored.lifecycle.isEmpty)

        tap(app.navigationBars["Program Guide"].buttons["BackButton"])
        watchAlpha(in: app)
        tapVisibleLivePlaybackButton("playback.liveGuide", in: app)
        XCTAssertTrue(app.scrollViews["liveGuide.schedule"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(dateButton.isHittable, app.debugDescription)
        let tuner = ["prepare:alpha", "start:alpha"]
        var playing = try await state(url)
        for _ in 0..<50 where playing.lifecycle != tuner || (playing.media["alpha"] ?? 0) == 0 {
            try await Task.sleep(for: .milliseconds(100))
            playing = try await state(url)
        }
        XCTAssertEqual(playing.lifecycle, tuner)
        XCTAssertGreaterThan(playing.media["alpha"] ?? 0, 0)
        XCTAssertEqual(playing.media["beta"], 0)
        tap(app.buttons["playback.guide.close"])
        tapVisibleLivePlaybackButton("playback-close", in: app)
        var closed = try await state(url)
        for _ in 0..<50 where closed.lifecycle.last != "close:alpha" {
            try await Task.sleep(for: .milliseconds(100))
            closed = try await state(url)
        }
        XCTAssertEqual(closed.lifecycle, tuner + ["stop:alpha", "close:alpha"])
        XCTAssertEqual(closed.invalidRequests, 0)
        XCTAssertEqual(closed.recordingWrites, 0)
    }

    @MainActor
    func testStandaloneGridNowReturnsToTheLiveEdgeWithoutReloadingTheSameWindow() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_LIVE_GUIDE_NOW_URL"],
              let url = URL(string: address), url.host() == "127.0.0.1" else {
            throw XCTSkip("Run with the authorized guide paging fixture.")
        }
        continueAfterFailure = false
        let provider = environment["MOONFIN_LIVE_GUIDE_NOW_PROVIDER"] == "emby" ? "Emby" : "Jellyfin"
        let rightToLeft = environment["MOONFIN_LIVE_GUIDE_NOW_RTL"] == "1"
        let panDirection: CGFloat = rightToLeft ? -1 : 1
        let language = rightToLeft ? ["-AppleLanguages", "(ar)", "-AppleLocale", "ar_SA"] : []
        XCUIDevice.shared.orientation = .portrait
        let app = launchHome(provider: provider, address: address, extraArguments: language,
                             homeTitle: rightToLeft ? "الرئيسية" : "Home")
        openLiveTV(in: app, librariesTitle: rightToLeft ? "المكتبات" : "Libraries",
                   liveTVTitle: rightToLeft ? "البث التلفزيوني المباشر" : "Live TV")
        tap(app.buttons["Program Guide"])
        chooseStandaloneGuideGrid(in: app, timelineTitle: rightToLeft ? "دليل الجدول الزمني" : "Guide Timeline")

        let grid = app.scrollViews["liveGuide.standalone.schedule"]
        let now = app.buttons[rightToLeft ? "الآن" : "Now"]
        let channel = grid.buttons["liveGuide.channel.guide-018"]
        let program = grid.buttons["Programme 018, Guide Channel 018"]
        let first = grid.buttons["liveGuide.channel.guide-001"]
        let firstBatch = (1...50).map { String(format: "guide-%03d", $0) }
        XCTAssertTrue(first.waitForExistence(timeout: 12), app.debugDescription)
        let initial = try await state(url)
        let original = try XCTUnwrap(initial.guideWindows?.first)
        XCTAssertEqual(initial.guideWindows?.map(\.channels), [firstBatch])
        let formatter = ISO8601DateFormatter()
        let liveStart = try XCTUnwrap(formatter.date(from: original.start))
        let liveEnd = try XCTUnwrap(formatter.date(from: original.end))
        XCTAssertEqual(liveEnd.timeIntervalSince(liveStart), 3 * 60 * 60)
        let timeStyle = Date.FormatStyle().hour().minute().locale(Locale(identifier: rightToLeft ? "ar_SA" : "en_US"))
        let liveHeader = grid.staticTexts[liveStart.formatted(timeStyle)]
        let channelHeader = grid.staticTexts["Channel"]
        XCTAssertTrue(liveHeader.waitForExistence(timeout: 8), grid.debugDescription)
        let startingHeader = liveHeader.frame
        XCTAssertEqual(startingHeader.midY, channelHeader.frame.midY, accuracy: 4)
        XCTAssertLessThan(startingHeader.midY, first.frame.midY)

        for _ in 0..<6 where !channel.isHittable { grid.swipeUp(velocity: .slow) }
        XCTAssertTrue(channel.isHittable, app.debugDescription)
        XCTAssertFalse(first.isHittable, "Start from a genuinely scrolled vertical position.")
        XCTAssertTrue(liveHeader.exists, "The current time header must remain above later channel rows.")
        XCTAssertEqual(liveHeader.frame.midY, startingHeader.midY, accuracy: 8,
                       "The genuine timeline header must stay fixed while channel rows move vertically.")
        XCTAssertEqual(channelHeader.frame.midY, startingHeader.midY, accuracy: 8)
        XCTAssertTrue(program.isHittable, app.debugDescription)
        let startingFrame = program.frame
        let appOrigin = app.coordinate(withNormalizedOffset: .zero)
        let viewport = grid.frame
        let rowY = min(startingFrame.midY, viewport.maxY - 16) - app.frame.minY
        let edge: CGFloat = rightToLeft ? 0.19 : 0.81
        let center: CGFloat = rightToLeft ? 0.45 : 0.55
        let dragStart = appOrigin.withOffset(CGVector(dx: viewport.minX + viewport.width * edge - app.frame.minX, dy: rowY))
        let dragEnd = appOrigin.withOffset(CGVector(dx: viewport.minX + viewport.width * center - app.frame.minX, dy: rowY))
        func panProgramme() -> CGRect {
            var frame = program.frame
            for _ in 0..<3 where (startingFrame.midX - frame.midX) * panDirection <= 60 {
                dragStart.press(forDuration: 0.1, thenDragTo: dragEnd, withVelocity: .slow, thenHoldForDuration: 0.3)
                frame = program.frame
            }
            return frame
        }
        let scrolledFrame = panProgramme()
        XCTAssertGreaterThan(scrolledFrame.width, 0)
        let displacement = (startingFrame.midX - scrolledFrame.midX) * panDirection
        XCTAssertGreaterThan(displacement, 60)
        XCTAssertEqual((startingHeader.midX - liveHeader.frame.midX) * panDirection, displacement, accuracy: 8,
                       "The time header must pan horizontally alongside its programme.")
        XCTAssertEqual(liveHeader.frame.midY, startingHeader.midY, accuracy: 8)
        let scrolled = XCTAttachment(screenshot: app.screenshot())
        scrolled.name = "Pinned time header above later rows and panned programmes"
        scrolled.lifetime = .keepAlways
        add(scrolled)

        let programLeft = max(scrolledFrame.minX, (rightToLeft ? viewport.minX : channel.frame.maxX) + 6)
        let programRight = min(scrolledFrame.maxX, (rightToLeft ? channel.frame.minX : viewport.maxX) - 6)
        let programTop = max(scrolledFrame.minY, liveHeader.frame.maxY + 8)
        let programBottom = min(scrolledFrame.maxY, viewport.maxY - 8)
        XCTAssertGreaterThan(programRight - programLeft, 24)
        XCTAssertGreaterThan(programBottom - programTop, 16)
        appOrigin.withOffset(CGVector(dx: (programLeft + programRight) / 2 - app.frame.minX,
                                      dy: (programTop + programBottom) / 2 - app.frame.minY)).tap()
        let details = app.navigationBars["Programme 018"]
        XCTAssertTrue(details.waitForExistence(timeout: 12), app.debugDescription)
        let viewingDetails = try await state(url)
        XCTAssertTrue(viewingDetails.lifecycle.isEmpty)
        XCTAssertTrue(viewingDetails.media.values.allSatisfy { $0 == 0 })
        tap(details.buttons["BackButton"])
        XCTAssertTrue(program.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertGreaterThan((startingFrame.midX - panProgramme().midX) * panDirection, 60)

        guard Date().addingTimeInterval(35) < liveStart.addingTimeInterval(30 * 60) else {
            throw XCTSkip("The device clock is crossing a half hour. Rerun for the unchanged live window.")
        }
        tap(now)
        var returnedFrame = program.frame
        for _ in 0..<24 where abs(returnedFrame.midX - startingFrame.midX) > 8 {
            try await Task.sleep(for: .milliseconds(150))
            returnedFrame = program.frame
        }
        XCTAssertEqual(returnedFrame.midX, startingFrame.midX, accuracy: 8,
                       "Now must bring the live leading edge back on screen even when the window is unchanged.")
        XCTAssertEqual(returnedFrame.midY, startingFrame.midY, accuracy: 8,
                       "The horizontal jump must preserve the current vertical channel position.")
        XCTAssertEqual(liveHeader.frame.midX, startingHeader.midX, accuracy: 8)
        XCTAssertEqual(liveHeader.frame.midY, startingHeader.midY, accuracy: 8)
        XCTAssertTrue(program.isHittable)
        XCTAssertTrue(channel.isHittable)
        XCTAssertFalse(first.isHittable)
        let returned = XCTAttachment(screenshot: app.screenshot())
        returned.name = "Guide Grid returned to the live edge at the same channel"
        returned.lifetime = .keepAlways
        add(returned)
        let same = try await state(url)
        XCTAssertEqual(same.guideWindows, [original], "A same-window jump is a local scroll without a duplicate guide read.")

        tap(app.buttons["Later"])
        let future = grid.buttons["Later Programme 001, Guide Channel 001"]
        XCTAssertTrue(future.waitForExistence(timeout: 12), app.debugDescription)
        let laterHeader = grid.staticTexts[liveEnd.formatted(timeStyle)]
        XCTAssertTrue(laterHeader.waitForExistence(timeout: 6))
        XCTAssertEqual(laterHeader.frame.midY, startingHeader.midY, accuracy: 8)
        let moved = try await state(url)
        let futureWindow = try XCTUnwrap(moved.guideWindows?.last)
        XCTAssertEqual(moved.guideWindows?.map(\.channels), [firstBatch, firstBatch])
        XCTAssertEqual(formatter.date(from: futureWindow.start), liveEnd)
        XCTAssertEqual(formatter.date(from: futureWindow.end), liveEnd.addingTimeInterval(3 * 60 * 60))

        tap(now)
        XCTAssertTrue(grid.buttons["Programme 001, Guide Channel 001"].waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertTrue(liveHeader.waitForExistence(timeout: 6))
        XCTAssertEqual(liveHeader.frame.midY, startingHeader.midY, accuracy: 8)
        XCTAssertFalse(future.exists)
        let restored = try await state(url)
        XCTAssertEqual(restored.guideWindows, [original, futureWindow, original])
        XCTAssertTrue(restored.lifecycle.isEmpty)
        XCTAssertTrue(restored.media.values.allSatisfy { $0 == 0 })
        XCTAssertTrue(restored.favoriteChanges.isEmpty)
        XCTAssertEqual(restored.recordingWrites, 0)
        XCTAssertEqual(restored.invalidRequests, 0)
    }

    @MainActor
    func testStandaloneAllGuideLoadsOnlyTheAuthorizedPrefixAndPagesAsYouScroll() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_LIVE_GUIDE_PAGING_URL"],
              let url = URL(string: address), url.host() == "127.0.0.1" else {
            throw XCTSkip("Run with the authorized guide paging fixture.")
        }
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = launchHome(provider: "Jellyfin", address: address)
        openLiveTV(in: app)
        tap(app.buttons["Program Guide"])
        let grid = environment["MOONFIN_LIVE_GUIDE_PAGING_MODE"] == "grid"
        if grid { chooseStandaloneGuideGrid(in: app) }
        let scheduleID = grid ? "liveGuide.standalone.schedule" : "liveGuide.standalone.nowNext"
        let channelPrefix = grid ? "liveGuide.channel." : "liveGuide.nowNext."
        let schedule = app.scrollViews[scheduleID]
        let firstRow = schedule.buttons[channelPrefix + "guide-001"]
        let continuationRow = schedule.buttons[channelPrefix + "guide-051"]
        XCTAssertTrue(firstRow.waitForExistence(timeout: 12), app.debugDescription)

        let firstBatch = (1...50).map { String(format: "guide-%03d", $0) }
        let nextBatch = (51...100).map { String(format: "guide-%03d", $0) }
        let initial = try await state(url)
        let initialWindows = try XCTUnwrap(initial.guideWindows)
        XCTAssertEqual(initialWindows.map(\.channels), [firstBatch],
                       "Opening All must request only the first 50 authorized channel programmes.")
        XCTAssertTrue(initial.lifecycle.isEmpty)
        XCTAssertEqual(initial.invalidRequests, 0)

        var scrolled = initial
        for _ in 0..<20 where (scrolled.guideWindows?.count ?? 0) < 2 {
            schedule.swipeUp(velocity: .slow)
            scrolled = try await state(url)
        }
        for _ in 0..<5 where !continuationRow.exists { schedule.swipeUp(velocity: .slow) }
        XCTAssertTrue(continuationRow.waitForExistence(timeout: 8), app.debugDescription)
        let afterScroll = try await state(url)
        let pageWindows = try XCTUnwrap(afterScroll.guideWindows)
        XCTAssertEqual(pageWindows.map(\.channels), [firstBatch, nextBatch])
        XCTAssertEqual(pageWindows.map(\.start), [initialWindows[0].start, initialWindows[0].start])
        XCTAssertEqual(pageWindows.map(\.end), [initialWindows[0].end, initialWindows[0].end])
        XCTAssertTrue(afterScroll.lifecycle.isEmpty)
        let secondPage = XCTAttachment(screenshot: app.screenshot())
        secondPage.name = "The guide at the second authorized programme page"
        secondPage.lifetime = .keepAlways
        add(secondPage)

        tap(app.buttons["Later"])
        let future = grid ? schedule.buttons["Later Programme 001, Guide Channel 001"] : firstRow
        XCTAssertTrue(future.waitForExistence(timeout: 12), app.debugDescription)
        if !grid {
            let replaced = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS %@", "Later Programme 001"),
                                                      object: future)
            XCTAssertEqual(XCTWaiter.wait(for: [replaced], timeout: 12), .completed, app.debugDescription)
        }
        let shifted = try await state(url)
        let shiftedWindows = try XCTUnwrap(shifted.guideWindows)
        XCTAssertEqual(shiftedWindows.map(\.channels), [firstBatch, nextBatch, firstBatch])
        let dateFormat = ISO8601DateFormatter()
        let previousStart = try XCTUnwrap(dateFormat.date(from: initialWindows[0].start))
        let previousEnd = try XCTUnwrap(dateFormat.date(from: initialWindows[0].end))
        let requested = try XCTUnwrap(shiftedWindows.last)
        XCTAssertEqual(dateFormat.date(from: requested.start), previousStart.addingTimeInterval(3 * 60 * 60))
        XCTAssertEqual(dateFormat.date(from: requested.end), previousEnd.addingTimeInterval(3 * 60 * 60))
        XCTAssertFalse(continuationRow.exists)
        XCTAssertTrue(shifted.lifecycle.isEmpty)
        XCTAssertTrue(shifted.media.values.allSatisfy { $0 == 0 })
        XCTAssertTrue(shifted.favoriteChanges.isEmpty)
        XCTAssertEqual(shifted.recordingWrites, 0)
        XCTAssertEqual(shifted.invalidRequests, 0)
    }

    @MainActor
    func testStandalonePremierePagesAuthoritativeRawRowsAndTunesOnlyTheConfirmedChannel() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_LIVE_GUIDE_PREMIERE_PAGING_URL"],
              let url = URL(string: address), url.host() == "127.0.0.1" else {
            throw XCTSkip("Run with the authorized sparse Premiere guide and rolling HLS fixture.")
        }
        continueAfterFailure = false
        let provider = environment["MOONFIN_LIVE_GUIDE_PREMIERE_PAGING_PROVIDER"] == "emby" ? "Emby" : "Jellyfin"
        XCUIDevice.shared.orientation = .portrait
        let app = launchHome(provider: provider, address: address)
        openLiveTV(in: app)
        tap(app.buttons["Program Guide"])
        chooseStandaloneGuideGrid(in: app)
        let schedule = app.scrollViews["liveGuide.standalone.schedule"]
        let filter = "liveGuide.standalone.filter"
        let ordinary = schedule.buttons["liveGuide.channel.guide-001"]
        let firstPremiere = schedule.buttons["liveGuide.channel.alpha"]
        let nextPremiere = schedule.buttons["liveGuide.channel.guide-111"]
        let feature = schedule.buttons["Premiere 061, Alpha Channel"]
        let filtered = schedule.buttons["liveGuide.filtered.alpha.alpha-premiere-ordinary"]
        func ids(_ range: ClosedRange<Int>) -> [String] {
            range.map { $0 == 61 ? "alpha" : String(format: "guide-%03d", $0) }
        }
        func changeFixture(_ action: String) async throws {
            var request = URLRequest(url: url.appending(path: "fixture/" + action))
            request.httpMethod = "POST"
            let (_, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 204)
        }

        XCTAssertTrue(ordinary.waitForExistence(timeout: 12), app.debugDescription)
        let initial = try await state(url)
        let window = try XCTUnwrap(initial.guideWindows?.first)
        XCTAssertEqual(initial.guideWindows?.map(\.channels), [ids(1...50)])
        XCTAssertTrue(initial.lifecycle.isEmpty)

        selectGuideFilter("Premiere", identifier: filter, in: app)
        XCTAssertTrue(firstPremiere.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertTrue(feature.exists)
        XCTAssertFalse(schedule.buttons["liveGuide.channel.guide-054"].exists)
        let selected = try await state(url)
        XCTAssertEqual(selected.guideWindows?.map(\.channels), [ids(1...50), ids(51...100)],
                       "Reuse the seen raw prefix and scan the next 50 channels for enough confirmed premieres.")

        XCTAssertTrue(filtered.exists)
        XCTAssertNotEqual(filtered.value as? String, "No Program")
        let filteredFrame = filtered.frame
        let featureFrame = feature.frame
        let alphaGap = schedule.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "liveGuide.gap.alpha."))
            .allElementsBoundByIndex.first { gap in
                let frame = gap.frame
                return featureFrame.minY <= frame.midY && frame.midY <= featureFrame.maxY
                    && filteredFrame.maxX < frame.midX && frame.midX < featureFrame.minX
            }
        XCTAssertEqual(alphaGap?.value as? String, "No Program",
                       "The actual gap between Alpha's excluded airing and Premiere must show No Program.")
        let firstPage = XCTAttachment(screenshot: app.screenshot())
        firstPage.name = "Locally filtered Premiere rows with the original schedule gap"
        firstPage.lifetime = .keepAlways
        add(firstPage)

        XCTAssertFalse(nextPremiere.isHittable)
        var paged = selected
        for _ in 0..<14 where (paged.guideWindows?.count ?? 0) < 3 {
            schedule.swipeUp(velocity: .slow)
            paged = try await state(url)
        }
        for _ in 0..<8 where !nextPremiere.isHittable { schedule.swipeUp(velocity: .slow) }
        XCTAssertTrue(nextPremiere.isHittable, app.debugDescription)
        let afterScroll = try await state(url)
        let windows = try XCTUnwrap(afterScroll.guideWindows)
        XCTAssertEqual(windows.map(\.channels), [ids(1...50), ids(51...100), ids(101...150)])
        XCTAssertTrue(windows.allSatisfy { $0.start == window.start && $0.end == window.end })
        XCTAssertTrue(afterScroll.lifecycle.isEmpty)
        XCTAssertEqual(afterScroll.invalidRequests, 0)

        selectGuideFilter("All", identifier: filter, in: app)
        XCTAssertTrue(schedule.waitForExistence(timeout: 8), app.debugDescription)
        for _ in 0..<8 where !ordinary.isHittable { schedule.swipeDown(velocity: .fast) }
        XCTAssertTrue(ordinary.isHittable, app.debugDescription)
        let returned = try await state(url)
        XCTAssertEqual(returned.guideWindows, windows)
        XCTAssertTrue(returned.lifecycle.isEmpty)

        selectGuideFilter("Premiere", identifier: filter, in: app)
        XCTAssertTrue(firstPremiere.waitForExistence(timeout: 12), app.debugDescription)
        try await changeFixture("revoke-alpha")
        tap(filtered)
        let error = app.alerts["Live TV Channel"]
        XCTAssertTrue(error.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertTrue(error.staticTexts["This channel is no longer available."].exists)
        let denied = try await state(url)
        XCTAssertTrue(denied.lifecycle.isEmpty)
        XCTAssertTrue(denied.media.values.allSatisfy { $0 == 0 })
        XCTAssertEqual(denied.invalidRequests, 0)
        tap(error.buttons["OK"])

        try await changeFixture("restore-alpha")
        tap(app.navigationBars["Program Guide"].buttons["BackButton"])
        tap(app.buttons["Program Guide"])
        chooseStandaloneGuideGrid(in: app)
        selectGuideFilter("Premiere", identifier: filter, in: app)
        XCTAssertTrue(firstPremiere.waitForExistence(timeout: 12), app.debugDescription)
        tap(filtered)
        let alphaTuner = ["prepare:alpha", "start:alpha"]
        var playing = try await state(url)
        for _ in 0..<60 where playing.lifecycle != alphaTuner || (playing.media["alpha"] ?? 0) == 0 {
            try await Task.sleep(for: .milliseconds(100))
            playing = try await state(url)
        }
        XCTAssertEqual(playing.lifecycle, alphaTuner)
        XCTAssertGreaterThan(playing.media["alpha"] ?? 0, 0)
        XCTAssertEqual(playing.media["beta"], 0)
        tapVisibleLivePlaybackButton("playback-close", in: app)
        var closed = try await state(url)
        for _ in 0..<50 where closed.lifecycle.last != "close:alpha" {
            try await Task.sleep(for: .milliseconds(100))
            closed = try await state(url)
        }
        XCTAssertEqual(closed.lifecycle, alphaTuner + ["stop:alpha", "close:alpha"])
        XCTAssertTrue(closed.favoriteChanges.isEmpty)
        XCTAssertEqual(closed.recordingWrites, 0)
        XCTAssertEqual(closed.invalidRequests, 0)
    }

    // test/viewmodels/live_tv_guide_view_model_test.dart applies a Favorite change to the selected channel.
    @MainActor
    func testStockJellyfinStandaloneGuideFavoritesOnlyTheSelectedAiringChannel() async throws {
        struct Fixture: Decodable {
            let selected: String
            let neighbor: String
            let title: String
            let channel: String
            let viewer: String
        }

        struct Receipt: Decodable {
            struct Event: Decodable {
                let method: String
                let path: String
                let status: Int
                let authorized: Bool
                let viewer: String?
                let favorite: Bool?
            }

            struct Window: Decodable, Equatable {
                let start: String
                let end: String
            }

            let reads: [Event]
            let writes: [Event]
            let guide: [Window]
            let playback: [Event]
        }

        let env = ProcessInfo.processInfo.environment
        guard let url = env["MOONFIN_GUIDE_STOCK_FAVORITE_URL"].flatMap(URL.init(string:)), url.host == "127.0.0.1",
              let key = env["MOONFIN_GUIDE_STOCK_FAVORITE_KEY"], let password = env["MOONFIN_GUIDE_STOCK_FAVORITE_PASSWORD"],
              let raw = env["MOONFIN_GUIDE_STOCK_FAVORITE_AIRING"] else {
            throw XCTSkip("Run with the disposable stock Jellyfin standalone Guide Favorites fixture.")
        }
        let stock = try JSONDecoder().decode(Fixture.self, from: Data(raw.utf8))
        let channelPath = "/LiveTv/Channels/" + stock.selected
        let favoritePath = "/UserFavoriteItems/" + stock.selected

        func receipt(_ phase: String = "state", method: String = "GET") async throws -> Receipt {
            var request = URLRequest(url: url.appending(path: "fixture/" + phase))
            request.httpMethod = method
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }

        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = launchHome(provider: "Jellyfin", address: url.absoluteString,
                             username: "guide-viewer", password: password)
        defer { app.terminate() }
        let libraries = app.navigationBars["Libraries"]
        let libraryTab = app.tabBars.buttons["Libraries"].firstMatch
        XCTAssertTrue(libraryTab.waitForExistence(timeout: 8), app.debugDescription)
        for _ in 0..<3 where !libraries.exists {
            let window = app.windows.firstMatch
            let frame = libraryTab.frame
            window.coordinate(withNormalizedOffset: .zero).withOffset(
                CGVector(dx: frame.midX - window.frame.minX, dy: frame.midY - window.frame.minY)
            ).tap()
            if libraries.waitForExistence(timeout: 2) { break }
        }
        XCTAssertTrue(libraries.exists, app.debugDescription)
        tap(app.buttons["Live TV"].firstMatch)
        tap(app.buttons["Program Guide"])
        chooseStandaloneGuideGrid(in: app)

        let schedule = app.scrollViews["liveGuide.standalone.schedule"]
        let selected = schedule.buttons["liveGuide.channel." + stock.selected].firstMatch
        let neighbor = schedule.buttons["liveGuide.channel." + stock.neighbor].firstMatch
        let card = schedule.buttons[stock.title + ", " + stock.channel].firstMatch
        let title = app.navigationBars[stock.title].firstMatch
        let favorite = app.buttons["liveGuide.standalone.favoriteChannel"].firstMatch
        let watch = app.buttons["Watch Live"].firstMatch
        let filter = "liveGuide.standalone.filter"

        func open(expect label: String) {
            XCTAssertTrue(card.waitForExistence(timeout: 8) && card.isHittable, app.debugDescription)
            tap(card)
            XCTAssertTrue(title.waitForExistence(timeout: 8) && watch.exists, app.debugDescription)
            XCTAssertTrue(favorite.wait(for: \.label, toEqual: label, timeout: 8), app.debugDescription)
        }

        func backIfNeeded() {
            if title.exists {
                let back = title.buttons["BackButton"].firstMatch
                tap(back.exists ? back : title.buttons.firstMatch)
            }
            XCTAssertTrue(schedule.waitForExistence(timeout: 8), app.debugDescription)
        }

        func verifyMutation(_ state: Receipt, since before: Receipt, method: String, value: Bool) throws {
            let writes = state.writes.dropFirst(before.writes.count)
            XCTAssertEqual(writes.count, 1)
            let write = try XCTUnwrap(writes.first)
            XCTAssertEqual(write.method, method)
            XCTAssertEqual(write.path, favoritePath)
            XCTAssertTrue(write.authorized && (200..<300).contains(write.status))
            let reads = state.reads.dropFirst(before.reads.count).filter {
                $0.path == channelPath && $0.viewer == stock.viewer && $0.authorized && $0.status == 200
            }
            XCTAssertTrue(reads.contains { $0.favorite == !value })
            XCTAssertEqual(reads.last?.favorite, value)
            XCTAssertTrue(state.playback.isEmpty)
        }

        XCTAssertTrue(selected.waitForExistence(timeout: 8) && neighbor.exists, app.debugDescription)
        let initial = try await receipt()
        let guideWindow = try XCTUnwrap(initial.guide.first)
        open(expect: "Favorite Channel")
        backIfNeeded()
        let cancelled = try await receipt()
        XCTAssertTrue(cancelled.writes.isEmpty && cancelled.playback.isEmpty)

        open(expect: "Favorite Channel")
        _ = try await receipt("deny-channel", method: "POST")
        tap(favorite)
        let refused = app.alerts["Favorite Channel"]
        XCTAssertTrue(refused.waitForExistence(timeout: 8), app.debugDescription)
        tap(refused.buttons["OK"])
        XCTAssertTrue(favorite.exists && favorite.label == "Favorite Channel", app.debugDescription)
        let denied = try await receipt()
        XCTAssertTrue(denied.writes.isEmpty && denied.playback.isEmpty)
        XCTAssertTrue(denied.reads.dropFirst(cancelled.reads.count).contains {
            $0.path == channelPath && $0.viewer == stock.viewer && $0.status == 403 && $0.authorized
        })

        _ = try await receipt("allow-channel", method: "POST")
        tap(favorite)
        XCTAssertTrue(favorite.wait(for: \.label, toEqual: "Unfavorite Channel", timeout: 8), app.debugDescription)
        let added = try await receipt()
        try verifyMutation(added, since: denied, method: "POST", value: true)
        backIfNeeded()

        selectGuideFilter("Favorites", identifier: filter, in: app)
        XCTAssertTrue(selected.waitForExistence(timeout: 8) && neighbor.exists, app.debugDescription)
        open(expect: "Unfavorite Channel")
        tap(favorite)
        let settled = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            !title.exists || (favorite.exists && favorite.label == "Favorite Channel")
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [settled], timeout: 8), .completed, app.debugDescription)
        backIfNeeded()
        XCTAssertTrue(neighbor.waitForExistence(timeout: 8) && !selected.exists, app.debugDescription)
        let removed = try await receipt()
        try verifyMutation(removed, since: added, method: "DELETE", value: false)

        selectGuideFilter("All", identifier: filter, in: app)
        XCTAssertTrue(selected.waitForExistence(timeout: 8) && neighbor.exists, app.debugDescription)
        open(expect: "Favorite Channel")
        backIfNeeded()
        let final = try await receipt()
        XCTAssertEqual(final.writes.count, 2)
        XCTAssertTrue(final.playback.isEmpty)
        XCTAssertTrue(final.guide.allSatisfy { $0 == guideWindow })
    }

    @MainActor
    func testStandaloneGuideFavoritesLoadsOnlyTheMissingConfirmedOffPageChannel() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_LIVE_GUIDE_FAVORITES_PAGING_URL"],
              let url = URL(string: address), url.host() == "127.0.0.1" else {
            throw XCTSkip("Run with the authenticated off-page Favorites guide fixture.")
        }
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = launchHome(provider: "Jellyfin", address: address)
        openLiveTV(in: app)
        tap(app.buttons["Program Guide"])
        let grid = environment["MOONFIN_LIVE_GUIDE_PAGING_MODE"] == "grid"
        if grid { chooseStandaloneGuideGrid(in: app) }
        let schedule = app.scrollViews[grid ? "liveGuide.standalone.schedule" : "liveGuide.standalone.nowNext"]
        let channel = grid ? "liveGuide.channel." : "liveGuide.nowNext."
        let ordinary = schedule.buttons[channel + "guide-001"]
        let firstFavorite = schedule.buttons[channel + "guide-007"]
        let offPageFavorite = schedule.buttons[channel + "guide-103"]
        let filter = "liveGuide.standalone.filter"
        XCTAssertTrue(ordinary.waitForExistence(timeout: 12), app.debugDescription)
        let initial = try await state(url)
        let start = try XCTUnwrap(initial.guideWindows)
        let firstPage = (1...50).map { String(format: "guide-%03d", $0) }
        XCTAssertEqual(start.map(\.channels), [firstPage])
        XCTAssertFalse(offPageFavorite.exists)
        XCTAssertTrue(initial.lifecycle.isEmpty)

        selectGuideFilter("Favorites", identifier: filter, in: app)
        XCTAssertTrue(firstFavorite.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(offPageFavorite.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(ordinary.exists)
        if grid {
            XCTAssertTrue(schedule.buttons["Programme 007, Guide Channel 007"].exists)
            XCTAssertTrue(schedule.buttons["Programme 103, Guide Channel 103"].exists)
        } else {
            XCTAssertTrue(firstFavorite.label.contains("Programme 007"), firstFavorite.debugDescription)
            XCTAssertTrue(offPageFavorite.label.contains("Programme 103"), offPageFavorite.debugDescription)
        }
        let favoriteState = try await state(url)
        let windows = try XCTUnwrap(favoriteState.guideWindows)
        XCTAssertEqual(windows.map(\.channels), [firstPage, ["guide-103"]],
                       "Favorited 007 is already cached; the only missing authorized favourite is 103.")
        XCTAssertEqual(windows.map(\.start), [start[0].start, start[0].start])
        XCTAssertEqual(windows.map(\.end), [start[0].end, start[0].end])
        XCTAssertTrue(favoriteState.lifecycle.isEmpty)
        let capture = XCTAttachment(screenshot: app.screenshot())
        capture.name = "The authorized off-page favorite and the already loaded favorite"
        capture.lifetime = .keepAlways
        add(capture)

        selectGuideFilter("All", identifier: filter, in: app)
        XCTAssertTrue(ordinary.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(offPageFavorite.exists, "Returning to All must not put a sparse favorite before the unrequested rows.")
        let restored = try await state(url)
        XCTAssertEqual(restored.guideWindows, windows)

        selectGuideFilter("Favorites", identifier: filter, in: app)
        XCTAssertTrue(firstFavorite.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(offPageFavorite.waitForExistence(timeout: 8), app.debugDescription)
        let returned = try await state(url)
        XCTAssertEqual(returned.guideWindows, windows)
        XCTAssertTrue(returned.lifecycle.isEmpty)
        XCTAssertTrue(returned.media.values.allSatisfy { $0 == 0 })
        XCTAssertTrue(returned.favoriteChanges.isEmpty)
        XCTAssertEqual(returned.recordingWrites, 0)
        XCTAssertEqual(returned.invalidRequests, 0)
    }

    @MainActor
    func testStandaloneMoviesGuideUsesCappedAuthenticatedSearchAndKeepsVerifiedGaps() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_LIVE_GUIDE_MOVIES_URL"],
              let url = URL(string: address), url.host() == "127.0.0.1" else {
            throw XCTSkip("Run with the authorized sparse Movies guide fixture.")
        }
        continueAfterFailure = false
        let emby = environment["MOONFIN_LIVE_GUIDE_MOVIES_PROVIDER"] == "emby"
        XCUIDevice.shared.orientation = .portrait
        let app = launchHome(provider: emby ? "Emby" : "Jellyfin", address: address)
        openLiveTV(in: app)
        tap(app.buttons["Program Guide"])
        chooseStandaloneGuideGrid(in: app)
        let filter = "liveGuide.standalone.filter"
        let grid = app.scrollViews["liveGuide.standalone.schedule"]
        let ordinary = grid.buttons["liveGuide.channel.movie-channel-001"]
        let firstMovie = grid.buttons["liveGuide.channel.movie-channel-075"]
        let nextMovie = grid.buttons["liveGuide.channel.movie-channel-275"]
        func ids(_ range: ClosedRange<Int>) -> [String] {
            range.map { String(format: "movie-channel-%03d", $0) }
        }
        func receipt() async throws -> MovieGuideReceipt {
            let (data, _) = try await URLSession.shared.data(from: url.appending(path: "fixture/state"))
            return try JSONDecoder().decode(MovieGuideReceipt.self, from: data)
        }
        XCTAssertTrue(ordinary.waitForExistence(timeout: 12), app.debugDescription)
        let initial = try await receipt()
        XCTAssertEqual(initial.guideReads.map(\.channels), [ids(1...50)])
        XCTAssertEqual(initial.guideReads.first?.method, "GET")
        XCTAssertEqual(initial.guideReads.first?.moviesOnly, false)
        let window = try XCTUnwrap(initial.guideReads.first)
        XCTAssertTrue(initial.tuneAttempts.isEmpty)

        selectGuideFilter("Movies", identifier: filter, in: app)
        XCTAssertTrue(firstMovie.waitForExistence(timeout: 12), app.debugDescription)
        let feature = grid.buttons["Feature 075, Guide Channel 075"]
        XCTAssertTrue(feature.exists)
        XCTAssertFalse(ordinary.exists)
        XCTAssertFalse(grid.buttons["liveGuide.channel.movie-channel-099"].exists)
        XCTAssertFalse(grid.buttons["liveGuide.channel.movie-channel-150"].exists)
        XCTAssertFalse(grid.buttons["liveGuide.channel.movie-channel-401"].exists)
        let expectedChannels = emby ? [ids(1...50), ids(1...100), ids(101...200), ids(75...98),
                                      ids(201...300), ids(301...400), ids(275...298)]
                                   : [ids(1...50), ids(1...200), ids(75...98), ids(201...400), ids(275...298)]
        let expectedMethods = emby ? Array(repeating: "GET", count: 7) : ["GET", "POST", "GET", "POST", "GET"]
        let expectedFlags = emby ? [false, true, true, false, true, true, false] : [false, true, false, true, false]
        let expectedFirstCount = emby ? 4 : 3
        let selected = try await receipt()
        let selectedCount = selected.guideReads.count
        XCTAssertTrue((expectedFirstCount...expectedChannels.count).contains(selectedCount),
                      "The first category page should have bounded flagged requests and one raw backfill. Reads: \(selected.guideReads.map { $0.channels.count })")
        if selectedCount > expectedFirstCount {
            let firstPrefetchRow = grid.buttons["liveGuide.channel.movie-channel-087"]
            XCTAssertTrue(firstPrefetchRow.isHittable, "Prefetch requires the viewport to have reached the last 12 of the first 24 matches.")
        }
        XCTAssertEqual(selected.guideReads.map(\.channels), Array(expectedChannels.prefix(selectedCount)))
        XCTAssertEqual(selected.guideReads.map(\.moviesOnly), Array(expectedFlags.prefix(selectedCount)))
        XCTAssertEqual(selected.guideReads.map(\.method), Array(expectedMethods.prefix(selectedCount)))
        XCTAssertTrue(selected.guideReads.allSatisfy { $0.start == window.start && $0.end == window.end })

        let filtered = grid.buttons["liveGuide.filtered.movie-channel-075.movie-channel-075-broadcast"]
        XCTAssertTrue(filtered.exists)
        XCTAssertNotEqual(filtered.value as? String, "No Program",
                          "The verified excluded non-movie airing must remain a blank schedule cell.")
        let filteredFrame = filtered.frame
        let featureFrame = feature.frame
        let movieGap = grid.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@",
                                                         "liveGuide.gap.movie-channel-075."))
            .allElementsBoundByIndex.first { gap in
                let frame = gap.frame
                return featureFrame.minY <= frame.midY && frame.midY <= featureFrame.maxY
                    && filteredFrame.maxX < frame.midX && frame.midX < featureFrame.minX
            }
        XCTAssertEqual(movieGap?.value as? String, "No Program",
                       "The empty time range between the excluded airing and the movie must show No Program.")
        let calendar = XCTAttachment(screenshot: app.screenshot())
        calendar.name = "Sparse filtered Movies in the actual programme grid"
        calendar.lifetime = .keepAlways
        add(calendar)

        XCTAssertFalse(nextMovie.isHittable)
        var paged = selected
        for _ in 0..<12 where paged.guideReads.count < expectedChannels.count {
            grid.swipeUp(velocity: .slow)
            paged = try await receipt()
        }
        for _ in 0..<8 where !nextMovie.isHittable { grid.swipeUp(velocity: .slow) }
        XCTAssertTrue(nextMovie.isHittable, app.debugDescription)
        let afterScroll = try await receipt()
        XCTAssertEqual(afterScroll.guideReads.map(\.channels), expectedChannels)
        XCTAssertEqual(afterScroll.guideReads.map(\.moviesOnly), expectedFlags)
        XCTAssertEqual(afterScroll.guideReads.map(\.method), expectedMethods)
        XCTAssertTrue(afterScroll.guideReads.allSatisfy { $0.start == window.start && $0.end == window.end })
        XCTAssertTrue(afterScroll.tuneAttempts.isEmpty)
        XCTAssertEqual(afterScroll.invalidRequests, 0)

        selectGuideFilter("All", identifier: filter, in: app)
        XCTAssertTrue(grid.waitForExistence(timeout: 8), app.debugDescription)
        for _ in 0..<6 where !ordinary.isHittable { grid.swipeDown(velocity: .fast) }
        XCTAssertTrue(ordinary.isHittable, app.debugDescription)
        XCTAssertFalse(firstMovie.exists)
        let returned = try await receipt()
        XCTAssertEqual(returned.guideReads, afterScroll.guideReads)
        XCTAssertTrue(returned.tuneAttempts.isEmpty)
        XCTAssertEqual(returned.invalidRequests, 0)
    }

    @MainActor
    func testStandaloneMoviesGuideFallsBackOnlyForAnExplicitUnsupportedFilter() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_LIVE_GUIDE_MOVIES_URL"],
              let url = URL(string: address), url.host() == "127.0.0.1",
              let status = environment["MOONFIN_LIVE_GUIDE_MOVIES_FILTER_STATUS"], ["400", "403"].contains(status) else {
            throw XCTSkip("Run with the Movies guide fixture returning HTTP 400 or 403 for the filter.")
        }
        continueAfterFailure = false
        let emby = environment["MOONFIN_LIVE_GUIDE_MOVIES_PROVIDER"] == "emby"
        XCUIDevice.shared.orientation = .portrait
        let app = launchHome(provider: emby ? "Emby" : "Jellyfin", address: address)
        openLiveTV(in: app)
        tap(app.buttons["Program Guide"])
        chooseStandaloneGuideGrid(in: app)
        let grid = app.scrollViews["liveGuide.standalone.schedule"]
        XCTAssertTrue(grid.buttons["liveGuide.channel.movie-channel-001"].waitForExistence(timeout: 12), app.debugDescription)
        selectGuideFilter("Movies", identifier: "liveGuide.standalone.filter", in: app)
        if status == "400" {
            XCTAssertTrue(grid.buttons["liveGuide.channel.movie-channel-075"].waitForExistence(timeout: 12), app.debugDescription)
        } else {
            XCTAssertTrue(app.staticTexts["Guide Unavailable"].waitForExistence(timeout: 12), app.debugDescription)
            XCTAssertFalse(grid.exists)
        }

        let (data, _) = try await URLSession.shared.data(from: url.appending(path: "fixture/state"))
        let receipt = try JSONDecoder().decode(MovieGuideReceipt.self, from: data)
        if emby {
            var expected = [1...50, 1...100, 101...200]
            if status == "400" { expected += [1...100, 101...200, 201...300, 301...400, 401...425] }
            XCTAssertEqual(receipt.guideReads.map(\.channels), expected.map { range in
                range.map { String(format: "movie-channel-%03d", $0) }
            })
            XCTAssertEqual(receipt.guideReads.map(\.method), Array(repeating: "GET", count: expected.count))
            XCTAssertEqual(receipt.guideReads.map(\.moviesOnly), [false, true, true] + Array(repeating: false, count: expected.count - 3))
        } else {
            XCTAssertEqual(receipt.guideReads.map { $0.channels.count }, status == "400" ? [50, 200, 425] : [50, 200])
            XCTAssertEqual(receipt.guideReads.map(\.moviesOnly), status == "400" ? [false, true, false] : [false, true])
        }
        let window = try XCTUnwrap(receipt.guideReads.first)
        XCTAssertTrue(receipt.guideReads.allSatisfy { $0.start == window.start && $0.end == window.end })
        XCTAssertTrue(receipt.tuneAttempts.isEmpty)
        XCTAssertEqual(receipt.invalidRequests, 0)
    }

    @MainActor
    func testStandaloneEmbyMoviesStopsFetchingWhenTheFilterIsSuperseded() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["MOONFIN_LIVE_GUIDE_MOVIES_SUPERSEDE"] == "1",
              let address = environment["MOONFIN_LIVE_GUIDE_MOVIES_URL"],
              let url = URL(string: address), url.host() == "127.0.0.1" else {
            throw XCTSkip("Run with the Emby Movies fixture holding its first category fragment.")
        }
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = launchHome(provider: "Emby", address: address)
        openLiveTV(in: app)
        tap(app.buttons["Program Guide"])
        chooseStandaloneGuideGrid(in: app)
        let filter = "liveGuide.standalone.filter"
        let grid = app.scrollViews["liveGuide.standalone.schedule"]
        let ordinary = grid.buttons["liveGuide.channel.movie-channel-001"]
        let movie = grid.buttons["liveGuide.channel.movie-channel-075"]
        func ids(_ range: ClosedRange<Int>) -> [String] {
            range.map { String(format: "movie-channel-%03d", $0) }
        }
        func receipt() async throws -> MovieGuideReceipt {
            let (data, _) = try await URLSession.shared.data(from: url.appending(path: "fixture/state"))
            return try JSONDecoder().decode(MovieGuideReceipt.self, from: data)
        }
        func waitForHeldFragment(_ status: String) async throws -> MovieGuideReceipt {
            var snapshot = try await receipt()
            for _ in 0..<60 where snapshot.heldMovieFragment != status {
                try await Task.sleep(for: .milliseconds(100))
                snapshot = try await receipt()
            }
            XCTAssertEqual(snapshot.heldMovieFragment, status)
            return snapshot
        }

        XCTAssertTrue(ordinary.waitForExistence(timeout: 12), app.debugDescription)
        selectGuideFilter("Movies", identifier: filter, in: app)
        let held = try await waitForHeldFragment("waiting")
        XCTAssertEqual(held.guideReads.map(\.channels), [ids(1...50), ids(1...100)])
        XCTAssertEqual(held.guideReads.map(\.filter), [nil, "IsMovie"])

        selectGuideFilter("All", identifier: filter, in: app)
        XCTAssertTrue(ordinary.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertFalse(movie.exists)
        var release = URLRequest(url: url.appending(path: "fixture/release-movies"))
        release.httpMethod = "POST"
        let (_, response) = try await URLSession.shared.data(for: release)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 204)
        let released = try await waitForHeldFragment("returned")
        XCTAssertEqual(released.guideReads, held.guideReads)

        selectGuideFilter("Movies", identifier: filter, in: app)
        XCTAssertTrue(movie.waitForExistence(timeout: 12), app.debugDescription)
        let completed = try await receipt()
        XCTAssertEqual(completed.guideReads.map(\.channels), [ids(1...50), ids(1...100), ids(1...100), ids(101...200), ids(75...98)])
        XCTAssertEqual(completed.guideReads.map(\.filter), [nil, "IsMovie", "IsMovie", "IsMovie", nil])
        XCTAssertEqual(completed.guideReads.map(\.method), Array(repeating: "GET", count: 5))
        let window = try XCTUnwrap(completed.guideReads.first)
        XCTAssertTrue(completed.guideReads.allSatisfy { $0.start == window.start && $0.end == window.end })
        XCTAssertTrue(completed.tuneAttempts.isEmpty)
        XCTAssertEqual(completed.invalidRequests, 0)
    }

    @MainActor
    func testStandaloneJellyfinGuidePagesExactSeriesSportsNewsAndKidsFlags() async throws {
        try await verifyStandaloneGuideCategoryRequests(provider: "Jellyfin")
    }

    @MainActor
    func testStandaloneEmbyGuidePagesExactSeriesSportsNewsAndKidsFlags() async throws {
        try await verifyStandaloneGuideCategoryRequests(provider: "Emby")
    }

    @MainActor
    private func verifyStandaloneGuideCategoryRequests(provider: String) async throws {
        let environment = ProcessInfo.processInfo.environment
        let configuredProvider = environment["MOONFIN_LIVE_GUIDE_CATEGORY_MATRIX_PROVIDER"] ?? "jellyfin"
        guard configuredProvider == provider.lowercased(), let address = environment["MOONFIN_LIVE_GUIDE_CATEGORY_MATRIX_URL"],
              let url = URL(string: address), url.host() == "127.0.0.1" else {
            throw XCTSkip("Run with the authorized \(provider) guide category matrix fixture.")
        }
        continueAfterFailure = false
        let emby = provider == "Emby"
        let deniesSports = environment["MOONFIN_LIVE_GUIDE_MATRIX_DENIED_SPORTS"] == "1"
        XCUIDevice.shared.orientation = .portrait
        let app = launchHome(provider: provider, address: address)
        openLiveTV(in: app)
        tap(app.buttons["Program Guide"])
        chooseStandaloneGuideGrid(in: app)
        let grid = app.scrollViews["liveGuide.standalone.schedule"]
        let filter = "liveGuide.standalone.filter"
        func channel(_ number: Int) -> XCUIElement {
            grid.buttons[String(format: "liveGuide.channel.movie-channel-%03d", number)]
        }
        func receipt() async throws -> MovieGuideReceipt {
            let (data, _) = try await URLSession.shared.data(from: url.appending(path: "fixture/state"))
            return try JSONDecoder().decode(MovieGuideReceipt.self, from: data)
        }

        XCTAssertTrue(channel(1).waitForExistence(timeout: 12), app.debugDescription)
        let initial = try await receipt()
        let window = try XCTUnwrap(initial.guideReads.first)
        var expected: [([Int], String?)] = [(Array(1...50), nil)]
        func expect(_ range: ClosedRange<Int>, flag: String? = nil) {
            if emby {
                for first in stride(from: range.lowerBound, through: range.upperBound, by: 100) {
                    expected.append((Array(first...min(first + 99, range.upperBound)), flag))
                }
            } else {
                expected.append((Array(range), flag))
            }
        }
        func confirmReads() async throws -> Int {
            let actual = try await receipt()
            XCTAssertEqual(actual.guideReads.map(\.channels.count), expected.map { $0.0.count },
                           "Filtering should read only the capped candidate batch and matching channels' raw schedules.")
            XCTAssertEqual(actual.guideReads.map(\.filter), expected.map(\.1))
            let channels = expected.map { range, _ in
                range.map { String(format: "movie-channel-%03d", $0) }
            }
            XCTAssertEqual(actual.guideReads.map(\.channels), channels)
            XCTAssertEqual(actual.guideReads.map(\.method), channels.map { ids in
                !emby && ids.joined(separator: ",").utf8.count > 1800 ? "POST" : "GET"
            })
            XCTAssertTrue(actual.guideReads.allSatisfy { $0.start == window.start && $0.end == window.end })
            XCTAssertTrue(actual.tuneAttempts.isEmpty)
            XCTAssertEqual(actual.invalidRequests, 0)
            return actual.guideReads.count
        }
        _ = try await confirmReads()

        selectGuideFilter("Series", identifier: filter, in: app)
        XCTAssertTrue(channel(55).waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertTrue(grid.buttons["Series 055, Guide Channel 055"].exists)
        XCTAssertFalse(channel(54).exists)
        XCTAssertFalse(channel(199).exists)
        XCTAssertFalse(channel(401).exists)
        expect(1...200, flag: "IsSeries")
        expect(55...84)
        var readCount = try await confirmReads()
        XCTAssertFalse(channel(255).isHittable)
        expect(201...400, flag: "IsSeries")
        expect(255...284)
        for _ in 0..<12 where readCount < expected.count {
            grid.swipeUp(velocity: .slow)
            readCount = try await receipt().guideReads.count
        }
        for _ in 0..<8 where !channel(255).isHittable { grid.swipeUp(velocity: .slow) }
        XCTAssertTrue(channel(255).isHittable, app.debugDescription)
        _ = try await confirmReads()

        selectGuideFilter("All", identifier: filter, in: app)
        XCTAssertTrue(grid.waitForExistence(timeout: 8), app.debugDescription)
        for _ in 0..<8 where !channel(1).isHittable { grid.swipeDown(velocity: .fast) }
        XCTAssertTrue(channel(1).isHittable, app.debugDescription)
        _ = try await confirmReads()

        for (label, candidates) in [("Sports", 89...118), ("News", 124...153), ("Kids", 165...194)] {
            selectGuideFilter(label, identifier: filter, in: app)
            expect(1...200, flag: "Is" + label)
            if deniesSports && label == "Sports" {
                XCTAssertTrue(app.staticTexts["Guide Unavailable"].waitForExistence(timeout: 12), app.debugDescription)
                XCTAssertFalse(grid.exists)
            } else {
                let first = candidates.lowerBound
                XCTAssertTrue(channel(first).waitForExistence(timeout: 12), app.debugDescription)
                XCTAssertTrue(grid.buttons[String(format: "%@ %03d, Guide Channel %03d", label, first, first)].exists)
                XCTAssertFalse(channel(55).exists)
                XCTAssertFalse(channel(54).exists)
                XCTAssertFalse(channel(199).exists)
                XCTAssertFalse(channel(401).exists)
                expect(candidates)
            }
            _ = try await confirmReads()
        }

        selectGuideFilter("Premiere", identifier: filter, in: app)
        XCTAssertTrue(channel(207).waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertTrue(grid.buttons["Premiere 207, Guide Channel 207"].exists)
        let cachedRaw = Set(expected.filter { $0.1 == nil }.flatMap(\.0))
        for first in stride(from: 1, through: 425, by: 50) {
            let missing = (first...min(first + 49, 425)).filter { !cachedRaw.contains($0) }
            if !missing.isEmpty { expected.append((missing, nil)) }
        }
        _ = try await confirmReads()
    }

    @MainActor
    func testStandaloneGridPinsChannelNamesWhileProgrammesScrollAndWatchesTheExactChannel() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_LIVE_GUIDE_CHANNEL_RAIL_URL"],
              let url = URL(string: address), url.host() == "127.0.0.1" else {
            throw XCTSkip("Run with the authorized empty guide and rolling HLS fixture.")
        }
        continueAfterFailure = false
        let provider = environment["MOONFIN_LIVE_GUIDE_CHANNEL_RAIL_PROVIDER"] == "emby" ? "Emby" : "Jellyfin"
        let rightToLeft = environment["MOONFIN_LIVE_GUIDE_CHANNEL_RAIL_RTL"] == "1"
        let panDirection: CGFloat = rightToLeft ? -1 : 1
        XCUIDevice.shared.orientation = .portrait
        let language = rightToLeft ? ["-AppleLanguages", "(ar)", "-AppleLocale", "ar_SA"] : []
        let app = launchHome(provider: provider, address: address, extraArguments: language,
                             homeTitle: rightToLeft ? "الرئيسية" : "Home")
        openLiveTV(in: app, librariesTitle: rightToLeft ? "المكتبات" : "Libraries",
                   liveTVTitle: rightToLeft ? "البث التلفزيوني المباشر" : "Live TV")
        tap(app.buttons["Program Guide"])
        chooseStandaloneGuideGrid(in: app, timelineTitle: rightToLeft ? "دليل الجدول الزمني" : "Guide Timeline")

        let grid = app.scrollViews["liveGuide.standalone.schedule"]
        let alpha = grid.buttons["liveGuide.channel.alpha"]
        let beta = grid.buttons["liveGuide.channel.beta"]
        let program = grid.buttons["Beta Upcoming, Beta Channel"]
        XCTAssertTrue(beta.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertTrue(program.exists)
        XCTAssertTrue(alpha.isHittable)
        XCTAssertTrue(beta.isHittable)
        let startAlpha = alpha.frame
        let startBeta = beta.frame
        let startProgram = program.frame
        if rightToLeft {
            let initialLayout = XCTAttachment(screenshot: app.screenshot())
            initialLayout.name = "Arabic Grid before moving the programme times"
            initialLayout.lifetime = .keepAlways
            add(initialLayout)
        }
        XCTAssertLessThan((startBeta.midX - grid.frame.midX) * panDirection, -60,
                          "The channel label must start at the actual leading edge for the writing direction.")
        XCTAssertEqual(startBeta.width, startAlpha.width, accuracy: 1)
        let initial = try await state(url)
        XCTAssertEqual(initial.guideWindows?.map(\.channels), [["alpha", "beta"]])
        XCTAssertTrue(initial.lifecycle.isEmpty)

        let appOrigin = app.coordinate(withNormalizedOffset: .zero)
        let viewport = grid.frame
        let programmeY = startBeta.midY - app.frame.minY
        let startFraction: CGFloat = rightToLeft ? 0.12 : 0.88
        let endFraction: CGFloat = rightToLeft ? 0.52 : 0.48
        let dragStart = appOrigin.withOffset(CGVector(dx: viewport.minX + viewport.width * startFraction - app.frame.minX,
                                                       dy: programmeY))
        let dragEnd = appOrigin.withOffset(CGVector(dx: viewport.minX + viewport.width * endFraction - app.frame.minX,
                                                     dy: programmeY))
        func panProgramAway() -> CGRect {
            var moved = program.frame
            for _ in 0..<3 where (startProgram.midX - moved.midX) * panDirection <= 60 {
                dragStart.press(forDuration: 0.1, thenDragTo: dragEnd, withVelocity: .slow, thenHoldForDuration: 0.3)
                moved = program.frame
            }
            return moved
        }
        let movedProgram = panProgramAway()
        XCTAssertGreaterThan((startProgram.midX - movedProgram.midX) * panDirection, 60,
                             "The schedule must physically pan independently of the channel names.")
        let panned = XCTAttachment(screenshot: app.screenshot())
        panned.name = "Standalone channels aligned beside the panned programmes"
        panned.lifetime = .keepAlways
        add(panned)
        XCTAssertEqual(beta.frame.midX, startBeta.midX, accuracy: 8,
                       "Beta must stay at its original leading position while its programme moves.")
        XCTAssertEqual(beta.frame.width, startBeta.width, accuracy: 1)
        XCTAssertEqual(alpha.frame.midX, startAlpha.midX, accuracy: 8)
        XCTAssertEqual(beta.frame.midY, startBeta.midY, accuracy: 8)
        XCTAssertEqual(movedProgram.midY, beta.frame.midY, accuracy: 8)
        XCTAssertTrue(alpha.isHittable)
        XCTAssertTrue(beta.isHittable)
        let browsing = try await state(url)
        XCTAssertEqual(browsing.guideWindows, initial.guideWindows)
        XCTAssertTrue(browsing.lifecycle.isEmpty)
        XCTAssertTrue(browsing.media.values.allSatisfy { $0 == 0 })

        let visibleProgramStart = max(movedProgram.minX, (rightToLeft ? grid.frame.minX : beta.frame.maxX) + 6)
        let visibleProgramEnd = min(movedProgram.maxX, (rightToLeft ? beta.frame.minX : grid.frame.maxX) - 6)
        XCTAssertGreaterThan(visibleProgramEnd - visibleProgramStart, 24)
        appOrigin.withOffset(CGVector(dx: (visibleProgramStart + visibleProgramEnd) / 2 - app.frame.minX,
                                      dy: movedProgram.midY - app.frame.minY)).tap()
        let details = app.navigationBars["Beta Upcoming"]
        XCTAssertTrue(details.waitForExistence(timeout: 12), app.debugDescription)
        let reviewingDetails = try await state(url)
        XCTAssertTrue(reviewingDetails.lifecycle.isEmpty)
        XCTAssertTrue(reviewingDetails.media.values.allSatisfy { $0 == 0 })
        tap(details.buttons["BackButton"])
        XCTAssertTrue(beta.waitForExistence(timeout: 12), app.debugDescription)

        XCTAssertGreaterThan((startProgram.midX - panProgramAway().midX) * panDirection, 60)
        XCTAssertEqual(beta.frame.midX, startBeta.midX, accuracy: 8)
        tap(beta)
        let betaTuner = ["prepare:beta", "start:beta"]
        var playing = try await state(url)
        for _ in 0..<60 where playing.lifecycle != betaTuner || (playing.media["beta"] ?? 0) == 0 {
            try await Task.sleep(for: .milliseconds(100))
            playing = try await state(url)
        }
        XCTAssertEqual(playing.lifecycle, betaTuner)
        XCTAssertGreaterThan(playing.media["beta"] ?? 0, 0)
        tapVisibleLivePlaybackButton("playback-close", in: app)
        var closed = try await state(url)
        for _ in 0..<50 where closed.lifecycle.last != "close:beta" {
            try await Task.sleep(for: .milliseconds(100))
            closed = try await state(url)
        }
        XCTAssertEqual(closed.lifecycle, betaTuner + ["stop:beta", "close:beta"])
        XCTAssertEqual(closed.guideWindows, initial.guideWindows)
        XCTAssertEqual(closed.media["alpha"], 0)
        XCTAssertTrue(closed.favoriteChanges.isEmpty)
        XCTAssertEqual(closed.recordingWrites, 0)
        XCTAssertEqual(closed.invalidRequests, 0)
    }

    @MainActor
    func testStandaloneGenuineGuideGapWatchesOnlyItsConfirmedChannel() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_LIVE_GUIDE_STANDALONE_GAP_URL"],
              let url = URL(string: address), url.host() == "127.0.0.1" else {
            throw XCTSkip("Run with the authorized empty guide and rolling HLS fixture.")
        }
        continueAfterFailure = false
        let provider = environment["MOONFIN_LIVE_GUIDE_STANDALONE_GAP_PROVIDER"] == "emby" ? "Emby" : "Jellyfin"
        XCUIDevice.shared.orientation = .portrait
        let app = launchHome(provider: provider, address: address)
        openLiveTV(in: app)
        func openGuide() {
            tap(app.buttons["Program Guide"])
            chooseStandaloneGuideGrid(in: app)
        }
        func reopenGuide() {
            tap(app.navigationBars["Program Guide"].buttons["BackButton"])
            openGuide()
        }
        func changeFixture(_ action: String) async throws {
            var request = URLRequest(url: url.appending(path: "fixture/" + action))
            request.httpMethod = "POST"
            let (_, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 204)
        }
        func assertUntuned() async throws {
            let receipt = try await state(url)
            XCTAssertTrue(receipt.lifecycle.isEmpty)
            XCTAssertTrue(receipt.media.values.allSatisfy { $0 == 0 })
            XCTAssertEqual(receipt.invalidRequests, 0)
        }

        openGuide()
        let schedule = app.scrollViews["liveGuide.standalone.schedule"]
        let beta = schedule.buttons["liveGuide.channel.beta"]
        let betaGap = schedule.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "liveGuide.gap.beta.")).firstMatch
        XCTAssertTrue(beta.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertTrue(schedule.staticTexts["No Program"].firstMatch.exists || betaGap.value as? String == "No Program")
        XCTAssertTrue(betaGap.waitForExistence(timeout: 8),
                      "The authorized standalone Beta row must expose a real No Program slot as an action.")
        XCTAssertEqual(betaGap.value as? String, "No Program")
        XCTAssertTrue(betaGap.label.contains("Beta Channel"))
        try await assertUntuned()
        let initial = try await state(url)
        XCTAssertEqual(initial.guideWindows?.map(\.channels), [["alpha", "beta"]])

        let error = app.alerts["Live TV Channel"]
        try await changeFixture("revoke-beta")
        tap(betaGap)
        XCTAssertTrue(error.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertTrue(error.staticTexts["This channel is no longer available."].exists)
        try await assertUntuned()
        let revoked = try await state(url)
        XCTAssertEqual(revoked.guideWindows?.last?.channels, ["alpha"])
        tap(error.buttons["OK"])

        try await changeFixture("restore-beta")
        reopenGuide()
        XCTAssertTrue(betaGap.waitForExistence(timeout: 12), app.debugDescription)
        try await changeFixture("replace-gap-channel")
        tap(betaGap)
        XCTAssertTrue(error.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertTrue(error.staticTexts["This channel is no longer available."].exists)
        try await assertUntuned()
        let replaced = try await state(url)
        XCTAssertEqual(replaced.guideWindows?.last?.channels, ["alpha", "beta-replacement"])
        tap(error.buttons["OK"])

        try await changeFixture("restore-gap-channel")
        reopenGuide()
        XCTAssertTrue(betaGap.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertEqual(betaGap.value as? String, "No Program")
        let actionableGap = XCTAttachment(screenshot: app.screenshot())
        actionableGap.name = "Standalone guide's genuine Beta gap"
        actionableGap.lifetime = .keepAlways
        add(actionableGap)
        tap(betaGap)
        let betaTuner = ["prepare:beta", "start:beta"]
        var playing = try await state(url)
        for _ in 0..<60 where playing.lifecycle != betaTuner || (playing.media["beta"] ?? 0) == 0 {
            try await Task.sleep(for: .milliseconds(100))
            playing = try await state(url)
        }
        XCTAssertEqual(playing.lifecycle, betaTuner)
        XCTAssertGreaterThan(playing.media["beta"] ?? 0, 0)
        XCTAssertEqual(playing.media["alpha"], 0)

        tapVisibleLivePlaybackButton("playback-close", in: app)
        var closed = try await state(url)
        for _ in 0..<50 where closed.lifecycle.last != "close:beta" {
            try await Task.sleep(for: .milliseconds(100))
            closed = try await state(url)
        }
        XCTAssertEqual(closed.lifecycle, betaTuner + ["stop:beta", "close:beta"])
        XCTAssertEqual(closed.media["alpha"], 0)
        XCTAssertTrue(closed.favoriteChanges.isEmpty)
        XCTAssertEqual(closed.recordingWrites, 0)
        XCTAssertEqual(closed.invalidRequests, 0)
    }

    @MainActor
    func testEmptyGuideCellWatchesOnlyItsExactAuthorizedChannel() async throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_LIVE_GUIDE_GAP_URL"],
              let url = URL(string: address), url.host() == "127.0.0.1" else {
            throw XCTSkip("Run with the authorized guide gap and rolling HLS fixture.")
        }
        continueAfterFailure = false
        let app = launchChannel(provider: "Jellyfin", address: address)
        let preview = app.buttons["playback.guide.preview"]
        let guideBar = app.navigationBars["Program Guide"]
        let alert = app.alerts["Live TV Channel"]
        let alphaTuner = ["prepare:alpha", "start:alpha"]

        func gap(_ channel: String) -> XCUIElement {
            app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "liveGuide.gap." + channel + ".")).firstMatch
        }

        func changeFixture(_ action: String) async throws {
            var request = URLRequest(url: url.appending(path: "fixture/" + action))
            request.httpMethod = "POST"
            let (_, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 204)
        }

        func assertStillPlayingAlpha() async throws {
            let receipt = try await state(url)
            XCTAssertEqual(receipt.lifecycle, alphaTuner)
            XCTAssertEqual(receipt.media["beta"], 0)
            XCTAssertEqual(receipt.recordingWrites, 0)
            XCTAssertEqual(receipt.favoriteChanges, [])
            XCTAssertEqual(receipt.invalidRequests, 0)
        }

        tapVisibleLivePlaybackButton("playback.liveGuide", in: app)
        let alpha = gap("alpha")
        let beta = gap("beta")
        XCTAssertTrue(preview.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(app.buttons["playback.guide.current"].exists)
        XCTAssertFalse(app.buttons["playback.guide.next"].exists)
        XCTAssertTrue(alpha.waitForExistence(timeout: 8), "The empty timetable should offer Alpha live. \(app.debugDescription)")
        XCTAssertTrue(beta.exists, "A gap before a later program should also be actionable.")
        tap(alpha)
        XCTAssertTrue(guideBar.waitForNonExistence(timeout: 8), app.debugDescription)
        try await assertStillPlayingAlpha()

        tapVisibleLivePlaybackButton("playback.liveGuide", in: app)
        XCTAssertTrue(beta.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.buttons["liveGuide.channel.alpha"].isSelected)
        try await changeFixture("revoke-beta")
        tap(beta)
        XCTAssertTrue(alert.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(alert.staticTexts["This channel is no longer available."].exists)
        XCTAssertTrue(guideBar.exists)
        try await assertStillPlayingAlpha()
        tap(alert.buttons["OK"])

        try await changeFixture("restore-beta")
        try await changeFixture("replace-gap-channel")
        tap(beta)
        XCTAssertTrue(alert.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(alert.staticTexts["This channel is no longer available."].exists)
        try await assertStillPlayingAlpha()
        tap(alert.buttons["OK"])

        try await changeFixture("restore-gap-channel")
        tap(beta)
        XCTAssertTrue(guideBar.waitForNonExistence(timeout: 8), app.debugDescription)
        let retuned = alphaTuner + ["stop:alpha", "close:alpha", "prepare:beta", "start:beta"]
        var receipt = try await state(url)
        for _ in 0..<60 where receipt.lifecycle != retuned || (receipt.media["beta"] ?? 0) == 0 {
            try await Task.sleep(for: .milliseconds(100))
            receipt = try await state(url)
        }
        XCTAssertEqual(receipt.lifecycle, retuned)
        XCTAssertGreaterThan(receipt.media["beta"] ?? 0, 0)

        tapVisibleLivePlaybackButton("playback.liveGuide", in: app)
        XCTAssertTrue(beta.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.buttons["liveGuide.channel.beta"].isSelected)
        XCTAssertFalse(app.buttons["playback.guide.current"].exists)
        let upcoming = app.buttons["playback.guide.next"]
        XCTAssertTrue(upcoming.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(upcoming.label.contains("Beta Upcoming"))
        tap(beta)
        XCTAssertTrue(guideBar.waitForNonExistence(timeout: 8), app.debugDescription)
        let returned = try await state(url)
        XCTAssertEqual(returned.lifecycle, retuned)

        tapVisibleLivePlaybackButton("playback-close", in: app)
        for _ in 0..<50 where receipt.lifecycle.last != "close:beta" {
            try await Task.sleep(for: .milliseconds(100))
            receipt = try await state(url)
        }
        XCTAssertEqual(receipt.lifecycle, retuned + ["stop:beta", "close:beta"])
        XCTAssertGreaterThan(receipt.media["alpha"] ?? 0, 0)
        XCTAssertEqual(receipt.recordingWrites, 0)
        XCTAssertEqual(receipt.favoriteChanges, [])
        XCTAssertEqual(receipt.invalidRequests, 0)
    }

    @MainActor
    private func openBetaUpcoming(in app: XCUIApplication) {
        let upcoming = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Beta Upcoming")).firstMatch
        let grid = app.scrollViews.containing(.button, identifier: "liveGuide.channel.beta").firstMatch
        XCTAssertTrue(grid.waitForExistence(timeout: 8), app.debugDescription)
        for _ in 0..<4 where !upcoming.isHittable {
            grid.swipeLeft()
        }
        tap(upcoming)
        XCTAssertTrue(app.navigationBars["Beta Upcoming"].waitForExistence(timeout: 8))
    }

    @MainActor
    func testHomeOnNowRejectsChangedAndRevokedAiringsBeforeTuningTheExactChannel() async throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_HOME_ON_NOW_URL"],
              let url = URL(string: address), url.host == "127.0.0.1" else {
            throw XCTSkip("Run with the authorized Home On Now fixture and rolling HLS.")
        }
        continueAfterFailure = false
        let app = launchHome(provider: "Jellyfin", address: address,
                             extraArguments: ["-alwaysAuthenticateSavedProfiles", "NO", "-showServerMessagesButton", "NO"])

        func seekState() async throws -> HomeOnNowState {
            let (data, response) = try await URLSession.shared.data(from: url.appending(path: "fixture/state"))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(HomeOnNowState.self, from: data)
        }

        func changeFixture(_ path: String) async throws {
            var request = URLRequest(url: url.appending(path: "fixture/" + path))
            request.httpMethod = "POST"
            let (_, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 204)
        }

        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 12), app.debugDescription)
        tap(app.buttons["home.options"])
        tap(app.buttons["Edit Home"])
        let setting = app.switches["home.row.builtin:onNow"]
        let form = app.collectionViews.containing(.switch, identifier: "home.activity.merge").firstMatch
        for _ in 0..<15 where !setting.isHittable {
            if form.exists { form.swipeUp() } else { app.swipeUp() }
        }
        XCTAssertTrue(setting.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(setting.value as? String, "0")
        let before = try await seekState()
        XCTAssertEqual(before.recommendations, 0)
        XCTAssertTrue(before.lifecycle.isEmpty)
        for _ in 0..<3 where setting.value as? String != "1" {
            setting.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.5)).tap()
        }
        XCTAssertEqual(setting.value as? String, "1", app.debugDescription)
        tap(app.navigationBars["Edit Home"].buttons["Done"])

        let alpha = app.buttons["home.onNow.program.alpha-program"]
        let beta = app.buttons["home.onNow.program.beta-program"]
        XCTAssertTrue(alpha.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertTrue(beta.exists, app.debugDescription)
        XCTAssertFalse(app.buttons["home.onNow.program.alpha-expired"].exists)
        XCTAssertFalse(app.buttons["home.onNow.program.alpha-upcoming"].exists)
        XCTAssertFalse(app.buttons["home.onNow.program.unknown-program"].exists)
        XCTAssertTrue(alpha.label.contains("Alpha Program"))
        XCTAssertTrue(alpha.label.contains("Alpha Channel"))

        // The pinned Program destination tunes the channel. A stale card must fail in Home.
        let unavailable = app.alerts["Couldn’t Watch Live"]
        try await changeFixture("change-airing")
        tap(alpha)
        XCTAssertTrue(unavailable.waitForExistence(timeout: 10), app.debugDescription)
        let changed = try await seekState()
        XCTAssertTrue(changed.lifecycle.isEmpty)
        XCTAssertEqual(changed.scheduleChecks, ["alpha"])
        tap(unavailable.buttons["OK"])

        let replacement = app.buttons["home.onNow.program.alpha-replacement"]
        XCTAssertTrue(replacement.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertTrue(app.navigationBars["Home"].exists)
        replacement.press(forDuration: 0.8)
        tap(app.buttons["Details"])
        XCTAssertTrue(app.navigationBars["Alpha Replacement"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.buttons["home.onNow.watch"].exists)
        XCTAssertTrue(app.staticTexts["Description for the current program."].exists)
        let viewingDetails = try await seekState()
        XCTAssertTrue(viewingDetails.lifecycle.isEmpty)
        let listingsBeforeReturn = viewingDetails.recommendations
        tap(app.navigationBars["Alpha Replacement"].buttons["BackButton"])
        var returned = try await seekState()
        for _ in 0..<40 where returned.recommendations <= listingsBeforeReturn {
            try await Task.sleep(for: .milliseconds(100))
            returned = try await seekState()
        }
        XCTAssertGreaterThan(returned.recommendations, listingsBeforeReturn)
        XCTAssertTrue(beta.exists)

        try await changeFixture("revoke-beta")
        tap(beta)
        XCTAssertTrue(unavailable.waitForExistence(timeout: 10), app.debugDescription)
        let revoked = try await seekState()
        XCTAssertTrue(revoked.lifecycle.isEmpty)
        XCTAssertEqual(revoked.scheduleChecks, ["alpha"])
        tap(unavailable.buttons["OK"])

        XCTAssertTrue(beta.waitForNonExistence(timeout: 12), app.debugDescription)
        XCTAssertTrue(app.navigationBars["Home"].exists)
        tap(replacement)
        let close = app.buttons["playback-close"]
        XCTAssertTrue(close.waitForExistence(timeout: 15), app.debugDescription)
        var during = try await seekState()
        for _ in 0..<45 where during.lifecycle.last != "start:alpha" || (during.segments["alpha"] ?? 0) == 0 {
            try await Task.sleep(for: .milliseconds(150))
            during = try await seekState()
        }
        XCTAssertEqual(during.lifecycle, ["prepare:alpha", "start:alpha"])
        XCTAssertEqual(during.scheduleChecks, ["alpha", "alpha"])
        XCTAssertGreaterThan(during.segments["alpha"] ?? 0, 0)
        XCTAssertEqual(during.segments["beta"], 0)
        tap(close)
        var final = try await seekState()
        for _ in 0..<45 where final.lifecycle.last != "close:alpha" {
            try await Task.sleep(for: .milliseconds(150))
            final = try await seekState()
        }
        XCTAssertEqual(final.lifecycle, ["prepare:alpha", "start:alpha", "stop:alpha", "close:alpha"])
        XCTAssertEqual(final.invalidRequests, 0)
        XCTAssertEqual(final.recordingWrites, 0)
    }

    @MainActor
    func testHomeOnNowShowsAuthorizedRecommendedArtworkAndKeepsItsExactTune() async throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_HOME_ON_NOW_ARTWORK_URL"],
              let url = URL(string: address), url.host == "127.0.0.1" else {
            throw XCTSkip("Run with the authorized Home On Now artwork fixture.")
        }
        continueAfterFailure = false
        let provider = ProcessInfo.processInfo.environment["MOONFIN_HOME_ON_NOW_ARTWORK_PROVIDER"] == "emby" ? "Emby" : "Jellyfin"
        let app = launchHome(provider: provider, address: address,
                             extraArguments: ["-homeRowsStyle", "v1", "-alwaysAuthenticateSavedProfiles", "NO",
                                              "-showServerMessagesButton", "NO"])

        func receipt() async throws -> HomeOnNowState {
            let (data, response) = try await URLSession.shared.data(from: url.appending(path: "fixture/state"))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(HomeOnNowState.self, from: data)
        }
        func waitForReceipt(_ message: String, until matches: (HomeOnNowState) -> Bool) async throws -> HomeOnNowState {
            var state = try await receipt()
            for _ in 0..<100 where !matches(state) {
                try await Task.sleep(for: .milliseconds(100))
                state = try await receipt()
            }
            XCTAssertTrue(matches(state), message + " \(state)")
            return state
        }
        func changeFixture(_ path: String) async throws {
            var request = URLRequest(url: url.appending(path: "fixture/" + path))
            request.httpMethod = "POST"
            let (_, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 204)
        }
        func assertArtwork(_ card: XCUIElement, colors: [[Int]]) throws {
            var matches = 0
            for _ in 0..<8 where matches < colors.count {
                let pixels = try livePreviewSample(card.screenshot()).rgb
                matches = colors.filter { color in
                    stride(from: 0, to: pixels.count, by: 3).filter { index in
                        zip(pixels[index..<index + 3], color).allSatisfy { abs(Int($0) - $1) <= 28 }
                    }.count >= 5
                }.count
            }
            XCTAssertEqual(matches, colors.count, "The visible On Now card must show the expected artwork colors.")
        }

        tap(app.buttons["home.options"])
        tap(app.buttons["Edit Home"])
        let setting = app.switches["home.row.builtin:onNow"]
        let form = app.collectionViews.containing(.switch, identifier: "home.activity.merge").firstMatch
        for _ in 0..<15 where !setting.isHittable {
            if form.exists { form.swipeUp() } else { app.swipeUp() }
        }
        XCTAssertTrue(setting.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(setting.value as? String, "0")
        let disabled = try await receipt()
        XCTAssertEqual(disabled.recommendations, 0)
        XCTAssertEqual(disabled.programmeImages, [])
        for _ in 0..<3 where setting.value as? String != "1" {
            setting.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.5)).tap()
        }
        XCTAssertEqual(setting.value as? String, "1", app.debugDescription)
        tap(app.navigationBars["Edit Home"].buttons["Done"])

        let alpha = app.buttons["home.onNow.program.alpha-program"]
        let beta = app.buttons["home.onNow.program.beta-program"]
        XCTAssertTrue(alpha.waitForExistence(timeout: 12), app.debugDescription)
        reveal(alpha, in: app)
        let initial = try await waitForReceipt("On Now must request the authorized recommendation's exact own Primary.") {
            $0.programmeImages?.contains("alpha-program") == true && ($0.artwork?["alpha"] ?? 0) > 0
        }
        XCTAssertFalse(initial.programmeImages?.contains("beta-program") ?? true, "An airing without programme art keeps the logo.")
        XCTAssertTrue(initial.lifecycle.isEmpty)
        try assertArtwork(alpha, colors: [[240, 16, 224]])

        try await changeFixture("change-airing")
        tap(alpha)
        let unavailable = app.alerts["Couldn’t Watch Live"]
        XCTAssertTrue(unavailable.waitForExistence(timeout: 12), app.debugDescription)
        let rejected = try await receipt()
        XCTAssertEqual(rejected.scheduleChecks, ["alpha"])
        XCTAssertTrue(rejected.lifecycle.isEmpty)
        tap(unavailable.buttons["OK"])

        let current = app.buttons["home.onNow.program.alpha-replacement"]
        XCTAssertTrue(current.waitForExistence(timeout: 12), app.debugDescription)
        reveal(current, in: app)
        XCTAssertTrue(current.label.contains("Alpha Replacement"))
        let updated = try await waitForReceipt("The refreshed airing must request its own promoted Primary.") {
            $0.programmeImages?.contains("alpha-replacement") == true
        }
        let programmeColors = [[236, 59, 37], [44, 182, 88], [39, 119, 222], [239, 199, 58]]
        try assertArtwork(current, colors: programmeColors)
        try await changeFixture("release-on-now-artwork")
        _ = try await waitForReceipt("Release the previous programme image after its card was replaced.") { $0.releasedArtwork == true }
        XCTAssertFalse(alpha.exists)
        try assertArtwork(current, colors: programmeColors)
        let capture = XCTAttachment(screenshot: app.screenshot())
        capture.name = "Current authorized On Now programme artwork and channel caption"
        capture.lifetime = .keepAlways
        add(capture)
        XCTAssertGreaterThan(updated.recommendations, initial.recommendations)

        XCTAssertTrue(beta.waitForExistence(timeout: 8), app.debugDescription)
        let shelf = app.scrollViews.containing(.button, identifier: "home.onNow.program.beta-program").firstMatch
        if beta.frame.maxX > app.frame.maxX - 2 { shelf.swipeLeft() }
        _ = try await waitForReceipt("The second card should try its newly advertised Primary while retaining the channel logo.") {
            $0.programmeImages?.contains("beta-program") == true && ($0.artwork?["beta"] ?? 0) > 0
        }
        try assertArtwork(beta, colors: [[248, 140, 24]])
        let beforeTune = try await receipt()
        XCTAssertEqual(beforeTune.redirectTargetHits, 0)
        XCTAssertEqual(beforeTune.programmeDetails, [])
        XCTAssertEqual(beforeTune.scheduleChecks, ["alpha"])
        XCTAssertEqual(Set(beforeTune.programmeImages ?? []), ["alpha-program", "alpha-replacement", "beta-program"])
        XCTAssertTrue(beforeTune.lifecycle.isEmpty)
        if !current.isHittable { shelf.swipeRight() }
        tap(current)

        let close = app.buttons["playback-close"]
        XCTAssertTrue(close.waitForExistence(timeout: 15), app.debugDescription)
        let playing = try await waitForReceipt("An explicit card tap must open only the exact authorized Alpha HLS.") {
            $0.lifecycle == ["prepare:alpha", "start:alpha"] && ($0.segments["alpha"] ?? 0) > 0
        }
        XCTAssertEqual(playing.scheduleChecks, ["alpha", "alpha"])
        XCTAssertEqual(playing.segments["beta"], 0)
        tap(close)
        let finished = try await waitForReceipt("The same Alpha tuner must close normally.") {
            $0.lifecycle.last == "close:alpha"
        }
        XCTAssertEqual(finished.lifecycle, ["prepare:alpha", "start:alpha", "stop:alpha", "close:alpha"])
        XCTAssertEqual(finished.programmeDetails, [])
        XCTAssertEqual(finished.redirectTargetHits, 0)
        XCTAssertEqual(finished.invalidRequests, 0)
        XCTAssertEqual(finished.recordingWrites, 0)
    }

    @MainActor
    func testClassicOnNowImageTypesAreIndependentAndKeepProviderOrder() async throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_HOME_ON_NOW_IMAGE_TYPES_URL"],
              let url = URL(string: address), url.host == "127.0.0.1" else {
            throw XCTSkip("Run with the authorized Home On Now image types fixture.")
        }
        continueAfterFailure = false
        let provider = ProcessInfo.processInfo.environment["MOONFIN_HOME_ON_NOW_IMAGE_TYPES_PROVIDER"] == "emby" ? "Emby" : "Jellyfin"
        let app = launchHome(provider: provider, address: address,
                             extraArguments: ["-homeRowsStyle", "v1", "-alwaysAuthenticateSavedProfiles", "NO",
                                              "-showServerMessagesButton", "NO"])
        let alpha = app.buttons["home.onNow.program.alpha-program"]
        let beta = app.buttons["home.onNow.program.beta-program"]
        let editForm = app.collectionViews.containing(.switch, identifier: "home.activity.merge").firstMatch

        func receipt() async throws -> HomeOnNowState {
            let (data, response) = try await URLSession.shared.data(from: url.appending(path: "fixture/state"))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(HomeOnNowState.self, from: data)
        }

        func openEditor() {
            tap(app.buttons["home.options"])
            tap(app.buttons["Edit Home"])
        }

        func setRow(_ id: String, enabled: Bool) {
            let toggle = app.switches["home.row.builtin:" + id]
            for _ in 0..<15 where !toggle.isHittable {
                if editForm.exists { editForm.swipeUp() } else { app.swipeUp() }
            }
            XCTAssertTrue(toggle.waitForExistence(timeout: 5), app.debugDescription)
            let value = enabled ? "1" : "0"
            for _ in 0..<3 where toggle.value as? String != value {
                toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.5)).tap()
            }
            XCTAssertEqual(toggle.value as? String, value)
        }

        func chooseImage(_ value: String, for row: String, keeping otherRow: String,
                         value otherValue: String, afterRowToggle: Bool = false) {
            let artworkSettings = app.descendants(matching: .any)["home.imageTypes"].firstMatch
            for _ in 0..<12 where !artworkSettings.isHittable {
                let viewport = editForm.exists ? editForm : app
                if afterRowToggle { viewport.swipeDown() } else { viewport.swipeUp() }
            }
            XCTAssertTrue(artworkSettings.isHittable, app.debugDescription)
            tap(artworkSettings)

            func picker(for row: String, returningUp: Bool = false) -> XCUIElement {
                let item = app.descendants(matching: .any)["home.imageTypes.row.builtin:" + row].firstMatch
                for _ in 0..<6 {
                    if item.isHittable { break }
                    if returningUp { app.swipeDown() } else { app.swipeUp() }
                }
                XCTAssertTrue(item.waitForExistence(timeout: 5), "The authorized Classic On Now row needs its own native artwork choice.")
                return item
            }

            func assertChoice(_ choice: String, on item: XCUIElement) {
                let selected = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label ENDSWITH %@", choice), object: item)
                XCTAssertEqual(XCTWaiter.wait(for: [selected], timeout: 6), .completed, item.debugDescription)
            }

            let item = picker(for: row)
            tap(item)
            tap(app.buttons[value])
            assertChoice(value, on: item)
            assertChoice(otherValue, on: picker(for: otherRow, returningUp: otherRow == "liveTV"))
            tap(app.navigationBars["Image Type per Row"].buttons["BackButton"])
        }

        func finishEditor() {
            tap(app.navigationBars["Edit Home"].buttons["Done"])
            XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 8))
        }

        func exactPixels(_ card: XCUIElement, colors: [[Int]]) throws {
            XCTAssertTrue(card.waitForExistence(timeout: 12))
            reveal(card, in: app)
            let shelf = app.scrollViews.containing(.button, identifier: card.identifier).firstMatch
            if card.frame.maxX > app.frame.maxX - 2 { shelf.swipeLeft() }
            if card.frame.minX < app.frame.minX + 2 { shelf.swipeRight() }
            var expected = 0
            for _ in 0..<12 where expected < colors.count {
                let rgb = try livePreviewSample(card.screenshot()).rgb
                expected = colors.filter { color in
                    stride(from: 0, to: rgb.count, by: 3).filter { index in
                        zip(rgb[index..<index + 3], color).allSatisfy { abs(Int($0) - $1) <= 20 }
                    }.count >= 5
                }.count
            }
            XCTAssertEqual(expected, colors.count, "Expected programme image colors for \(card.label).")
        }

        func capture(_ name: String) {
            let attachment = XCTAttachment(screenshot: app.screenshot())
            attachment.name = name
            attachment.lifetime = .keepAlways
            add(attachment)
        }

        let primary = [[39, 119, 222], [44, 182, 88], [236, 59, 37], [239, 199, 58]]
        let thumb = [[49, 106, 212], [58, 220, 164], [95, 44, 157], [171, 79, 27]]
        let banner = [[37, 141, 182], [91, 70, 197], [216, 61, 125], [228, 205, 35]]
        let backdrop = [[31, 194, 201], [63, 182, 92], [153, 38, 173], [196, 97, 25]]

        openEditor()
        setRow("onNow", enabled: true)
        finishEditor()
        XCTAssertTrue(beta.waitForExistence(timeout: 12))
        XCTAssertTrue(alpha.waitForExistence(timeout: 12))
        XCTAssertLessThan(beta.frame.minX, alpha.frame.minX, "The server recommended Beta ahead of Alpha.")
        try exactPixels(alpha, colors: primary)
        let initialWidth = alpha.frame.width
        let initialHeight = alpha.frame.height
        let initial = try await receipt()
        XCTAssertEqual(Set(initial.artworkTypes ?? []), ["alpha-program:Primary", "beta-program:Primary"])

        openEditor()
        chooseImage("Thumbnail", for: "onNow", keeping: "liveTV", value: "Default")
        finishEditor()
        try exactPixels(beta, colors: backdrop)
        try exactPixels(alpha, colors: thumb)
        XCTAssertEqual(alpha.frame.width, initialWidth, accuracy: 1)
        XCTAssertEqual(alpha.frame.height, initialHeight, accuracy: 1)
        let spokenTitle = alpha.label.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        XCTAssertTrue(spokenTitle.contains("Alpha Program") && spokenTitle.contains("12 Alpha Channel"), alpha.label)
        capture("Standalone On Now Thumbnail and preserved programme caption")

        openEditor()
        setRow("onNow", enabled: false)
        chooseImage("Banner", for: "liveTV", keeping: "onNow", value: "Thumbnail", afterRowToggle: true)
        setRow("liveTV", enabled: true)
        finishEditor()
        XCTAssertTrue(app.staticTexts["home.liveTV.onNow"].waitForExistence(timeout: 12))
        try exactPixels(beta, colors: backdrop)
        try exactPixels(alpha, colors: banner)
        capture("Bundled Live TV On Now Banner and preserved programme caption")

        openEditor()
        setRow("onNow", enabled: true)
        chooseImage("Default", for: "onNow", keeping: "liveTV", value: "Banner", afterRowToggle: true)
        finishEditor()
        XCTAssertTrue(app.staticTexts["home.onNow.standalone"].waitForExistence(timeout: 12))
        XCTAssertFalse(app.staticTexts["home.liveTV.onNow"].exists)
        try exactPixels(alpha, colors: primary)
        XCTAssertEqual(alpha.frame.width, initialWidth, accuracy: 1)
        XCTAssertEqual(alpha.frame.height, initialHeight, accuracy: 1)

        let final = try await receipt()
        XCTAssertEqual(Set(final.artworkTypes ?? []), ["alpha-program:Primary", "beta-program:Primary",
                                                       "alpha-program:Thumb", "alpha-program:Banner", "beta-program:Backdrop/0"])
        XCTAssertEqual(final.programmeDetails, [])
        XCTAssertTrue(final.lifecycle.isEmpty)
        XCTAssertTrue(final.scheduleChecks.isEmpty)
        XCTAssertEqual(final.invalidRequests, 0)
        XCTAssertEqual(final.recordingWrites, 0)
    }

    @MainActor
    func testOnNowCarouselSelectsOnFirstTapRefreshesAndTunesOnlyOnRepeat() async throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_HOME_ON_NOW_CAROUSEL_URL"],
              let url = URL(string: address), url.host == "127.0.0.1" else {
            throw XCTSkip("Run with the authorized Home On Now Carousel fixture.")
        }
        continueAfterFailure = false
        let provider = ProcessInfo.processInfo.environment["MOONFIN_HOME_ON_NOW_CAROUSEL_PROVIDER"] == "emby" ? "Emby" : "Jellyfin"
        let app = launchHome(provider: provider, address: address,
                             extraArguments: ["-homeRowsStyle", "carousel", "-alwaysAuthenticateSavedProfiles", "NO",
                                              "-showServerMessagesButton", "NO"])

        func receipt() async throws -> HomeOnNowState {
            let (data, response) = try await URLSession.shared.data(from: url.appending(path: "fixture/state"))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(HomeOnNowState.self, from: data)
        }

        func waitForReceipt(_ message: String, until matches: (HomeOnNowState) -> Bool) async throws -> HomeOnNowState {
            var state = try await receipt()
            for _ in 0..<80 where !matches(state) {
                try await Task.sleep(for: .milliseconds(125))
                state = try await receipt()
            }
            XCTAssertTrue(matches(state), message + " \(state)")
            return state
        }

        func assertPanel(_ panel: XCUIElement, title: String, channel: String, overview: String) {
            let expected = NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@ AND label CONTAINS %@",
                                       title, channel, overview)
            XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: expected, object: panel)], timeout: 8),
                           .completed, panel.debugDescription)
        }

        func capture(_ name: String) {
            let attachment = XCTAttachment(screenshot: app.screenshot())
            attachment.name = name
            attachment.lifetime = .keepAlways
            add(attachment)
        }

        tap(app.buttons["home.options"])
        tap(app.buttons["Edit Home"])
        let setting = app.switches["home.row.builtin:onNow"]
        let form = app.collectionViews.containing(.switch, identifier: "home.activity.merge").firstMatch
        for _ in 0..<15 where !setting.isHittable {
            if form.exists { form.swipeUp() } else { app.swipeUp() }
        }
        XCTAssertTrue(setting.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(setting.value as? String, "0")
        for _ in 0..<3 where setting.value as? String != "1" {
            setting.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.5)).tap()
        }
        XCTAssertEqual(setting.value as? String, "1")
        tap(app.navigationBars["Edit Home"].buttons["Done"])

        let beta = app.buttons["home.onNow.program.beta-program"]
        let alpha = app.buttons["home.onNow.program.alpha-program"]
        let panel = app.descendants(matching: .any)["home.carousel.home.onNow.standalone"].firstMatch
        XCTAssertTrue(beta.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertTrue(alpha.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertTrue(panel.waitForExistence(timeout: 8), "Carousel needs the authorized On Now programme panel.")
        XCTAssertLessThan(beta.frame.minX, alpha.frame.minX)
        XCTAssertLessThanOrEqual(alpha.frame.maxX, app.frame.maxX, "Both portrait cards must fit without scrolling.")
        XCTAssertLessThan(beta.frame.width, beta.frame.height)
        assertPanel(panel, title: "Beta Program", channel: "Beta Channel", overview: "Beta's separate programme summary.")

        tap(alpha)
        assertPanel(panel, title: "Alpha Program", channel: "Alpha Channel", overview: "Alpha's currently authorized programme summary.")
        XCTAssertTrue(alpha.isSelected)
        let selected = try await waitForReceipt("Both visible Carousel cards must use their exact own Primary.") {
            Set($0.artworkTypes ?? []) == ["beta-program:Primary", "alpha-program:Primary"]
        }
        XCTAssertTrue(selected.lifecycle.isEmpty)
        XCTAssertTrue(selected.scheduleChecks.isEmpty)
        capture("First tap selects the second authorized Carousel programme without tuning")

        beta.press(forDuration: 0.8)
        tap(app.buttons["Details"])
        let details = app.navigationBars["Beta Program"]
        XCTAssertTrue(details.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.buttons["home.onNow.watch"].exists)
        XCTAssertTrue(app.staticTexts["Beta's separate programme summary."].exists)
        let detailReceipt = try await receipt()
        XCTAssertTrue(detailReceipt.lifecycle.isEmpty)
        XCTAssertTrue(detailReceipt.scheduleChecks.isEmpty)

        var change = URLRequest(url: url.appending(path: "fixture/change-airing"))
        change.httpMethod = "POST"
        let (_, response) = try await URLSession.shared.data(for: change)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 204)
        tap(details.buttons["BackButton"])

        let replacement = app.buttons["home.onNow.program.alpha-replacement"]
        XCTAssertTrue(replacement.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertFalse(alpha.exists)
        assertPanel(panel, title: "Beta Program", channel: "Beta Channel", overview: "Beta's separate programme summary.")
        XCTAssertFalse(replacement.isSelected, "The old card's selection cannot arm its replacement.")
        tap(replacement)
        assertPanel(panel, title: "Alpha Replacement", channel: "Alpha Channel", overview: "Alpha's replacement programme summary.")
        XCTAssertTrue(replacement.isSelected)
        let refreshed = try await receipt()
        XCTAssertGreaterThan(refreshed.recommendations, selected.recommendations)
        XCTAssertTrue(refreshed.lifecycle.isEmpty)
        XCTAssertTrue(refreshed.scheduleChecks.isEmpty)
        capture("Refreshed airing requires its own explicit Carousel selection")

        tap(replacement)
        let close = app.buttons["playback-close"]
        XCTAssertTrue(close.waitForExistence(timeout: 15), app.debugDescription)
        let playing = try await waitForReceipt("Repeat tap must tune the exact replacement's authorized Alpha channel.") {
            $0.lifecycle == ["prepare:alpha", "start:alpha"] && ($0.segments["alpha"] ?? 0) > 0
        }
        XCTAssertEqual(playing.scheduleChecks, ["alpha"])
        XCTAssertEqual(playing.segments["beta"], 0)
        tap(close)
        let closed = try await waitForReceipt("The selected tuner must close normally.") { $0.lifecycle.last == "close:alpha" }
        XCTAssertEqual(closed.lifecycle, ["prepare:alpha", "start:alpha", "stop:alpha", "close:alpha"])
        XCTAssertEqual(closed.programmeDetails, [])
        XCTAssertEqual(closed.invalidRequests, 0)
        XCTAssertEqual(closed.recordingWrites, 0)
    }

    @MainActor
    func testModernOnNowExpandsAndArmsOnlyTheExactCurrentAiring() async throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_HOME_ON_NOW_MODERN_URL"],
              let url = URL(string: address), url.host == "127.0.0.1" else {
            throw XCTSkip("Run with the authorized Modern On Now fixture.")
        }
        continueAfterFailure = false
        let provider = ProcessInfo.processInfo.environment["MOONFIN_HOME_ON_NOW_MODERN_PROVIDER"] == "emby" ? "Emby" : "Jellyfin"
        let app = launchHome(provider: provider, address: address,
                             extraArguments: ["-homeRowsStyle", "v2", "-alwaysAuthenticateSavedProfiles", "NO",
                                              "-showServerMessagesButton", "NO"])

        func receipt() async throws -> HomeOnNowState {
            let (data, response) = try await URLSession.shared.data(from: url.appending(path: "fixture/state"))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(HomeOnNowState.self, from: data)
        }

        func waitForReceipt(_ message: String, until matches: (HomeOnNowState) -> Bool) async throws -> HomeOnNowState {
            var state = try await receipt()
            for _ in 0..<80 where !matches(state) {
                try await Task.sleep(for: .milliseconds(125))
                state = try await receipt()
            }
            XCTAssertTrue(matches(state), message + " \(state)")
            return state
        }

        func expand(_ card: XCUIElement, from compact: CGRect) async throws {
            tap(card)
            var frame = card.frame
            for _ in 0..<45 {
                if frame.width > compact.width * 1.5, frame.minX >= app.frame.minX - 1, frame.maxX <= app.frame.maxX + 1 {
                    break
                }
                try await Task.sleep(for: .milliseconds(100))
                frame = card.frame
            }
            XCTAssertGreaterThan(frame.width, compact.width * 1.5, card.debugDescription)
            XCTAssertGreaterThanOrEqual(frame.minX, app.frame.minX - 1)
            XCTAssertLessThanOrEqual(frame.maxX, app.frame.maxX + 1)
            XCTAssertEqual(frame.height, compact.height, accuracy: 1, "Modern widens the card at a fixed artwork height.")
            XCTAssertTrue(card.isSelected)
        }

        func assertColors(_ card: XCUIElement, colors: [[Int]]) throws {
            var expected = 0
            for _ in 0..<12 where expected < colors.count {
                let rgb = try livePreviewSample(card.screenshot()).rgb
                expected = colors.filter { color in
                    stride(from: 0, to: rgb.count, by: 3).filter { index in
                        zip(rgb[index..<index + 3], color).allSatisfy { abs(Int($0) - $1) <= 20 }
                    }.count >= 5
                }.count
            }
            XCTAssertEqual(expected, colors.count, "Expected the authorized expanded artwork for \(card.label).")
        }

        func capture(_ name: String) {
            let attachment = XCTAttachment(screenshot: app.screenshot())
            attachment.name = name
            attachment.lifetime = .keepAlways
            add(attachment)
        }

        tap(app.buttons["home.options"])
        tap(app.buttons["Edit Home"])
        let setting = app.switches["home.row.builtin:onNow"]
        let form = app.collectionViews.containing(.switch, identifier: "home.activity.merge").firstMatch
        for _ in 0..<15 where !setting.isHittable {
            if form.exists { form.swipeUp() } else { app.swipeUp() }
        }
        XCTAssertTrue(setting.waitForExistence(timeout: 5), app.debugDescription)
        if app.frame.width > 600, setting.value as? String != "1" {
            let viewport = form.exists ? form : app.collectionViews.firstMatch
            let top = app.navigationBars["Edit Home"].frame.maxY + 14
            let bottom = viewport.frame.maxY - 14
            for _ in 0..<4 {
                let switchFrame = setting.frame
                if switchFrame.minY >= top && switchFrame.maxY <= bottom { break }
                let above = switchFrame.minY < top
                let from = viewport.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: above ? 0.36 : 0.58))
                let to = viewport.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: above ? 0.58 : 0.36))
                from.press(forDuration: 0.05, thenDragTo: to, withVelocity: .slow, thenHoldForDuration: 0.2)
            }
            XCTAssertGreaterThanOrEqual(setting.frame.minY, top, setting.debugDescription)
            XCTAssertLessThanOrEqual(setting.frame.maxY, bottom, setting.debugDescription)
            XCTAssertTrue(setting.wait(for: \.isEnabled, toEqual: true, timeout: 8), setting.debugDescription)
            setting.tap()
        }
        for _ in 0..<3 where setting.value as? String != "1" {
            setting.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.5)).tap()
        }
        if setting.value as? String != "1" { capture("On Now activation control before viewport verification") }
        XCTAssertEqual(setting.value as? String, "1", setting.debugDescription)
        tap(app.navigationBars["Edit Home"].buttons["Done"])

        let beta = app.buttons["home.onNow.program.beta-program"]
        let alpha = app.buttons["home.onNow.program.alpha-program"]
        XCTAssertTrue(beta.waitForExistence(timeout: 12), app.debugDescription)
        let betaCompact = beta.frame
        XCTAssertLessThan(betaCompact.width, betaCompact.height * 0.9, "An untouched Modern programme must be portrait.")
        XCTAssertTrue(alpha.waitForExistence(timeout: 12), app.debugDescription)
        let alphaCompact = alpha.frame
        XCTAssertEqual(alphaCompact.width, betaCompact.width, accuracy: 1)
        XCTAssertLessThan(betaCompact.minX, alphaCompact.minX)
        XCTAssertLessThanOrEqual(alphaCompact.maxX, app.frame.maxX)
        XCTAssertFalse(app.descendants(matching: .any)["home.carousel.home.onNow.standalone"].exists)
        _ = try await waitForReceipt("Modern loads both exact owned portraits before selection.") {
            Set($0.artworkTypes ?? []) == ["alpha-program:Primary", "beta-program:Primary"]
        }

        try await expand(beta, from: betaCompact)
        let first = try await waitForReceipt("The selected Beta uses its exact first indexed Backdrop.") {
            $0.artworkTypes?.contains("beta-program:Backdrop/0") == true
        }
        XCTAssertTrue(first.lifecycle.isEmpty)
        XCTAssertTrue(first.scheduleChecks.isEmpty)
        try assertColors(beta, colors: [[31, 194, 201], [63, 182, 92], [153, 38, 173], [196, 97, 25]])
        capture("First Modern tap widens the selected programme without tuning")

        let frame = app.frame
        let centreY = (beta.frame.minY + beta.frame.height * 0.35 - frame.minY) / frame.height
        let right = app.coordinate(withNormalizedOffset: CGVector(dx: 0.87, dy: centreY))
        let left = app.coordinate(withNormalizedOffset: CGVector(dx: 0.30, dy: centreY))
        for _ in 0..<3 {
            if alpha.exists, alpha.isHittable, alpha.frame.maxX <= frame.maxX { break }
            right.press(forDuration: 0.05, thenDragTo: left)
        }
        try await expand(alpha, from: alphaCompact)
        let second = try await waitForReceipt("The selected Alpha uses its exact own Thumb.") {
            $0.artworkTypes?.contains("alpha-program:Thumb") == true
        }
        XCTAssertTrue(second.lifecycle.isEmpty)
        XCTAssertTrue(second.scheduleChecks.isEmpty)
        try assertColors(alpha, colors: [[49, 106, 212], [58, 220, 164], [95, 44, 157], [171, 79, 27]])
        capture("Modern selection moves to the second programme and its own Thumb")

        alpha.press(forDuration: 0.8)
        tap(app.buttons["Details"])
        let details = app.navigationBars["Alpha Program"]
        XCTAssertTrue(details.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.buttons["home.onNow.watch"].exists)
        let detailReceipt = try await receipt()
        XCTAssertTrue(detailReceipt.lifecycle.isEmpty)
        XCTAssertTrue(detailReceipt.scheduleChecks.isEmpty)

        var change = URLRequest(url: url.appending(path: "fixture/change-airing"))
        change.httpMethod = "POST"
        let (_, response) = try await URLSession.shared.data(for: change)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 204)
        tap(details.buttons["BackButton"])

        let replacement = app.buttons["home.onNow.program.alpha-replacement"]
        XCTAssertTrue(replacement.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertFalse(alpha.exists)
        XCTAssertFalse(replacement.isSelected)
        XCTAssertEqual(replacement.frame.width, alphaCompact.width, accuracy: 1)
        _ = try await waitForReceipt("The changed airing starts again with its own Primary.") {
            $0.artworkTypes?.contains("alpha-replacement:Primary") == true
        }
        try await expand(replacement, from: alphaCompact)
        let armed = try await waitForReceipt("The changed airing needs its own first tap and authorized artwork.") {
            $0.artworkTypes?.contains("alpha-replacement:Thumb") == true
        }
        XCTAssertTrue(armed.lifecycle.isEmpty)
        XCTAssertTrue(armed.scheduleChecks.isEmpty)
        XCTAssertGreaterThan(armed.recommendations, second.recommendations)

        tap(replacement)
        let close = app.buttons["playback-close"]
        XCTAssertTrue(close.waitForExistence(timeout: 15), app.debugDescription)
        let playing = try await waitForReceipt("Only a repeated tap on this airing tunes Alpha.") {
            $0.lifecycle == ["prepare:alpha", "start:alpha"] && ($0.segments["alpha"] ?? 0) > 0
        }
        XCTAssertEqual(playing.scheduleChecks, ["alpha"])
        XCTAssertEqual(playing.segments["beta"], 0)
        tap(close)
        let closed = try await waitForReceipt("The selected tuner must close normally.") { $0.lifecycle.last == "close:alpha" }
        XCTAssertEqual(closed.lifecycle, ["prepare:alpha", "start:alpha", "stop:alpha", "close:alpha"])
        XCTAssertEqual(Set(closed.artworkTypes ?? []), ["alpha-program:Primary", "alpha-program:Thumb",
            "beta-program:Primary", "beta-program:Backdrop/0", "alpha-replacement:Primary", "alpha-replacement:Thumb"])
        XCTAssertEqual(closed.programmeDetails, [])
        XCTAssertEqual(closed.invalidRequests, 0)
        XCTAssertEqual(closed.recordingWrites, 0)
        XCTAssertTrue(replacement.waitForExistence(timeout: 10))
        XCTAssertFalse(replacement.isSelected)
        XCTAssertEqual(replacement.frame.width, alphaCompact.width, accuracy: 1)
    }

    private struct HomeOnNowState: Decodable {
        let lifecycle: [String]
        let artwork: [String: Int]?
        let programmeImages: [String]?
        let artworkTypes: [String]?
        let programmeDetails: [String]?
        let redirectTargetHits: Int?
        let releasedArtwork: Bool?
        let segments: [String: Int]
        let invalidRequests: Int
        let recordingWrites: Int
        let recommendations: Int
        let scheduleChecks: [String]
    }

    @MainActor
    func testHomeLiveTVCompositeUsesAvailabilityAndTunesOnlyTheAuthorizedFavorite() async throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_LIVE_TV_HOME_URL"],
              let url = URL(string: address), url.host == "127.0.0.1" else {
            throw XCTSkip("Run with the authenticated Home Live TV fixture.")
        }
        continueAfterFailure = false
        let app = launchHome(provider: "Jellyfin", address: address)

        func receipt() async throws -> HomeLiveTVState {
            let (data, response) = try await URLSession.shared.data(from: url.appending(path: "fixture/state"))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(HomeLiveTVState.self, from: data)
        }

        func awaitReceipt(_ ready: (HomeLiveTVState) -> Bool) async throws -> HomeLiveTVState {
            var current = try await receipt()
            for _ in 0..<45 where !ready(current) {
                try await Task.sleep(for: .milliseconds(150))
                current = try await receipt()
            }
            return current
        }

        func updateFixture(_ path: String) async throws {
            var request = URLRequest(url: url.appending(path: "fixture/" + path))
            request.httpMethod = "POST"
            let (_, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 204)
        }

        func openEditor() {
            tap(app.buttons["home.options"])
            tap(app.buttons["Edit Home"])
            XCTAssertTrue(app.navigationBars["Edit Home"].waitForExistence(timeout: 12), app.debugDescription)
        }

        func closeEditor() { tap(app.navigationBars["Edit Home"].buttons["Done"]) }

        func showSetting(_ setting: XCUIElement) {
            let form = app.collectionViews.containing(.switch, identifier: "home.activity.merge").firstMatch
            for _ in 0..<8 where !setting.isHittable {
                if form.exists { form.swipeUp() } else { app.swipeUp() }
            }
        }

        func enable(_ setting: XCUIElement) {
            showSetting(setting)
            XCTAssertTrue(setting.isHittable, setting.debugDescription)
            XCTAssertTrue(setting.isEnabled, setting.debugDescription)
            XCTAssertEqual(setting.value as? String, "0")
            setting.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.5)).tap()
            XCTAssertEqual(setting.value as? String, "1", setting.debugDescription)
        }

        let initially = try await receipt()
        XCTAssertEqual(initially.lineups, 0)
        XCTAssertEqual(initially.recommendations, 0)
        XCTAssertEqual(initially.channelProbes, 0)
        XCTAssertEqual(initially.programProbes, 0)

        let hub = app.switches["home.row.builtin:liveTV"]
        let standalone = app.switches["home.row.builtin:onNow"]
        openEditor()
        showSetting(hub)
        XCTAssertTrue(hub.waitForExistence(timeout: 6), app.debugDescription)
        XCTAssertEqual(hub.value as? String, "0")
        showSetting(standalone)
        XCTAssertTrue(standalone.isEnabled)
        XCTAssertEqual(standalone.value as? String, "0")
        let probed = try await awaitReceipt { $0.programProbes > initially.programProbes }
        XCTAssertGreaterThan(probed.channelProbes, initially.channelProbes)
        XCTAssertGreaterThan(probed.programProbes, initially.programProbes)
        XCTAssertEqual(probed.lineups, 0)
        XCTAssertEqual(probed.recommendations, 0)
        closeEditor()

        try await updateFixture("phase/unavailable")
        openEditor()
        let unavailable = try await awaitReceipt { $0.channelProbes > probed.channelProbes }
        XCTAssertGreaterThan(unavailable.channelProbes, probed.channelProbes)
        XCTAssertEqual(unavailable.programProbes, probed.programProbes)
        XCTAssertTrue(hub.waitForNonExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(standalone.waitForNonExistence(timeout: 5), app.debugDescription)
        closeEditor()

        try await updateFixture("phase/lineup")
        openEditor()
        let lineupOnly = try await awaitReceipt { $0.programProbes > unavailable.programProbes }
        XCTAssertGreaterThan(lineupOnly.programProbes, unavailable.programProbes)
        showSetting(hub)
        XCTAssertTrue(hub.isEnabled)
        showSetting(standalone)
        XCTAssertTrue(standalone.exists)
        XCTAssertFalse(standalone.isEnabled)
        XCTAssertEqual(lineupOnly.lineups, 0)
        XCTAssertEqual(lineupOnly.recommendations, 0)
        closeEditor()

        try await updateFixture("phase/airing")
        openEditor()
        let ready = try await awaitReceipt { $0.programProbes > lineupOnly.programProbes }
        XCTAssertGreaterThan(ready.programProbes, lineupOnly.programProbes)
        enable(hub)
        closeEditor()

        let guide = app.buttons["home.liveTV.link.guide"]
        let alpha = app.buttons["home.liveTV.favorite.alpha"]
        let beta = app.buttons["home.liveTV.favorite.beta"]
        let bundledAiring = app.staticTexts["home.liveTV.onNow"]
        let standaloneAiring = app.staticTexts["home.onNow.standalone"]
        XCTAssertTrue(guide.waitForExistence(timeout: 12), app.debugDescription)
        reveal(bundledAiring, in: app)
        XCTAssertTrue(bundledAiring.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(standaloneAiring.exists)
        reveal(alpha, in: app)
        XCTAssertTrue(alpha.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(beta.exists)
        XCTAssertLessThan(alpha.frame.minX, beta.frame.minX)
        let enabled = try await awaitReceipt { $0.recommendations > 0 }
        XCTAssertGreaterThan(enabled.lineups, 0)
        XCTAssertGreaterThan(enabled.recommendations, 0)
        XCTAssertTrue(enabled.lifecycle.isEmpty)

        reveal(guide, in: app)
        tap(guide)
        XCTAssertTrue(app.navigationBars["Program Guide"].waitForExistence(timeout: 12), app.debugDescription)
        tap(app.buttons["liveGuide.sort"])
        tap(app.buttons["Name"])
        tap(app.navigationBars["Program Guide"].buttons["BackButton"])
        reveal(beta, in: app)
        XCTAssertTrue(beta.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertLessThan(beta.frame.minX, alpha.frame.minX)

        openEditor()
        enable(standalone)
        closeEditor()
        reveal(standaloneAiring, in: app)
        XCTAssertTrue(standaloneAiring.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertFalse(bundledAiring.exists)
        XCTAssertTrue(alpha.exists)
        XCTAssertTrue(beta.exists)

        try await updateFixture("revoke-beta")
        tap(beta)
        let denied = app.alerts["Couldn’t Watch Live"]
        XCTAssertTrue(denied.waitForExistence(timeout: 10), app.debugDescription)
        let refused = try await receipt()
        XCTAssertTrue(refused.lifecycle.isEmpty)
        XCTAssertGreaterThan(refused.lineups, enabled.lineups)
        tap(denied.buttons["OK"])
        XCTAssertTrue(beta.waitForNonExistence(timeout: 12), app.debugDescription)

        tap(alpha)
        let close = app.buttons["playback-close"]
        XCTAssertTrue(close.waitForExistence(timeout: 18), app.debugDescription)
        let playing = try await awaitReceipt { $0.lifecycle.last == "start:alpha" && ($0.segments["alpha"] ?? 0) > 0 }
        XCTAssertEqual(playing.lifecycle, ["prepare:alpha", "start:alpha"])
        XCTAssertGreaterThan(playing.segments["alpha"] ?? 0, 0)
        XCTAssertEqual(playing.segments["beta"], 0)
        tap(close)
        let finished = try await awaitReceipt { $0.lifecycle.last == "close:alpha" }
        XCTAssertEqual(finished.lifecycle, ["prepare:alpha", "start:alpha", "stop:alpha", "close:alpha"])
        XCTAssertEqual(finished.invalidRequests, 0)
        XCTAssertEqual(finished.recordingWrites, 0)
    }

    private struct HomeLiveTVState: Decodable {
        let lineups: Int
        let recommendations: Int
        let channelProbes: Int
        let programProbes: Int
        let lifecycle: [String]
        let segments: [String: Int]
        let invalidRequests: Int
        let recordingWrites: Int
    }

    @MainActor
    private func launchHome(provider: String, address: String, extraArguments: [String] = [],
                            homeTitle: String = "Home", username loginName: String = "viewer",
                            password: String? = nil) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime"] + extraArguments
        app.launch()
        let server = app.textFields["login.address"]
        reveal(server, in: app)
        tap(server)
        server.typeText(address)
        if provider == "Emby" {
            let picker = app.buttons["login.type"]
            reveal(picker, in: app)
            tap(picker)
            tap(app.buttons["Emby"])
        }
        let username = app.textFields["login.username"]
        reveal(username, in: app)
        if username.frame.midY > app.frame.midY {
            let from = app.coordinate(withNormalizedOffset: CGVector(dx: 0.48, dy: 0.45))
            let to = app.coordinate(withNormalizedOffset: CGVector(dx: 0.48, dy: 0.20))
            from.press(forDuration: 0.05, thenDragTo: to)
        }
        tap(username)
        username.typeText(loginName)
        if let password {
            let field = app.secureTextFields["login.password"]
            reveal(field, in: app)
            tap(field)
            field.typeText(password)
        }
        let submit = app.buttons["login.signIn"]
        reveal(submit, in: app)
        tap(submit)
        if password != nil {
            let decline = app.sheets["Save Password?"].buttons["Not Now"]
            if decline.waitForExistence(timeout: 4), decline.isHittable { decline.tap() }
        }
        XCTAssertTrue(app.navigationBars[homeTitle].waitForExistence(timeout: 15))

        return app
    }

    @MainActor
    private func launchChannel(provider: String, address: String) -> XCUIApplication {
        let app = launchHome(provider: provider, address: address)
        openLiveTV(in: app)
        watchAlpha(in: app)
        return app
    }

    @MainActor
    private func openLiveTV(in app: XCUIApplication, librariesTitle: String = "Libraries", liveTVTitle: String = "Live TV") {
        let libraryTab = app.tabBars.buttons[librariesTitle].firstMatch
        tap(libraryTab.exists ? libraryTab : app.buttons["rectangle.stack"].firstMatch)
        tap(app.buttons[liveTVTitle])
    }

    @MainActor
    private func watchAlpha(in app: XCUIApplication) {
        tap(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Alpha Channel")).firstMatch)
        tap(app.buttons["Watch Live"])
    }

    private struct FixtureState: Decodable {
        let lifecycle: [String]
        let favoriteChanges: [String]
        let media: [String: Int]
        let invalidRequests: Int
        let recordingWrites: Int?
        let guideCancellation: GuideCancellationReceipt?
        let favoriteReadbackFailures: Int?
        let guideWindows: [GuideWindowReceipt]?
    }

    private struct GuideWindowReceipt: Decodable, Equatable {
        let channels: [String]
        let start: String
        let end: String
    }

    private struct GuideCancellationReceipt: Decodable {
        let timerIDs: [String]
        let seriesIDs: [String]
        let deleteAttempts: [String]
    }

    private func state(_ url: URL) async throws -> FixtureState {
        let (data, _) = try await URLSession.shared.data(from: url.appending(path: "fixture/state"))
        return try JSONDecoder().decode(FixtureState.self, from: data)
    }

    @MainActor
    private func chooseStandaloneGuideGrid(in app: XCUIApplication, timelineTitle: String = "Guide Timeline") {
        if app.frame.width < app.frame.height {
            let layout = app.buttons["liveGuide.standalone.layout"]
            XCTAssertTrue(layout.waitForExistence(timeout: 8), app.debugDescription)
            if layout.value as? String != timelineTitle { tap(layout) }
        }
        XCTAssertTrue(app.scrollViews["liveGuide.standalone.schedule"].waitForExistence(timeout: 8), app.debugDescription)
    }

    @MainActor
    private func guideFilterControl(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    @MainActor
    private func guideFilterIsSelected(_ title: String, identifier: String, in app: XCUIApplication) -> Bool {
        let segments = app.segmentedControls[identifier]
        if segments.exists, segments.isHittable {
            return segments.buttons[title].isSelected
        }
        return guideFilterControl(identifier, in: app).value as? String == title
    }

    @MainActor
    private func selectGuideFilter(_ title: String, identifier: String, in app: XCUIApplication) {
        let control = guideFilterControl(identifier, in: app)
        XCTAssertTrue(control.waitForExistence(timeout: 8), app.debugDescription)
        let segments = app.segmentedControls[identifier]
        if segments.exists, segments.isHittable {
            let option = segments.buttons[title]
            XCTAssertTrue(option.waitForExistence(timeout: 6),
                          "The guide should offer the provider-supported \(title) filter. \(app.debugDescription)")
            selectGuideFilterSegment(option, in: app)
            return
        }
        guard !guideFilterIsSelected(title, identifier: identifier, in: app) else { return }
        tap(control)
        let choices = app.buttons.matching(NSPredicate(format: "label == %@", title))
        let choice = choices.allElementsBoundByIndex.first { $0.isHittable } ?? choices.firstMatch
        XCTAssertTrue(choice.waitForExistence(timeout: 6),
                      "The guide should offer the provider-supported \(title) filter. \(app.debugDescription)")
        tap(choice)
        let selected = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", title), object: control)
        XCTAssertEqual(XCTWaiter.wait(for: [selected], timeout: 8), .completed, app.debugDescription)
    }

    @MainActor
    private func selectGuideFilterSegment(_ option: XCUIElement, in app: XCUIApplication) {
        XCTAssertTrue(option.wait(for: \.isHittable, toEqual: true, timeout: 8), app.debugDescription)
        for _ in 0..<2 where !option.isSelected {
            let viewport = app.frame
            let frame = option.frame
            XCTAssertTrue(viewport.contains(CGPoint(x: frame.midX, y: frame.midY)), app.debugDescription)
            let origin = app.coordinate(withNormalizedOffset: .zero)
            origin.withOffset(CGVector(dx: frame.midX - viewport.minX, dy: frame.midY - viewport.minY)).tap()
            if option.wait(for: \.isSelected, toEqual: true, timeout: 2) { return }
        }
        XCTAssertTrue(option.isSelected, app.debugDescription)
    }

    @MainActor
    private func setFavoritesOnly(_ enabled: Bool, in app: XCUIApplication) {
        let filter = app.buttons["playback.channels.favoritesOnly"]
        tap(filter)
        let expected = enabled ? "On" : "Off"
        let updated = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", expected), object: filter)
        XCTAssertEqual(XCTWaiter.wait(for: [updated], timeout: 10), .completed)
    }

    @MainActor
    private func waitForFavorite(_ element: XCUIElement, expected: String) {
        let matched = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", expected), object: element)
        XCTAssertEqual(XCTWaiter.wait(for: [matched], timeout: 10), .completed)
    }

    @MainActor
    private func tapVisibleLivePlaybackButton(_ identifier: String, in app: XCUIApplication) {
        let control = app.buttons[identifier]
        let origin = app.coordinate(withNormalizedOffset: .zero)
        let reveal = app.coordinate(withNormalizedOffset: CGVector(dx: 0.53, dy: 0.41))
        for _ in 0..<4 {
            if control.exists && control.isEnabled {
                // A hidden player button may have an accessibility element but no valid hit point.
                let viewport = app.frame
                let frame = control.frame
                let center = CGPoint(x: frame.midX, y: frame.midY)
                if !frame.isEmpty, center.x.isFinite, center.y.isFinite, viewport.contains(center) {
                    origin.withOffset(CGVector(dx: center.x - viewport.minX, dy: center.y - viewport.minY)).tap()
                    return
                }
            }
            reveal.tap()
        }
        XCTFail("Playback control \(identifier) did not reveal in the visible viewport. " + app.debugDescription)
    }

    @MainActor
    private func tapAvailableChannelPicker(_ element: XCUIElement) {
        XCTAssertTrue(element.waitForExistence(timeout: 12))
        XCTAssertTrue(element.wait(for: \.isEnabled, toEqual: true, timeout: 12))
        element.tap()
    }

    @MainActor
    private func tap(_ element: XCUIElement) {
        XCTAssertTrue(element.waitForExistence(timeout: 12), element.debugDescription)
        element.tap()
    }

    @MainActor
    private func reveal(_ element: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<25 {
            if element.isHittable { return }
            app.swipeUp()
        }
    }
}
#elseif os(tvOS)
@MainActor
final class LiveTVChannelPickerUITests: XCTestCase {
    func testSiriRemoteFavoritesTheExactSavedRecording() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["MOONFIN_DVR_SAVED_FAVORITE"] == "YES",
              let url = environment["MOONFIN_DVR_SAVED_SHELVES_URL"].flatMap(URL.init(string:)),
              url.host == "127.0.0.1" else {
            throw XCTSkip("Run with the seeded Jellyfin Saved Recordings fixture.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launch()
        openLiveTVLibrary(in: app, with: remote)

        let recordings = app.cells["Recordings"].firstMatch
        XCTAssertTrue(recordings.waitForExistence(timeout: 10), app.debugDescription)
        for _ in 0..<6 where !hasFocus(recordings) { remote.press(.down) }
        XCTAssertTrue(hasFocus(recordings), app.debugDescription)
        remote.press(.select)

        let movie = app.buttons["Archive Movie Recording"].firstMatch
        XCTAssertTrue(movie.waitForExistence(timeout: 10), app.debugDescription)
        for _ in 0..<8 where !hasFocus(movie) { remote.press(.down) }
        XCTAssertTrue(hasFocus(movie), app.debugDescription)
        remote.press(.select)

        let favorite = element("dvr.recording.favorite", in: app)
        XCTAssertTrue(favorite.waitForExistence(timeout: 10), "The selected recording should expose a Favorite action to Siri Remote.")
        func favoriteHasFocus() -> Bool {
            hasFocus(favorite) || hasFocus(app.cells[favorite.label].firstMatch)
        }
        for _ in 0..<5 where !favoriteHasFocus() { remote.press(.down) }
        XCTAssertTrue(favoriteHasFocus(), app.debugDescription)
        XCTAssertEqual(favorite.label, "Add to Favorites")
        let (unselected, _) = try await URLSession.shared.data(from: url.appending(path: "fixture/saved-state"))
        let before = try XCTUnwrap(JSONSerialization.jsonObject(with: unselected) as? [String: Any])
        XCTAssertEqual((before["favoriteEvents"] as? [[String: Any]])?.compactMap { $0["method"] as? String }, ["GET"])

        remote.press(.select)
        XCTAssertTrue(favorite.wait(for: \.label, toEqual: "Remove from Favorites", timeout: 8), app.debugDescription)
        for _ in 0..<5 where !favoriteHasFocus() { remote.press(.down) }
        XCTAssertTrue(favoriteHasFocus(), app.debugDescription)
        remote.press(.select)
        XCTAssertTrue(favorite.wait(for: \.label, toEqual: "Add to Favorites", timeout: 8), app.debugDescription)
        remote.press(.menu)
        XCTAssertTrue(movie.waitForExistence(timeout: 8), app.debugDescription)

        let (selected, _) = try await URLSession.shared.data(from: url.appending(path: "fixture/saved-state"))
        let final = try XCTUnwrap(JSONSerialization.jsonObject(with: selected) as? [String: Any])
        let events = try XCTUnwrap(final["favoriteEvents"] as? [[String: Any]])
        XCTAssertEqual(events.compactMap { $0["method"] as? String }, ["GET", "GET", "POST", "GET", "GET", "DELETE", "GET"])
        let changes = events.filter { ($0["method"] as? String) != "GET" }
        XCTAssertEqual(changes.compactMap { $0["path"] as? String },
                       Array(repeating: "/UserFavoriteItems/aaaa0000000000000000000000000002", count: 2))
        XCTAssertEqual(changes.compactMap { $0["user"] as? String }, ["viewer", "viewer"])
        XCTAssertEqual(final["negotiations"] as? [String], [])
        XCTAssertEqual(final["invalidWrites"] as? [String], [])
    }

    func testSiriRemoteArtworkRecordingRowReturnsFromTheExactDetails() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["MOONFIN_DVR_SAVED_ROW_ARTWORK"] == "YES",
              let url = environment["MOONFIN_DVR_SAVED_SHELVES_URL"].flatMap(URL.init(string:)),
              url.host() == "127.0.0.1" else {
            throw XCTSkip("Run with the seeded Jellyfin Saved Recordings artwork fixture.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launch()
        defer { app.terminate() }
        openLiveTVLibrary(in: app, with: remote)
        let recordings = app.cells["Recordings"].firstMatch
        XCTAssertTrue(recordings.waitForExistence(timeout: 10), app.debugDescription)
        for _ in 0..<6 where !hasFocus(recordings) { remote.press(.down) }
        XCTAssertTrue(hasFocus(recordings), app.debugDescription)
        remote.press(.select)

        let title = "Recent Documentary Recording"
        let row = app.buttons[title].firstMatch
        let rowCell = app.cells.matching(NSPredicate(format: "label BEGINSWITH %@", title)).firstMatch
        func rowHasFocus() -> Bool { hasFocus(row) || hasFocus(rowCell) }
        XCTAssertTrue(row.waitForExistence(timeout: 10), app.debugDescription)
        for _ in 0..<6 where !rowHasFocus() { remote.press(.down) }
        XCTAssertTrue(rowHasFocus(), app.debugDescription)
        let (data, _) = try await URLSession.shared.data(from: url.appending(path: "fixture/saved-state"))
        let state = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let reads = try XCTUnwrap(state["artworkReads"] as? [[String: Any]])
        XCTAssertTrue(reads.contains { $0["id"] as? String == "aaaa0000000000000000000000000001"
            && ($0["route"] as? String)?.hasSuffix("/Images/Primary") == true })
        let photo = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        photo.name = "Apple TV focused recording row with authorized artwork"
        photo.lifetime = .keepAlways
        add(photo)

        remote.press(.select)
        let detail = app.navigationBars[title]
        XCTAssertTrue(detail.waitForExistence(timeout: 8), app.debugDescription)
        remote.press(.menu)
        XCTAssertTrue(row.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(detail.exists, app.debugDescription)
        for _ in 0..<12 where !rowHasFocus() { try await Task.sleep(for: .milliseconds(100)) }
        XCTAssertTrue(rowHasFocus(), app.debugDescription)
    }

    func testSiriRemoteBrowsesChannelsWithoutTuningThenConfirmsTheSwitch() async throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_LIVE_TV_CAROUSEL_URL"],
              let url = URL(string: address), url.host == "127.0.0.1" else {
            throw XCTSkip("Run with the seeded Apple TV rolling HLS fixture.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launch()
        openAlpha(in: app, with: remote)

        let alpha = app.buttons["playback.channel.carousel.alpha"]
        let beta = app.buttons["playback.channel.carousel.beta"]
        openCarousel(in: app, with: remote)
        XCTAssertTrue(alpha.wait(for: \.hasFocus, toEqual: true, timeout: 10), app.debugDescription)
        XCTAssertTrue(alpha.isSelected)
        XCTAssertTrue(alpha.label.contains("12"), alpha.debugDescription)
        let upcoming = NSPredicate(format: "label CONTAINS %@", "Alpha Upcoming")
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: upcoming, object: alpha)], timeout: 12), .completed)
        XCTAssertTrue(alpha.label.contains("Alpha Program"), alpha.debugDescription)

        remote.press(.right)
        XCTAssertTrue(beta.wait(for: \.hasFocus, toEqual: true, timeout: 6), app.debugDescription)
        XCTAssertTrue(beta.label.contains("101.2"), beta.debugDescription)
        XCTAssertTrue(beta.label.contains("Beta Upcoming"), beta.debugDescription)
        let artwork = XCTAttachment(screenshot: app.screenshot())
        artwork.name = "Channel artwork and program cards"
        artwork.lifetime = .keepAlways
        add(artwork)
        let browsing = try await state(url)
        XCTAssertEqual(browsing.lifecycle, ["prepare:alpha", "start:alpha"])
        XCTAssertGreaterThan(browsing.media["alpha"] ?? 0, 0)
        XCTAssertGreaterThan(browsing.artwork?["alpha"] ?? 0, 0)
        XCTAssertGreaterThan(browsing.artwork?["beta"] ?? 0, 0)
        XCTAssertEqual(browsing.invalidRequests, 0)

        remote.press(.menu)
        XCTAssertTrue(beta.waitForNonExistence(timeout: 8), app.debugDescription)
        let returned = try await state(url)
        XCTAssertEqual(returned.lifecycle, browsing.lifecycle)

        openCarousel(in: app, with: remote)
        XCTAssertTrue(alpha.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
        let allChannels = app.buttons["playback.channels.all"]
        for _ in 0..<3 where !hasFocus(allChannels) { remote.press(.down) }
        XCTAssertTrue(hasFocus(allChannels), app.debugDescription)
        remote.press(.select)
        XCTAssertTrue(app.buttons["playback.channels.favoritesOnly"].waitForExistence(timeout: 8), app.debugDescription)
        remote.press(.menu)
        XCTAssertTrue(allChannels.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
        remote.press(.up)
        XCTAssertTrue(alpha.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
        remote.press(.right)
        XCTAssertTrue(beta.wait(for: \.hasFocus, toEqual: true, timeout: 6), app.debugDescription)
        remote.press(.select)
        XCTAssertTrue(beta.waitForNonExistence(timeout: 10), app.debugDescription)

        var tuned = try await state(url)
        for _ in 0..<50 where tuned.lifecycle.last != "start:beta" || (tuned.media["beta"] ?? 0) == 0 {
            try await Task.sleep(for: .milliseconds(100))
            tuned = try await state(url)
        }
        XCTAssertEqual(tuned.lifecycle, ["prepare:alpha", "start:alpha", "stop:alpha", "close:alpha", "prepare:beta", "start:beta"])
        XCTAssertGreaterThan(tuned.media["beta"] ?? 0, 0)

        openCarousel(in: app, with: remote)
        XCTAssertTrue(beta.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
        XCTAssertTrue(beta.isSelected)
        remote.press(.select)
        XCTAssertTrue(beta.waitForNonExistence(timeout: 8), app.debugDescription)
        let same = try await state(url)
        XCTAssertEqual(same.lifecycle, tuned.lifecycle)

        remote.press(.menu)
        var final = try await state(url)
        for _ in 0..<50 where final.lifecycle.last != "close:beta" {
            try await Task.sleep(for: .milliseconds(100))
            final = try await state(url)
        }
        XCTAssertEqual(final.lifecycle, tuned.lifecycle + ["stop:beta", "close:beta"])
        XCTAssertEqual(final.invalidRequests, 0)
    }

    func testSiriRemoteUsesGuideOrderAndFocusesTheCurrentChannelAcrossThePicker() async throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_LIVE_TV_PLAYER_ORDER_TV_URL"],
              let url = URL(string: address), url.host == "127.0.0.1" else {
            throw XCTSkip("Run with the seeded Apple TV player order HLS fixture.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launch()
        openAlpha(in: app, with: remote)
        openCarousel(in: app, with: remote)

        let alpha = app.buttons["playback.channel.carousel.alpha"]
        let beta = app.buttons["playback.channel.carousel.beta"]
        XCTAssertTrue(alpha.wait(for: \.hasFocus, toEqual: true, timeout: 10), app.debugDescription)
        XCTAssertTrue(alpha.isSelected)
        XCTAssertTrue(alpha.label.contains("10.10"))
        remote.press(.left)
        XCTAssertTrue(beta.wait(for: \.hasFocus, toEqual: true, timeout: 6), app.debugDescription)
        XCTAssertTrue(beta.label.contains("10.2"))
        XCTAssertFalse(beta.isSelected)
        remote.press(.right)
        XCTAssertTrue(alpha.wait(for: \.hasFocus, toEqual: true, timeout: 6), app.debugDescription)

        let allChannels = app.buttons["playback.channels.all"]
        for _ in 0..<3 where !hasFocus(allChannels) { remote.press(.down) }
        XCTAssertTrue(hasFocus(allChannels), app.debugDescription)
        remote.press(.select)
        let alphaRow = app.buttons["playback.channel.alpha"]
        let betaRow = app.buttons["playback.channel.beta"]
        XCTAssertTrue(alphaRow.wait(for: \.hasFocus, toEqual: true, timeout: 10), app.debugDescription)
        XCTAssertTrue(alphaRow.isSelected)
        XCTAssertLessThan(betaRow.frame.minY, alphaRow.frame.minY)
        remote.press(.menu)
        XCTAssertTrue(allChannels.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
        remote.press(.up)
        XCTAssertTrue(alpha.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)

        let beforeClose = try await state(url)
        XCTAssertEqual(beforeClose.lifecycle, ["prepare:alpha", "start:alpha"])
        remote.press(.select)
        XCTAssertTrue(alpha.waitForNonExistence(timeout: 10), app.debugDescription)
        let afterCurrent = try await state(url)
        XCTAssertEqual(afterCurrent.lifecycle, beforeClose.lifecycle)
        remote.press(.menu)

        var final = try await state(url)
        for _ in 0..<50 where final.lifecycle.last != "close:alpha" {
            try await Task.sleep(for: .milliseconds(100))
            final = try await state(url)
        }
        XCTAssertEqual(final.lifecycle, ["prepare:alpha", "start:alpha", "stop:alpha", "close:alpha"])
        XCTAssertGreaterThan(final.media["alpha"] ?? 0, 0)
        XCTAssertEqual(final.media["beta"], 0)
        XCTAssertEqual(final.invalidRequests, 0)
    }

    func testSiriRemoteSchedulesTheCurrentAiringWithoutChangingTheLiveTuner() async throws {
        guard ProcessInfo.processInfo.environment["MOONFIN_LIVE_PLAYER_TV_CURRENT_RECORD"] == "1" else {
            throw XCTSkip("Run with the authenticated Apple TV current recording fixture.")
        }
        let url = try seededGuideFixture()
        continueAfterFailure = false
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        let expectedTuner = ["prepare:alpha", "start:alpha"]
        app.launch()
        openAlpha(in: app, with: remote)

        let fullscreenRecord = app.buttons["playback.liveRecording"].firstMatch
        let guideRecord = app.buttons["playback.guide.liveRecording"].firstMatch
        let preview = app.buttons["playback.guide.preview"]
        let current = app.buttons["playback.guide.current"]
        let next = app.buttons["playback.guide.next"]
        let dialog = app.navigationBars["Alpha Program"]
        let close = app.buttons["dvr.player.close"].firstMatch
        let schedule = app.cells["Record Current Program"].firstMatch
        let cancelRecording = app.cells["Cancel Current Recording"].firstMatch

        func focusRecord() -> XCUIElement {
            if fullscreenRecord.exists {
                for _ in 0..<4 where !hasFocus(fullscreenRecord) { remote.press(.up) }
                if hasFocus(fullscreenRecord) { return fullscreenRecord }
            }
            if !preview.exists { openProgramGuide(in: app, with: remote) }
            XCTAssertTrue(current.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(current.label.contains("Alpha Program"), app.debugDescription)
            XCTAssertTrue(guideRecord.waitForExistence(timeout: 5),
                          "The visible live Record control must be reachable with Siri Remote in the player or its Guide.")
            for _ in 0..<5 where !hasFocus(guideRecord) {
                if hasFocus(next) && guideRecord.frame.midY < next.frame.minY { remote.press(.up) }
                else { remote.press(.right) }
            }
            XCTAssertTrue(hasFocus(guideRecord), app.debugDescription)
            return guideRecord
        }

        let record = focusRecord()
        let focused = try await state(url)
        XCTAssertEqual(focused.lifecycle, expectedTuner)
        XCTAssertEqual(focused.recordingWrites, 0)
        remote.press(.select)
        XCTAssertTrue(dialog.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(schedule.waitForExistence(timeout: 8), app.debugDescription)
        let initialDialog = XCTAttachment(screenshot: app.screenshot())
        initialDialog.name = "Alpha current programme recording confirmation before any write"
        initialDialog.lifetime = .keepAlways
        add(initialDialog)
        XCTAssertTrue(close.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(hasFocus(close), app.debugDescription)
        let opened = try await state(url)
        XCTAssertEqual(opened.recordingWrites, 0)
        XCTAssertEqual(opened.lifecycle, expectedTuner)
        remote.press(.select)
        XCTAssertTrue(dialog.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(record.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
        let cancelled = try await state(url)
        XCTAssertEqual(cancelled.recordingWrites, 0)

        remote.press(.select)
        XCTAssertTrue(schedule.waitForExistence(timeout: 8), app.debugDescription)
        for _ in 0..<4 where !hasFocus(schedule) { remote.press(.down) }
        XCTAssertTrue(hasFocus(schedule), app.debugDescription)
        let ready = try await state(url)
        XCTAssertEqual(ready.recordingWrites, 0)
        remote.press(.select)

        let result = app.alerts["Recording"]
        XCTAssertTrue(result.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(result.staticTexts["Recording scheduled."].exists, app.debugDescription)
        XCTAssertTrue(result.buttons["OK"].firstMatch.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
        remote.press(.select)
        XCTAssertTrue(result.waitForNonExistence(timeout: 8), app.debugDescription)
        let scheduled = try await state(url)
        XCTAssertEqual(scheduled.recordingWrites, 1)
        XCTAssertEqual(scheduled.lifecycle, expectedTuner)
        let requests = try XCTUnwrap(scheduled.playerRecordReceipts)
        XCTAssertEqual(requests.filter { $0.hasPrefix("schedule:") }, ["schedule:alpha-program"])
        let writeIndex = try XCTUnwrap(requests.firstIndex(of: "schedule:alpha-program"))
        XCTAssertEqual(requests[..<writeIndex].last, "airing:alpha-program")
        XCTAssertTrue(requests[..<writeIndex].contains("defaults:alpha-program"))

        if !hasFocus(record) { _ = focusRecord() }
        remote.press(.select)
        XCTAssertTrue(cancelRecording.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(schedule.exists, app.debugDescription)
        let confirmed = try await state(url)
        let readback = try XCTUnwrap(confirmed.playerRecordReceipts)
        XCTAssertTrue(readback.dropFirst(writeIndex + 1).contains("timer:alpha-program"))
        let confirmation = XCTAttachment(screenshot: app.screenshot())
        confirmation.name = "Exact Alpha programme shows its scheduled recording after readback"
        confirmation.lifetime = .keepAlways
        add(confirmation)
        remote.press(.menu)
        XCTAssertTrue(dialog.waitForNonExistence(timeout: 8), app.debugDescription)
        if !preview.exists { openProgramGuide(in: app, with: remote) }
        try await assertMovingPreview(preview, in: app, name: "Moving Alpha after recording the current programme")
        let returned = try await state(url)
        XCTAssertEqual(returned.lifecycle, expectedTuner)
        XCTAssertEqual(returned.recordingWrites, 1)
        XCTAssertEqual(returned.media["beta"], 0)
        XCTAssertEqual(returned.invalidRequests, 0)
    }

    func testSiriRemoteRecordsTheExactStockJellyfinSeriesFromFullscreen() async throws {
        try await exerciseStockJellyfinSeriesFromFullscreen(cancellation: false)
    }

    func testSiriRemoteCancelsTheExactStockJellyfinSeriesScopeFromFullscreen() async throws {
        try await exerciseStockJellyfinSeriesFromFullscreen(cancellation: true)
    }

    private func exerciseStockJellyfinSeriesFromFullscreen(cancellation: Bool) async throws {
        let fixture = ProcessInfo.processInfo.environment
        guard let url = fixture["MOONFIN_ACTIVE_DVR_URL"].flatMap(URL.init(string:)),
              url.host == "127.0.0.1", let key = fixture["MOONFIN_ACTIVE_DVR_SERIES_KEY"],
              let channel = fixture["MOONFIN_ACTIVE_DVR_SERIES_CHANNEL"],
              let program = fixture["MOONFIN_ACTIVE_DVR_SERIES_PROGRAM"],
              let viewer = fixture["MOONFIN_ACTIVE_DVR_USER_ID"] else {
            throw XCTSkip("Run with the disposable stock Jellyfin fullscreen series fixture.")
        }
        let repeatEpisode = fixture["MOONFIN_ACTIVE_DVR_SERIES_REPEAT"] == "1"
        continueAfterFailure = false
        struct Event: Decodable {
            let kind: String
            let route: String?
            let method: String?
            let program: String?
            let channel: String?
            let viewer: String?
            let rule: String?
            let currentTimer: String?
            let seriesTimer: String?
            let currentStatus: String?
            let newOnly: Bool?
            let skipRecorded: Bool?
            let session: String?
            let stream: String?
            let canSeek: Bool?
            let status: Int
            let authorized: Bool
        }
        struct Receipt: Decodable { let events: [Event] }
        func receipt() async throws -> [Event] {
            var request = URLRequest(url: url.appending(path: "fixture/state"))
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data).events
        }
        func until(timeout: Duration = .seconds(14), _ condition: ([Event]) -> Bool,
                   file: StaticString = #filePath, line: UInt = #line) async throws -> [Event] {
            let deadline = ContinuousClock.now + timeout
            var events = try await receipt()
            while !condition(events), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(150))
                events = try await receipt()
            }
            XCTAssertTrue(condition(events), "Stock Jellyfin did not report the expected DVR event.", file: file, line: line)
            return events
        }

        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launch()
        defer { app.terminate() }
        openLiveTVLibrary(in: app, with: remote)
        let channelRow = app.cells.matching(NSPredicate(format: "label BEGINSWITH %@", "DVR Channel")).firstMatch
        XCTAssertTrue(channelRow.waitForExistence(timeout: 12), app.debugDescription)
        for _ in 0..<8 where !hasFocus(channelRow) { remote.press(.down) }
        XCTAssertTrue(hasFocus(channelRow), app.debugDescription)
        remote.press(.select)
        let watch = app.cells["Watch Live"].firstMatch
        XCTAssertTrue(watch.waitForExistence(timeout: 12), app.debugDescription)
        for direction in [XCUIRemote.Button.up, .up, .up, .down] where !hasFocus(watch) { remote.press(direction) }
        XCTAssertTrue(hasFocus(watch), app.debugDescription)
        remote.press(.select)
        let closePlayer = element("playback-close", in: app)
        XCTAssertTrue(closePlayer.waitForExistence(timeout: 12), app.debugDescription)
        let playing = try await until { $0.contains { $0.kind == "start" } }
        let start = try XCTUnwrap(playing.first { $0.kind == "start" })
        let session = try XCTUnwrap(start.session)
        let tuner = try XCTUnwrap(start.stream)
        XCTAssertEqual(start.channel, channel)

        let record = app.cells["Record"].firstMatch
        let cancelCurrent = app.cells["Cancel Recording"].firstMatch
        let guide = app.cells["Program Guide"].firstMatch
        let timeline = app.cells["Live TV Timeline"].firstMatch
        let controls = [record, cancelCurrent, guide, timeline, app.cells["Channels"].firstMatch,
                        app.cells["Favorite Channel"].firstMatch, app.cells["Unfavorite Channel"].firstMatch,
                        app.cells["Show more options."].firstMatch]
        func selectTransport(_ target: XCUIElement) {
            for _ in 0..<4 where !controls.contains(where: hasFocus) { remote.press(.up) }
            XCTAssertTrue(target.waitForExistence(timeout: 12), app.debugDescription)
            for _ in 0..<8 where !hasFocus(target) {
                let focused = controls.first(where: hasFocus)
                remote.press((focused?.frame.midX ?? 0) > target.frame.midX ? .left : .right)
            }
            XCTAssertTrue(hasFocus(target), app.debugDescription)
            remote.press(.select)
        }
        let airing = app.navigationBars["Telescope Workshop"]
        let close = app.buttons["dvr.player.close"].firstMatch
        let createSeries = app.cells["Record Series"].firstMatch
        let notRecorded = app.buttons["Episodes Not Already Recorded"].firstMatch
        let newOnly = app.buttons["New Episodes Only"].firstMatch
        let all = app.buttons["All Episodes"].firstMatch
        func selectRow(_ row: XCUIElement) {
            XCTAssertTrue(row.waitForExistence(timeout: 8), app.debugDescription)
            for _ in 0..<9 where !hasFocus(row) { remote.press(.down) }
            XCTAssertTrue(hasFocus(row), app.debugDescription)
            remote.press(.select)
        }
        func openSeriesChoices() {
            selectTransport(record)
            XCTAssertTrue(airing.waitForExistence(timeout: 10), app.debugDescription)
            XCTAssertTrue(app.cells["Record Current Episode"].firstMatch.exists, app.debugDescription)
            selectRow(createSeries)
            XCTAssertTrue(newOnly.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(notRecorded.exists)
            XCTAssertTrue(all.exists)
        }

        if cancellation {
            let mode = try XCTUnwrap(fixture["MOONFIN_ACTIVE_DVR_SERIES_CANCEL_MODE"])
            XCTAssertTrue(["episode", "series"].contains(mode))
            let cancelRule = mode == "series"
            let expectedTimer = try XCTUnwrap(fixture["MOONFIN_ACTIVE_DVR_SERIES_CANCEL_TIMER"])
            let expectedRule = try XCTUnwrap(fixture["MOONFIN_ACTIVE_DVR_SERIES_CANCEL_RULE"])
            let currentAction = app.cells["Cancel Current Recording"].firstMatch
            let seriesAction = app.cells["Cancel Series Recording"].firstMatch
            let settings = app.cells["Series Settings"].firstMatch
            let confirm = app.buttons[cancelRule ? "Cancel Series" : "Cancel Recording"].firstMatch
            let keepRecording = app.sheets.buttons["Cancel"].firstMatch
            func openCancellation() {
                selectTransport(cancelCurrent)
                XCTAssertTrue(airing.waitForExistence(timeout: 10), app.debugDescription)
                XCTAssertTrue(currentAction.exists && seriesAction.exists && settings.exists, app.debugDescription)
                selectRow(cancelRule ? seriesAction : currentAction)
                XCTAssertTrue(confirm.waitForExistence(timeout: 8), app.debugDescription)
                XCTAssertTrue(keepRecording.wait(for: \.hasFocus, toEqual: true, timeout: 5), app.debugDescription)
            }

            openCancellation()
            let opened = try await receipt()
            XCTAssertFalse(opened.contains { $0.kind == "write" })
            XCTAssertTrue(opened.contains { $0.kind == "timers" && $0.currentTimer == expectedTimer
                && $0.seriesTimer == expectedRule && $0.currentStatus == "InProgress" && $0.viewer == viewer })
            let confirmation = XCTAttachment(screenshot: app.screenshot())
            confirmation.name = cancelRule ? "Confirm cancellation of the exact series rule" : "Confirm cancellation of the exact current episode"
            confirmation.lifetime = .keepAlways
            add(confirmation)
            remote.press(.menu)
            XCTAssertTrue(confirm.waitForNonExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(airing.exists, "Back closes the confirmation and leaves the correct airing open.")
            for _ in 0..<7 where !hasFocus(close) { remote.press(.up) }
            XCTAssertTrue(hasFocus(close), app.debugDescription)
            remote.press(.select)
            XCTAssertTrue(airing.waitForNonExistence(timeout: 8), app.debugDescription)
            let declined = try await receipt()
            XCTAssertFalse(declined.contains { $0.kind == "write" })

            openCancellation()
            let beforeConfirm = try await receipt()
            XCTAssertFalse(beforeConfirm.contains { $0.kind == "write" })
            let horizontal = confirm.frame.midX - keepRecording.frame.midX
            let vertical = confirm.frame.midY - keepRecording.frame.midY
            let direction: XCUIRemote.Button
            if abs(horizontal) > abs(vertical) {
                direction = horizontal > 0 ? .right : .left
            } else {
                direction = vertical > 0 ? .down : .up
            }
            remote.press(direction)
            XCTAssertTrue(confirm.wait(for: \.hasFocus, toEqual: true, timeout: 5), app.debugDescription)
            remote.press(.select)
            let result = app.alerts["Recording"]
            XCTAssertTrue(result.waitForExistence(timeout: 12), app.debugDescription)
            let message = cancelRule ? "Series recording canceled." : "Recording canceled."
            XCTAssertTrue(result.staticTexts[message].exists, app.debugDescription)
            XCTAssertTrue(result.buttons["OK"].firstMatch.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
            remote.press(.select)
            XCTAssertTrue(result.waitForNonExistence(timeout: 8), app.debugDescription)

            let submitted = try await until { $0.contains { $0.kind == "write" } }
            let writes = submitted.filter { $0.kind == "write" }
            XCTAssertEqual(writes.count, 1)
            let write = try XCTUnwrap(writes.first)
            XCTAssertEqual(write.route, cancelRule ? "/livetv/seriestimers/\(expectedRule)" : "/livetv/timers/\(expectedTimer)")
            XCTAssertEqual(write.method, "DELETE")
            XCTAssertEqual(write.status, 204)
            XCTAssertTrue(write.authorized)
            let refreshed = Array(submitted.dropFirst(beforeConfirm.count).prefix { $0.kind != "write" })
            let programRead = try XCTUnwrap(refreshed.lastIndex { $0.kind == "airing" && $0.channel == channel && $0.viewer == viewer })
            let timerRead = try XCTUnwrap(refreshed.lastIndex { $0.kind == "timers" && $0.currentTimer == expectedTimer
                && $0.seriesTimer == expectedRule && $0.viewer == viewer })
            XCTAssertLessThan(programRead, timerRead)

            selectTransport(record)
            XCTAssertTrue(airing.waitForExistence(timeout: 10), app.debugDescription)
            XCTAssertTrue(app.cells["Record Current Episode"].firstMatch.exists, app.debugDescription)
            XCTAssertFalse(currentAction.exists, app.debugDescription)
            if cancelRule {
                XCTAssertTrue(createSeries.exists, app.debugDescription)
                XCTAssertFalse(seriesAction.exists, app.debugDescription)
                XCTAssertFalse(settings.exists, app.debugDescription)
            } else {
                XCTAssertFalse(createSeries.exists, app.debugDescription)
                XCTAssertTrue(seriesAction.exists, app.debugDescription)
                XCTAssertTrue(app.staticTexts["This series rule skips the current airing."].exists, app.debugDescription)
                selectRow(settings)
                XCTAssertTrue(app.navigationBars["Series Settings"].waitForExistence(timeout: 10), app.debugDescription)
                let readback = try await until { events in
                    events.contains { $0.kind == "seriesRead" && $0.rule == expectedRule && $0.newOnly == true }
                }
                XCTAssertEqual(readback.filter { $0.kind == "write" }.count, 1)
                remote.press(.menu)
                XCTAssertTrue(airing.waitForExistence(timeout: 8), app.debugDescription)
            }
            remote.press(.menu)
            XCTAssertTrue(airing.waitForNonExistence(timeout: 8), app.debugDescription)
        } else {
            openSeriesChoices()
            let beforeCancel = try await receipt()
            XCTAssertFalse(beforeCancel.contains { $0.kind == "write" })
            remote.press(.menu)
            XCTAssertTrue(newOnly.waitForNonExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(airing.exists, "Back dismisses the episode chooser before the airing sheet.")
            for _ in 0..<6 where !hasFocus(close) { remote.press(.up) }
            XCTAssertTrue(hasFocus(close), app.debugDescription)
            remote.press(.select)
            XCTAssertTrue(airing.waitForNonExistence(timeout: 8), app.debugDescription)
            let canceled = try await receipt()
            XCTAssertFalse(canceled.contains { $0.kind == "write" })

            openSeriesChoices()
            let beforeConfirm = try await receipt()
            XCTAssertFalse(beforeConfirm.contains { $0.kind == "write" })
            for _ in 0..<6 where !hasFocus(newOnly) {
                remote.press(hasFocus(all) ? .up : .down)
            }
            XCTAssertTrue(hasFocus(newOnly), app.debugDescription)
            let confirmation = XCTAttachment(screenshot: app.screenshot())
            confirmation.name = "Stock Apple TV series picker with New Episodes Only focused"
            confirmation.lifetime = .keepAlways
            add(confirmation)
            remote.press(.select)
            let result = app.alerts["Recording"]
            XCTAssertTrue(result.waitForExistence(timeout: 12), app.debugDescription)
            XCTAssertTrue(result.staticTexts["Series recording scheduled."].exists, app.debugDescription)
            XCTAssertTrue(result.buttons["OK"].firstMatch.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
            remote.press(.select)
            XCTAssertTrue(result.waitForNonExistence(timeout: 8), app.debugDescription)

            let submitted = try await until { $0.contains { $0.kind == "write" } }
            let writes = submitted.filter { $0.kind == "write" }
            XCTAssertEqual(writes.count, 1)
            let write = try XCTUnwrap(writes.first)
            XCTAssertEqual(write.route, "/livetv/seriestimers")
            XCTAssertEqual(write.method, "POST")
            XCTAssertEqual(write.program, program)
            XCTAssertEqual(write.channel, channel)
            XCTAssertEqual(write.newOnly, true)
            XCTAssertEqual(write.skipRecorded, true)
            XCTAssertTrue(write.authorized)
            XCTAssertTrue((200..<300).contains(write.status))
            let refreshed = Array(submitted.dropFirst(beforeConfirm.count).prefix { $0.kind != "write" })
            XCTAssertTrue(refreshed.contains { $0.kind == "defaults" && $0.program == program })
            XCTAssertTrue(refreshed.contains { $0.kind == "airing" && $0.channel == channel && $0.viewer == viewer })
            XCTAssertTrue(refreshed.contains { $0.kind == "timers" && $0.viewer == viewer && $0.currentTimer == nil })

            selectTransport(repeatEpisode ? record : cancelCurrent)
            XCTAssertTrue(airing.waitForExistence(timeout: 10), app.debugDescription)
            let settings = app.cells["Series Settings"].firstMatch
            XCTAssertTrue(settings.waitForExistence(timeout: 10),
                          "The existing series rule must be recognized independently of the current airing's one-time timer.")
            XCTAssertTrue(app.cells["Cancel Series Recording"].firstMatch.exists, app.debugDescription)
            XCTAssertFalse(createSeries.exists, app.debugDescription)
            XCTAssertEqual(app.cells["Cancel Current Recording"].firstMatch.exists, !repeatEpisode, app.debugDescription)
            if repeatEpisode {
                XCTAssertTrue(app.cells["Record Current Episode"].firstMatch.exists)
                XCTAssertTrue(app.staticTexts["This series rule skips the current airing."].exists)
            }
            selectRow(settings)
            XCTAssertTrue(app.navigationBars["Series Settings"].waitForExistence(timeout: 10), app.debugDescription)
            let episodeSettings = element("dvr.series.episodes", in: app)
            XCTAssertTrue(episodeSettings.waitForExistence(timeout: 10), app.debugDescription)
            XCTAssertTrue(episodeSettings.label.contains("New Episodes Only")
                          || (episodeSettings.value as? String)?.contains("New Episodes Only") == true,
                          episodeSettings.debugDescription)
            let read = try await until { $0.contains { $0.kind == "seriesRead" && $0.newOnly == true && $0.skipRecorded == true } }
            XCTAssertNotNil(read.last { $0.kind == "seriesRead" }?.rule)
            remote.press(.menu)
            XCTAssertTrue(airing.waitForExistence(timeout: 8), app.debugDescription)
            remote.press(.menu)
            XCTAssertTrue(airing.waitForNonExistence(timeout: 8), app.debugDescription)
        }

        _ = try await until(timeout: .seconds(105)) { $0.contains { $0.canSeek == true && $0.session == session } }
        selectTransport(timeline)
        let position = element("playback.liveTVStatus", in: app)
        XCTAssertTrue(position.waitForExistence(timeout: 8), app.debugDescription)
        remote.press(.menu)
        XCTAssertTrue(position.waitForNonExistence(timeout: 8), app.debugDescription)
        selectTransport(guide)
        let preview = app.buttons["playback.guide.preview"].firstMatch
        XCTAssertTrue(preview.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
        try await assertMovingPreview(preview, in: app, name: "Stock live tuner continues after the recording action")
        let stillLive = try await receipt()
        XCTAssertFalse(stillLive.contains { $0.kind == "stop" || $0.kind == "close" })
        remote.press(.menu)
        XCTAssertTrue(preview.waitForNonExistence(timeout: 8), app.debugDescription)
        remote.press(.menu)
        XCTAssertTrue(closePlayer.waitForNonExistence(timeout: 8), app.debugDescription)
        let ended = try await until { $0.contains { $0.kind == "close" } }
        XCTAssertEqual(ended.filter { $0.kind == "write" }.count, 1)
        XCTAssertEqual(ended.filter { $0.kind == "start" }.count, 1)
        XCTAssertEqual(ended.filter { $0.kind == "stop" }.map(\.session), [session])
        XCTAssertEqual(ended.filter { $0.kind == "close" }.map(\.stream), [tuner])
        XCTAssertTrue(ended.allSatisfy { $0.authorized && (200..<300).contains($0.status) })
    }

    func testSiriRemoteCancelsOnlyTheExactStockJellyfinCurrentRecording() async throws {
        try await exerciseStockJellyfinCurrentRecordingCancellation(fullscreen: false)
    }

    func testSiriRemoteCancelsTheStockRecordingFromTheFullscreenLiveTransport() async throws {
        try await exerciseStockJellyfinCurrentRecordingCancellation(fullscreen: true)
    }

    private func exerciseStockJellyfinCurrentRecordingCancellation(fullscreen: Bool) async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let url = environment["MOONFIN_ACTIVE_DVR_URL"].flatMap(URL.init(string:)),
              url.host == "127.0.0.1", let key = environment["MOONFIN_ACTIVE_DVR_CANCEL_KEY"],
              let timer = environment["MOONFIN_ACTIVE_DVR_CANCEL_TIMER"],
              let channel = environment["MOONFIN_ACTIVE_DVR_CANCEL_CHANNEL"],
              let viewer = environment["MOONFIN_ACTIVE_DVR_USER_ID"] else {
            throw XCTSkip("Run with the disposable stock Jellyfin DVR cancellation fixture.")
        }
        continueAfterFailure = false
        struct Event: Decodable {
            let kind: String
            let target: String?
            let method: String?
            let viewer: String?
            let currentTimer: String?
            let decoyTimer: String?
            let session: String?
            let stream: String?
            let ticks: Int64?
            let canSeek: Bool?
            let status: Int
            let authorized: Bool
        }
        struct Receipt: Decodable { let events: [Event] }
        func receipt() async throws -> [Event] {
            var request = URLRequest(url: url.appending(path: "fixture/state"))
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data).events
        }
        func until(timeout: Duration = .seconds(14), _ condition: ([Event]) -> Bool,
                   file: StaticString = #filePath, line: UInt = #line) async throws -> [Event] {
            let deadline = ContinuousClock.now + timeout
            var events = try await receipt()
            while !condition(events), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(150))
                events = try await receipt()
            }
            XCTAssertTrue(condition(events), "Stock Jellyfin did not report the expected event.", file: file, line: line)
            return events
        }

        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launch()
        defer { app.terminate() }
        openLiveTVLibrary(in: app, with: remote)
        let channelRow = app.cells.matching(NSPredicate(format: "label BEGINSWITH %@", "DVR Channel")).firstMatch
        XCTAssertTrue(channelRow.waitForExistence(timeout: 12), app.debugDescription)
        for _ in 0..<8 where !hasFocus(channelRow) { remote.press(.down) }
        XCTAssertTrue(hasFocus(channelRow), app.debugDescription)
        remote.press(.select)
        let watch = app.cells["Watch Live"].firstMatch
        XCTAssertTrue(watch.waitForExistence(timeout: 12), app.debugDescription)
        for direction in [XCUIRemote.Button.up, .up, .up, .down] where !hasFocus(watch) { remote.press(direction) }
        XCTAssertTrue(hasFocus(watch), app.debugDescription)
        remote.press(.select)
        let playerClose = element("playback-close", in: app)
        XCTAssertTrue(playerClose.waitForExistence(timeout: 12), app.debugDescription)
        let playing = try await until { $0.contains { $0.kind == "start" } }
        let start = try XCTUnwrap(playing.first { $0.kind == "start" })
        XCTAssertEqual(start.target, channel)
        let playbackSession = try XCTUnwrap(start.session)
        let tuner = try XCTUnwrap(start.stream)
        if !fullscreen { openProgramGuide(in: app, with: remote) }

        let preview = app.buttons["playback.guide.preview"]
        let guideRecord = app.buttons["playback.guide.liveRecording"].firstMatch
        let next = app.buttons["playback.guide.next"]
        let dialog = app.navigationBars["Growing DVR Fixture"]
        let close = app.buttons["dvr.player.close"].firstMatch
        let cancellation = app.cells["Cancel Current Recording"].firstMatch
        let confirm = app.buttons["Cancel Recording"].firstMatch
        let transportCancel = app.cells["Cancel Recording"].firstMatch
        let transportRecord = app.cells["Record"].firstMatch
        let transportGuide = app.cells["Program Guide"].firstMatch
        let transportTimeline = app.cells["Live TV Timeline"].firstMatch
        func focusTransport(_ target: XCUIElement) {
            let actions = [transportCancel, transportRecord, transportGuide, transportTimeline,
                           app.cells["Channels"].firstMatch, app.cells["Show more options."].firstMatch,
                           app.cells["Favorite Channel"].firstMatch, app.cells["Unfavorite Channel"].firstMatch]
            for _ in 0..<4 where !actions.contains(where: hasFocus) { remote.press(.up) }
            XCTAssertTrue(target.waitForExistence(timeout: 10),
                          "The current airing must expose its direct action in the fullscreen live transport. \(app.debugDescription)")
            for _ in 0..<8 where !hasFocus(target) {
                let current = actions.first(where: hasFocus)
                remote.press((current?.frame.midX ?? 0) > target.frame.midX ? .left : .right)
            }
            XCTAssertTrue(hasFocus(target), app.debugDescription)
        }
        func focusRecord() {
            if fullscreen {
                XCTAssertFalse(preview.exists)
                focusTransport(transportCancel)
                return
            }
            XCTAssertTrue(guideRecord.waitForExistence(timeout: 10), app.debugDescription)
            for _ in 0..<6 where !hasFocus(guideRecord) {
                if hasFocus(next), guideRecord.frame.midY < next.frame.minY { remote.press(.up) }
                else { remote.press(.right) }
            }
            XCTAssertTrue(hasFocus(guideRecord), app.debugDescription)
        }
        func openCancellation() {
            focusRecord()
            remote.press(.select)
            XCTAssertTrue(dialog.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(cancellation.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(app.staticTexts["Recording in Progress"].exists, app.debugDescription)
            for _ in 0..<5 where !hasFocus(cancellation) { remote.press(.down) }
            XCTAssertTrue(hasFocus(cancellation), app.debugDescription)
            remote.press(.select)
            XCTAssertTrue(confirm.waitForExistence(timeout: 8), app.debugDescription)
        }

        openCancellation()
        let opened = try await receipt()
        XCTAssertFalse(opened.contains { $0.kind == "write" })
        let prompt = XCTAttachment(screenshot: app.screenshot())
        prompt.name = "Remote confirmation for the exact current Jellyfin recording"
        prompt.lifetime = .keepAlways
        add(prompt)
        remote.press(.menu)
        XCTAssertTrue(confirm.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(dialog.exists, "Back from confirmation returns to the recording detail.")
        XCTAssertTrue(close.exists, app.debugDescription)
        for _ in 0..<6 where !hasFocus(close) { remote.press(.up) }
        XCTAssertTrue(hasFocus(close), app.debugDescription)
        remote.press(.select)
        XCTAssertTrue(dialog.waitForNonExistence(timeout: 8), app.debugDescription)
        if fullscreen { focusTransport(transportCancel) }
        else { XCTAssertTrue(guideRecord.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription) }
        let declined = try await receipt()
        XCTAssertFalse(declined.contains { $0.kind == "write" })

        openCancellation()
        let preCommit = try await receipt()
        XCTAssertFalse(preCommit.contains { $0.kind == "write" })
        for direction in [XCUIRemote.Button.down, .up, .down] where !hasFocus(confirm) { remote.press(direction) }
        XCTAssertTrue(hasFocus(confirm), app.debugDescription)
        remote.press(.select)

        let result = app.alerts["Recording"]
        XCTAssertTrue(result.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertTrue(result.staticTexts["Recording canceled."].exists, app.debugDescription)
        XCTAssertTrue(result.buttons["OK"].firstMatch.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
        remote.press(.select)
        XCTAssertTrue(result.waitForNonExistence(timeout: 8), app.debugDescription)
        if fullscreen { focusTransport(transportRecord) }
        else { XCTAssertTrue(guideRecord.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription) }

        remote.press(.select)
        let offered = app.cells["Record Current Program"].firstMatch
        XCTAssertTrue(offered.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(cancellation.exists, app.debugDescription)
        let changed = try await until {
            $0.dropFirst(preCommit.count).contains { $0.kind == "timers" && $0.currentTimer != "InProgress" }
        }
        let confirmed = Array(changed.dropFirst(preCommit.count))
        let writeIndex = try XCTUnwrap(confirmed.firstIndex { $0.kind == "write" })
        let earlier = confirmed[..<writeIndex]
        let airingIndex = try XCTUnwrap(earlier.lastIndex { $0.kind == "airing" && $0.target == channel })
        let timerIndex = try XCTUnwrap(earlier.lastIndex { $0.kind == "timers" && $0.currentTimer == "InProgress" })
        XCTAssertLessThan(airingIndex, timerIndex)
        XCTAssertEqual(earlier[airingIndex].viewer, viewer)
        XCTAssertEqual(earlier[timerIndex].viewer, viewer)
        let writes = changed.filter { $0.kind == "write" }
        XCTAssertEqual(writes.count, 1)
        XCTAssertEqual(writes.first?.target, timer)
        XCTAssertEqual(writes.first?.method, "DELETE")
        XCTAssertEqual(writes.first?.status, 204)
        XCTAssertTrue(writes.first?.authorized == true)
        let readback = try XCTUnwrap(confirmed.dropFirst(writeIndex + 1).first { $0.kind == "timers" })
        XCTAssertTrue(readback.currentTimer == nil || readback.currentTimer == "Cancelled")
        XCTAssertEqual(readback.decoyTimer, "New")
        XCTAssertEqual(readback.viewer, viewer)
        XCTAssertTrue(readback.authorized)

        remote.press(.menu)
        XCTAssertTrue(dialog.waitForNonExistence(timeout: 8), app.debugDescription)
        if fullscreen {
            _ = try await until(timeout: .seconds(105)) { $0.contains { $0.canSeek == true && $0.session == playbackSession } }
            focusTransport(transportTimeline)
            remote.press(.select)
            let timelineStatus = element("playback.liveTVStatus", in: app)
            XCTAssertTrue(timelineStatus.waitForExistence(timeout: 8), app.debugDescription)
            remote.press(.menu)
            XCTAssertTrue(timelineStatus.waitForNonExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(playerClose.exists)
            focusTransport(transportGuide)
            remote.press(.select)
            XCTAssertTrue(preview.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
        } else {
            XCTAssertTrue(guideRecord.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
        }
        try await assertMovingPreview(preview, in: app, name: "Stock channel continues playing after timer cancellation")
        let retained = try await receipt()
        XCTAssertEqual(retained.filter { $0.kind == "start" }.count, 1)
        XCTAssertFalse(retained.contains { $0.kind == "stop" || $0.kind == "close" })
        remote.press(.menu)
        XCTAssertTrue(preview.waitForNonExistence(timeout: 8), app.debugDescription)
        remote.press(.menu)
        XCTAssertTrue(playerClose.waitForNonExistence(timeout: 8), app.debugDescription)
        let final = try await until { $0.contains { $0.kind == "close" } }
        XCTAssertEqual(final.filter { $0.kind == "write" }.count, 1)
        let stopped = final.filter { $0.kind == "stop" }
        let closed = final.filter { $0.kind == "close" }
        XCTAssertEqual(stopped.count, 1)
        XCTAssertEqual(stopped.first?.session, playbackSession)
        XCTAssertEqual(closed.count, 1)
        XCTAssertEqual(closed.first?.stream, tuner)
        XCTAssertTrue(final.allSatisfy { $0.authorized && (200..<300).contains($0.status) })
    }

    func testSiriRemoteChangesTheCurrentChannelFavoriteAndKeepsItsLiveTuner() async throws {
        guard ProcessInfo.processInfo.environment["MOONFIN_LIVE_PLAYER_TV_CURRENT_FAVORITE"] == "1" else {
            throw XCTSkip("Run with the authenticated Apple TV current-channel favorite fixture.")
        }
        let url = try seededGuideFixture()
        continueAfterFailure = false
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        let expectedTuner = ["prepare:alpha", "start:alpha"]
        app.launch()
        openAlpha(in: app, with: remote)
        openProgramGuide(in: app, with: remote)
        let preview = app.buttons["playback.guide.preview"]
        let current = app.buttons["playback.guide.current"]
        XCTAssertTrue(current.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(current.label.contains("Alpha Program"), app.debugDescription)
        try await assertMovingPreview(preview, in: app, name: "Playing Alpha before favorite changes")
        remote.press(.menu)
        XCTAssertTrue(preview.waitForNonExistence(timeout: 8), app.debugDescription)

        let guide = app.cells["Program Guide"].firstMatch
        let channels = app.cells["Channels"].firstMatch
        let more = app.cells["Show more options."].firstMatch
        let audio = app.cells["Audio"].firstMatch
        let unfavorite = app.cells["Unfavorite Channel"].firstMatch
        let favorite = app.cells["Favorite Channel"].firstMatch

        func focusTransportAction(_ target: XCUIElement) {
            let actions = [guide, channels, more, audio, favorite, unfavorite]
            for _ in 0..<3 where !actions.contains(where: hasFocus) { remote.press(.up) }
            XCTAssertTrue(guide.exists, app.debugDescription)
            XCTAssertTrue(channels.exists, app.debugDescription)
            XCTAssertTrue(target.exists || target.waitForExistence(timeout: 5),
                          "The live transport should expose the confirmed current channel’s favorite action.")
            for _ in 0..<8 where !hasFocus(target) {
                if let focused = actions.first(where: hasFocus) {
                    remote.press(target.frame.midX < focused.frame.midX ? .left : .right)
                } else {
                    remote.press(.up)
                }
            }
            XCTAssertTrue(hasFocus(target), app.debugDescription)
        }

        focusTransportAction(unfavorite)
        XCTAssertTrue(unfavorite.images["heart.fill"].exists, app.debugDescription)
        let focused = try await state(url)
        XCTAssertEqual(focused.lifecycle, expectedTuner)
        XCTAssertEqual(focused.favoriteChanges, [])
        XCTAssertTrue(try XCTUnwrap(focused.playerFavoriteReceipts).contains("read:alpha:on"))
        let initialStatus = XCTAttachment(screenshot: app.screenshot())
        initialStatus.name = "Live Alpha with the confirmed Unfavorite Channel action"
        initialStatus.lifetime = .keepAlways
        add(initialStatus)

        remote.press(.select)
        focusTransportAction(favorite)
        XCTAssertTrue(favorite.images["heart"].exists, app.debugDescription)
        let removed = try await state(url)
        XCTAssertEqual(removed.favoriteChanges, ["-alpha"])
        let afterRemoval = try XCTUnwrap(removed.playerFavoriteReceipts)
        XCTAssertEqual(afterRemoval.filter { $0.hasPrefix("write:") }, ["write:alpha:off"])
        let removeIndex = try XCTUnwrap(afterRemoval.firstIndex(of: "write:alpha:off"))
        XCTAssertEqual(afterRemoval[..<removeIndex].last, "read:alpha:on")
        XCTAssertTrue(afterRemoval.dropFirst(removeIndex + 1).contains("read:alpha:off"))
        XCTAssertEqual(removed.lifecycle, expectedTuner)
        let removedStatus = XCTAttachment(screenshot: app.screenshot())
        removedStatus.name = "Live Alpha exposes Favorite Channel after readback"
        removedStatus.lifetime = .keepAlways
        add(removedStatus)

        remote.press(.select)
        focusTransportAction(unfavorite)
        let restored = try await state(url)
        XCTAssertEqual(restored.favoriteChanges, ["-alpha", "+alpha"])
        let afterRestoring = try XCTUnwrap(restored.playerFavoriteReceipts)
        XCTAssertEqual(afterRestoring.filter { $0.hasPrefix("write:") }, ["write:alpha:off", "write:alpha:on"])
        let restoreIndex = try XCTUnwrap(afterRestoring.firstIndex(of: "write:alpha:on"))
        XCTAssertEqual(afterRestoring[..<restoreIndex].last, "read:alpha:off")
        XCTAssertTrue(afterRestoring.dropFirst(restoreIndex + 1).contains("read:alpha:on"))
        XCTAssertEqual(restored.lifecycle, expectedTuner)

        focusTransportAction(guide)
        remote.press(.select)
        try await assertMovingPreview(preview, in: app, name: "Same moving Alpha after both favorite selections")
        XCTAssertTrue(current.label.contains("Alpha Program"), app.debugDescription)
        let returned = try await state(url)
        XCTAssertEqual(returned.lifecycle, expectedTuner)
        XCTAssertEqual(returned.favoriteChanges, ["-alpha", "+alpha"])
        XCTAssertGreaterThan(returned.media["alpha"] ?? 0, focused.media["alpha"] ?? 0)
        XCTAssertEqual(returned.media["beta"], 0)
        XCTAssertEqual(returned.recordingWrites, 0)
        XCTAssertEqual(returned.invalidRequests, 0)
    }

    func testSiriRemoteChangesStockJellyfinLiveQualityWithoutLosingTheChannel() async throws {
        let fixture = ProcessInfo.processInfo.environment
        guard let url = fixture["MOONFIN_STOCK_LIVE_REWIND_URL"].flatMap(URL.init(string:)),
              url.host == "127.0.0.1", let item = fixture["MOONFIN_STOCK_LIVE_REWIND_ITEM"],
              let viewer = fixture["MOONFIN_STOCK_LIVE_REWIND_USER"],
              let key = fixture["MOONFIN_STOCK_LIVE_REWIND_KEY"], !key.isEmpty,
              let mode = fixture["MOONFIN_STOCK_LIVE_QUALITY"],
              ["accepted", "refused", "stop-refused", "stop-held-close", "stop-held-refused-close"].contains(mode) else {
            throw XCTSkip("Run with the disposable stock Jellyfin Apple TV live Quality fixture.")
        }
        continueAfterFailure = false
        struct Source: Decodable {
            let source: String?
            let tuner: String?
        }
        struct Event: Decodable {
            let phase: String
            let status: Int
            let item: String?
            let viewer: String?
            let session: String?
            let source: String?
            let tuner: String?
            let sources: [Source]?
            let ticks: Int64?
            let paused: Bool?
            let method: String?
            let cap: Int?
            let queryCap: String?
            let profileCap: Int?
            let videoCopy: Bool?
            let openTuner: Bool?
            let error: String?
            let device: String?
            let authorized: Bool
        }
        struct Manifest: Decodable {
            let session: String?
            let source: String?
            let tuner: String?
            let videoBitrate: String?
            let allowVideoCopy: String?
            let status: Int
            let variants: [String]
        }
        struct Receipt: Decodable {
            let events: [Event]
            let qualityManifests: [Manifest]
        }
        func receipt(releasingStop: Bool = false) async throws -> Receipt {
            let action = releasingStop ? "release" : "state"
            var request = URLRequest(url: url.appending(path: "fixture/\(action)"))
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            if releasingStop { request.httpMethod = "POST" }
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }
        func until(timeout: Duration = .seconds(28), _ predicate: (Receipt) -> Bool) async throws -> Receipt {
            let deadline = ContinuousClock.now + timeout
            var value = try await receipt()
            while !predicate(value), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(180))
                value = try await receipt()
            }
            XCTAssertTrue(predicate(value), "Jellyfin did not reach the expected Quality state. \(value.events)")
            return value
        }

        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launchArguments = ["-maximumBitrate", "0"]
        app.launch()
        defer { app.terminate() }
        openLiveTVLibrary(in: app, with: remote)
        let channel = app.cells.matching(NSPredicate(format: "label BEGINSWITH %@", "DVR Channel")).firstMatch
        XCTAssertTrue(channel.waitForExistence(timeout: 12), app.debugDescription)
        for _ in 0..<8 where !hasFocus(channel) { remote.press(.down) }
        XCTAssertTrue(hasFocus(channel), app.debugDescription)
        remote.press(.select)
        let watch = app.cells["Watch Live"].firstMatch
        XCTAssertTrue(watch.waitForExistence(timeout: 12), app.debugDescription)
        for direction in [XCUIRemote.Button.up, .up, .up, .down] where !hasFocus(watch) { remote.press(direction) }
        XCTAssertTrue(hasFocus(watch), app.debugDescription)
        remote.press(.select)
        let close = element("playback-close", in: app)
        XCTAssertTrue(close.waitForExistence(timeout: 16), app.debugDescription)

        let quality = app.cells["Quality"].firstMatch
        let info = app.cells["Playback Info"].firstMatch
        let guide = app.cells["Program Guide"].firstMatch
        let more = app.cells["Show more options."].firstMatch
        let controls = [quality, info, guide, more, app.cells["Channels"].firstMatch,
                        app.cells["Favorite Channel"].firstMatch, app.cells["Live TV Timeline"].firstMatch,
                        app.cells["Audio"].firstMatch, app.cells["Subtitles"].firstMatch]
        func selectInTransport(_ target: XCUIElement, missing message: String = "The live transport action is unavailable.") {
            for direction in [XCUIRemote.Button.up, .up, .down, .up] where !controls.contains(where: hasFocus) {
                remote.press(direction)
            }
            XCTAssertTrue(target.waitForExistence(timeout: 8), "\(message) \(app.debugDescription)")
            for _ in 0..<10 where !hasFocus(target) {
                let current = controls.first(where: hasFocus)
                remote.press((current?.frame.midX ?? 0) > target.frame.midX ? .left : .right)
            }
            XCTAssertTrue(hasFocus(target), app.debugDescription)
            remote.press(.select)
        }
        let limited = app.buttons["2 Mbps"].firstMatch
        let automatic = app.buttons["Automatic"].firstMatch
        let cancel = app.buttons["Cancel"].firstMatch
        func showQuality() {
            selectInTransport(quality, missing: "A ready stock Jellyfin live tuner needs Quality in the Siri Remote transport.")
            XCTAssertTrue(automatic.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(limited.exists, app.debugDescription)
        }
        func selectRow(_ target: XCUIElement, moving direction: XCUIRemote.Button) {
            XCTAssertTrue(target.waitForExistence(timeout: 6), app.debugDescription)
            let row = app.cells[target.label].firstMatch
            let targets = [target, row]
            for _ in 0..<10 where !targets.contains(where: hasFocus) { remote.press(direction) }
            XCTAssertTrue(targets.contains(where: hasFocus), app.debugDescription)
            remote.press(.select)
        }
        func capture(_ name: String) {
            let image = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            image.name = name
            image.lifetime = .keepAlways
            add(image)
        }
        let opened = try await until { $0.events.contains { $0.phase == "start" && $0.status == 204 } }
        let start = try XCTUnwrap(opened.events.first { $0.phase == "start" })
        let initialSession = try XCTUnwrap(start.session)
        let source = try XCTUnwrap(start.source)
        let firstTuner = try XCTUnwrap(start.tuner)
        XCTAssertEqual(start.item, item)
        XCTAssertTrue(start.authorized)

        showQuality()
        XCTAssertTrue(automatic.isSelected, app.debugDescription)
        capture("Native stock Live TV quality chooser with Automatic selected")
        selectRow(cancel, moving: .up)
        XCTAssertTrue(automatic.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(close.exists, "Cancel must keep the original live player.")
        let cancelled = try await receipt()
        XCTAssertEqual(cancelled.events.filter { $0.phase == "prepare" }.count, 1)
        XCTAssertEqual(cancelled.events.filter { $0.phase == "start" }.count, 1)
        XCTAssertFalse(cancelled.events.contains { ["stop", "close", "encoderStop"].contains($0.phase) })
        let originalProgress = try await until { $0.events.contains { $0.phase == "progress" && $0.session == initialSession } }
        let originalPosition = try XCTUnwrap(originalProgress.events.last { $0.phase == "progress" }?.ticks)

        showQuality()
        selectRow(limited, moving: .down)
        let negotiated = try await until { $0.events.contains { $0.phase == "candidate" && $0.queryCap == "2000000" } }
        let plan = try XCTUnwrap(negotiated.events.last { $0.phase == "prepare" })
        XCTAssertEqual(plan.item, item)
        XCTAssertEqual(plan.viewer, viewer)
        XCTAssertEqual(plan.cap, 2_000_000)
        XCTAssertEqual(plan.profileCap, 2_000_000)
        XCTAssertEqual(plan.videoCopy, false)
        XCTAssertEqual(plan.openTuner, true)
        XCTAssertTrue(plan.authorized)
        let candidate = try XCTUnwrap(negotiated.events.last { $0.phase == "candidate" })
        let hadCandidate = try XCTUnwrap(negotiated.events.firstIndex { $0.phase == "candidate" && $0.queryCap == "2000000" })
        let candidateSession = try XCTUnwrap(candidate.session)
        let candidateTuner = try XCTUnwrap(candidate.sources?.first { $0.source == source }?.tuner)
        XCTAssertNotEqual(candidateSession, initialSession)
        XCTAssertEqual(candidateTuner, firstTuner, "Stock keeps one shared tuner while both logical references are open.")
        XCTAssertNil(candidate.error)
        XCTAssertEqual(candidate.status, 200)

        let closesWhileStopPending = mode.hasPrefix("stop-held")
        if closesWhileStopPending || mode == "stop-refused" {
            let pending = try await until { $0.events.contains { $0.phase == "stopPending" && $0.session == initialSession } }
            let manifest = try XCTUnwrap(pending.events.firstIndex {
                $0.phase == "manifest" && $0.session == candidateSession && $0.status == 200
            })
            let stop = try XCTUnwrap(pending.events.firstIndex { $0.phase == "stopPending" && $0.session == initialSession })
            XCTAssertLessThan(hadCandidate, manifest)
            XCTAssertLessThan(manifest, stop)
        }

        if closesWhileStopPending {
            let preparing = element("playback.quality.preparing", in: app)
            XCTAssertTrue(preparing.wait(for: \.isHittable, toEqual: true, timeout: 8), app.debugDescription)
            if mode == "stop-held-close" {
                remote.press(.menu)
            } else {
                capture("Close Player while the original live Stop is held")
                selectRow(app.navigationBars["Quality"].buttons["Close Player"].firstMatch, moving: .up)
            }
            XCTAssertTrue(close.waitForNonExistence(timeout: 8), "The remote must be able to leave the player while Stop is held.")
            XCTAssertTrue(automatic.waitForNonExistence(timeout: 8), app.debugDescription)
            let leaving = try await receipt()
            XCTAssertEqual(leaving.events.filter { $0.phase == "start" }.map(\.session), [initialSession])
            XCTAssertFalse(leaving.events.contains { ["close", "encoderStop"].contains($0.phase) })
            _ = try await receipt(releasingStop: true)
        } else if mode == "refused" || mode == "stop-refused" {
            let refusal = try await until {
                let refusedRequest = mode == "refused"
                    ? $0.qualityManifests.contains { $0.session == candidateSession && $0.status == 409 }
                    : $0.events.contains { $0.phase == "stop" && $0.session == initialSession && $0.status == 409 }
                return refusedRequest && $0.events.contains { $0.phase == "encoderStop" && $0.session == candidateSession }
            }
            let candidateManifest = try XCTUnwrap(refusal.qualityManifests.first { $0.session == candidateSession })
            XCTAssertEqual(candidateManifest.source, source)
            XCTAssertEqual(candidateManifest.tuner, candidateTuner)
            XCTAssertEqual(candidateManifest.status, mode == "refused" ? 409 : 200)
            XCTAssertEqual(refusal.events.filter { $0.phase == "close" }.map(\.tuner), [candidateTuner])
            let error = element("playback.quality.error", in: app)
            XCTAssertTrue(error.wait(for: \.isHittable, toEqual: true, timeout: 12), app.debugDescription)
            XCTAssertTrue(automatic.isSelected, app.debugDescription)
            capture(mode == "refused" ? "Refused candidate stream with original Automatic quality retained"
                    : "Refused original Stop with Automatic quality retained")
            selectRow(cancel, moving: .up)
            XCTAssertTrue(automatic.waitForNonExistence(timeout: 8), app.debugDescription)
            let refusalIndex = try XCTUnwrap(refusal.events.firstIndex {
                $0.status == 409 && ($0.phase == "manifest" || $0.phase == "stop")
            })
            let continuing = try await until {
                $0.events.dropFirst(refusalIndex + 1).contains {
                    $0.phase == "progress" && $0.session == initialSession && $0.paused == false
                        && ($0.ticks ?? 0) > originalPosition
                }
            }
            XCTAssertEqual(continuing.events.filter { $0.phase == "start" }.count, 1)
            XCTAssertFalse(continuing.events.contains { $0.phase == "stop" && $0.session == initialSession && $0.status == 204 })
            XCTAssertFalse(continuing.events.contains { $0.phase == "encoderStop" && $0.session == initialSession })
        } else {
            let changed = try await until(timeout: .seconds(50)) { $0.events.filter { $0.phase == "start" }.count == 2 }
            XCTAssertTrue(automatic.waitForNonExistence(timeout: 8), app.debugDescription)
            let replacement = try XCTUnwrap(changed.events.last { $0.phase == "start" })
            let replacementSession = try XCTUnwrap(replacement.session)
            XCTAssertNotEqual(replacementSession, initialSession)
            XCTAssertEqual(replacementSession, candidate.session)
            XCTAssertEqual(replacement.item, item)
            XCTAssertEqual(replacement.source, source)
            XCTAssertEqual(replacement.method, "Transcode")
            XCTAssertEqual(replacement.paused, false)
            XCTAssertTrue(candidate.sources?.contains { $0.source == source && $0.tuner == replacement.tuner } == true)
            let oldStop = try XCTUnwrap(changed.events.firstIndex { $0.phase == "stop" && $0.session == initialSession })
            let newStart = try XCTUnwrap(changed.events.firstIndex { $0.phase == "start" && $0.session == replacementSession })
            let manifest = try XCTUnwrap(changed.events.firstIndex {
                $0.phase == "manifest" && $0.session == replacementSession && $0.status == 200
            })
            XCTAssertLessThan(hadCandidate, manifest)
            XCTAssertLessThan(manifest, oldStop, "Jellyfin must serve the replacement manifest before retiring the original session.")
            XCTAssertLessThan(oldStop, newStart)
            let delivery = try XCTUnwrap(changed.qualityManifests.first { $0.session == replacementSession })
            XCTAssertEqual(delivery.source, source)
            XCTAssertEqual(delivery.tuner, replacement.tuner)
            XCTAssertEqual(delivery.status, 200)
            XCTAssertEqual(delivery.allowVideoCopy?.lowercased(), "false")
            XCTAssertLessThanOrEqual(try XCTUnwrap(delivery.videoBitrate.flatMap(Int.init)), 2_000_000)
            XCTAssertFalse(delivery.variants.isEmpty)
            showQuality()
            XCTAssertTrue(limited.isSelected, app.debugDescription)
            capture("Stock Jellyfin accepted 2 Mbps for the same live channel")
            remote.press(.menu)
            XCTAssertTrue(automatic.waitForNonExistence(timeout: 8), app.debugDescription)
        }

        if !closesWhileStopPending {
            selectInTransport(info)
            let method = element("playback.information.method", in: app)
            XCTAssertTrue(method.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertEqual(element("playback.information.videoCodec", in: app).value as? String, "H.264")
            XCTAssertFalse(element("playback.information.observedVideoCodec", in: app).exists)
            remote.press(.menu)
            XCTAssertTrue(method.waitForNonExistence(timeout: 8), app.debugDescription)
            selectInTransport(guide)
            let preview = app.buttons["playback.guide.preview"].firstMatch
            XCTAssertTrue(preview.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
            try await assertMovingPreview(preview, in: app, name: "Stock tuner still playing the original channel after Quality")
            remote.press(.menu)
            XCTAssertTrue(preview.waitForNonExistence(timeout: 8), app.debugDescription)
            remote.press(.menu)
            XCTAssertTrue(close.waitForNonExistence(timeout: 8), app.debugDescription)
        }

        let expectedCount = mode == "accepted" ? 2 : 1
        _ = try await until { $0.events.filter { $0.phase == "encoderStop" }.count >= 2 }
        if closesWhileStopPending { try await Task.sleep(for: .seconds(1)) }
        let ended = try await receipt()
        let starts = ended.events.filter { $0.phase == "start" }
        let stops = ended.events.filter { $0.phase == "stop" && $0.status == 204 }
        let refusedStops = ended.events.filter { $0.phase == "stop" && $0.status != 204 }
        let releases = ended.events.filter { $0.phase == "close" }
        let encoderStops = ended.events.filter { $0.phase == "encoderStop" }
        XCTAssertEqual(starts.count, expectedCount)
        XCTAssertEqual(stops.map(\.session), starts.map(\.session))
        let expectsRefusedStop = mode == "stop-refused" || mode == "stop-held-refused-close"
        XCTAssertEqual(refusedStops.map(\.session), expectsRefusedStop ? [initialSession] : [])
        XCTAssertTrue(refusedStops.allSatisfy { $0.status == 409 })
        XCTAssertEqual(releases.map(\.tuner), [firstTuner, candidateTuner])
        XCTAssertEqual(encoderStops.map(\.session), mode == "accepted" || closesWhileStopPending
                       ? [initialSession, candidateSession] : [candidateSession, initialSession])
        XCTAssertTrue(encoderStops.allSatisfy { $0.device == "moonfin-stock-rewind-tv" })
        XCTAssertTrue(ended.events.allSatisfy { $0.authorized && ($0.item == nil || $0.item == item) })
        XCTAssertTrue((starts + stops + releases).allSatisfy { (200..<300).contains($0.status) })
    }

    func testSiriRemoteOpensStockJellyfinLivePlaybackInformationWithoutRetuning() async throws {
        try await verifyStockJellyfinLivePlaybackInformation(retunes: false)
    }

    func testSiriRemoteKeepsStockJellyfinLivePlaybackInformationScopedThroughRetunes() async throws {
        try await verifyStockJellyfinLivePlaybackInformation(retunes: true)
    }

    private func verifyStockJellyfinLivePlaybackInformation(retunes: Bool) async throws {
        let fixture = ProcessInfo.processInfo.environment
        guard let url = fixture["MOONFIN_STOCK_LIVE_REWIND_URL"].flatMap(URL.init(string:)),
              url.host == "127.0.0.1", let item = fixture["MOONFIN_STOCK_LIVE_REWIND_ITEM"],
              let key = fixture["MOONFIN_STOCK_LIVE_REWIND_KEY"], !key.isEmpty,
              let program = fixture["MOONFIN_STOCK_LIVE_INFO_PROGRAM"], !program.isEmpty,
              let channelName = fixture["MOONFIN_STOCK_LIVE_INFO_CHANNEL"], !channelName.isEmpty else {
            throw XCTSkip("Run with the disposable stock Jellyfin Apple TV live Playback Info fixture.")
        }
        continueAfterFailure = false
        struct Event: Decodable {
            let phase: String
            let status: Int
            let item: String?
            let session: String?
            let source: String?
            let tuner: String?
            let ticks: Int64?
            let paused: Bool?
            let canSeek: Bool?
            let method: String?
            let authorized: Bool
        }
        struct Stream: Decodable {
            let type: String
            let index: Int?
            let codec: String?
            let width: Int?
            let height: Int?
            let channels: Int?

            enum CodingKeys: String, CodingKey {
                case type = "Type", codec = "Codec", width = "Width", height = "Height"
                case index = "Index", channels = "Channels"
            }
        }
        struct Source: Decodable {
            let id: String
            let tuner: String?
            let container: String?
            let infinite: Bool?
            let streams: [Stream]
        }
        struct ContextRead: Decodable {
            let status: Int
            let viewer: String?
            let authorized: Bool
        }
        struct RetuneContext: Decodable {
            let second: String
            let secondLabel: String
            let secondProgram: String
            let empty: String
            let emptyLabel: String
            let viewer: String
        }
        struct Receipt: Decodable {
            let events: [Event]
            let sources: [Source]
            let requests: [[String: String]]
            let recordingWrites: Int
            let contextReads: [ContextRead]
            let heldContextReads: Int?
        }
        func receipt() async throws -> Receipt {
            var request = URLRequest(url: url.appending(path: "fixture/state"))
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }
        func until(timeout: Duration = .seconds(18), _ predicate: (Receipt) -> Bool) async throws -> Receipt {
            let deadline = ContinuousClock.now + timeout
            var value = try await receipt()
            while !predicate(value), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(200))
                value = try await receipt()
            }
            XCTAssertTrue(predicate(value), "Stock Jellyfin did not report the expected live playback state.")
            return value
        }

        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launch()
        defer { app.terminate() }
        openLiveTVLibrary(in: app, with: remote)
        let channelNumber = try XCTUnwrap(channelName.split(separator: " ").first)
        let channel = app.cells.matching(NSPredicate(format: "label BEGINSWITH %@ AND label CONTAINS %@",
                                                     String(channelNumber), "DVR Channel")).firstMatch
        XCTAssertTrue(channel.waitForExistence(timeout: 12), app.debugDescription)
        for _ in 0..<8 where !hasFocus(channel) { remote.press(.down) }
        XCTAssertTrue(hasFocus(channel), app.debugDescription)
        remote.press(.select)
        let watch = app.cells["Watch Live"].firstMatch
        XCTAssertTrue(watch.waitForExistence(timeout: 12), app.debugDescription)
        for direction in [XCUIRemote.Button.up, .up, .up, .down] where !hasFocus(watch) { remote.press(direction) }
        XCTAssertTrue(hasFocus(watch), app.debugDescription)
        remote.press(.select)
        let close = element("playback-close", in: app)
        XCTAssertTrue(close.waitForExistence(timeout: 16), app.debugDescription)

        let guide = app.cells["Program Guide"].firstMatch
        let record = app.cells["Record"].firstMatch
        let info = app.cells["Playback Info"].firstMatch
        let timeline = app.cells["Live TV Timeline"].firstMatch
        let controls = [info, guide, record, timeline, app.cells["Channels"].firstMatch,
                        app.cells["Favorite Channel"].firstMatch, app.cells["Show more options."].firstMatch,
                        app.cells["Audio"].firstMatch]
        func selectTransport(_ target: XCUIElement, missing message: String = "The live transport action must remain reachable.") {
            for _ in 0..<4 where !controls.contains(where: hasFocus) { remote.press(.up) }
            XCTAssertTrue(target.waitForExistence(timeout: 8), "\(message) \(app.debugDescription)")
            for _ in 0..<8 where !hasFocus(target) {
                let current = controls.first(where: hasFocus)
                remote.press((current?.frame.midX ?? 0) > target.frame.midX ? .left : .right)
            }
            XCTAssertTrue(hasFocus(target), app.debugDescription)
            remote.press(.select)
        }
        let first = try await until { !$0.requests.isEmpty && $0.events.contains { $0.phase == "start" } }
        let start = try XCTUnwrap(first.events.first { $0.phase == "start" })
        let session = try XCTUnwrap(start.session)
        let source = try XCTUnwrap(start.source)
        let tuner = try XCTUnwrap(start.tuner)
        XCTAssertEqual(start.item, item)
        XCTAssertEqual(start.method, "Transcode")
        XCTAssertTrue(start.authorized)
        XCTAssertTrue(first.requests.contains { $0["mediasourceid"] == source && $0["playsessionid"] == session })

        selectTransport(info, missing: "Stock Live TV must offer Playback Info in AVKit's Siri Remote transport.")
        let method = element("playback.information.method", in: app)
        XCTAssertTrue(method.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(method.value as? String, "Server Stream")
        let channelContext = element("playback.information.channel", in: app)
        let programContext = element("playback.information.program", in: app)
        XCTAssertTrue(channelContext.waitForExistence(timeout: 8), "Playback Info should show the tuned channel number and name.")
        XCTAssertEqual(channelContext.value as? String, channelName)
        XCTAssertTrue(programContext.waitForExistence(timeout: 8), "Playback Info should show the exact on-now program.")
        XCTAssertEqual(programContext.value as? String, program)
        let negotiated = try XCTUnwrap(first.sources.first { $0.id == source && $0.tuner == tuner })
        XCTAssertEqual(negotiated.container?.lowercased(), "ts")
        XCTAssertEqual(negotiated.infinite, true)
        XCTAssertEqual(element("playback.information.container", in: app).value as? String, negotiated.container?.uppercased())
        let video = try XCTUnwrap(negotiated.streams.first { $0.type == "Video" })
        XCTAssertEqual(video.codec?.lowercased(), "h264")
        XCTAssertEqual(video.index, -1)
        XCTAssertEqual(video.width, 320)
        XCTAssertEqual(video.height, 240)
        XCTAssertTrue(negotiated.streams.contains {
            $0.type == "Audio" && $0.index == -1 && $0.codec?.lowercased() == "aac" && $0.channels == 1
        })
        let codec = element("playback.information.videoCodec", in: app)
        for _ in 0..<10 where !codec.exists { remote.press(.down) }
        XCTAssertTrue(codec.exists, app.debugDescription)
        XCTAssertEqual(codec.value as? String, "H.264")
        XCTAssertEqual(element("playback.information.videoResolution", in: app).value as? String, "320 × 240")
        let audio = app.staticTexts["1 channels"].firstMatch
        for _ in 0..<10 where !audio.exists { remote.press(.down) }
        XCTAssertTrue(audio.exists, app.debugDescription)
        let capture = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        capture.name = "Source metadata for stock Jellyfin Live TV"
        capture.lifetime = .keepAlways
        add(capture)

        let requested = element("playback.information.outputVideoCodec", in: app)
        for _ in 0..<14 where !requested.isHittable { remote.press(.down) }
        XCTAssertTrue(requested.isHittable, app.debugDescription)
        XCTAssertTrue((requested.value as? String)?.contains("H.264") == true)
        XCTAssertFalse(element("playback.information.observedVideoCodec", in: app).exists)
        XCTAssertFalse(element("playback.information.observedAudioCodec", in: app).exists)
        let output = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        output.name = "Stock live stream requested formats"
        output.lifetime = .keepAlways
        add(output)

        let beforeBack = try await until { $0.events.contains { $0.phase == "progress" && $0.paused == false } }
        let position = try XCTUnwrap(beforeBack.events.last { $0.phase == "progress" && $0.paused == false }?.ticks)
        remote.press(.menu)
        XCTAssertTrue(method.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(close.exists, "One Back dismisses Playback Info and keeps the same live player.")
        let afterBack = try await until {
            $0.events.dropFirst(beforeBack.events.count).contains { $0.phase == "progress" && $0.paused == false }
        }
        let returned = try XCTUnwrap(afterBack.events.last { $0.phase == "progress" })
        XCTAssertEqual(returned.session, session)
        XCTAssertEqual(returned.source, source)
        let advance = try XCTUnwrap(returned.ticks) - position
        XCTAssertGreaterThanOrEqual(advance, 0)
        XCTAssertLessThan(advance, 240_000_000, "Returning from Playback Info must keep the original source position.")

        if retunes {
            let encodedContext = try XCTUnwrap(fixture["MOONFIN_STOCK_LIVE_INFO_RETUNE"])
            let target = try JSONDecoder().decode(RetuneContext.self, from: Data(encodedContext.utf8))
            let channels = app.cells["Channels"].firstMatch
            func tune(_ channelID: String, from original: Event) async throws -> Event {
                selectTransport(channels)
                let card = app.buttons["playback.channel.carousel." + channelID].firstMatch
                let selected = app.buttons["playback.channel.carousel." + (original.item ?? "")].firstMatch
                XCTAssertTrue(selected.wait(for: \.hasFocus, toEqual: true, timeout: 10), app.debugDescription)
                for move in [XCUIRemote.Button.right, .right, .left, .left, .left] where !hasFocus(card) {
                    remote.press(move)
                }
                XCTAssertTrue(card.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
                remote.press(.select)
                XCTAssertTrue(card.waitForNonExistence(timeout: 8), app.debugDescription)
                let changed = try await until(timeout: .seconds(22)) { state in
                    state.events.contains { $0.phase == "start" && $0.item == channelID && (200..<300).contains($0.status) }
                }
                let ready = try XCTUnwrap(changed.events.lastIndex { $0.phase == "start" && $0.item == channelID })
                let stopped = try XCTUnwrap(changed.events.firstIndex { $0.phase == "stop" && $0.session == original.session })
                let released = try XCTUnwrap(changed.events.firstIndex { $0.phase == "close" && $0.tuner == original.tuner })
                XCTAssertLessThan(stopped, ready)
                XCTAssertLessThan(released, ready)
                XCTAssertEqual(changed.events[stopped].item, original.item)
                XCTAssertNotEqual(changed.events[ready].session, original.session)
                XCTAssertNotEqual(changed.events[ready].tuner, original.tuner)
                return changed.events[ready]
            }
            func backFromInfo() {
                remote.press(.menu)
                XCTAssertTrue(method.waitForNonExistence(timeout: 8), app.debugDescription)
                XCTAssertTrue(close.exists, app.debugDescription)
            }

            func controlContext(_ action: String) async throws {
                var request = URLRequest(url: url.appending(path: "fixture/" + action))
                request.httpMethod = "POST"
                request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
                let (_, response) = try await URLSession.shared.data(for: request)
                XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 204)
            }

            try await controlContext("hold-context")
            selectTransport(info)
            XCTAssertTrue(method.waitForExistence(timeout: 8), app.debugDescription)
            _ = try await until { $0.heldContextReads == 1 }
            XCTAssertFalse(channelContext.exists)
            XCTAssertFalse(programContext.exists)
            backFromInfo()

            let second = try await tune(target.second, from: start)
            selectTransport(info)
            XCTAssertTrue(channelContext.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertEqual(channelContext.value as? String, target.secondLabel)
            XCTAssertTrue(programContext.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertEqual(programContext.value as? String, target.secondProgram)
            XCTAssertEqual(app.descendants(matching: .any).matching(identifier: "playback.information.program").count, 1,
                           "Playback Info must present only the program for the accepted channel.")
            let beforeRelease = try await receipt().contextReads.count
            try await controlContext("release-context")
            _ = try await until { $0.contextReads.count == beforeRelease + 1 }
            XCTAssertEqual(channelContext.value as? String, target.secondLabel)
            XCTAssertEqual(programContext.value as? String, target.secondProgram)
            backFromInfo()

            let priorReads = try await receipt().contextReads.count
            try await controlContext("refuse-context")
            selectTransport(info)
            XCTAssertTrue(method.waitForExistence(timeout: 8), app.debugDescription)
            let refused = try await until { $0.contextReads.dropFirst(priorReads).contains { [401, 403].contains($0.status) } }
            XCTAssertEqual(refused.contextReads.dropFirst(priorReads).count, 1)
            XCTAssertEqual(refused.contextReads.last?.viewer, target.viewer)
            XCTAssertEqual(refused.contextReads.last?.authorized, true)
            XCTAssertFalse(refused.events.contains { $0.phase == "stop" && $0.session == second.session })
            XCTAssertFalse(programContext.exists, "A refused lookup must omit the old on-now program.")
            XCTAssertFalse(channelContext.exists, "A refused lookup must omit the unavailable optional channel details.")
            XCTAssertEqual(method.value as? String, "Server Stream")
            backFromInfo()

            let empty = try await tune(target.empty, from: second)
            selectTransport(info)
            XCTAssertTrue(channelContext.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertEqual(channelContext.value as? String, target.emptyLabel)
            XCTAssertFalse(programContext.exists, "A future listing is not currently airing.")
            backFromInfo()
            let beforeExit = try await receipt()
            XCTAssertFalse(beforeExit.events.contains { $0.phase == "stop" && $0.session == empty.session })
            remote.press(.menu)
            let ended = try await until { $0.events.contains { $0.phase == "close" && $0.tuner == empty.tuner } }
            XCTAssertEqual(ended.events.filter { $0.phase == "start" }.map(\.item), [item, target.second, target.empty])
            XCTAssertEqual(ended.events.filter { $0.phase == "stop" }.map(\.session), [session, second.session, empty.session])
            XCTAssertEqual(ended.events.filter { $0.phase == "close" }.map(\.tuner), [tuner, second.tuner, empty.tuner])
            XCTAssertEqual(ended.events.filter { $0.phase == "start" || $0.phase == "stop" || $0.phase == "close" }.count, 9)
            XCTAssertTrue(ended.events.allSatisfy { $0.authorized && (200..<300).contains($0.status) })
            XCTAssertTrue(ended.contextReads.allSatisfy { $0.viewer == target.viewer && $0.authorized })
            XCTAssertTrue(ended.contextReads.contains { $0.status == 200 })
            XCTAssertEqual(ended.recordingWrites, 0)
            return
        }

        selectTransport(record)
        let airing = app.navigationBars[program]
        XCTAssertTrue(airing.waitForExistence(timeout: 8), app.debugDescription)
        remote.press(.menu)
        XCTAssertTrue(airing.waitForNonExistence(timeout: 8), app.debugDescription)
        _ = try await until(timeout: .seconds(105)) { $0.events.contains { $0.session == session && $0.canSeek == true } }
        selectTransport(timeline)
        let livePosition = element("playback.liveTVStatus", in: app)
        XCTAssertTrue(livePosition.waitForExistence(timeout: 8), app.debugDescription)
        remote.press(.menu)
        XCTAssertTrue(livePosition.waitForNonExistence(timeout: 8), app.debugDescription)
        selectTransport(guide)
        let preview = app.buttons["playback.guide.preview"].firstMatch
        XCTAssertTrue(preview.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
        try await assertMovingPreview(preview, in: app, name: "Same stock live tuner after Playback Info")
        remote.press(.menu)
        XCTAssertTrue(preview.waitForNonExistence(timeout: 8), app.debugDescription)

        let stillLive = try await receipt()
        XCTAssertFalse(stillLive.events.contains { $0.phase == "stop" || $0.phase == "close" })
        remote.press(.menu)
        XCTAssertTrue(close.waitForNonExistence(timeout: 8), app.debugDescription)
        let ended = try await until { $0.events.contains { $0.phase == "close" } }
        XCTAssertEqual(ended.events.filter { $0.phase == "start" }.count, 1)
        XCTAssertEqual(ended.events.filter { $0.phase == "stop" }.count, 1)
        XCTAssertEqual(ended.events.filter { $0.phase == "close" }.count, 1)
        XCTAssertEqual(ended.events.first { $0.phase == "stop" }?.session, session)
        XCTAssertEqual(ended.events.first { $0.phase == "close" }?.tuner, tuner)
        XCTAssertEqual(ended.recordingWrites, 0)
        XCTAssertTrue(ended.events.allSatisfy {
            $0.authorized && (200..<300).contains($0.status) && ($0.item == nil || $0.item == item)
                && ($0.session == nil || $0.session == session) && ($0.tuner == nil || $0.tuner == tuner)
                && ($0.source == nil || $0.source == source)
        })
    }

    private enum StockLiveTransportScenario: String {
        case rewind, transient, retry
        case retryAfterRetune = "retry-after-retune"
    }

    func testSiriRemoteRewindsTheRetainedStockJellyfinChannelAndReturnsToLive() async throws {
        try await verifyStockLiveTransport(.rewind)
    }

    func testSiriRemoteKeepsTheStockLiveDelayAfterATransientInterruption() async throws {
        try await verifyStockLiveTransport(.transient)
    }

    func testSiriRemoteRetriesOnlyTheInterruptedStockJellyfinChannel() async throws {
        try await verifyStockLiveTransport(.retry)
    }

    func testSiriRemoteNamesTheRetunedStockJellyfinChannelWhenItFails() async throws {
        try await verifyStockLiveTransport(.retryAfterRetune)
    }

    private func verifyStockLiveTransport(_ scenario: StockLiveTransportScenario) async throws {
        let fixture = ProcessInfo.processInfo.environment
        guard scenario == .rewind || fixture["MOONFIN_STOCK_LIVE_RECOVERY"] == scenario.rawValue else {
            throw XCTSkip("Run with the matching stock Jellyfin Apple TV recovery scenario.")
        }
        guard let url = fixture["MOONFIN_STOCK_LIVE_REWIND_URL"].flatMap(URL.init(string:)),
              url.host == "127.0.0.1", let item = fixture["MOONFIN_STOCK_LIVE_REWIND_ITEM"],
              let key = fixture["MOONFIN_STOCK_LIVE_REWIND_KEY"], !key.isEmpty else {
            throw XCTSkip("Run with the disposable stock Jellyfin Apple TV tuner.")
        }
        continueAfterFailure = false
        struct Report: Decodable {
            let phase: String
            let status: Int
            let item: String?
            let session: String?
            let source: String?
            let tuner: String?
            let ticks: Int64?
            let paused: Bool?
            let canSeek: Bool?
            let authorized: Bool
        }
        struct RecoveryEvent: Decodable {
            let phase: String
            let status: Int
            let item: String
            let session: String?
            let source: String?
            let tuner: String?
            let seconds: Double
        }
        struct Receipt: Decodable {
            let windowSeconds: Double
            let sawShortWindow: Bool
            let events: [Report]
            let recovery: [RecoveryEvent]?
            let recordingWrites: Int?
        }
        func control(_ action: String) async throws {
            var request = URLRequest(url: url.appending(path: "fixture/" + action))
            request.httpMethod = "POST"
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (_, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 204, "The exact stock fixture must accept \(action).")
        }
        func receipt() async throws -> Receipt {
            var request = URLRequest(url: url.appending(path: "fixture/state"))
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }
        func until(timeout: Duration = .seconds(14), _ predicate: (Receipt) -> Bool) async throws -> Receipt {
            let deadline = ContinuousClock.now + timeout
            var value = try await receipt()
            while !predicate(value), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(200))
                value = try await receipt()
            }
            XCTAssertTrue(predicate(value), "Jellyfin did not report the expected playback state.")
            return value
        }

        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launchArguments = ["-playback.skipBackSeconds", "30", "-playback.skipForwardSeconds", "10"]
        app.launch()
        defer { app.terminate() }
        openLiveTVLibrary(in: app, with: remote)
        let channel = app.cells.matching(NSPredicate(format: "label BEGINSWITH %@", "DVR Channel")).firstMatch
        XCTAssertTrue(channel.waitForExistence(timeout: 12), app.debugDescription)
        for _ in 0..<8 where !hasFocus(channel) { remote.press(.down) }
        XCTAssertTrue(hasFocus(channel), app.debugDescription)
        remote.press(.select)
        let watch = app.cells["Watch Live"].firstMatch
        XCTAssertTrue(watch.waitForExistence(timeout: 12), app.debugDescription)
        for direction in [XCUIRemote.Button.up, .up, .up, .down] where !hasFocus(watch) { remote.press(direction) }
        XCTAssertTrue(hasFocus(watch), app.debugDescription)
        remote.press(.select)
        let close = element("playback-close", in: app)
        XCTAssertTrue(close.waitForExistence(timeout: 16), app.debugDescription)

        let transport = app.cells["Live TV Timeline"].firstMatch
        let guide = app.cells["Program Guide"].firstMatch
        let channels = app.cells["Channels"].firstMatch
        let favorite = app.cells.matching(NSPredicate(format: "label CONTAINS %@", "Favorite")).firstMatch
        let first = try await until { $0.sawShortWindow && $0.events.contains { $0.phase == "start" } }
        XCTAssertLessThan(first.windowSeconds, 60)
        XCTAssertFalse(transport.exists, "A short tuner buffer must not expose rewind.")
        let start = try XCTUnwrap(first.events.first { $0.phase == "start" })
        let session = try XCTUnwrap(start.session)
        let source = try XCTUnwrap(start.source)
        let tuner = try XCTUnwrap(start.tuner)
        XCTAssertEqual(start.item, item)
        XCTAssertEqual(start.canSeek, false)
        XCTAssertTrue(start.authorized)

        func finishRecoveryPlayback(expectedChannels: [String], expectedStops: [String], expectedTuners: [String]) async throws -> Receipt {
            remote.press(.menu)
            XCTAssertTrue(close.waitForNonExistence(timeout: 8), app.debugDescription)
            let ended = try await until { $0.events.filter { $0.phase == "close" }.count >= expectedTuners.count }
            let starts = ended.events.filter { $0.phase == "start" }
            let stops = ended.events.filter { $0.phase == "stop" }
            XCTAssertEqual(starts.map(\.item), expectedChannels)
            XCTAssertEqual(starts.map(\.session), expectedStops)
            XCTAssertEqual(stops.map(\.item), expectedChannels)
            XCTAssertEqual(stops.map(\.session), expectedStops)
            XCTAssertEqual(ended.events.filter { $0.phase == "close" }.map(\.tuner), expectedTuners)
            XCTAssertTrue(ended.events.allSatisfy { $0.authorized && (200..<300).contains($0.status)
                && ($0.item == nil || expectedChannels.contains($0.item ?? "")) })
            XCTAssertEqual(ended.recordingWrites, 0)
            return ended
        }

        if scenario == .retry || scenario == .retryAfterRetune {
            let failedChannel = try XCTUnwrap(fixture["MOONFIN_STOCK_LIVE_FAILURE_ITEM"])
            let failedName = try XCTUnwrap(fixture["MOONFIN_STOCK_LIVE_FAILURE_NAME"])
            let retuned = scenario == .retryAfterRetune
            if retuned {
                XCTAssertNotEqual(failedChannel, item)
                let controls = [channels, guide, transport, favorite, app.cells["Playback Info"].firstMatch,
                                app.cells["Quality"].firstMatch]
                for _ in 0..<4 where !controls.contains(where: hasFocus) { remote.press(.up) }
                XCTAssertTrue(channels.waitForExistence(timeout: 8), app.debugDescription)
                for _ in 0..<8 where !hasFocus(channels) {
                    guard let current = controls.first(where: hasFocus) else { break }
                    remote.press(current.frame.midX > channels.frame.midX ? .left : .right)
                }
                XCTAssertTrue(hasFocus(channels), app.debugDescription)
                remote.press(.select)
                let target = app.buttons["playback.channel.carousel." + failedChannel].firstMatch
                let current = app.buttons["playback.channel.carousel." + item].firstMatch
                XCTAssertTrue(current.wait(for: \.hasFocus, toEqual: true, timeout: 10), app.debugDescription)
                for direction in [XCUIRemote.Button.right, .right, .left, .left, .left] where !hasFocus(target) {
                    remote.press(direction)
                }
                XCTAssertTrue(hasFocus(target), app.debugDescription)
                let beforeSelection = try await receipt()
                XCTAssertEqual(beforeSelection.events.filter { $0.phase == "start" }.map(\.session), [session])
                XCTAssertFalse(beforeSelection.events.contains { $0.phase == "stop" || $0.phase == "close" })
                remote.press(.select)
                XCTAssertTrue(current.waitForNonExistence(timeout: 8), app.debugDescription)
            } else {
                XCTAssertEqual(failedChannel, item)
            }
            let moving = try await until(timeout: .seconds(35)) {
                $0.events.contains { $0.phase == "progress" && $0.item == failedChannel
                    && $0.paused == false && ($0.ticks ?? 0) > 20_000_000 }
            }
            let active = try XCTUnwrap(moving.events.last { $0.phase == "start" && $0.item == failedChannel })
            let interruptedSession = try XCTUnwrap(active.session)
            let interruptedSource = try XCTUnwrap(active.source)
            let interruptedTuner = try XCTUnwrap(active.tuner)
            let earlierChannels = retuned ? [item] : []
            let earlierSessions = retuned ? [session] : []
            let earlierTuners = retuned ? [tuner] : []
            if retuned {
                let started = try XCTUnwrap(moving.events.firstIndex { $0.phase == "start" && $0.session == interruptedSession })
                XCTAssertTrue(moving.events.prefix(started).contains { $0.phase == "stop" && $0.session == session })
                XCTAssertTrue(moving.events.prefix(started).contains { $0.phase == "close" && $0.tuner == tuner })
            }
            try await control("interrupt-live")
            _ = try await until(timeout: .seconds(35)) { $0.recovery?.contains { $0.phase == "mediaFailure" } == true }
            let alert = app.alerts["Playback Unavailable"].firstMatch
            XCTAssertTrue(alert.waitForExistence(timeout: 95), "The exhausted live stream should show a native Retry prompt.")
            let failed = try await until { $0.events.contains { $0.phase == "close" && $0.tuner == interruptedTuner } }
            let fault = try XCTUnwrap(failed.recovery?.first { $0.phase == "mediaFailure" })
            XCTAssertEqual(fault.item, failedChannel)
            XCTAssertEqual(fault.session, interruptedSession)
            XCTAssertEqual(fault.source, interruptedSource)
            XCTAssertEqual(fault.tuner, interruptedTuner)
            XCTAssertEqual(fault.status, 410)
            let refused = try XCTUnwrap(failed.recovery).filter { $0.phase == "refusedRecovery" }
            XCTAssertTrue((2...3).contains(refused.count), "Only the bounded same-channel recovery requests may fail.")
            XCTAssertTrue(refused.allSatisfy { $0.item == failedChannel && $0.status == 503 })
            for (previous, later) in zip(refused, refused.dropFirst()) {
                XCTAssertGreaterThanOrEqual(later.seconds - previous.seconds, 9.5, "Recovery must allow time between attempts.")
            }
            XCTAssertEqual(failed.events.filter { $0.phase == "start" }.map(\.session), earlierSessions + [interruptedSession])
            XCTAssertEqual(failed.events.filter { $0.phase == "stop" }.map(\.session), earlierSessions + [interruptedSession])
            XCTAssertEqual(failed.events.filter { $0.phase == "close" }.map(\.tuner), earlierTuners + [interruptedTuner])
            let alertMessage = alert.staticTexts["Failed to play \(failedName)"].firstMatch
            XCTAssertTrue(alertMessage.waitForExistence(timeout: 6),
                          "The accessible failure message should name the channel the viewer was actually watching. \(alert.debugDescription)")
            if retuned { XCTAssertFalse(alert.staticTexts["Failed to play DVR Channel"].exists, alert.debugDescription) }
            let retry = alert.buttons["Retry"].firstMatch
            XCTAssertTrue(retry.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(alert.buttons["Close Player"].exists)
            for move in [XCUIRemote.Button.up, .left, .down, .right, .up] where !hasFocus(retry) { remote.press(move) }
            XCTAssertTrue(hasFocus(retry), app.debugDescription)
            let captured = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            captured.name = "Stock live failure identifies \(failedName) and offers focused Retry"
            captured.lifetime = .keepAlways
            add(captured)
            try await control("restore-live")
            let beforeRetry = try await receipt()
            XCTAssertEqual(beforeRetry.recovery?.filter { $0.phase == "negotiate" }.map(\.session), [interruptedSession])
            remote.press(.select)
            XCTAssertTrue(alert.waitForNonExistence(timeout: 8), app.debugDescription)
            let retried = try await until(timeout: .seconds(35)) { receipt in
                receipt.events.dropFirst(beforeRetry.events.count).contains {
                    $0.phase == "progress" && $0.item == failedChannel && $0.session != interruptedSession
                        && $0.paused == false && ($0.ticks ?? 0) > 10_000_000
                }
            }
            let replacement = try XCTUnwrap(retried.events.last { $0.phase == "start" && $0.item == failedChannel
                && $0.session != interruptedSession })
            let replacementSession = try XCTUnwrap(replacement.session)
            let replacementTuner = try XCTUnwrap(replacement.tuner)
            XCTAssertEqual(replacement.item, failedChannel)
            XCTAssertEqual(replacement.status, 204)
            XCTAssertEqual(retried.recovery?.filter { $0.phase == "negotiate" }.map(\.session), [interruptedSession, replacementSession])
            let restored = try XCTUnwrap(retried.recovery?.first { $0.phase == "mediaRestored" })
            XCTAssertEqual(restored.session, replacementSession)
            XCTAssertEqual(restored.source, replacement.source)
            XCTAssertEqual(restored.tuner, replacementTuner)
            if retuned {
                openProgramGuide(in: app, with: remote)
                let preview = app.buttons["playback.guide.preview"].firstMatch
                XCTAssertTrue(preview.waitForExistence(timeout: 8), app.debugDescription)
                try await assertMovingPreview(preview, in: app, name: "Retry returns to the selected stock channel in Guide")
                let selected = app.scrollViews["liveGuide.schedule"].buttons["liveGuide.channel." + failedChannel]
                XCTAssertTrue(selected.waitForExistence(timeout: 8), app.debugDescription)
                XCTAssertTrue(selected.isSelected, app.debugDescription)
                remote.press(.menu)
                XCTAssertTrue(preview.waitForNonExistence(timeout: 8), app.debugDescription)
                let afterGuide = try await receipt()
                XCTAssertEqual(afterGuide.events.filter { $0.phase == "start" }.map(\.session), earlierSessions + [interruptedSession, replacementSession])
                XCTAssertFalse(afterGuide.events.contains { $0.phase == "stop" && $0.session == replacementSession })
            }
            _ = try await finishRecoveryPlayback(expectedChannels: earlierChannels + [failedChannel, failedChannel],
                                                  expectedStops: earlierSessions + [interruptedSession, replacementSession],
                                                  expectedTuners: earlierTuners + [interruptedTuner, replacementTuner])
            return
        }

        _ = try await until(timeout: .seconds(105)) {
            $0.windowSeconds >= 62 && $0.events.contains { $0.canSeek == true }
        }
        for _ in 0..<4 where ![transport, guide, channels, favorite].contains(where: hasFocus) { remote.press(.up) }
        XCTAssertTrue(transport.waitForExistence(timeout: 12),
                      "The retained stock HLS window needs a Siri Remote action in AVKit's live transport.")
        for _ in 0..<7 where !hasFocus(transport) {
            let focused = [guide, channels, favorite].first(where: hasFocus)
            remote.press((focused?.frame.midX ?? 0) > transport.frame.midX ? .left : .right)
        }
        XCTAssertTrue(hasFocus(transport), app.debugDescription)
        remote.press(.select)

        let rewind = app.buttons["playback.liveTVRewind"].firstMatch
        let forward = app.buttons["playback.liveTVForward"].firstMatch
        let goLive = app.buttons["playback.liveTVGoLive"].firstMatch
        let status = element("playback.liveTVStatus", in: app)
        XCTAssertTrue(status.waitForExistence(timeout: 10), app.debugDescription)
        remote.press(.playPause)
        let paused = try await until {
            $0.events.contains { $0.phase == "progress" && $0.session == session && $0.paused == true }
        }
        let liveTicks = try XCTUnwrap(paused.events.last { $0.paused == true }?.ticks)
        func choose(_ control: XCUIElement) {
            XCTAssertTrue(control.exists, app.debugDescription)
            for _ in 0..<4 where ![rewind, forward, goLive].contains(where: hasFocus) { remote.press(.down) }
            for _ in 0..<6 where !hasFocus(control) {
                let focused = [rewind, forward, goLive].first(where: hasFocus)
                remote.press((focused?.frame.midX ?? 0) > control.frame.midX ? .left : .right)
            }
            XCTAssertTrue(hasFocus(control), app.debugDescription)
            remote.press(.select)
        }

        choose(rewind)
        let rewound = try await until {
            $0.events.dropFirst(paused.events.count).contains {
                $0.paused == true && ($0.ticks ?? .max) < liveTicks - 150_000_000
            }
        }
        let behind = NSPredicate(format: "label CONTAINS %@", "behind live")
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: behind, object: status)], timeout: 8),
                       .completed)
        let rewindCapture = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        rewindCapture.name = "Retained stock Jellyfin channel behind live"
        rewindCapture.lifetime = .keepAlways
        add(rewindCapture)

        if scenario == .transient {
            func measuredDelay() throws -> Int {
                let clock = try XCTUnwrap(status.label.split(whereSeparator: { !$0.isNumber && $0 != ":" })
                    .first { $0.contains(":") })
                return clock.split(separator: ":").compactMap { Int($0) }.reduce(0) { $0 * 60 + $1 }
            }
            let originalDelay = try measuredDelay()
            XCTAssertGreaterThan(originalDelay, 20)
            let rewoundTicks = try XCTUnwrap(rewound.events.last { $0.phase == "progress" && $0.paused == true }?.ticks)
            try await control("interrupt-live")
            remote.press(.playPause)
            let interrupted = try await until(timeout: .seconds(24)) { $0.recovery?.contains { $0.phase == "mediaFailure" } == true }
            let fault = try XCTUnwrap(interrupted.recovery?.first { $0.phase == "mediaFailure" })
            XCTAssertEqual(fault.item, item)
            XCTAssertEqual(fault.session, session)
            XCTAssertEqual(fault.source, source)
            XCTAssertEqual(fault.tuner, tuner)
            XCTAssertEqual(fault.status, 503)
            try await control("restore-live")
            let restored = try await until { $0.recovery?.contains { $0.phase == "mediaRestored" && $0.session == session } == true }
            let moving = try await until { receipt in
                receipt.events.dropFirst(restored.events.count).contains {
                    $0.phase == "progress" && $0.session == session && $0.paused == false && ($0.ticks ?? 0) > rewoundTicks + 10_000_000
                }
            }
            XCTAssertFalse(moving.events.contains { $0.phase == "stop" || $0.phase == "close" })
            XCTAssertEqual(moving.recovery?.filter { $0.phase == "negotiate" }.map(\.session), [session])
            XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: behind, object: status)], timeout: 8), .completed)
            XCTAssertEqual(try measuredDelay(), originalDelay, accuracy: 12)
            XCTAssertFalse(app.alerts["Playback Unavailable"].exists)
            let capture = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            capture.name = "The original stock tuner continues behind live after one playlist interruption"
            capture.lifetime = .keepAlways
            add(capture)
            remote.press(.menu)
            XCTAssertTrue(status.waitForNonExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(close.exists, "One Back must dismiss only the live Timeline.")
            _ = try await finishRecoveryPlayback(expectedChannels: [item], expectedStops: [session], expectedTuners: [tuner])
            return
        }

        choose(forward)
        let previous = try XCTUnwrap(rewound.events.last { $0.paused == true }?.ticks)
        let advanced = try await until {
            $0.events.dropFirst(rewound.events.count).contains {
                $0.paused == true && ($0.ticks ?? 0) > previous + 60_000_000 && ($0.ticks ?? 0) < liveTicks
            }
        }
        choose(goLive)
        let live = try await until {
            $0.events.dropFirst(advanced.events.count).contains {
                $0.paused == false && ($0.ticks ?? 0) >= liveTicks - 30_000_000
            }
        }
        let clock = NSPredicate(format: "label == %@", "Live")
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: clock, object: status)], timeout: 8),
                       .completed)
        let liveCapture = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        liveCapture.name = "Same stock Jellyfin tuner caught up and playing"
        liveCapture.lifetime = .keepAlways
        add(liveCapture)

        remote.press(.menu)
        XCTAssertTrue(status.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(close.exists, "The first Back closes the Timeline only.")
        XCTAssertEqual(live.events.filter { $0.phase == "start" }.count, 1)
        let stillPlaying = try await receipt()
        XCTAssertFalse(stillPlaying.events.contains { $0.phase == "stop" || $0.phase == "close" })
        openProgramGuide(in: app, with: remote)
        let guidePreview = app.buttons["playback.guide.preview"].firstMatch
        XCTAssertTrue(guidePreview.waitForExistence(timeout: 8), app.debugDescription)
        remote.press(.menu)
        XCTAssertTrue(guidePreview.waitForNonExistence(timeout: 8), app.debugDescription)
        remote.press(.menu)
        XCTAssertTrue(close.waitForNonExistence(timeout: 8), app.debugDescription)
        let ended = try await until { $0.events.contains { $0.phase == "close" } }
        let stops = ended.events.filter { $0.phase == "stop" }
        let releases = ended.events.filter { $0.phase == "close" }
        XCTAssertEqual(ended.events.filter { $0.phase == "start" }.count, 1)
        XCTAssertEqual(stops.count, 1)
        XCTAssertEqual(releases.count, 1)
        XCTAssertEqual(stops.first?.session, session)
        XCTAssertEqual(releases.first?.tuner, tuner)
        XCTAssertTrue(ended.events.allSatisfy {
            $0.authorized && (200..<300).contains($0.status) && ($0.item == nil || $0.item == item)
                && ($0.session == nil || $0.session == session) && ($0.tuner == nil || $0.tuner == tuner)
                && ($0.source == nil || $0.source == source)
        })
    }

    func testSiriRemoteGuideShowsMovingVideoAndKeepsOneTunerUntilRetune() async throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_LIVE_PLAYER_GUIDE_TV_URL"],
              let url = URL(string: address), url.host == "127.0.0.1" else {
            throw XCTSkip("Run with the seeded Apple TV rolling program guide fixture.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launch()
        openAlpha(in: app, with: remote)
        openProgramGuide(in: app, with: remote)

        let preview = app.buttons["playback.guide.preview"]
        let current = app.buttons["playback.guide.current"]
        let beta = app.buttons["liveGuide.channel.beta"]
        XCTAssertTrue(beta.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertTrue(current.waitForExistence(timeout: 8))
        XCTAssertTrue(current.label.contains("Alpha Program"), current.debugDescription)
        try await assertMovingPreview(preview, in: app, name: "Alpha guide live video")
        XCTAssertTrue(preview.wait(for: \.hasFocus, toEqual: true, timeout: 5), app.debugDescription)

        let alphaTuner = ["prepare:alpha", "start:alpha"]
        let initial = try await state(url)
        XCTAssertEqual(initial.lifecycle, alphaTuner)
        XCTAssertGreaterThan(initial.media["alpha"] ?? 0, 0)
        XCTAssertEqual(initial.media["beta"], 0)

        remote.press(.select)
        XCTAssertTrue(preview.waitForNonExistence(timeout: 8), app.debugDescription)
        openProgramGuide(in: app, with: remote)
        XCTAssertTrue(preview.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
        remote.press(.menu)
        XCTAssertTrue(preview.waitForNonExistence(timeout: 8), app.debugDescription)
        let returned = try await state(url)
        XCTAssertEqual(returned.lifecycle, alphaTuner)

        openProgramGuide(in: app, with: remote)
        XCTAssertTrue(preview.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
        for _ in 0..<7 where !hasFocus(beta) { remote.press(.down) }
        if !hasFocus(beta) { remote.press(.left) }
        XCTAssertTrue(hasFocus(beta), app.debugDescription)
        let browsing = try await state(url)
        XCTAssertEqual(browsing.lifecycle, alphaTuner)
        XCTAssertEqual(browsing.media["beta"], 0)
        remote.press(.select)
        XCTAssertTrue(preview.waitForNonExistence(timeout: 8), app.debugDescription)

        let retuned = alphaTuner + ["stop:alpha", "close:alpha", "prepare:beta", "start:beta"]
        var tuned = try await state(url)
        for _ in 0..<60 where tuned.lifecycle != retuned || (tuned.media["beta"] ?? 0) == 0 {
            try await Task.sleep(for: .milliseconds(100))
            tuned = try await state(url)
        }
        XCTAssertEqual(tuned.lifecycle, retuned)
        XCTAssertGreaterThan(tuned.media["beta"] ?? 0, 0)

        openProgramGuide(in: app, with: remote)
        XCTAssertTrue(current.waitForExistence(timeout: 8))
        XCTAssertTrue(current.label.contains("Beta Program"), current.debugDescription)
        try await assertMovingPreview(preview, in: app, name: "Beta guide live video")
        remote.press(.menu)
        XCTAssertTrue(preview.waitForNonExistence(timeout: 8), app.debugDescription)
        remote.press(.menu)
        var final = try await state(url)
        for _ in 0..<50 where final.lifecycle.last != "close:beta" {
            try await Task.sleep(for: .milliseconds(100))
            final = try await state(url)
        }
        XCTAssertEqual(final.lifecycle, retuned + ["stop:beta", "close:beta"])
        XCTAssertEqual(final.invalidRequests, 0)
        XCTAssertEqual(final.recordingWrites, 0)
    }

    func testSiriRemoteGuideReachesThePlayingChannelInALongLineup() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["MOONFIN_LIVE_PLAYER_GUIDE_TV_ANCHOR"] == "1",
              let address = environment["MOONFIN_LIVE_PLAYER_GUIDE_TV_URL"],
              let url = URL(string: address), url.host() == "127.0.0.1" else {
            throw XCTSkip("Run with the seeded Apple TV in-player guide anchor fixture.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launch()
        openAlpha(in: app, with: remote)
        openProgramGuide(in: app, with: remote)

        let preview = app.buttons["playback.guide.preview"]
        XCTAssertTrue(preview.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
        let schedule = app.scrollViews["liveGuide.schedule"]
        XCTAssertTrue(schedule.waitForExistence(timeout: 10), app.debugDescription)
        let current = schedule.buttons["liveGuide.channel.alpha"]
        let before = try await state(url)
        XCTAssertEqual(before.lifecycle, ["prepare:alpha", "start:alpha"])
        let channelIDs = try XCTUnwrap(before.guideWindows).flatMap(\.channels)
        XCTAssertEqual(Set(channelIDs).count, 105)
        XCTAssertTrue(channelIDs.contains("alpha"))

        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Apple TV in-player Guide anchored at channel 61"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        XCTAssertTrue(current.waitForExistence(timeout: 4), app.debugDescription)
        XCTAssertTrue(current.isHittable, "Entering Guide should bring the playing row into the viewport.")
        XCTAssertTrue(current.label.contains("61"))
        XCTAssertTrue(current.isSelected)
        for _ in 0..<5 where !hasFocus(current) { remote.press(.down) }
        XCTAssertTrue(hasFocus(current), app.debugDescription)
        let nextChannel = schedule.buttons["liveGuide.channel.guide-062"]
        remote.press(.down)
        XCTAssertTrue(hasFocus(nextChannel), app.debugDescription)
        remote.press(.up)
        XCTAssertTrue(hasFocus(current), app.debugDescription)
        let focusedRow = XCTAttachment(screenshot: app.screenshot())
        focusedRow.name = "Siri Remote focus on the playing channel's guide row"
        focusedRow.lifetime = .keepAlways
        add(focusedRow)

        remote.press(.down)
        XCTAssertTrue(hasFocus(nextChannel), app.debugDescription)
        remote.press(.menu)
        XCTAssertTrue(preview.waitForNonExistence(timeout: 8), app.debugDescription)
        openProgramGuide(in: app, with: remote)
        XCTAssertTrue(preview.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
        XCTAssertTrue(current.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(current.isHittable)
        XCTAssertTrue(current.isSelected)
        remote.press(.menu)
        XCTAssertTrue(preview.waitForNonExistence(timeout: 8), app.debugDescription)
        let returned = try await state(url)
        XCTAssertEqual(returned.lifecycle, before.lifecycle)
        XCTAssertGreaterThan(returned.media["alpha"] ?? 0, 0)
        XCTAssertEqual(returned.invalidRequests, 0)
        XCTAssertEqual(returned.recordingWrites, 0)
    }

    func testSiriRemoteGuideFiltersConfirmedFavoritesAndKeepsThePlayingChannel() async throws {
        let url = try seededGuideFixture()
        continueAfterFailure = false
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launch()
        openAlpha(in: app, with: remote)
        openProgramGuide(in: app, with: remote)

        let preview = app.buttons["playback.guide.preview"]
        let current = app.buttons["playback.guide.current"]
        let alpha = app.buttons["liveGuide.channel.alpha"]
        let beta = app.buttons["liveGuide.channel.beta"]
        let all = app.buttons["liveGuide.tvFilter.all"]
        let favorites = app.buttons["liveGuide.tvFilter.favorites"]
        let alphaTuner = ["prepare:alpha", "start:alpha"]
        XCTAssertTrue(preview.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
        XCTAssertTrue(current.waitForExistence(timeout: 8))
        XCTAssertTrue(current.label.contains("Alpha Program"))
        XCTAssertTrue(alpha.isSelected)
        XCTAssertTrue(beta.waitForExistence(timeout: 8))
        let initial = try await state(url)
        let guideWindow = try XCTUnwrap(initial.guideWindows?.first)
        XCTAssertEqual(guideWindow.channels, ["alpha", "beta"])
        XCTAssertEqual(initial.lifecycle, alphaTuner)
        XCTAssertTrue(all.waitForExistence(timeout: 8),
                      "The Apple TV guide must expose All and Favorites as separate remote actions.")
        XCTAssertTrue(favorites.exists)
        XCTAssertTrue(all.isSelected)

        focusGuideFilters(all: all, favorites: favorites, in: app, with: remote)
        if !hasFocus(favorites) { remote.press(.right) }
        XCTAssertTrue(hasFocus(favorites), app.debugDescription)
        XCTAssertTrue(all.isSelected, "Directional focus must leave the current filter selected until Select.")
        remote.press(.select)
        XCTAssertTrue(favorites.wait(for: \.isSelected, toEqual: true, timeout: 8), app.debugDescription)
        XCTAssertTrue(alpha.waitForNonExistence(timeout: 8))
        XCTAssertTrue(beta.exists)
        XCTAssertTrue(current.waitForExistence(timeout: 8))
        XCTAssertTrue(current.label.contains("Alpha Program"))
        try await assertMovingPreview(preview, in: app, name: "Alpha keeps playing while Favorites excludes its row")

        remote.press(.left)
        XCTAssertTrue(hasFocus(all), app.debugDescription)
        XCTAssertTrue(favorites.isSelected)
        remote.press(.select)
        XCTAssertTrue(all.wait(for: \.isSelected, toEqual: true, timeout: 8), app.debugDescription)
        XCTAssertTrue(alpha.waitForExistence(timeout: 8))
        XCTAssertTrue(alpha.isSelected)
        XCTAssertTrue(beta.exists)
        let browsing = try await state(url)
        XCTAssertEqual(browsing.guideWindows, [guideWindow])
        XCTAssertEqual(browsing.lifecycle, alphaTuner)
        XCTAssertEqual(browsing.media["beta"], 0)

        remote.press(.right)
        XCTAssertTrue(hasFocus(favorites), app.debugDescription)
        remote.press(.select)
        XCTAssertTrue(favorites.wait(for: \.isSelected, toEqual: true, timeout: 8))
        focusGuideChannel(beta, in: app, with: remote)
        XCTAssertTrue(favorites.isSelected)
        let focused = app.staticTexts["playback.guide.focus.title"]
        XCTAssertTrue(focused.wait(for: \.label, toEqual: "Beta Program", timeout: 8), app.debugDescription)
        try await changeFavoriteGuideFixture("revoke-beta", at: url)
        remote.press(.select)
        let denial = app.alerts["Live TV Channel"]
        XCTAssertTrue(denial.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertTrue(denial.staticTexts["This channel is no longer available."].exists)
        let revoked = try await state(url)
        XCTAssertEqual(revoked.lifecycle, alphaTuner)
        XCTAssertEqual(revoked.media["beta"], 0)
        XCTAssertEqual(revoked.guideWindows?.last?.channels, ["alpha"])
        XCTAssertEqual(revoked.guideWindows?.last?.start, guideWindow.start)
        XCTAssertEqual(revoked.guideWindows?.last?.end, guideWindow.end)
        remote.press(.select)
        XCTAssertTrue(denial.waitForNonExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["No Favorite Channels"].waitForExistence(timeout: 8), app.debugDescription)

        try await changeFavoriteGuideFixture("restore-beta", at: url)
        remote.press(.menu)
        XCTAssertTrue(preview.waitForNonExistence(timeout: 8), app.debugDescription)
        openProgramGuide(in: app, with: remote)
        XCTAssertTrue(preview.wait(for: \.hasFocus, toEqual: true, timeout: 8))
        XCTAssertTrue(all.waitForExistence(timeout: 8))
        focusGuideFilters(all: all, favorites: favorites, in: app, with: remote)
        if !hasFocus(favorites) { remote.press(.right) }
        XCTAssertTrue(hasFocus(favorites), app.debugDescription)
        remote.press(.select)
        XCTAssertTrue(favorites.wait(for: \.isSelected, toEqual: true, timeout: 8))
        XCTAssertTrue(beta.waitForExistence(timeout: 8), app.debugDescription)
        let confirmed = XCTAttachment(screenshot: app.screenshot())
        confirmed.name = "Authorized Favorites on Apple TV while Alpha remains playing"
        confirmed.lifetime = .keepAlways
        add(confirmed)
        focusGuideChannel(beta, in: app, with: remote)
        XCTAssertTrue(favorites.isSelected)
        remote.press(.select)
        XCTAssertTrue(preview.waitForNonExistence(timeout: 8), app.debugDescription)

        let betaTuner = alphaTuner + ["stop:alpha", "close:alpha", "prepare:beta", "start:beta"]
        var tuned = try await state(url)
        for _ in 0..<60 where tuned.lifecycle != betaTuner || (tuned.media["beta"] ?? 0) == 0 {
            try await Task.sleep(for: .milliseconds(100))
            tuned = try await state(url)
        }
        XCTAssertEqual(tuned.lifecycle, betaTuner)
        XCTAssertGreaterThan(tuned.media["beta"] ?? 0, 0)
        remote.press(.menu)
        var closed = try await state(url)
        for _ in 0..<50 where closed.lifecycle.last != "close:beta" {
            try await Task.sleep(for: .milliseconds(100))
            closed = try await state(url)
        }
        XCTAssertEqual(closed.lifecycle, betaTuner + ["stop:beta", "close:beta"])
        XCTAssertEqual(closed.favoriteChanges, [])
        XCTAssertEqual(closed.invalidRequests, 0)
        XCTAssertEqual(closed.recordingWrites, 0)
    }

    // test/viewmodels/live_tv_guide_view_model_test.dart applies a Favorite change to the selected channel.
    func testSiriRemoteStockJellyfinStandaloneGuideFavoritesOnlyTheSelectedAiringChannel() async throws {
        struct Fixture: Decodable {
            let selected: String
            let neighbor: String
            let title: String
            let channel: String
            let viewer: String
        }

        struct Receipt: Decodable {
            struct Event: Decodable {
                let method: String
                let path: String
                let status: Int
                let authorized: Bool
                let viewer: String?
                let favorite: Bool?
            }

            struct Window: Decodable, Equatable {
                let start: String
                let end: String
            }

            let reads: [Event]
            let writes: [Event]
            let guide: [Window]
            let playback: [Event]
        }

        let env = ProcessInfo.processInfo.environment
        guard let url = env["MOONFIN_GUIDE_STOCK_FAVORITE_URL"].flatMap(URL.init(string:)), url.host == "127.0.0.1",
              let key = env["MOONFIN_GUIDE_STOCK_FAVORITE_KEY"], let raw = env["MOONFIN_GUIDE_STOCK_FAVORITE_AIRING"] else {
            throw XCTSkip("Run with the disposable stock Jellyfin Apple TV Guide Favorites fixture.")
        }
        let stock = try JSONDecoder().decode(Fixture.self, from: Data(raw.utf8))
        let channelPath = "/LiveTv/Channels/" + stock.selected
        let favoritePath = "/UserFavoriteItems/" + stock.selected

        func receipt(_ phase: String = "state", method: String = "GET") async throws -> Receipt {
            var request = URLRequest(url: url.appending(path: "fixture/" + phase))
            request.httpMethod = method
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }

        continueAfterFailure = false
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launch()
        defer { app.terminate() }
        openStandaloneProgramGuide(in: app, with: remote)

        let schedule = app.scrollViews["liveGuide.standalone.schedule"]
        let guideBar = app.navigationBars["Program Guide"]
        let selected = schedule.buttons["liveGuide.channel." + stock.selected].firstMatch
        let neighbor = schedule.buttons["liveGuide.channel." + stock.neighbor].firstMatch
        let card = schedule.buttons[stock.title + ", " + stock.channel].firstMatch
        let detail = app.navigationBars[stock.title].firstMatch
        let button = app.buttons["liveGuide.standalone.favoriteChannel"].firstMatch
        let favoriteFilter = app.buttons["liveGuide.tvFilter.favorites"]
        let allFilter = app.buttons["liveGuide.tvFilter.all"]
        let watch = app.cells["Watch Live"].firstMatch

        func expectFocus(_ element: XCUIElement) {
            let expectation = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in self.hasFocus(element) }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: 8), .completed, app.debugDescription)
        }

        func actionRow(_ label: String) -> XCUIElement {
            app.cells.matching(NSPredicate(format: "label BEGINSWITH %@", label)).firstMatch
        }

        func actionHasFocus(_ label: String) -> Bool {
            hasFocus(button) || hasFocus(actionRow(label))
        }

        func focusAction(_ label: String) {
            XCTAssertTrue(actionRow(label).waitForExistence(timeout: 8), app.debugDescription)
            for _ in 0..<6 where !actionHasFocus(label) { remote.press(.down) }
            for _ in 0..<6 where !actionHasFocus(label) { remote.press(.up) }
            XCTAssertTrue(actionHasFocus(label), app.debugDescription)
        }

        func expectUpdatedAction(_ label: String) {
            XCTAssertTrue(actionRow(label).waitForExistence(timeout: 8), app.debugDescription)
            let predicate = NSPredicate { _, _ in actionHasFocus(label) }
            XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: nil)],
                                          timeout: 8), .completed, app.debugDescription)
        }

        func focusCard() {
            XCTAssertTrue(selected.waitForExistence(timeout: 8), app.debugDescription)
            focusGuideChannel(selected, in: app, with: remote)
            for _ in 0..<7 where !hasFocus(card) { remote.press(.right) }
            expectFocus(card)
        }

        func open(expect label: String) {
            expectFocus(card)
            remote.press(.select)
            XCTAssertTrue(detail.waitForExistence(timeout: 8) && watch.exists, app.debugDescription)
            XCTAssertTrue(actionRow(label).waitForExistence(timeout: 8), app.debugDescription)
        }

        func back(to focused: XCUIElement) {
            remote.press(.menu)
            XCTAssertTrue(detail.waitForNonExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(guideBar.exists && schedule.exists, app.debugDescription)
            expectFocus(focused)
        }

        func verifyMutation(_ state: Receipt, since before: Receipt, method: String, value: Bool) throws {
            let writes = state.writes.dropFirst(before.writes.count)
            XCTAssertEqual(writes.count, 1)
            let write = try XCTUnwrap(writes.first)
            XCTAssertEqual(write.method, method)
            XCTAssertEqual(write.path, favoritePath)
            XCTAssertTrue(write.authorized && (200..<300).contains(write.status))
            let reads = state.reads.dropFirst(before.reads.count).filter {
                $0.path == channelPath && $0.viewer == stock.viewer && $0.authorized && $0.status == 200
            }
            XCTAssertTrue(reads.contains { $0.favorite == !value })
            XCTAssertEqual(reads.last?.favorite, value)
            XCTAssertTrue(state.playback.isEmpty)
        }

        focusCard()
        XCTAssertTrue(neighbor.exists, app.debugDescription)
        let initial = try await receipt()
        let window = try XCTUnwrap(initial.guide.first)
        open(expect: "Favorite Channel")
        back(to: card)
        let dismissed = try await receipt()
        XCTAssertTrue(dismissed.writes.isEmpty && dismissed.playback.isEmpty)

        open(expect: "Favorite Channel")
        focusAction("Favorite Channel")
        _ = try await receipt("deny-channel", method: "POST")
        remote.press(.select)
        let refusal = app.alerts["Favorite Channel"]
        XCTAssertTrue(refusal.waitForExistence(timeout: 8), app.debugDescription)
        expectFocus(refusal.buttons["OK"].firstMatch)
        remote.press(.select)
        XCTAssertTrue(refusal.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(actionRow("Favorite Channel").waitForExistence(timeout: 8), app.debugDescription)
        let denied = try await receipt()
        XCTAssertTrue(denied.writes.isEmpty && denied.playback.isEmpty)
        XCTAssertTrue(denied.reads.dropFirst(dismissed.reads.count).contains {
            $0.path == channelPath && $0.viewer == stock.viewer && $0.status == 403 && $0.authorized
        })

        _ = try await receipt("allow-channel", method: "POST")
        focusAction("Favorite Channel")
        remote.press(.select)
        expectUpdatedAction("Unfavorite Channel")
        let added = try await receipt()
        try verifyMutation(added, since: denied, method: "POST", value: true)
        back(to: card)
        selectStandaloneGuideFavorites(from: selected, in: app, with: remote)
        XCTAssertTrue(selected.exists && neighbor.exists, app.debugDescription)

        focusCard()
        open(expect: "Unfavorite Channel")
        focusAction("Unfavorite Channel")
        remote.press(.select)
        expectUpdatedAction("Favorite Channel")
        back(to: favoriteFilter)
        XCTAssertTrue(favoriteFilter.isSelected && neighbor.exists && !selected.exists, app.debugDescription)
        let removed = try await receipt()
        try verifyMutation(removed, since: added, method: "DELETE", value: false)

        remote.press(.left)
        expectFocus(allFilter)
        remote.press(.select)
        XCTAssertTrue(allFilter.wait(for: \.isSelected, toEqual: true, timeout: 8), app.debugDescription)
        focusCard()
        open(expect: "Favorite Channel")
        back(to: card)

        let final = try await receipt()
        XCTAssertEqual(final.writes.count, 2)
        XCTAssertTrue(final.playback.isEmpty)
        XCTAssertTrue(final.guide.allSatisfy { $0 == window })
    }

    func testSiriRemoteStandaloneFavoritesLoadsOnlyTheConfirmedOffPageChannel() async throws {
        let url = try seededGuideFixture()
        continueAfterFailure = false
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launch()
        openStandaloneProgramGuide(in: app, with: remote)

        let schedule = app.scrollViews["liveGuide.standalone.schedule"]
        let all = app.buttons["liveGuide.tvFilter.all"]
        let favorites = app.buttons["liveGuide.tvFilter.favorites"]
        let ordinary = schedule.buttons["liveGuide.channel.guide-001"]
        let firstFavorite = schedule.buttons["liveGuide.channel.guide-007"]
        let offPageFavorite = schedule.buttons["liveGuide.channel.guide-103"]
        XCTAssertTrue(ordinary.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertTrue(all.waitForExistence(timeout: 8), app.debugDescription)
        let initial = try await state(url)
        let initialWindows = try XCTUnwrap(initial.guideWindows)
        let firstPage = (1...50).map { String(format: "guide-%03d", $0) }
        XCTAssertEqual(initialWindows.map(\.channels), [firstPage])
        XCTAssertFalse(offPageFavorite.exists)

        focusGuideFilters(all: all, favorites: favorites, in: app, with: remote)
        if !hasFocus(favorites) { remote.press(.right) }
        XCTAssertTrue(hasFocus(favorites), app.debugDescription)
        remote.press(.select)
        XCTAssertTrue(favorites.wait(for: \.isSelected, toEqual: true, timeout: 8))
        XCTAssertTrue(firstFavorite.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(offPageFavorite.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(ordinary.exists)
        XCTAssertTrue(schedule.buttons["Programme 103, Guide Channel 103"].exists)
        let window = try XCTUnwrap(initialWindows.first)
        let filtered = try await state(url)
        XCTAssertEqual(filtered.guideWindows?.map(\.channels), [firstPage, ["guide-103"]])
        XCTAssertEqual(filtered.guideWindows?.map(\.start), [window.start, window.start])
        XCTAssertEqual(filtered.guideWindows?.map(\.end), [window.end, window.end])
        let capture = XCTAttachment(screenshot: app.screenshot())
        capture.name = "Apple TV authorized cached and off-page Favorites"
        capture.lifetime = .keepAlways
        add(capture)

        remote.press(.left)
        XCTAssertTrue(hasFocus(all), app.debugDescription)
        remote.press(.select)
        XCTAssertTrue(ordinary.waitForExistence(timeout: 8))
        XCTAssertFalse(offPageFavorite.exists)
        remote.press(.right)
        XCTAssertTrue(hasFocus(favorites), app.debugDescription)
        remote.press(.select)
        XCTAssertTrue(offPageFavorite.waitForExistence(timeout: 8))
        let restored = try await state(url)
        XCTAssertEqual(restored.guideWindows, filtered.guideWindows)
        XCTAssertTrue(restored.lifecycle.isEmpty)
        XCTAssertTrue(restored.media.values.allSatisfy { $0 == 0 })
        XCTAssertTrue(restored.favoriteChanges.isEmpty)
        XCTAssertEqual(restored.recordingWrites, 0)
        XCTAssertEqual(restored.invalidRequests, 0)

        remote.press(.left)
        XCTAssertTrue(hasFocus(all), app.debugDescription)
        remote.press(.select)
        XCTAssertTrue(all.wait(for: \.isSelected, toEqual: true, timeout: 8))
        XCTAssertTrue(ordinary.waitForExistence(timeout: 8))
        let nextChannel = schedule.buttons["liveGuide.channel.guide-051"]
        XCTAssertFalse(nextChannel.exists)
        let beforeScroll = try await state(url)
        XCTAssertEqual(beforeScroll.guideWindows, filtered.guideWindows)
        remote.press(.down)
        XCTAssertTrue(hasFocus(ordinary), app.debugDescription)
        for _ in 0..<60 where !hasFocus(nextChannel) { remote.press(.down) }
        XCTAssertTrue(hasFocus(nextChannel), app.debugDescription)
        let continued = try await state(url)
        let secondPage = (51...100).map { String(format: "guide-%03d", $0) }
        XCTAssertEqual(continued.guideWindows?.map(\.channels), [firstPage, ["guide-103"], secondPage])
        XCTAssertEqual(continued.guideWindows?.map(\.start), Array(repeating: window.start, count: 3))
        XCTAssertEqual(continued.guideWindows?.map(\.end), Array(repeating: window.end, count: 3))
        XCTAssertTrue(continued.lifecycle.isEmpty)
        XCTAssertTrue(continued.media.values.allSatisfy { $0 == 0 })
        XCTAssertTrue(continued.favoriteChanges.isEmpty)
        XCTAssertEqual(continued.recordingWrites, 0)
        XCTAssertEqual(continued.invalidRequests, 0)
        let continuedCapture = XCTAttachment(screenshot: app.screenshot())
        continuedCapture.name = "Siri Remote focus reached channel 051 after the next All page"
        continuedCapture.lifetime = .keepAlways
        add(continuedCapture)
    }

    private enum StandaloneTVCategory: String {
        case movies, series

        var title: String { rawValue.capitalized }
        var flag: String { self == .movies ? "IsMovie" : "IsSeries" }
        var firstMatches: ClosedRange<Int> { self == .movies ? 75...98 : 55...84 }
        var nextMatches: ClosedRange<Int> { self == .movies ? 275...298 : 255...284 }
        var falseMatch: String { self == .movies ? "movie-channel-099" : "movie-channel-054" }
        var programmePrefix: String { self == .movies ? "Feature" : "Series" }
        var filteredAlphaProgram: String { self == .movies ? "alpha-upcoming" : "alpha-program" }
    }

    func testSiriRemoteStandaloneMoviesLoadsAuthorizedPagesAndKeepsVerifiedGaps() async throws {
        try await verifyStandaloneCategoryPaging(.movies)
    }

    func testSiriRemoteStandaloneSeriesLoadsAuthorizedPagesAndKeepsVerifiedGaps() async throws {
        try await verifyStandaloneCategoryPaging(.series)
    }

    func testSiriRemoteStandaloneEmbyMoviesLoadsAuthorizedPagesAndKeepsVerifiedGaps() async throws {
        try requireEmbyTVGuideFixture()
        try await verifyStandaloneCategoryPaging(.movies, emby: true)
    }

    func testSiriRemoteStandaloneEmbySeriesLoadsAuthorizedPagesAndKeepsVerifiedGaps() async throws {
        try requireEmbyTVGuideFixture()
        try await verifyStandaloneCategoryPaging(.series, emby: true)
    }

    private func verifyStandaloneCategoryPaging(_ category: StandaloneTVCategory, emby: Bool = false) async throws {
        let url = try seededGuideFixture()
        continueAfterFailure = false
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launch()
        openStandaloneProgramGuide(in: app, with: remote)

        let grid = app.scrollViews["liveGuide.standalone.schedule"]
        let all = app.buttons["liveGuide.tvFilter.all"]
        let favorites = app.buttons["liveGuide.tvFilter.favorites"]
        let categoryButton = app.buttons["liveGuide.tvFilter." + category.rawValue]
        let filterRail = [all, favorites, app.buttons["liveGuide.tvFilter.movies"],
                          app.buttons["liveGuide.tvFilter.series"], app.buttons["liveGuide.tvFilter.genres"]]
        let ordinary = grid.buttons["liveGuide.channel.movie-channel-001"]
        let firstNumber = String(format: "%03d", category.firstMatches.lowerBound)
        let firstID = "movie-channel-" + firstNumber
        let nextID = String(format: "movie-channel-%03d", category.nextMatches.lowerBound)
        let firstMatch = grid.buttons["liveGuide.channel." + firstID]
        let nextMatch = grid.buttons["liveGuide.channel." + nextID]
        func ids(_ range: ClosedRange<Int>) -> [String] {
            range.map { String(format: "movie-channel-%03d", $0) }
        }

        XCTAssertTrue(ordinary.waitForExistence(timeout: 12), app.debugDescription)
        let initial = try await readMovieGuideReceipt(url)
        XCTAssertEqual(initial.guideReads.map(\.channels), [ids(1...50)])
        let window = try XCTUnwrap(initial.guideReads.first)
        XCTAssertEqual(window.method, "GET")
        XCTAssertNil(window.filter)
        XCTAssertTrue(initial.tuneAttempts.isEmpty)
        XCTAssertTrue(categoryButton.waitForExistence(timeout: 8),
                      "The authorized Apple TV standalone guide must expose \(category.title) to the Siri Remote.")

        focusGuideFilters(all: all, favorites: favorites, in: app, with: remote)
        for _ in 0..<4 where !hasFocus(categoryButton) { remote.press(.right) }
        XCTAssertTrue(hasFocus(categoryButton), app.debugDescription)
        XCTAssertTrue(all.isSelected, "Focus should leave All selected until Select.")
        let beforeSelection = try await readMovieGuideReceipt(url)
        XCTAssertEqual(beforeSelection.guideReads, initial.guideReads)
        XCTAssertTrue(beforeSelection.tuneAttempts.isEmpty)

        remote.press(.select)
        XCTAssertTrue(categoryButton.wait(for: \.isSelected, toEqual: true, timeout: 8))
        XCTAssertTrue(firstMatch.waitForExistence(timeout: 12), app.debugDescription)
        let feature = grid.buttons["\(category.programmePrefix) \(firstNumber), Guide Channel \(firstNumber)"]
        XCTAssertTrue(feature.exists)
        XCTAssertFalse(ordinary.exists)
        XCTAssertFalse(grid.buttons["liveGuide.channel." + category.falseMatch].exists)
        XCTAssertFalse(grid.buttons["liveGuide.channel.movie-channel-401"].exists)
        let firstCategoryPage = try await readMovieGuideReceipt(url)
        let firstCandidateRanges = emby ? [1...100, 101...200] : [1...200]
        let secondCandidateRanges = emby ? [201...300, 301...400] : [201...400]
        let candidateMethod = emby ? "GET" : "POST"
        XCTAssertEqual(firstCategoryPage.guideReads.map(\.channels),
                       ([1...50] + firstCandidateRanges + [category.firstMatches]).map(ids))
        XCTAssertEqual(firstCategoryPage.guideReads.map(\.method),
                       ["GET"] + Array(repeating: candidateMethod, count: firstCandidateRanges.count) + ["GET"])
        XCTAssertEqual(firstCategoryPage.guideReads.map(\.filter),
                       [nil] + Array(repeating: category.flag, count: firstCandidateRanges.count) + [nil])
        if emby {
            let foreignFragment = category == .movies ? "150" : "199"
            XCTAssertFalse(grid.buttons["liveGuide.channel.movie-channel-" + foreignFragment].exists)
        }
        XCTAssertTrue(firstCategoryPage.guideReads.allSatisfy { $0.start == window.start && $0.end == window.end })
        XCTAssertTrue(firstCategoryPage.tuneAttempts.isEmpty)
        XCTAssertEqual(firstCategoryPage.invalidRequests, 0)

        let filtered = grid.buttons["liveGuide.filtered.\(firstID).\(firstID)-broadcast"]
        XCTAssertTrue(filtered.exists)
        XCTAssertNotEqual(filtered.value as? String, "No Program")
        let filteredFrame = filtered.frame
        let featureFrame = feature.frame
        let genuineGap = grid.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@",
                                                          "liveGuide.gap.\(firstID)."))
            .allElementsBoundByIndex.first { gap in
                let frame = gap.frame
                return featureFrame.minY <= frame.midY && frame.midY <= featureFrame.maxY
                    && filteredFrame.maxX < frame.midX && frame.midX < featureFrame.minX
            }
        XCTAssertEqual(genuineGap?.value as? String, "No Program")
        let screenshot = app.screenshot()
        let capture = XCTAttachment(screenshot: screenshot)
        capture.name = "Typed \(category.title) with a blank filtered airing and genuine No Program gap"
        capture.lifetime = .keepAlways
        add(capture)
        if category == .series || emby {
            let movies = app.buttons["liveGuide.tvFilter.movies"]
            var captions = [(all, "All"), (favorites, "Favorites"), (movies, "Movies")]
            if category == .series { captions.append((categoryButton, "Series")) }
            for (button, text) in captions {
                let caption = button.staticTexts.firstMatch
                XCTAssertEqual(button.label, text)
                XCTAssertTrue(app.frame.contains(button.frame), "The \(text) option must fit in the guide rail.")
                // Vision can read the two vertical lowercase l glyphs in All as capital I.
                try assertRenderedGuideCaption(text, in: caption.exists ? caption.frame : button.frame,
                                               screenshot: screenshot, appFrame: app.frame,
                                               alternateRecognition: text == "All" ? "AII" : nil)
            }
        }

        for _ in 0..<4 where !hasFocus(all) { remote.press(.left) }
        XCTAssertTrue(hasFocus(all), app.debugDescription)
        XCTAssertTrue(categoryButton.isSelected)
        for _ in 0..<3 where !hasFocus(firstMatch) { remote.press(.down) }
        XCTAssertTrue(hasFocus(firstMatch), app.debugDescription)
        for _ in 0..<42 where !hasFocus(nextMatch) { remote.press(.down) }
        XCTAssertTrue(hasFocus(nextMatch), app.debugDescription)
        let afterScroll = try await readMovieGuideReceipt(url)
        let firstPageCount = firstCategoryPage.guideReads.count
        XCTAssertEqual(Array(afterScroll.guideReads.prefix(firstPageCount)), firstCategoryPage.guideReads)
        let continuation = afterScroll.guideReads.dropFirst(firstPageCount)
        XCTAssertEqual(continuation.map(\.channels), (secondCandidateRanges + [category.nextMatches]).map(ids))
        XCTAssertEqual(continuation.map(\.method),
                       Array(repeating: candidateMethod, count: secondCandidateRanges.count) + ["GET"])
        XCTAssertEqual(continuation.map(\.filter), Array(repeating: category.flag, count: secondCandidateRanges.count) + [nil])
        XCTAssertTrue(afterScroll.guideReads.allSatisfy { $0.start == window.start && $0.end == window.end })
        XCTAssertTrue(afterScroll.tuneAttempts.isEmpty)
        XCTAssertEqual(afterScroll.invalidRequests, 0)

        for _ in 0..<42 where !filterRail.contains(where: hasFocus) { remote.press(.up) }
        for _ in 0..<5 where !hasFocus(all) { remote.press(.left) }
        XCTAssertTrue(hasFocus(all), app.debugDescription)
        remote.press(.select)
        XCTAssertTrue(all.wait(for: \.isSelected, toEqual: true, timeout: 8))
        XCTAssertTrue(ordinary.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(firstMatch.exists)
        let returning = try await readMovieGuideReceipt(url)
        XCTAssertEqual(returning.guideReads, afterScroll.guideReads)
        XCTAssertTrue(returning.tuneAttempts.isEmpty)
        XCTAssertEqual(returning.invalidRequests, 0)

        for _ in 0..<4 where !hasFocus(categoryButton) { remote.press(.right) }
        XCTAssertTrue(hasFocus(categoryButton), app.debugDescription)
        remote.press(.select)
        XCTAssertTrue(firstMatch.waitForExistence(timeout: 8), app.debugDescription)
        for _ in 0..<4 where !hasFocus(all) { remote.press(.left) }
        XCTAssertTrue(hasFocus(all), app.debugDescription)
        for _ in 0..<3 where !hasFocus(firstMatch) { remote.press(.down) }
        XCTAssertTrue(hasFocus(firstMatch), app.debugDescription)
        for _ in 0..<4 where !hasFocus(filtered) { remote.press(.right) }
        XCTAssertTrue(hasFocus(filtered), app.debugDescription)
        let beforeTune = try await readMovieGuideReceipt(url)
        XCTAssertTrue(beforeTune.tuneAttempts.isEmpty)
        remote.press(.select)
        var afterTune = try await readMovieGuideReceipt(url)
        for _ in 0..<50 where afterTune.tuneAttempts.isEmpty {
            try await Task.sleep(for: .milliseconds(100))
            afterTune = try await readMovieGuideReceipt(url)
        }
        XCTAssertEqual(Set(afterTune.tuneAttempts), ["/Items/\(firstID)/PlaybackInfo"],
                       "Only explicit selection of the filtered cell may attempt playback of its authorized channel.")
    }

    func testSiriRemoteStandaloneMoviesDoesNotBroadenAnAuthorizationFailure() async throws {
        try await verifyStandaloneCategoryDenial(.movies)
    }

    func testSiriRemoteStandaloneSeriesDoesNotBroadenAnAuthorizationFailure() async throws {
        try await verifyStandaloneCategoryDenial(.series)
    }

    private func verifyStandaloneCategoryDenial(_ category: StandaloneTVCategory) async throws {
        let statusKey = category == .movies ? "MOONFIN_LIVE_GUIDE_MOVIES_FILTER_STATUS" : "MOONFIN_LIVE_GUIDE_SERIES_FILTER_STATUS"
        guard ProcessInfo.processInfo.environment[statusKey] == "403" else {
            throw XCTSkip("Run with the seeded Apple TV \(category.title) guide fixture returning HTTP 403.")
        }
        let url = try seededGuideFixture()
        continueAfterFailure = false
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launch()
        openStandaloneProgramGuide(in: app, with: remote)

        let ordinary = app.buttons["liveGuide.channel.movie-channel-001"]
        let all = app.buttons["liveGuide.tvFilter.all"]
        let favorites = app.buttons["liveGuide.tvFilter.favorites"]
        let categoryButton = app.buttons["liveGuide.tvFilter." + category.rawValue]
        XCTAssertTrue(ordinary.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertTrue(categoryButton.waitForExistence(timeout: 8), app.debugDescription)
        let initial = try await readMovieGuideReceipt(url)
        let window = try XCTUnwrap(initial.guideReads.first)
        focusGuideFilters(all: all, favorites: favorites, in: app, with: remote)
        for _ in 0..<4 where !hasFocus(categoryButton) { remote.press(.right) }
        XCTAssertTrue(hasFocus(categoryButton), app.debugDescription)
        remote.press(.select)
        XCTAssertTrue(app.staticTexts["Guide Unavailable"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(ordinary.exists)
        let denied = try await readMovieGuideReceipt(url)
        let deniedChannelIDs = (1...200).map { String(format: "movie-channel-%03d", $0) }
        let deniedRead = try XCTUnwrap(denied.guideReads.last)
        XCTAssertEqual(denied.guideReads.count, 2)
        XCTAssertEqual(deniedRead.channels, deniedChannelIDs)
        XCTAssertEqual(deniedRead.filter, category.flag)
        XCTAssertEqual(deniedRead.method, "POST")
        XCTAssertEqual(denied.guideReads.map(\.start), [window.start, window.start])
        XCTAssertEqual(denied.guideReads.map(\.end), [window.end, window.end])
        XCTAssertTrue(denied.tuneAttempts.isEmpty)
        XCTAssertEqual(denied.invalidRequests, 0)

        for _ in 0..<4 where !hasFocus(all) { remote.press(.left) }
        XCTAssertTrue(hasFocus(all), app.debugDescription)
        remote.press(.select)
        XCTAssertTrue(ordinary.waitForExistence(timeout: 8), app.debugDescription)
        let restored = try await readMovieGuideReceipt(url)
        XCTAssertEqual(restored.guideReads, denied.guideReads)
        XCTAssertTrue(restored.tuneAttempts.isEmpty)
    }

    func testSiriRemoteStandaloneMoviesOnlyTunesTheSelectedFilteredCell() async throws {
        try await verifyStandaloneCategoryPlayback(.movies)
    }

    func testSiriRemoteStandaloneSeriesOnlyTunesTheSelectedFilteredCell() async throws {
        try await verifyStandaloneCategoryPlayback(.series)
    }

    func testSiriRemoteStandaloneEmbyMoviesOnlyTunesTheSelectedFilteredCell() async throws {
        try requireEmbyTVGuideFixture()
        try await verifyStandaloneCategoryPlayback(.movies, emby: true)
    }

    func testSiriRemoteStandaloneEmbySeriesOnlyTunesTheSelectedFilteredCell() async throws {
        try requireEmbyTVGuideFixture()
        try await verifyStandaloneCategoryPlayback(.series, emby: true)
    }

    func testSiriRemoteStandaloneEmbyMoviesFallsBackOnlyForAnUnsupportedFilter() async throws {
        try await verifyStandaloneEmbyCategoryFallback(.movies)
    }

    func testSiriRemoteStandaloneEmbySeriesFallsBackOnlyForAnUnsupportedFilter() async throws {
        try await verifyStandaloneEmbyCategoryFallback(.series)
    }

    private func verifyStandaloneEmbyCategoryFallback(_ category: StandaloneTVCategory) async throws {
        try requireEmbyTVGuideFixture()
        let statusKey = category == .movies ? "MOONFIN_LIVE_GUIDE_MOVIES_FILTER_STATUS" : "MOONFIN_LIVE_GUIDE_SERIES_FILTER_STATUS"
        guard let status = ProcessInfo.processInfo.environment[statusKey], ["400", "403"].contains(status) else {
            throw XCTSkip("Run the Emby fixture with HTTP 400 or 403 on the final typed guide fragment.")
        }
        let url = try seededGuideFixture()
        continueAfterFailure = false
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launch()
        openStandaloneProgramGuide(in: app, with: remote)

        let grid = app.scrollViews["liveGuide.standalone.schedule"]
        let ordinary = grid.buttons["liveGuide.channel.movie-channel-001"]
        let number = String(format: "%03d", category.firstMatches.lowerBound)
        let firstMatch = grid.buttons["liveGuide.channel.movie-channel-" + number]
        let all = app.buttons["liveGuide.tvFilter.all"]
        let favorites = app.buttons["liveGuide.tvFilter.favorites"]
        let categoryButton = app.buttons["liveGuide.tvFilter." + category.rawValue]
        XCTAssertTrue(ordinary.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertTrue(categoryButton.waitForExistence(timeout: 8))
        func ids(_ range: ClosedRange<Int>) -> [String] {
            range.map { String(format: "movie-channel-%03d", $0) }
        }
        let initial = try await readMovieGuideReceipt(url)
        XCTAssertEqual(initial.guideReads.map(\.channels), [ids(1...50)])
        let window = try XCTUnwrap(initial.guideReads.first)
        focusGuideFilters(all: all, favorites: favorites, in: app, with: remote)
        for _ in 0..<4 where !hasFocus(categoryButton) { remote.press(.right) }
        XCTAssertTrue(hasFocus(categoryButton), app.debugDescription)
        XCTAssertTrue(all.isSelected)
        let beforeSelection = try await readMovieGuideReceipt(url)
        XCTAssertEqual(initial.guideReads, beforeSelection.guideReads)
        remote.press(.select)
        if status == "400" {
            XCTAssertTrue(firstMatch.waitForExistence(timeout: 12), app.debugDescription)
            let foreignFragment = category == .movies ? "150" : "199"
            XCTAssertFalse(grid.buttons["liveGuide.channel.movie-channel-" + foreignFragment].exists)
            XCTAssertFalse(grid.buttons["liveGuide.channel." + category.falseMatch].exists)
        } else {
            XCTAssertTrue(app.staticTexts["Guide Unavailable"].waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertFalse(grid.exists)
        }
        let receipt = try await readMovieGuideReceipt(url)
        let fallback = status == "400" ? [1...100, 101...200, 201...300, 301...400, 401...425] : []
        let expected = [1...50, 1...100, 101...200] + fallback
        XCTAssertEqual(receipt.guideReads.map(\.channels), expected.map(ids))
        XCTAssertEqual(receipt.guideReads.map(\.method), Array(repeating: "GET", count: expected.count))
        XCTAssertEqual(receipt.guideReads.map(\.filter), [nil, category.flag, category.flag] + Array(repeating: nil, count: fallback.count))
        XCTAssertTrue(receipt.guideReads.allSatisfy { $0.start == window.start && $0.end == window.end })
        XCTAssertTrue(receipt.tuneAttempts.isEmpty)
        XCTAssertEqual(receipt.invalidRequests, 0)

        for _ in 0..<4 where !hasFocus(all) { remote.press(.left) }
        XCTAssertTrue(hasFocus(all), app.debugDescription)
        remote.press(.select)
        XCTAssertTrue(ordinary.waitForExistence(timeout: 8), app.debugDescription)
        let returned = try await readMovieGuideReceipt(url)
        XCTAssertEqual(returned.guideReads, receipt.guideReads)
        XCTAssertTrue(returned.tuneAttempts.isEmpty)
    }

    private func requireEmbyTVGuideFixture() throws {
        guard ProcessInfo.processInfo.environment["MOONFIN_LIVE_PLAYER_GUIDE_TV_PROVIDER"] == "emby" else {
            throw XCTSkip("Run with the seeded Apple TV Emby guide fixture.")
        }
    }

    private func verifyStandaloneCategoryPlayback(_ category: StandaloneTVCategory, emby: Bool = false) async throws {
        let fixtureFlag = category == .movies ? "MOONFIN_LIVE_GUIDE_MOVIES_HLS" : "MOONFIN_LIVE_GUIDE_SERIES_HLS"
        guard ProcessInfo.processInfo.environment[fixtureFlag] == "1" else {
            throw XCTSkip("Run with the seeded Apple TV \(category.title) rolling HLS fixture.")
        }
        let url = try seededGuideFixture()
        continueAfterFailure = false
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launch()
        openStandaloneProgramGuide(in: app, with: remote)

        let all = app.buttons["liveGuide.tvFilter.all"]
        let favorites = app.buttons["liveGuide.tvFilter.favorites"]
        let categoryButton = app.buttons["liveGuide.tvFilter." + category.rawValue]
        let alpha = app.buttons["liveGuide.channel.alpha"]
        let beta = app.buttons["liveGuide.channel.beta"]
        let filtered = app.buttons["liveGuide.filtered.alpha." + category.filteredAlphaProgram]
        XCTAssertTrue(alpha.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(beta.exists)
        XCTAssertTrue(categoryButton.waitForExistence(timeout: 8))
        focusGuideFilters(all: all, favorites: favorites, in: app, with: remote)
        for _ in 0..<4 where !hasFocus(categoryButton) { remote.press(.right) }
        XCTAssertTrue(hasFocus(categoryButton), app.debugDescription)
        remote.press(.select)
        XCTAssertTrue(filtered.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(beta.exists, category == .series)
        for _ in 0..<4 where !hasFocus(all) { remote.press(.left) }
        XCTAssertTrue(hasFocus(all), app.debugDescription)
        remote.press(.down)
        XCTAssertTrue(hasFocus(alpha), app.debugDescription)
        for _ in 0..<6 where !hasFocus(filtered) { remote.press(.right) }
        XCTAssertTrue(hasFocus(filtered), app.debugDescription)
        let browsing = try await state(url)
        XCTAssertEqual(browsing.guideWindows?.map(\.channels), [["alpha", "beta"]])
        XCTAssertTrue(browsing.lifecycle.isEmpty)
        XCTAssertTrue(browsing.media.values.allSatisfy { $0 == 0 })

        remote.press(.select)
        XCTAssertTrue(element("playback-close", in: app).waitForExistence(timeout: 12), app.debugDescription)
        let alphaTuner = ["prepare:alpha", "start:alpha"]
        var playing = try await state(url)
        for _ in 0..<60 where playing.lifecycle != alphaTuner || (playing.media["alpha"] ?? 0) == 0 {
            try await Task.sleep(for: .milliseconds(100))
            playing = try await state(url)
        }
        XCTAssertEqual(playing.lifecycle, alphaTuner)
        XCTAssertGreaterThan(playing.media["alpha"] ?? 0, 0)
        XCTAssertEqual(playing.media["beta"], 0)
        if emby {
            let capture = XCTAttachment(screenshot: app.screenshot())
            capture.name = "Emby Alpha plays after explicit selection in the filtered \(category.title) guide"
            capture.lifetime = .keepAlways
            add(capture)
        }
        remote.press(.menu)
        var closed = try await state(url)
        for _ in 0..<50 where closed.lifecycle.last != "close:alpha" {
            try await Task.sleep(for: .milliseconds(100))
            closed = try await state(url)
        }
        XCTAssertEqual(closed.lifecycle, alphaTuner + ["stop:alpha", "close:alpha"])
        XCTAssertTrue(closed.favoriteChanges.isEmpty)
        XCTAssertEqual(closed.recordingWrites, 0)
        XCTAssertEqual(closed.invalidRequests, 0)
    }

    func testSiriRemoteStandaloneGenresUseExactJellyfinFlagsAndPreserveTheGuide() async throws {
        try await verifyStandaloneGenresPaging(emby: false)
    }

    func testSiriRemoteStandaloneEmbyGenresUseExactFlagsAndPreserveTheGuide() async throws {
        try requireEmbyTVGuideFixture()
        try await verifyStandaloneGenresPaging(emby: true)
    }

    private func verifyStandaloneGenresPaging(emby: Bool) async throws {
        let url = try seededGuideFixture()
        continueAfterFailure = false
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launch()
        openStandaloneProgramGuide(in: app, with: remote)

        let grid = app.scrollViews["liveGuide.standalone.schedule"]
        let ordinary = grid.buttons["liveGuide.channel.movie-channel-001"]
        let all = app.buttons["liveGuide.tvFilter.all"]
        let genres = app.buttons["liveGuide.tvFilter.genres"]
        let cases = [
            (name: "Sports", flag: "IsSports", matches: 89...118),
            (name: "News", flag: "IsNews", matches: 124...153),
            (name: "Kids", flag: "IsKids", matches: 165...194),
        ]
        func ids(_ range: ClosedRange<Int>) -> [String] {
            range.map { String(format: "movie-channel-%03d", $0) }
        }
        XCTAssertTrue(ordinary.waitForExistence(timeout: 12), app.debugDescription)
        let initial = try await readMovieGuideReceipt(url)
        let window = try XCTUnwrap(initial.guideReads.first)
        XCTAssertEqual(initial.guideReads.map(\.channels), [ids(1...50)])
        XCTAssertTrue(initial.tuneAttempts.isEmpty)
        XCTAssertTrue(genres.waitForExistence(timeout: 8),
                      "The authorized Apple TV standalone guide must expose one focusable Genres menu.")
        XCTAssertEqual(genres.label, "Genres")
        let initialFrame = app.screenshot()
        let initialCaption = genres.staticTexts.firstMatch
        try assertRenderedGuideCaption("Genres", in: initialCaption.exists ? initialCaption.frame : genres.frame,
                                       screenshot: initialFrame, appFrame: app.frame)

        var expectedChannels = [ids(1...50)]
        var expectedMethods = ["GET"]
        var expectedFlags: [String?] = [nil]
        var previousRead = initial
        var previousRow: XCUIElement?
        for category in cases {
            focusGenresMenu(genres, in: app, with: remote)
            let choice = focusGenreChoice(category.name, in: app, with: remote)
            XCTAssertTrue(hasFocus(choice), app.debugDescription)
            if previousRow == nil { XCTAssertTrue(all.isSelected) }
            let browsing = try await readMovieGuideReceipt(url)
            XCTAssertEqual(browsing.guideReads, previousRead.guideReads)
            XCTAssertTrue(browsing.tuneAttempts.isEmpty)

            remote.press(.select)
            let number = String(format: "%03d", category.matches.lowerBound)
            let exactRow = grid.buttons["liveGuide.channel.movie-channel-" + number]
            XCTAssertTrue(exactRow.waitForExistence(timeout: 12), app.debugDescription)
            XCTAssertTrue(grid.buttons["\(category.name) \(number), Guide Channel \(number)"].exists)
            XCTAssertEqual(genres.value as? String, category.name)
            XCTAssertFalse(ordinary.exists)
            XCTAssertFalse(previousRow?.exists ?? false)
            XCTAssertFalse(grid.buttons["liveGuide.channel.movie-channel-054"].exists)
            XCTAssertFalse(grid.buttons["liveGuide.channel.movie-channel-401"].exists)
            let updated = try await readMovieGuideReceipt(url)
            if emby { XCTAssertFalse(grid.buttons["liveGuide.channel.movie-channel-199"].exists) }
            let candidates = emby ? [ids(1...100), ids(101...200)] : [ids(1...200)]
            expectedChannels += candidates + [ids(category.matches)]
            expectedMethods += Array(repeating: emby ? "GET" : "POST", count: candidates.count) + ["GET"]
            expectedFlags += Array(repeating: category.flag, count: candidates.count) + [nil]
            XCTAssertEqual(updated.guideReads.map(\.channels), expectedChannels)
            XCTAssertEqual(updated.guideReads.map(\.method), expectedMethods)
            XCTAssertEqual(updated.guideReads.map(\.filter), expectedFlags)
            XCTAssertTrue(updated.guideReads.allSatisfy { $0.start == window.start && $0.end == window.end })
            XCTAssertTrue(updated.tuneAttempts.isEmpty)
            XCTAssertEqual(updated.invalidRequests, 0)
            previousRead = updated
            previousRow = exactRow
        }

        let firstKidsChannel = grid.buttons["liveGuide.channel.movie-channel-165"]
        let rail = [(all, "All"), (app.buttons["liveGuide.tvFilter.favorites"], "Favorites"),
                    (app.buttons["liveGuide.tvFilter.movies"], "Movies"),
                    (app.buttons["liveGuide.tvFilter.series"], "Series"), (genres, "Kids")]
        for _ in 0..<5 where !hasFocus(all) { remote.press(.left) }
        XCTAssertTrue(hasFocus(all), app.debugDescription)
        for _ in 0..<3 where !hasFocus(firstKidsChannel) { remote.press(.down) }
        XCTAssertTrue(hasFocus(firstKidsChannel), app.debugDescription)
        let activeFrame = app.screenshot()
        for (button, caption) in rail {
            XCTAssertTrue(button.exists)
            XCTAssertEqual(button.frame.height, genres.frame.height, accuracy: 4,
                           "The \(caption) control must fit on a single line in the Genres rail.")
            let label = button.staticTexts.firstMatch
            try assertRenderedGuideCaption(caption, in: label.exists ? label.frame : button.frame,
                                           screenshot: activeFrame, appFrame: app.frame,
                                           alternateRecognition: caption == "All" ? "AII" : nil)
        }
        XCTAssertEqual(genres.value as? String, "Kids")
        let capture = XCTAttachment(screenshot: activeFrame)
        capture.name = "Kids stays selected and legible after Siri Remote focus enters the schedule"
        capture.lifetime = .keepAlways
        add(capture)

        for _ in 0..<3 where !rail.contains(where: { hasFocus($0.0) }) { remote.press(.up) }
        for _ in 0..<5 where !hasFocus(all) { remote.press(.left) }
        XCTAssertTrue(hasFocus(all), app.debugDescription)
        remote.press(.select)
        XCTAssertTrue(ordinary.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(firstKidsChannel.exists)
        let returned = try await readMovieGuideReceipt(url)
        XCTAssertEqual(returned.guideReads, previousRead.guideReads)
        XCTAssertTrue(returned.tuneAttempts.isEmpty)
        XCTAssertEqual(returned.invalidRequests, 0)
    }

    func testSiriRemoteStandaloneGenresKeepAuthorizationFailureScopedToSports() async throws {
        try await verifyStandaloneGenresDenial(emby: false)
    }

    func testSiriRemoteStandaloneEmbyGenresKeepsAuthorizationFailureScopedToSports() async throws {
        try requireEmbyTVGuideFixture()
        try await verifyStandaloneGenresDenial(emby: true)
    }

    private func verifyStandaloneGenresDenial(emby: Bool) async throws {
        guard ProcessInfo.processInfo.environment["MOONFIN_LIVE_GUIDE_TV_GENRES_DENIED"] == "1" else {
            throw XCTSkip("Run with the seeded Apple TV Genres fixture returning HTTP 403 for Sports.")
        }
        let url = try seededGuideFixture()
        continueAfterFailure = false
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launch()
        openStandaloneProgramGuide(in: app, with: remote)

        let genres = app.buttons["liveGuide.tvFilter.genres"]
        let ordinary = app.buttons["liveGuide.channel.movie-channel-001"]
        XCTAssertTrue(ordinary.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertTrue(genres.waitForExistence(timeout: 8))
        let initial = try await readMovieGuideReceipt(url)
        let window = try XCTUnwrap(initial.guideReads.first)
        focusGenresMenu(genres, in: app, with: remote)
        let sports = focusGenreChoice("Sports", in: app, with: remote)
        XCTAssertTrue(hasFocus(sports), app.debugDescription)
        remote.press(.select)
        XCTAssertTrue(app.staticTexts["Guide Unavailable"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(ordinary.exists)
        let denied = try await readMovieGuideReceipt(url)
        func ids(_ range: ClosedRange<Int>) -> [String] {
            range.map { String(format: "movie-channel-%03d", $0) }
        }
        let candidates = emby ? [ids(1...100), ids(101...200)] : [ids(1...200)]
        let typedMethods = Array(repeating: emby ? "GET" : "POST", count: candidates.count)
        XCTAssertEqual(denied.guideReads.map(\.filter), [nil] + Array(repeating: "IsSports", count: candidates.count))
        XCTAssertEqual(denied.guideReads.map(\.method), ["GET"] + typedMethods)
        XCTAssertEqual(denied.guideReads.map(\.channels), [ids(1...50)] + candidates)
        XCTAssertTrue(denied.tuneAttempts.isEmpty)
        XCTAssertEqual(denied.invalidRequests, 0)

        focusGenresMenu(genres, in: app, with: remote)
        let news = focusGenreChoice("News", in: app, with: remote)
        XCTAssertTrue(hasFocus(news), app.debugDescription)
        remote.press(.select)
        XCTAssertTrue(app.buttons["liveGuide.channel.movie-channel-124"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.buttons["News 124, Guide Channel 124"].exists)
        let restored = try await readMovieGuideReceipt(url)
        XCTAssertEqual(Array(restored.guideReads.prefix(denied.guideReads.count)), denied.guideReads)
        let recovered = restored.guideReads.dropFirst(denied.guideReads.count)
        XCTAssertEqual(recovered.map(\.filter), Array(repeating: "IsNews", count: candidates.count) + [nil])
        XCTAssertEqual(recovered.map(\.method), typedMethods + ["GET"])
        XCTAssertEqual(recovered.map(\.channels), candidates + [ids(124...153)])
        XCTAssertTrue(restored.guideReads.allSatisfy { $0.start == window.start && $0.end == window.end })
        XCTAssertTrue(restored.tuneAttempts.isEmpty)
        XCTAssertEqual(restored.invalidRequests, 0)
    }

    func testSiriRemoteStandaloneGenresOnlyTunesTheExplicitlySelectedNewsCell() async throws {
        try await verifyStandaloneNewsPlayback(emby: false)
    }

    func testSiriRemoteStandaloneEmbyGenresOnlyTunesTheExplicitlySelectedNewsCell() async throws {
        try requireEmbyTVGuideFixture()
        try await verifyStandaloneNewsPlayback(emby: true)
    }

    private func verifyStandaloneNewsPlayback(emby: Bool) async throws {
        guard ProcessInfo.processInfo.environment["MOONFIN_LIVE_GUIDE_TV_GENRES_HLS"] == "1" else {
            throw XCTSkip("Run with the seeded Apple TV Genres rolling HLS fixture.")
        }
        let url = try seededGuideFixture()
        continueAfterFailure = false
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launch()
        openStandaloneProgramGuide(in: app, with: remote)

        let all = app.buttons["liveGuide.tvFilter.all"]
        let genres = app.buttons["liveGuide.tvFilter.genres"]
        let alpha = app.buttons["liveGuide.channel.alpha"]
        let beta = app.buttons["liveGuide.channel.beta"]
        let filtered = app.buttons["liveGuide.filtered.alpha.alpha-program"]
        XCTAssertTrue(beta.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(alpha.exists)
        XCTAssertTrue(genres.waitForExistence(timeout: 8))
        focusGenresMenu(genres, in: app, with: remote)
        let news = focusGenreChoice("News", in: app, with: remote)
        XCTAssertTrue(hasFocus(news), app.debugDescription)
        remote.press(.select)
        XCTAssertTrue(filtered.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(beta.exists)
        XCTAssertEqual(genres.value as? String, "News")
        for _ in 0..<5 where !hasFocus(all) { remote.press(.left) }
        XCTAssertTrue(hasFocus(all), app.debugDescription)
        for _ in 0..<3 where !hasFocus(alpha) { remote.press(.down) }
        XCTAssertTrue(hasFocus(alpha), app.debugDescription)
        for _ in 0..<6 where !hasFocus(filtered) { remote.press(.right) }
        XCTAssertTrue(hasFocus(filtered), app.debugDescription)
        let browsing = try await state(url)
        XCTAssertEqual(browsing.guideWindows?.map(\.channels), [["alpha", "beta"]])
        XCTAssertTrue(browsing.lifecycle.isEmpty)
        XCTAssertTrue(browsing.media.values.allSatisfy { $0 == 0 })

        remote.press(.select)
        XCTAssertTrue(element("playback-close", in: app).waitForExistence(timeout: 12), app.debugDescription)
        let alphaTuner = ["prepare:alpha", "start:alpha"]
        var playing = try await state(url)
        for _ in 0..<60 where playing.lifecycle != alphaTuner || (playing.media["alpha"] ?? 0) == 0 {
            try await Task.sleep(for: .milliseconds(100))
            playing = try await state(url)
        }
        XCTAssertEqual(playing.lifecycle, alphaTuner)
        XCTAssertGreaterThan(playing.media["alpha"] ?? 0, 0)
        XCTAssertEqual(playing.media["beta"], 0)
        if emby {
            let capture = XCTAttachment(screenshot: app.screenshot())
            capture.name = "Emby Alpha plays after explicit selection in the filtered News guide"
            capture.lifetime = .keepAlways
            add(capture)
        }
        remote.press(.menu)
        var closed = try await state(url)
        for _ in 0..<50 where closed.lifecycle.last != "close:alpha" {
            try await Task.sleep(for: .milliseconds(100))
            closed = try await state(url)
        }
        XCTAssertEqual(closed.lifecycle, alphaTuner + ["stop:alpha", "close:alpha"])
        XCTAssertTrue(closed.favoriteChanges.isEmpty)
        XCTAssertEqual(closed.recordingWrites, 0)
        XCTAssertEqual(closed.invalidRequests, 0)
    }

    func testSiriRemoteStandalonePremierePagesRawRowsAndTunesOnlyTheConfirmedChannel() async throws {
        try await verifyStandalonePremierePagingAndPlayback()
    }

    func testSiriRemoteStandaloneEmbyPremierePagesRawRowsAndTunesOnlyTheConfirmedChannel() async throws {
        try requireEmbyTVGuideFixture()
        try await verifyStandalonePremierePagingAndPlayback()
    }

    private func verifyStandalonePremierePagingAndPlayback() async throws {
        let url = try seededGuideFixture()
        continueAfterFailure = false
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launch()
        openStandaloneProgramGuide(in: app, with: remote)

        let schedule = app.scrollViews["liveGuide.standalone.schedule"]
        let all = app.buttons["liveGuide.tvFilter.all"]
        let genres = app.buttons["liveGuide.tvFilter.genres"]
        let rail = [all, app.buttons["liveGuide.tvFilter.favorites"], app.buttons["liveGuide.tvFilter.movies"],
                    app.buttons["liveGuide.tvFilter.series"], genres]
        let ordinary = schedule.buttons["liveGuide.channel.guide-001"]
        let alpha = schedule.buttons["liveGuide.channel.alpha"]
        let nextPremiere = schedule.buttons["liveGuide.channel.guide-111"]
        let premiere = schedule.buttons["Premiere 061, Alpha Channel"]
        let filteredRepeat = schedule.buttons["liveGuide.filtered.alpha.alpha-premiere-ordinary"]
        func ids(_ range: ClosedRange<Int>) -> [String] {
            range.map { $0 == 61 ? "alpha" : String(format: "guide-%03d", $0) }
        }
        func focusAll() {
            for _ in 0..<42 where !rail.contains(where: hasFocus) { remote.press(.up) }
            for _ in 0..<5 where !hasFocus(all) { remote.press(.left) }
            XCTAssertTrue(hasFocus(all), app.debugDescription)
        }
        func focusAlpha() {
            focusAll()
            for _ in 0..<3 where !hasFocus(alpha) { remote.press(.down) }
            XCTAssertTrue(hasFocus(alpha), app.debugDescription)
        }
        func focusFilteredRepeat() {
            focusAlpha()
            for _ in 0..<6 where !hasFocus(filteredRepeat) { remote.press(.right) }
            XCTAssertTrue(hasFocus(filteredRepeat), app.debugDescription)
        }
        func focusPremiereChoice() {
            focusGenresMenu(genres, in: app, with: remote)
            let choice = focusGenreChoice("Premiere", in: app, with: remote)
            XCTAssertTrue(hasFocus(choice), app.debugDescription)
        }

        XCTAssertTrue(ordinary.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertTrue(genres.waitForExistence(timeout: 8))
        let initial = try await state(url)
        let window = try XCTUnwrap(initial.guideWindows?.first)
        XCTAssertEqual(initial.guideWindows?.map(\.channels), [ids(1...50)])
        XCTAssertTrue(initial.lifecycle.isEmpty)
        focusPremiereChoice()
        XCTAssertTrue(all.isSelected)
        let beforeSelect = try await state(url)
        XCTAssertEqual(beforeSelect.guideWindows, initial.guideWindows)
        XCTAssertTrue(beforeSelect.lifecycle.isEmpty)

        remote.press(.select)
        XCTAssertTrue(alpha.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertEqual(genres.value as? String, "Premiere")
        XCTAssertTrue(premiere.exists)
        XCTAssertFalse(schedule.buttons["liveGuide.channel.guide-054"].exists)
        XCTAssertFalse(schedule.buttons["liveGuide.channel.guide-055"].exists)
        let selected = try await state(url)
        XCTAssertEqual(selected.guideWindows?.map(\.channels), [ids(1...50), ids(51...100)])
        XCTAssertTrue(selected.lifecycle.isEmpty)
        XCTAssertEqual(selected.invalidRequests, 0)

        XCTAssertTrue(filteredRepeat.exists)
        XCTAssertNotEqual(filteredRepeat.value as? String, "No Program")
        let repeatFrame = filteredRepeat.frame
        let premiereFrame = premiere.frame
        let actualGap = schedule.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "liveGuide.gap.alpha."))
            .allElementsBoundByIndex.first { gap in
                let frame = gap.frame
                return premiereFrame.minY <= frame.midY && frame.midY <= premiereFrame.maxY
                    && repeatFrame.maxX < frame.midX && frame.midX < premiereFrame.minX
            }
        XCTAssertEqual(actualGap?.value as? String, "No Program")
        focusAlpha()
        let screen = app.screenshot()
        let categoryCaption = genres.staticTexts.firstMatch
        try assertRenderedGuideCaption("Premiere", in: categoryCaption.exists ? categoryCaption.frame : genres.frame,
                                       screenshot: screen, appFrame: app.frame)
        for button in rail { XCTAssertEqual(button.frame.height, genres.frame.height, accuracy: 4) }
        XCTAssertEqual(genres.value as? String, "Premiere")
        let capture = XCTAttachment(screenshot: screen)
        capture.name = "Premiere remains selected beside the exact repeat and genuine gap"
        capture.lifetime = .keepAlways
        add(capture)

        for _ in 0..<42 where !hasFocus(nextPremiere) { remote.press(.down) }
        XCTAssertTrue(hasFocus(nextPremiere), app.debugDescription)
        let paged = try await state(url)
        let windows = try XCTUnwrap(paged.guideWindows)
        XCTAssertEqual(windows.map(\.channels), [ids(1...50), ids(51...100), ids(101...150)])
        XCTAssertTrue(windows.allSatisfy { $0.start == window.start && $0.end == window.end })
        XCTAssertTrue(paged.lifecycle.isEmpty)
        XCTAssertTrue(paged.media.values.allSatisfy { $0 == 0 })
        XCTAssertEqual(paged.invalidRequests, 0)

        focusAll()
        remote.press(.select)
        XCTAssertTrue(ordinary.waitForExistence(timeout: 8), app.debugDescription)
        let cached = try await state(url)
        XCTAssertEqual(cached.guideWindows, windows)
        XCTAssertTrue(cached.lifecycle.isEmpty)

        focusPremiereChoice()
        remote.press(.select)
        XCTAssertTrue(alpha.waitForExistence(timeout: 12), app.debugDescription)
        focusFilteredRepeat()
        try await changeFavoriteGuideFixture("revoke-alpha", at: url)
        remote.press(.select)
        let alert = app.alerts["Live TV Channel"]
        XCTAssertTrue(alert.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertTrue(alert.staticTexts["This channel is no longer available."].exists)
        let denied = try await state(url)
        XCTAssertTrue(denied.lifecycle.isEmpty)
        XCTAssertTrue(denied.media.values.allSatisfy { $0 == 0 })
        let refresh = try XCTUnwrap(denied.guideWindows).dropFirst(windows.count)
        XCTAssertEqual(refresh.map(\.channels), [ids(1...50), ids(51...101).filter { $0 != "alpha" }])
        XCTAssertEqual(denied.invalidRequests, 0)
        let denialCapture = XCTAttachment(screenshot: app.screenshot())
        denialCapture.name = "Revoked Alpha reports unavailable before any tuner opens"
        denialCapture.lifetime = .keepAlways
        add(denialCapture)
        try await changeFavoriteGuideFixture("restore-alpha", at: url)
        app.terminate()
        app.launch()
        openStandaloneProgramGuide(in: app, with: remote)
        XCTAssertTrue(ordinary.waitForExistence(timeout: 12), app.debugDescription)
        focusPremiereChoice()
        remote.press(.select)
        XCTAssertTrue(alpha.waitForExistence(timeout: 12), app.debugDescription)
        focusFilteredRepeat()
        let beforeTune = try await state(url)
        let confirmed = try XCTUnwrap(beforeTune.guideWindows).dropFirst(windows.count + refresh.count)
        XCTAssertEqual(confirmed.map(\.channels), [ids(1...50), ids(51...100)])
        XCTAssertTrue(beforeTune.lifecycle.isEmpty)
        remote.press(.select)
        XCTAssertTrue(element("playback-close", in: app).waitForExistence(timeout: 12), app.debugDescription)
        let alphaTuner = ["prepare:alpha", "start:alpha"]
        var playing = try await state(url)
        for _ in 0..<60 where playing.lifecycle != alphaTuner || (playing.media["alpha"] ?? 0) == 0 {
            try await Task.sleep(for: .milliseconds(100))
            playing = try await state(url)
        }
        XCTAssertEqual(playing.lifecycle, alphaTuner)
        XCTAssertGreaterThan(playing.media["alpha"] ?? 0, 0)
        XCTAssertEqual(playing.media["beta"], 0)
        let playingCapture = XCTAttachment(screenshot: app.screenshot())
        playingCapture.name = "Authorized Alpha plays after explicit selection from Premiere"
        playingCapture.lifetime = .keepAlways
        add(playingCapture)
        remote.press(.menu)
        var closed = try await state(url)
        for _ in 0..<50 where closed.lifecycle.last != "close:alpha" {
            try await Task.sleep(for: .milliseconds(100))
            closed = try await state(url)
        }
        XCTAssertEqual(closed.lifecycle, alphaTuner + ["stop:alpha", "close:alpha"])
        XCTAssertEqual(closed.invalidRequests, 0)
        XCTAssertTrue(closed.favoriteChanges.isEmpty)
        XCTAssertEqual(closed.recordingWrites, 0)
    }

    private func focusGenresMenu(_ genres: XCUIElement, in app: XCUIApplication, with remote: XCUIRemote) {
        if hasFocus(genres) { return }
        let all = app.buttons["liveGuide.tvFilter.all"]
        let favorites = app.buttons["liveGuide.tvFilter.favorites"]
        focusGuideFilters(all: all, favorites: favorites, in: app, with: remote)
        for _ in 0..<5 where !hasFocus(genres) { remote.press(.right) }
        XCTAssertTrue(hasFocus(genres), app.debugDescription)
    }

    private func focusGenreChoice(_ name: String, in app: XCUIApplication, with remote: XCUIRemote) -> XCUIElement {
        remote.press(.select)
        let titles = ["Sports", "News", "Kids", "Premiere"]
        XCTAssertTrue(app.cells.containing(NSPredicate(format: "label == %@", titles[0])).firstMatch.waitForExistence(timeout: 2)
                      || app.buttons[titles[0]].waitForExistence(timeout: 6), app.debugDescription)
        let items = titles.map { title in
            let cell = app.cells.containing(NSPredicate(format: "label == %@", title)).firstMatch
            return cell.exists ? cell : app.buttons[title].firstMatch
        }
        for (title, item) in zip(titles, items) {
            XCTAssertTrue(item.exists, "The authorized Apple TV Genres menu must expose \(title).")
        }
        let targetIndex = titles.firstIndex(of: name) ?? 0
        let target = items[targetIndex]
        for _ in 0..<6 where !hasFocus(target) {
            let currentIndex = items.firstIndex(where: hasFocus) ?? 0
            remote.press(currentIndex > targetIndex ? .up : .down)
        }
        return target
    }

    private func readMovieGuideReceipt(_ url: URL) async throws -> MovieGuideReceipt {
        let (data, _) = try await URLSession.shared.data(from: url.appending(path: "fixture/state"))
        return try JSONDecoder().decode(MovieGuideReceipt.self, from: data)
    }

    private func openStandaloneProgramGuide(in app: XCUIApplication, with remote: XCUIRemote) {
        openLiveTVLibrary(in: app, with: remote)
        let guideLink = app.cells["Program Guide"].firstMatch
        XCTAssertTrue(guideLink.waitForExistence(timeout: 8), app.debugDescription)
        for _ in 0..<4 where !hasFocus(guideLink) { remote.press(.down) }
        if !hasFocus(guideLink) { remote.press(.up) }
        XCTAssertTrue(hasFocus(guideLink), app.debugDescription)
        remote.press(.select)
    }

    private func seededGuideFixture() throws -> URL {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_LIVE_PLAYER_GUIDE_TV_URL"],
              let url = URL(string: address), url.host() == "127.0.0.1" else {
            throw XCTSkip("Run with a seeded Apple TV Program Guide fixture.")
        }
        return url
    }

    private func focusGuideFilters(all: XCUIElement, favorites: XCUIElement,
                                   in app: XCUIApplication, with remote: XCUIRemote) {
        if !hasFocus(all) && !hasFocus(favorites) { remote.press(.down) }
        for _ in 0..<6 where !hasFocus(all) && !hasFocus(favorites) { remote.press(.left) }
        XCTAssertTrue(hasFocus(all) || hasFocus(favorites), app.debugDescription)
    }

    private func focusGuideChannel(_ channel: XCUIElement, in app: XCUIApplication, with remote: XCUIRemote) {
        let all = app.buttons["liveGuide.tvFilter.all"]
        let favorites = app.buttons["liveGuide.tvFilter.favorites"]
        focusGuideFilters(all: all, favorites: favorites, in: app, with: remote)
        // Enter above the channel names so the focus engine does not pan toward the program columns.
        if hasFocus(favorites) { remote.press(.left) }
        XCTAssertTrue(hasFocus(all), app.debugDescription)
        for _ in 0..<6 where !hasFocus(channel) { remote.press(.down) }
        XCTAssertTrue(hasFocus(channel), app.debugDescription)
    }

    private func selectStandaloneGuideFavorites(from channel: XCUIElement, in app: XCUIApplication, with remote: XCUIRemote) {
        let grid = app.scrollViews["liveGuide.standalone.schedule"]
        let all = app.buttons["liveGuide.tvFilter.all"]
        let favorites = app.buttons["liveGuide.tvFilter.favorites"]
        // The date caption above later slots cannot take focus. Return to the channel rail before moving up.
        for _ in 0..<8 where !hasFocus(channel) { remote.press(.left) }
        XCTAssertTrue(hasFocus(channel), app.debugDescription)
        for _ in 0..<4 where !hasFocus(all) && !hasFocus(favorites) { remote.press(.up) }
        if hasFocus(all) { remote.press(.right) }
        XCTAssertTrue(hasFocus(favorites), app.debugDescription)
        remote.press(.select)
        XCTAssertTrue(favorites.wait(for: \.isSelected, toEqual: true, timeout: 8), app.debugDescription)
        XCTAssertTrue(grid.exists, "Selecting Favorites must keep the standalone guide onscreen.")
    }

    private func changeFavoriteGuideFixture(_ action: String, at url: URL) async throws {
        var request = URLRequest(url: url.appending(path: "fixture/" + action))
        request.httpMethod = "POST"
        let (_, response) = try await URLSession.shared.data(for: request)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 204)
    }

    func testSiriRemoteGuideShowsFullSortCaptionAndSortsWithoutRetuning() async throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_LIVE_PLAYER_GUIDE_TV_URL"],
              let url = URL(string: address), url.host() == "127.0.0.1" else {
            throw XCTSkip("Run with the seeded Apple TV guide sort and HLS fixture.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launch()
        openAlpha(in: app, with: remote)
        openProgramGuide(in: app, with: remote)

        let guide = app.navigationBars["Program Guide"]
        let preview = app.buttons["playback.guide.preview"]
        let current = app.buttons["playback.guide.current"]
        let sort = app.buttons["Sort Channels"]
        let sortCaption = sort.staticTexts.firstMatch
        let close = guide.buttons["Close"]
        let alpha = app.buttons["liveGuide.channel.alpha"]
        let beta = app.buttons["liveGuide.channel.beta"]
        let expectedAlpha = ["prepare:alpha", "start:alpha"]
        XCTAssertTrue(preview.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
        let header = app.screenshot()
        let caption = XCTAttachment(screenshot: header)
        caption.name = "Complete Apple TV guide sort caption"
        caption.lifetime = .keepAlways
        add(caption)
        XCTAssertTrue(sort.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(sort.label, "Sort Channels")
        XCTAssertTrue(guide.frame.contains(sort.frame), "Sort must remain in the guide navigation bar.")
        XCTAssertTrue(beta.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(alpha.isSelected)
        XCTAssertLessThan(alpha.frame.midY, beta.frame.midY, "Channel Number must put Alpha before Beta.")
        XCTAssertGreaterThan(guide.frame.width - preview.frame.width, 450)
        try assertRenderedGuideCaption("Sort By", in: sortCaption.exists ? sortCaption.frame : sort.frame,
                                       screenshot: header, appFrame: app.frame)

        for _ in 0..<3 where !hasFocus(close) && !hasFocus(sort) { remote.press(.up) }
        if hasFocus(close) && !hasFocus(sort) { remote.press(.right) }
        XCTAssertTrue(hasFocus(sort), app.debugDescription)
        remote.press(.select)
        let byNumber = app.cells.containing(NSPredicate(format: "label == %@", "Channel Number")).firstMatch
        let byName = app.cells.containing(NSPredicate(format: "label == %@", "Name")).firstMatch
        XCTAssertTrue(byNumber.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
        XCTAssertTrue(byName.exists, app.debugDescription)
        remote.press(.down)
        XCTAssertTrue(byName.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
        remote.press(.select)
        XCTAssertTrue(byName.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(beta.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertLessThan(beta.frame.midY, alpha.frame.midY, "Name must put Earlier Beta before Later Alpha.")
        XCTAssertTrue(alpha.isSelected)
        var browsing = try await state(url)
        XCTAssertEqual(browsing.lifecycle, expectedAlpha)
        XCTAssertEqual(browsing.media["beta"], 0)

        remote.press(.menu)
        XCTAssertTrue(preview.waitForNonExistence(timeout: 8), app.debugDescription)
        openProgramGuide(in: app, with: remote)
        XCTAssertTrue(preview.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
        XCTAssertTrue(beta.waitForExistence(timeout: 8))
        XCTAssertTrue(current.waitForExistence(timeout: 8))
        XCTAssertTrue(current.label.contains("Alpha Program"))
        XCTAssertLessThan(beta.frame.midY, alpha.frame.midY)
        focusGuideChannel(beta, in: app, with: remote)
        XCTAssertTrue(alpha.isSelected)
        let focused = app.staticTexts["playback.guide.focus.title"]
        XCTAssertTrue(focused.wait(for: \.label, toEqual: "Beta Program", timeout: 8), app.debugDescription)
        browsing = try await state(url)
        XCTAssertEqual(browsing.lifecycle, expectedAlpha)
        XCTAssertGreaterThan(browsing.media["alpha"] ?? 0, 0)
        XCTAssertEqual(browsing.media["beta"], 0)

        remote.press(.select)
        XCTAssertTrue(preview.waitForNonExistence(timeout: 8), app.debugDescription)
        let expectedBeta = expectedAlpha + ["stop:alpha", "close:alpha", "prepare:beta", "start:beta"]
        var tuned = try await state(url)
        for _ in 0..<60 where tuned.lifecycle != expectedBeta || (tuned.media["beta"] ?? 0) == 0 {
            try await Task.sleep(for: .milliseconds(100))
            tuned = try await state(url)
        }
        XCTAssertEqual(tuned.lifecycle, expectedBeta)
        XCTAssertGreaterThan(tuned.media["beta"] ?? 0, 0)

        openProgramGuide(in: app, with: remote)
        XCTAssertTrue(preview.wait(for: \.hasFocus, toEqual: true, timeout: 8))
        XCTAssertTrue(current.waitForExistence(timeout: 8))
        XCTAssertTrue(current.label.contains("Beta Program"))
        remote.press(.menu)
        XCTAssertTrue(preview.waitForNonExistence(timeout: 8))
        remote.press(.menu)
        var closed = try await state(url)
        for _ in 0..<50 where closed.lifecycle.last != "close:beta" {
            try await Task.sleep(for: .milliseconds(100))
            closed = try await state(url)
        }
        XCTAssertEqual(closed.lifecycle, expectedBeta + ["stop:beta", "close:beta"])
        XCTAssertEqual(closed.invalidRequests, 0)
        XCTAssertEqual(closed.favoriteChanges, [])
        XCTAssertEqual(closed.recordingWrites, 0)
    }

    func testSiriRemoteStandaloneGuideRestoresTheChannelTunedInPlayer() async throws {
        guard ProcessInfo.processInfo.environment["MOONFIN_LIVE_GUIDE_TV_STANDALONE_RETURN"] == "1" else {
            throw XCTSkip("Run with the standalone Apple TV Guide return fixture.")
        }
        let url = try seededGuideFixture()
        continueAfterFailure = false
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launch()
        openStandaloneProgramGuide(in: app, with: remote)

        let grid = app.scrollViews["liveGuide.standalone.schedule"]
        let alpha = grid.buttons["liveGuide.channel.alpha"]
        let beta = grid.buttons["liveGuide.channel.beta"]
        let all = app.buttons["liveGuide.tvFilter.all"]
        let favorites = app.buttons["liveGuide.tvFilter.favorites"]
        let dateControls = [app.buttons["Earlier"], app.buttons["Now"], app.buttons["Later"]]
        let later = app.buttons["Later"]
        XCTAssertTrue(alpha.waitForExistence(timeout: 10), app.debugDescription)
        let original = try await state(url)
        let originalWindow = try XCTUnwrap(original.guideWindows?.last)

        focusGuideFilters(all: all, favorites: favorites, in: app, with: remote)
        if !hasFocus(favorites) { remote.press(.right) }
        XCTAssertTrue(hasFocus(favorites), app.debugDescription)
        remote.press(.select)
        XCTAssertTrue(favorites.wait(for: \.isSelected, toEqual: true, timeout: 8), app.debugDescription)
        if !dateControls.contains(where: hasFocus) { remote.press(.down) }
        XCTAssertTrue(dateControls.contains(where: hasFocus), app.debugDescription)
        for _ in 0..<3 where !hasFocus(later) { remote.press(.right) }
        XCTAssertTrue(hasFocus(later), app.debugDescription)
        remote.press(.select)
        XCTAssertTrue(alpha.waitForExistence(timeout: 8), app.debugDescription)
        var selectedGuide = try await state(url)
        for _ in 0..<30 where selectedGuide.guideWindows?.last?.start == originalWindow.start {
            try await Task.sleep(for: .milliseconds(100))
            selectedGuide = try await state(url)
        }
        let shiftedWindow = try XCTUnwrap(selectedGuide.guideWindows?.last)
        XCTAssertNotEqual(shiftedWindow.start, originalWindow.start)
        let shiftedStart = try XCTUnwrap(ISO8601DateFormatter().date(from: shiftedWindow.start))
        let shiftedTime = grid.staticTexts[shiftedStart.formatted(.dateTime.hour().minute())].firstMatch
        XCTAssertTrue(shiftedTime.waitForExistence(timeout: 6), app.debugDescription)
        XCTAssertTrue(beta.exists, app.debugDescription)
        XCTAssertLessThan(alpha.frame.minY, beta.frame.minY)
        XCTAssertTrue(selectedGuide.lifecycle.isEmpty)

        remote.press(.up)
        for _ in 0..<8 where !hasFocus(all) { remote.press(.left) }
        XCTAssertTrue(hasFocus(all), app.debugDescription)
        for _ in 0..<7 where !hasFocus(alpha) { remote.press(.down) }
        XCTAssertTrue(hasFocus(alpha), app.debugDescription)
        remote.press(.select)
        XCTAssertTrue(element("playback-close", in: app).waitForExistence(timeout: 12), app.debugDescription)

        openCarousel(in: app, with: remote)
        let playingAlpha = app.buttons["playback.channel.carousel.alpha"]
        let switchToBeta = app.buttons["playback.channel.carousel.beta"]
        XCTAssertTrue(playingAlpha.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
        let beforeSwitch = try await state(url)
        XCTAssertEqual(beforeSwitch.lifecycle, ["prepare:alpha", "start:alpha"])
        XCTAssertGreaterThan(beforeSwitch.media["alpha"] ?? 0, 0)
        remote.press(.right)
        XCTAssertTrue(switchToBeta.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
        remote.press(.select)
        XCTAssertTrue(switchToBeta.waitForNonExistence(timeout: 8), app.debugDescription)
        let switched = beforeSwitch.lifecycle + ["stop:alpha", "close:alpha", "prepare:beta", "start:beta"]
        var playing = try await state(url)
        for _ in 0..<60 where playing.lifecycle != switched || (playing.media["beta"] ?? 0) == 0 {
            try await Task.sleep(for: .milliseconds(100))
            playing = try await state(url)
        }
        XCTAssertEqual(playing.lifecycle, switched)
        XCTAssertGreaterThan(playing.media["beta"] ?? 0, 0)

        remote.press(.menu)
        XCTAssertTrue(grid.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(favorites.isSelected, app.debugDescription)
        XCTAssertTrue(shiftedTime.exists, app.debugDescription)
        var returned = try await state(url)
        for _ in 0..<50 where returned.lifecycle.last != "close:beta" {
            try await Task.sleep(for: .milliseconds(100))
            returned = try await state(url)
        }
        XCTAssertEqual(returned.lifecycle, switched + ["stop:beta", "close:beta"])
        XCTAssertEqual(returned.guideWindows, playing.guideWindows)
        XCTAssertTrue(returned.favoriteChanges.isEmpty)
        XCTAssertEqual(returned.recordingWrites, 0)
        XCTAssertEqual(returned.invalidRequests, 0)

        for _ in 0..<30 where !hasFocus(beta) { try await Task.sleep(for: .milliseconds(100)) }
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Standalone Favorites guide after returning from Beta playback"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        XCTAssertTrue(hasFocus(beta), app.debugDescription)
        XCTAssertFalse(hasFocus(alpha), app.debugDescription)
    }

    // test/livetv/guide_dialog_test.dart allows the exact existing rule to be canceled from its airing.
    func testSiriRemoteStandaloneGuideCancelsTheExactStockSeriesRuleAndReturnsToTheAiring() async throws {
        try await runTVStandaloneGuideSeriesFixture(.cancel)
    }

    // test/livetv/guide_dialog_test.dart opens the selected rule's Series Settings from the Guide.
    func testSiriRemoteStandaloneGuideSeriesSaveRefreshesTheExactAiringAndGuide() async throws {
        try await runTVStandaloneGuideSeriesFixture(.edit)
    }

    // test/livetv/guide_dialog_test.dart keeps a one-time Record action on an unfinished skipped airing.
    func testSiriRemoteStandaloneGuideRecordsOnlyTheExactSkippedFutureAiring() async throws {
        try await runTVStandaloneGuideSeriesFixture(.recordSkipped)
    }

    // The pinned Guide View Model creates the exact selected Program timer and refreshes the Guide.
    func testSiriRemoteStandaloneGuideRecordsOnlyTheExactOrdinaryFutureAiring() async throws {
        try await runTVStandaloneGuideSeriesFixture(.recordOrdinary)
    }

    // The pinned Guide's Record Series chooser creates a rule for the selected Program.
    func testSiriRemoteStandaloneGuideCreatesOnlyTheChosenFutureSeriesRules() async throws {
        try await runTVStandaloneGuideSeriesFixture(.createSeries)
    }

    // The same pinned chooser applies to a series episode that is already airing.
    func testSiriRemoteStandaloneGuideCreatesOnlyTheChosenCurrentSeriesRules() async throws {
        try await runTVStandaloneGuideSeriesFixture(.createSeries, forCurrentAiring: true)
    }

    private enum TVStandaloneGuideSeriesScenario {
        case cancel, edit, recordSkipped, recordOrdinary, createSeries
    }

    private func runTVStandaloneGuideSeriesFixture(
        _ scenario: TVStandaloneGuideSeriesScenario, forCurrentAiring: Bool = false
    ) async throws {
        struct Stock: Decodable {
            struct Airing: Decodable {
                let title: String
                let episode: String?
                let program: String
                let excludedTimer: String?
                let channelID: String
            }

            let selected: Airing
            let sibling: Airing
            let other: Airing
            let single: Airing
            let ordinary: Airing?
            let createNew: Airing?
            let createAll: Airing?
            let createNotRecorded: Airing?
            let rule: String
            let skipped: Bool?
            let edits: Bool?
            let recordsSkipped: Bool?
            let recordsOrdinary: Bool?
            let createsSeries: Bool?
            let createsCurrentSeries: Bool?
        }

        struct Receipt: Decodable {
            struct Event: Decodable {
                let method: String
                let path: String
                let status: Int
                let authorized: Bool
                let mismatched: Bool?
            }

            let reads: [Event]
            let writes: [Event]
            struct Edit: Decodable {
                let path: String
                let status: Int
                let authorized: Bool
                let newOnly: Bool
            }

            struct GuideRead: Decodable {
                let path: String
                let status: Int
                let authorized: Bool
                let afterEdits: Int
            }

            let playback: [Event]
            let edits: [Edit]?
            let guideReads: [GuideRead]?

            struct RecordingRead: Decodable {
                let path: String
                let status: Int
                let authorized: Bool
                let afterWrites: Int
            }

            struct Reactivation: Decodable {
                let program: String
                let status: Int
                let authorized: Bool
            }

            let recordingReads: [RecordingRead]?
            let reactivations: [Reactivation]?

            struct Creation: Decodable {
                let program: String
                let status: Int
                let authorized: Bool
                let newOnly: Bool
                let skipRecorded: Bool
            }

            let creations: [Creation]?
        }

        let env = ProcessInfo.processInfo.environment
        guard let address = env["MOONFIN_GUIDE_SERIES_CANCEL_URL"].flatMap(URL.init(string:)), address.host == "127.0.0.1",
              let key = env["MOONFIN_GUIDE_SERIES_CANCEL_KEY"], let raw = env["MOONFIN_GUIDE_SERIES_CANCEL_STOCK"] else {
            throw XCTSkip("Run with the disposable stock Jellyfin Apple TV standalone Guide series fixture.")
        }
        let stock = try JSONDecoder().decode(Stock.self, from: Data(raw.utf8))
        guard (stock.edits == true) == (scenario == .edit),
              (stock.recordsSkipped == true) == (scenario == .recordSkipped),
              (stock.recordsOrdinary == true) == (scenario == .recordOrdinary),
              (stock.createsSeries == true) == (scenario == .createSeries),
              (stock.createsCurrentSeries == true) == forCurrentAiring else {
            throw XCTSkip("Run with the matching standalone Jellyfin Guide series fixture scenario.")
        }
        let rulePath = "/LiveTv/SeriesTimers/" + stock.rule
        let programPath = "/LiveTv/Programs/" + stock.selected.program

        func receipt(_ phase: String = "state", method: String = "GET") async throws -> Receipt {
            var request = URLRequest(url: address.appending(path: "fixture/" + phase))
            request.httpMethod = method
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }

        continueAfterFailure = false
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launch()
        defer { app.terminate() }
        openStandaloneProgramGuide(in: app, with: remote)

        let guide = app.scrollViews["liveGuide.standalone.schedule"]
        let guideBar = app.navigationBars["Program Guide"]
        let cancelSeries = element("liveGuide.standalone.cancelSeriesRecording", in: app)
        let cancelSingle = element("liveGuide.standalone.cancelRecording", in: app)
        let cancelRow = app.cells["Cancel Series Recording"].firstMatch
        let confirm = element("liveGuide.standalone.confirmCancelSeriesRecording", in: app)
        let settings = app.cells["Series Settings"].firstMatch
        let record = app.cells["Record"].firstMatch
        let skipped = stock.skipped == true
        let skipStatus = app.staticTexts["liveGuide.standalone.seriesSkippedAiring"].firstMatch

        func card(_ airing: Stock.Airing) -> XCUIElement {
            let title = NSPredicate(format: "label BEGINSWITH %@", airing.title)
            let predicate = airing.episode.map {
                NSCompoundPredicate(andPredicateWithSubpredicates: [title, NSPredicate(format: "label CONTAINS %@", $0)])
            } ?? title
            return guide.buttons.matching(predicate).firstMatch
        }

        func expectFocus(_ control: XCUIElement) {
            let expectation = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in self.hasFocus(control) }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: 8), .completed, app.debugDescription)
        }
        func focus(_ airing: Stock.Airing, moving direction: XCUIRemote.Button,
                   offscreenChannelDirection: XCUIRemote.Button = .down) {
            if forCurrentAiring {
                let program = card(airing)
                if !hasFocus(program) {
                    let rails = guide.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "liveGuide.channel."))
                    let target = rails["liveGuide.channel." + airing.channelID].firstMatch
                    func focusedRail() -> XCUIElement? { rails.allElementsBoundByIndex.first(where: hasFocus) }
                    for _ in 0..<8 where focusedRail() == nil && !hasFocus(program) { remote.press(.left) }
                    if let source = focusedRail(), !hasFocus(target) {
                        let vertical: XCUIRemote.Button
                        if target.exists {
                            vertical = target.frame.midY < source.frame.midY ? .up : .down
                        } else {
                            vertical = offscreenChannelDirection
                        }
                        for _ in 0..<6 where !hasFocus(target) { remote.press(vertical) }
                        expectFocus(target)
                    } else if !hasFocus(target) && !hasFocus(program) {
                        focusGuideChannel(target, in: app, with: remote)
                    }
                    for _ in 0..<8 where !hasFocus(program) { remote.press(.right) }
                }
            } else {
                for _ in 0..<10 where !hasFocus(card(airing)) { remote.press(direction) }
            }
            expectFocus(card(airing))
        }
        func open(_ airing: Stock.Airing) -> XCUIElement {
            expectFocus(card(airing))
            remote.press(.select)
            let details = app.navigationBars[airing.title]
            XCTAssertTrue(details.waitForExistence(timeout: 8), app.debugDescription)
            return details
        }
        func back(_ details: XCUIElement, to airing: Stock.Airing) {
            remote.press(.menu)
            XCTAssertTrue(details.waitForNonExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(guideBar.exists && guide.exists, app.debugDescription)
            expectFocus(card(airing))
            let title = app.staticTexts["liveGuide.standalone.focus.title"].firstMatch
            XCTAssertTrue(title.wait(for: \.label, toEqual: airing.title, timeout: 8), app.debugDescription)
        }
        func focusAction(_ row: XCUIElement) {
            XCTAssertTrue(row.waitForExistence(timeout: 8), app.debugDescription)
            for _ in 0..<7 where !hasFocus(row) { remote.press(.down) }
            for _ in 0..<7 where !hasFocus(row) { remote.press(.up) }
            XCTAssertTrue(hasFocus(row), app.debugDescription)
        }

        func expectUnavailableBadge(_ phase: String, status: Int, mismatched: Bool = false) async throws {
            let initial = try await receipt(phase, method: "POST")
            let details = open(stock.selected)
            func sawExpectedRead(_ snapshot: Receipt) -> Bool {
                snapshot.reads.dropFirst(initial.reads.count).contains {
                    $0.path == rulePath && $0.status == status && $0.authorized
                        && ($0.mismatched == true) == mismatched
                }
            }
            var snapshot = try await receipt()
            for _ in 0..<20 where !sawExpectedRead(snapshot) {
                try await Task.sleep(for: .milliseconds(200))
                snapshot = try await receipt()
            }
            XCTAssertTrue(sawExpectedRead(snapshot))
            XCTAssertFalse(skipStatus.exists, app.debugDescription)
            XCTAssertTrue(record.exists && !cancelSingle.exists, app.debugDescription)
            XCTAssertTrue(snapshot.writes.isEmpty && snapshot.playback.isEmpty)
            back(details, to: stock.selected)
            _ = try await receipt("allow-current", method: "POST")
        }

        func openConfirmation() {
            XCTAssertTrue(cancelSeries.waitForExistence(timeout: 8), app.debugDescription)
            for _ in 0..<7 where !hasFocus(cancelSeries) && !hasFocus(cancelRow) { remote.press(.down) }
            for _ in 0..<7 where !hasFocus(cancelSeries) && !hasFocus(cancelRow) { remote.press(.up) }
            XCTAssertTrue(hasFocus(cancelSeries) || hasFocus(cancelRow), app.debugDescription)
            remote.press(.select)
            XCTAssertTrue(confirm.waitForExistence(timeout: 8), app.debugDescription)
        }
        func confirmCancellation() {
            func confirmationHasFocus() -> Bool {
                guard confirm.exists else { return false }
                let frame = confirm.frame
                let matching = app.buttons.matching(NSPredicate(format: "label == %@", confirm.label))
                return matching.allElementsBoundByIndex.contains { $0.hasFocus && $0.frame == frame }
            }

            for direction in [XCUIRemote.Button.up, .down, .up, .down] where !confirmationHasFocus() {
                remote.press(direction)
            }
            XCTAssertTrue(confirmationHasFocus(), app.debugDescription)
            remote.press(.select)
        }

        let channel = guide.buttons["liveGuide.channel." + stock.selected.channelID].firstMatch
        XCTAssertTrue(channel.waitForExistence(timeout: 12), app.debugDescription)
        focusGuideChannel(channel, in: app, with: remote)
        if skipped {
            focus(stock.sibling, moving: .right)
            let sibling = open(stock.sibling)
            XCTAssertTrue(cancelSingle.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(cancelSeries.exists && settings.exists, app.debugDescription)
            XCTAssertFalse(skipStatus.exists, app.debugDescription)
            back(sibling, to: stock.sibling)
        }
        if scenario == .createSeries {
            let createNew = try XCTUnwrap(stock.createNew)
            let createAll = try XCTUnwrap(stock.createAll)
            let createNotRecorded = try XCTUnwrap(stock.createNotRecorded)
            let recordSeries = app.cells["Record Series"].firstMatch
            let newOnlyChoice = app.buttons["New Episodes Only"].firstMatch
            let allChoice = app.buttons["All Episodes"].firstMatch
            let notRecordedChoice = app.buttons["Episodes Not Already Recorded"].firstMatch
            let activeRecording = app.staticTexts["Recording in Progress"].firstMatch
            let heading = app.cells.containing(.staticText, identifier: "liveGuide.standalone.programHeading").firstMatch

            func openChoices() {
                focusAction(recordSeries)
                remote.press(.select)
                XCTAssertTrue(newOnlyChoice.waitForExistence(timeout: 8), app.debugDescription)
                XCTAssertTrue(allChoice.exists && notRecordedChoice.exists, app.debugDescription)
            }

            func selectEpisodeChoice(_ choice: XCUIElement) {
                XCTAssertTrue(choice.exists, app.debugDescription)
                func choiceHasFocus() -> Bool {
                    let buttons = app.buttons.matching(NSPredicate(format: "label == %@", choice.label))
                    return buttons.allElementsBoundByIndex.contains { $0.hasFocus && $0.frame == choice.frame }
                }
                for _ in 0..<6 where !choiceHasFocus() { remote.press(.down) }
                for _ in 0..<6 where !choiceHasFocus() { remote.press(.up) }
                XCTAssertTrue(choiceHasFocus(), app.debugDescription)
                remote.press(.select)
                XCTAssertTrue(choice.waitForNonExistence(timeout: 8), app.debugDescription)
            }

            func expectSeries(scheduled: Bool) {
                XCTAssertTrue(cancelSeries.waitForExistence(timeout: 10), app.debugDescription)
                XCTAssertFalse(recordSeries.exists, app.debugDescription)
                XCTAssertTrue(settings.exists, app.debugDescription)
                if scheduled {
                    XCTAssertTrue(cancelSingle.exists, app.debugDescription)
                    XCTAssertFalse(skipStatus.exists, app.debugDescription)
                    if forCurrentAiring {
                        XCTAssertTrue(activeRecording.waitForExistence(timeout: 10), app.debugDescription)
                    }
                } else {
                    XCTAssertTrue(skipStatus.waitForExistence(timeout: 8), app.debugDescription)
                    XCTAssertTrue(record.exists, app.debugDescription)
                    XCTAssertFalse(cancelSingle.exists, app.debugDescription)
                }
            }

            func verifyCreation(_ airing: Stock.Airing, count: Int, newOnly: Bool, skipRecorded: Bool,
                                scheduled: Bool, details: XCUIElement) async throws {
                expectSeries(scheduled: scheduled)
                XCTAssertTrue(details.exists, app.debugDescription)
                if forCurrentAiring {
                    let focused = NSPredicate { _, _ in
                        self.hasFocus(heading) || heading.staticTexts.allElementsBoundByIndex.contains(where: \.hasFocus)
                    }
                    XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: focused, object: nil)],
                                                  timeout: 8), .completed, app.debugDescription)
                }
                back(details, to: airing)
                var state = try await receipt()
                func sawGuideRefresh(_ snapshot: Receipt) -> Bool {
                    snapshot.recordingReads?.contains {
                        $0.path == "/LiveTv/Programs" && $0.afterWrites == count && $0.authorized && $0.status == 200
                    } == true
                }
                for _ in 0..<30 where !sawGuideRefresh(state) {
                    try await Task.sleep(for: .milliseconds(200))
                    state = try await receipt()
                }
                XCTAssertTrue(sawGuideRefresh(state))
                XCTAssertEqual(state.writes.count, count)
                XCTAssertEqual(state.creations?.count, count)
                let write = try XCTUnwrap(state.creations?.last)
                XCTAssertEqual(write.program, airing.program)
                XCTAssertTrue(write.status == 204 && write.authorized)
                XCTAssertEqual(write.newOnly, newOnly)
                XCTAssertEqual(write.skipRecorded, skipRecorded)
                XCTAssertTrue(state.playback.isEmpty)
                let path = "/LiveTv/Programs/" + airing.program
                let reads = try XCTUnwrap(state.recordingReads).filter { $0.authorized && $0.status == 200 }
                let beforeReadPaths = Set(reads.filter { $0.afterWrites == count - 1 }.map(\.path))
                XCTAssertTrue(Set(["/Users/Me", "/LiveTv/Timers/Defaults", path]).isSubset(of: beforeReadPaths))
                let afterReadPaths = reads.filter { $0.afterWrites == count }.map(\.path)
                XCTAssertTrue(afterReadPaths.contains(path))
                XCTAssertTrue(afterReadPaths.contains { $0.hasPrefix("/LiveTv/SeriesTimers/") })
                let reopened = open(airing)
                expectSeries(scheduled: scheduled)
                back(reopened, to: airing)
            }

            if forCurrentAiring {
                let initialRail = guide.buttons["liveGuide.channel." + createNew.channelID].firstMatch
                XCTAssertTrue(initialRail.waitForExistence(timeout: 8), app.debugDescription)
            }
            focus(createNew, moving: .right)
            let initial = open(createNew)
            XCTAssertTrue(recordSeries.exists && record.exists, app.debugDescription)
            XCTAssertFalse(cancelSeries.exists || cancelSingle.exists || settings.exists, app.debugDescription)
            openChoices()
            remote.press(.menu)
            XCTAssertTrue(newOnlyChoice.waitForNonExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(initial.exists && recordSeries.exists, app.debugDescription)
            back(initial, to: createNew)
            let passive = try await receipt()
            XCTAssertTrue(passive.writes.isEmpty && passive.playback.isEmpty)
            XCTAssertFalse(try XCTUnwrap(passive.recordingReads).contains { $0.path == "/LiveTv/Timers/Defaults" })

            let newDetails = open(createNew)
            _ = try await receipt("deny-program", method: "POST")
            openChoices()
            selectEpisodeChoice(newOnlyChoice)
            let refused = app.alerts["Recording"]
            XCTAssertTrue(refused.waitForExistence(timeout: 8), app.debugDescription)
            expectFocus(refused.buttons["OK"].firstMatch)
            remote.press(.select)
            XCTAssertTrue(refused.waitForNonExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(newDetails.exists && recordSeries.exists, app.debugDescription)
            XCTAssertFalse(cancelSeries.exists, app.debugDescription)
            let denied = try await receipt()
            XCTAssertTrue(denied.writes.isEmpty && denied.playback.isEmpty)
            XCTAssertTrue(try XCTUnwrap(denied.recordingReads).contains {
                $0.path == "/LiveTv/Programs/" + createNew.program && $0.status == 403 && $0.authorized
            })

            _ = try await receipt("allow-program", method: "POST")
            openChoices()
            selectEpisodeChoice(newOnlyChoice)
            try await verifyCreation(createNew, count: 1, newOnly: true, skipRecorded: true, scheduled: false, details: newDetails)

            focus(createAll, moving: .right)
            let allDetails = open(createAll)
            XCTAssertFalse(cancelSingle.exists, app.debugDescription)
            openChoices()
            selectEpisodeChoice(allChoice)
            try await verifyCreation(createAll, count: 2, newOnly: false, skipRecorded: false, scheduled: true, details: allDetails)

            focus(createNotRecorded, moving: .right, offscreenChannelDirection: .up)
            let notRecordedDetails = open(createNotRecorded)
            XCTAssertTrue(cancelSingle.waitForExistence(timeout: 8), app.debugDescription)
            if forCurrentAiring {
                XCTAssertTrue(activeRecording.exists, app.debugDescription)
            }
            XCTAssertFalse(cancelSeries.exists, app.debugDescription)
            openChoices()
            selectEpisodeChoice(notRecordedChoice)
            try await verifyCreation(createNotRecorded, count: 3, newOnly: false, skipRecorded: true, scheduled: true,
                                     details: notRecordedDetails)
            focus(stock.single, moving: .right)
            let unrelated = open(stock.single)
            XCTAssertTrue(cancelSingle.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertFalse(cancelSeries.exists, app.debugDescription)
            back(unrelated, to: stock.single)
            focus(stock.other, moving: .left)
            let otherRule = open(stock.other)
            XCTAssertTrue(cancelSeries.waitForExistence(timeout: 8), app.debugDescription)
            back(otherRule, to: stock.other)
            let final = try await receipt()
            XCTAssertEqual(final.writes.count, 3)
            XCTAssertTrue(final.playback.isEmpty)
            return
        }

        let recordingAiring = scenario == .recordOrdinary ? try XCTUnwrap(stock.ordinary) : stock.selected
        focus(recordingAiring, moving: .right)
        if scenario == .edit {
            let settingsBar = app.navigationBars["Series Settings"]
            let episodes = element("dvr.series.episodes", in: app)
            let save = element("dvr.series.save", in: app)
            let saveRow = app.cells["Save"].firstMatch

            func selectSave() {
                XCTAssertTrue(save.waitForExistence(timeout: 8), app.debugDescription)
                XCTAssertTrue(save.isEnabled, app.debugDescription)
                focusAction(saveRow)
                remote.press(.select)
            }

            func changeEpisodes(from original: String, to desired: String) {
                focusAction(settings)
                remote.press(.select)
                XCTAssertTrue(settingsBar.waitForExistence(timeout: 8), app.debugDescription)
                XCTAssertTrue(episodes.waitForExistence(timeout: 8), app.debugDescription)
                XCTAssertTrue(episodes.label.contains(original)
                              || (episodes.value as? String)?.contains(original) == true, episodes.debugDescription)
                XCTAssertTrue(save.exists && !save.isEnabled, app.debugDescription)
                let episodesRow = app.cells.matching(NSPredicate(format: "label BEGINSWITH %@", "Episodes")).firstMatch
                focusAction(episodesRow.exists ? episodesRow : episodes)
                remote.press(.select)
                let options = app.buttons.matching(NSPredicate(format: "label == %@", desired))
                let option = options.firstMatch
                XCTAssertTrue(option.waitForExistence(timeout: 8), app.debugDescription)
                func hasOptionFocus() -> Bool {
                    options.allElementsBoundByIndex.contains { $0.hasFocus && $0.frame == option.frame }
                }
                for _ in 0..<6 where !hasOptionFocus() { remote.press(.down) }
                for _ in 0..<6 where !hasOptionFocus() { remote.press(.up) }
                XCTAssertTrue(hasOptionFocus(), app.debugDescription)
                remote.press(.select)
                XCTAssertTrue(option.waitForNonExistence(timeout: 8), app.debugDescription)
                XCTAssertTrue(settingsBar.exists, app.debugDescription)
                XCTAssertTrue(episodes.label.contains(desired)
                              || (episodes.value as? String)?.contains(desired) == true, episodes.debugDescription)
                XCTAssertTrue(save.isEnabled, app.debugDescription)
            }

            func expectSchedule(_ scheduled: Bool) {
                if scheduled {
                    XCTAssertTrue(cancelSingle.waitForExistence(timeout: 10), app.debugDescription)
                    XCTAssertFalse(skipStatus.exists || record.exists, app.debugDescription)
                } else {
                    XCTAssertTrue(skipStatus.waitForExistence(timeout: 10), app.debugDescription)
                    XCTAssertTrue(record.exists, app.debugDescription)
                    XCTAssertFalse(cancelSingle.exists, app.debugDescription)
                }
                XCTAssertTrue(settings.exists && cancelSeries.exists, app.debugDescription)
            }

            func expectVerified(_ count: Int, newOnly: Bool) async throws {
                var state = try await receipt()
                func sawGuideRefresh(_ receipt: Receipt) -> Bool {
                    receipt.guideReads?.contains {
                        $0.path == "/LiveTv/Programs" && $0.afterEdits == count
                            && $0.authorized && $0.status == 200
                    } == true
                }
                for _ in 0..<30 where !sawGuideRefresh(state) {
                    try await Task.sleep(for: .milliseconds(200))
                    state = try await receipt()
                }
                XCTAssertTrue(sawGuideRefresh(state))
                let edits = try XCTUnwrap(state.edits)
                XCTAssertEqual(edits.count, count)
                let edit = try XCTUnwrap(edits.last)
                XCTAssertEqual(edit.path, rulePath)
                XCTAssertEqual(edit.status, 204)
                XCTAssertTrue(edit.authorized)
                XCTAssertEqual(edit.newOnly, newOnly)
                XCTAssertEqual(state.writes.count, count)
                XCTAssertTrue(state.playback.isEmpty)
                let reads = try XCTUnwrap(state.guideReads).filter {
                    $0.afterEdits == count && $0.authorized && $0.status == 200
                }
                XCTAssertTrue(reads.contains { $0.path == rulePath })
                XCTAssertTrue(reads.contains { $0.path == programPath })
            }

            let selected = open(stock.selected)
            expectSchedule(false)
            changeEpisodes(from: "New Episodes Only", to: "All Episodes")
            remote.press(.menu)
            XCTAssertTrue(settingsBar.waitForNonExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(selected.exists, app.debugDescription)
            expectSchedule(false)
            let abandoned = try await receipt()
            XCTAssertTrue(abandoned.writes.isEmpty && abandoned.playback.isEmpty)

            changeEpisodes(from: "New Episodes Only", to: "All Episodes")
            _ = try await receipt("deny-program", method: "POST")
            selectSave()
            let refused = app.alerts["Series Recording"]
            XCTAssertTrue(refused.waitForExistence(timeout: 8), app.debugDescription)
            expectFocus(refused.buttons["OK"].firstMatch)
            remote.press(.select)
            XCTAssertTrue(refused.waitForNonExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(settingsBar.exists && save.isEnabled, app.debugDescription)
            let denied = try await receipt()
            XCTAssertTrue(denied.writes.isEmpty && denied.playback.isEmpty)
            XCTAssertTrue(denied.reads.contains { $0.path == programPath && $0.status == 403 && $0.authorized })

            _ = try await receipt("allow-program", method: "POST")
            selectSave()
            XCTAssertTrue(settingsBar.waitForNonExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(selected.exists, app.debugDescription)
            expectSchedule(true)
            back(selected, to: stock.selected)
            try await expectVerified(1, newOnly: false)

            let refreshed = open(stock.selected)
            expectSchedule(true)
            changeEpisodes(from: "All Episodes", to: "New Episodes Only")
            selectSave()
            XCTAssertTrue(settingsBar.waitForNonExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(refreshed.exists, app.debugDescription)
            expectSchedule(false)
            back(refreshed, to: stock.selected)
            try await expectVerified(2, newOnly: true)

            let reopened = open(stock.selected)
            expectSchedule(false)
            back(reopened, to: stock.selected)
            focus(stock.sibling, moving: .left)
            let premiere = open(stock.sibling)
            expectSchedule(true)
            back(premiere, to: stock.sibling)
            focus(stock.other, moving: .right)
            let related = open(stock.other)
            expectSchedule(true)
            back(related, to: stock.other)
            focus(stock.single, moving: .right)
            let oneTime = open(stock.single)
            XCTAssertTrue(cancelSingle.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertFalse(cancelSeries.exists || skipStatus.exists, app.debugDescription)
            back(oneTime, to: stock.single)
            let final = try await receipt()
            XCTAssertEqual(final.writes.count, 2)
            XCTAssertTrue(final.playback.isEmpty)
            return
        }

        if scenario == .recordSkipped || scenario == .recordOrdinary {
            let linkedSeries = scenario == .recordSkipped
            let selectedProgramPath = "/LiveTv/Programs/" + recordingAiring.program
            let defaultsPath = "/LiveTv/Timers/Defaults"

            func expectRecordingState(scheduled: Bool) {
                if scheduled {
                    XCTAssertTrue(cancelSingle.waitForExistence(timeout: 10), app.debugDescription)
                    XCTAssertFalse(skipStatus.exists || record.exists, app.debugDescription)
                } else {
                    XCTAssertTrue(record.waitForExistence(timeout: 8), app.debugDescription)
                    XCTAssertFalse(cancelSingle.exists, app.debugDescription)
                    if linkedSeries {
                        XCTAssertTrue(skipStatus.waitForExistence(timeout: 8), app.debugDescription)
                    } else {
                        XCTAssertFalse(skipStatus.exists, app.debugDescription)
                    }
                }
                XCTAssertEqual(settings.exists, linkedSeries, app.debugDescription)
                XCTAssertEqual(cancelSeries.exists, linkedSeries, app.debugDescription)
            }

            let selected = open(recordingAiring)
            expectRecordingState(scheduled: false)
            let before = try await receipt()
            XCTAssertTrue(before.writes.isEmpty && before.playback.isEmpty)
            XCTAssertFalse(try XCTUnwrap(before.recordingReads).contains { $0.path == defaultsPath })
            back(selected, to: recordingAiring)

            let details = open(recordingAiring)
            expectRecordingState(scheduled: false)
            _ = try await receipt("deny-program", method: "POST")
            focusAction(record)
            remote.press(.select)
            let refused = app.alerts["Recording"]
            XCTAssertTrue(refused.waitForExistence(timeout: 8), app.debugDescription)
            expectFocus(refused.buttons["OK"].firstMatch)
            remote.press(.select)
            XCTAssertTrue(refused.waitForNonExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(details.exists, app.debugDescription)
            expectRecordingState(scheduled: false)
            let denied = try await receipt()
            XCTAssertTrue(denied.writes.isEmpty && denied.playback.isEmpty)
            XCTAssertTrue(try XCTUnwrap(denied.recordingReads).contains {
                $0.path == selectedProgramPath && $0.status == 403 && $0.authorized
            })

            _ = try await receipt("allow-program", method: "POST")
            focusAction(record)
            remote.press(.select)
            XCTAssertTrue(details.exists, app.debugDescription)
            expectRecordingState(scheduled: true)
            let scheduled = try await receipt()
            let reactivations = try XCTUnwrap(scheduled.reactivations)
            XCTAssertEqual(reactivations.count, 1)
            let write = try XCTUnwrap(reactivations.first)
            XCTAssertEqual(write.program, recordingAiring.program)
            XCTAssertTrue(write.status == 204 && write.authorized)
            XCTAssertEqual(scheduled.writes.count, 1)
            XCTAssertTrue(scheduled.playback.isEmpty)
            let actionReads = try XCTUnwrap(scheduled.recordingReads).dropFirst(try XCTUnwrap(denied.recordingReads).count)
            let authorizedReads = actionReads.filter { $0.authorized && $0.status == 200 }
            let prewritePaths = Set(authorizedReads.filter { $0.afterWrites == 0 }.map(\.path))
            XCTAssertTrue(Set(["/Users/Me", defaultsPath, selectedProgramPath]).isSubset(of: prewritePaths))
            let postwrite = authorizedReads.filter { $0.afterWrites == 1 }.map(\.path)
            XCTAssertTrue(postwrite.contains(selectedProgramPath))
            if linkedSeries {
                let timerID = try XCTUnwrap(recordingAiring.excludedTimer)
                XCTAssertTrue(prewritePaths.contains(rulePath))
                XCTAssertTrue(Set([rulePath, "/LiveTv/Timers/" + timerID]).isSubset(of: Set(postwrite)))
            } else {
                XCTAssertEqual(postwrite.filter { $0.hasPrefix("/LiveTv/Timers/") && $0 != defaultsPath }.count, 1)
                XCTAssertFalse(actionReads.contains { $0.path.hasPrefix("/LiveTv/SeriesTimers/") })
            }

            back(details, to: recordingAiring)
            var refreshed = try await receipt()
            func sawGuideRefresh(_ snapshot: Receipt) -> Bool {
                snapshot.recordingReads?.contains {
                    $0.path == "/LiveTv/Programs" && $0.afterWrites == 1 && $0.authorized && $0.status == 200
                } == true
            }
            for _ in 0..<30 where !sawGuideRefresh(refreshed) {
                try await Task.sleep(for: .milliseconds(200))
                refreshed = try await receipt()
            }
            XCTAssertTrue(sawGuideRefresh(refreshed))
            let reopened = open(recordingAiring)
            expectRecordingState(scheduled: true)
            back(reopened, to: recordingAiring)
            focus(stock.sibling, moving: .left)
            let siblingAfter = open(stock.sibling)
            XCTAssertTrue(cancelSingle.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertFalse(skipStatus.exists, app.debugDescription)
            back(siblingAfter, to: stock.sibling)
            focus(stock.other, moving: .right)
            let otherAfter = open(stock.other)
            XCTAssertTrue(cancelSingle.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(cancelSeries.exists, app.debugDescription)
            back(otherAfter, to: stock.other)
            focus(stock.single, moving: .right)
            let singleAfter = open(stock.single)
            XCTAssertTrue(cancelSingle.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertFalse(cancelSeries.exists, app.debugDescription)
            back(singleAfter, to: stock.single)
            let final = try await receipt()
            XCTAssertEqual(final.writes.count, 1)
            XCTAssertTrue(final.playback.isEmpty)
            return
        }

        if skipped {
            try await expectUnavailableBadge("deny-current", status: 403)
            try await expectUnavailableBadge("mismatch-current", status: 200, mismatched: true)
        }

        let selected = open(stock.selected)
        XCTAssertTrue(cancelSeries.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(cancelSingle.exists, !skipped, app.debugDescription)
        XCTAssertTrue(settings.exists, app.debugDescription)
        if skipped {
            XCTAssertTrue(skipStatus.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertEqual(skipStatus.label, "The series recording will skip this airing")
            focusAction(record)
            focusAction(settings)
            remote.press(.select)
            let settingsBar = app.navigationBars["Series Settings"]
            XCTAssertTrue(settingsBar.waitForExistence(timeout: 8), app.debugDescription)
            let episodes = element("dvr.series.episodes", in: app)
            XCTAssertTrue(episodes.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(episodes.label.contains("New Episodes Only")
                          || (episodes.value as? String)?.contains("New Episodes Only") == true,
                          episodes.debugDescription)
            remote.press(.menu)
            XCTAssertTrue(settingsBar.waitForNonExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(selected.exists, app.debugDescription)
            XCTAssertTrue(skipStatus.waitForExistence(timeout: 8), app.debugDescription)
        }
        let initial = try await receipt()
        if skipped {
            XCTAssertTrue(initial.reads.contains { $0.path == rulePath && $0.status == 200 && $0.authorized
                && $0.mismatched != true })
            XCTAssertTrue(initial.reads.contains { $0.path == programPath && $0.status == 200 && $0.authorized })
        }
        openConfirmation()
        remote.press(.menu)
        XCTAssertTrue(confirm.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(cancelSeries.exists && selected.exists, app.debugDescription)
        let dismissed = try await receipt()
        XCTAssertFalse(dismissed.reads.dropFirst(initial.reads.count).contains { $0.path == rulePath })
        XCTAssertTrue(dismissed.writes.isEmpty && dismissed.playback.isEmpty)
        back(selected, to: stock.selected)

        let deniedDetails = open(stock.selected)
        _ = try await receipt("deny-current", method: "POST")
        openConfirmation()
        confirmCancellation()
        let refusal = app.alerts["Recording"]
        XCTAssertTrue(refusal.waitForExistence(timeout: 8), app.debugDescription)
        expectFocus(refusal.buttons["OK"].firstMatch)
        remote.press(.select)
        XCTAssertTrue(refusal.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(cancelSeries.exists, app.debugDescription)
        XCTAssertEqual(cancelSingle.exists, !skipped, app.debugDescription)
        let denied = try await receipt()
        XCTAssertTrue(denied.reads.dropFirst(dismissed.reads.count).contains {
            $0.path == rulePath && $0.status == 403 && $0.authorized
        })
        XCTAssertTrue(denied.writes.isEmpty && denied.playback.isEmpty)

        _ = try await receipt("allow-current", method: "POST")
        openConfirmation()
        confirmCancellation()
        XCTAssertTrue(cancelSeries.waitForNonExistence(timeout: 12), app.debugDescription)
        XCTAssertTrue(deniedDetails.exists, app.debugDescription)
        XCTAssertFalse(settings.exists || skipStatus.exists, app.debugDescription)
        XCTAssertFalse(cancelSingle.exists, app.debugDescription)
        XCTAssertTrue(app.cells["Record Series"].firstMatch.exists, app.debugDescription)
        let saved = try await receipt()
        XCTAssertEqual(saved.writes.count, 1)
        let write = try XCTUnwrap(saved.writes.first)
        XCTAssertEqual(write.method, "DELETE")
        XCTAssertEqual(write.path, rulePath)
        XCTAssertEqual(write.status, 204)
        XCTAssertTrue(write.authorized && saved.playback.isEmpty)
        let reads = saved.reads.dropFirst(denied.reads.count)
        XCTAssertTrue(reads.contains { $0.path == "/Users/Me" && $0.authorized && $0.status == 200 })
        XCTAssertEqual(reads.filter { $0.path == rulePath && $0.authorized }.map(\.status), [200, 404])
        XCTAssertEqual(reads.filter { $0.path == programPath && $0.authorized && $0.status == 200 }.count, 2)
        back(deniedDetails, to: stock.selected)

        let selectedAgain = open(stock.selected)
        XCTAssertFalse(cancelSeries.exists || cancelSingle.exists, app.debugDescription)
        back(selectedAgain, to: stock.selected)
        focus(stock.sibling, moving: .left)
        let sibling = open(stock.sibling)
        XCTAssertFalse(cancelSeries.exists || cancelSingle.exists, app.debugDescription)
        back(sibling, to: stock.sibling)
        focus(stock.other, moving: .right)
        let other = open(stock.other)
        XCTAssertTrue(cancelSeries.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(cancelSingle.exists, app.debugDescription)
        back(other, to: stock.other)
        focus(stock.single, moving: .right)
        let single = open(stock.single)
        XCTAssertTrue(cancelSingle.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(cancelSeries.exists, app.debugDescription)
        back(single, to: stock.single)

        let finished = try await receipt()
        XCTAssertEqual(finished.writes.count, 1)
        XCTAssertTrue(finished.playback.isEmpty)
    }

    // The pinned Guide offers the live channel even from an upcoming or ended airing.
    @MainActor
    func testSiriRemoteStockJellyfinStandaloneGuideRemembersOnlyTheLastPlayingChannel() async throws {
        struct Fixture: Decodable {
            let selected: String
            let neighbor: String
            let viewer: String
            let peer: String
            let peerName: String
        }
        struct Receipt: Decodable {
            struct Read: Decodable {
                let path: String
                let viewer: String?
                let status: Int
                let authorized: Bool
            }
            struct Prepare: Decodable {
                let item: String
            }
            struct Event: Decodable {
                let phase: String
                let status: Int
                let item: String?
                let session: String?
                let source: String?
                let tuner: String?
                let ticks: Int64?
                let authorized: Bool
            }
            let viewerReads: [Read]
            let events: [Event]
            let segments: Int
            let prepares: [Prepare]
            let recordingWrites: Int
            let favoriteWrites: Int
        }

        let env = ProcessInfo.processInfo.environment
        guard let url = env["MOONFIN_STANDALONE_GUIDE_WATCH_URL"].flatMap(URL.init(string:)), url.host == "127.0.0.1",
              let key = env["MOONFIN_STANDALONE_GUIDE_WATCH_KEY"],
              let raw = env["MOONFIN_STANDALONE_GUIDE_WATCH_AIRINGS"] else {
            throw XCTSkip("Run with the disposable stock Jellyfin Apple TV last-tuned Guide fixture.")
        }
        let stock = try JSONDecoder().decode(Fixture.self, from: Data(raw.utf8))

        func receipt(_ phase: String = "state", method: String = "GET") async throws -> Receipt {
            var request = URLRequest(url: url.appending(path: "fixture/" + phase))
            request.httpMethod = method
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }

        continueAfterFailure = false
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        let guide = app.scrollViews["liveGuide.standalone.schedule"]
        let channel = guide.buttons["liveGuide.channel." + stock.selected]
        let neighbor = guide.buttons["liveGuide.channel." + stock.neighbor]
        let launch = app.cells["Program Guide"].firstMatch
        let all = app.buttons["liveGuide.tvFilter.all"]
        let favorites = app.buttons["liveGuide.tvFilter.favorites"]
        let close = element("playback-close", in: app)

        func expectFocus(_ cell: XCUIElement, timeout: TimeInterval = 8) {
            let focus = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in self.hasFocus(cell) }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [focus], timeout: timeout), .completed, app.debugDescription)
        }

        func reenterGuide() {
            remote.press(.menu)
            XCTAssertTrue(guide.waitForNonExistence(timeout: 8), app.debugDescription)
            expectFocus(launch)
            remote.press(.select)
            XCTAssertTrue(guide.waitForExistence(timeout: 10), app.debugDescription)
        }

        func switchToPeer() {
            remote.press(.menu)
            XCTAssertTrue(launch.waitForExistence(timeout: 8), app.debugDescription)
            remote.press(.menu)
            XCTAssertTrue(launch.waitForNonExistence(timeout: 8), app.debugDescription)
            let homeTab = app.tabBars.buttons["Home"].firstMatch
            let librariesTab = app.tabBars.buttons["Libraries"].firstMatch
            for _ in 0..<7 where !hasFocus(librariesTab) && !hasFocus(homeTab) { remote.press(.up) }
            if !hasFocus(homeTab) { remote.press(.left) }
            expectFocus(homeTab)
            let home = app.navigationBars["Home"].firstMatch
            if !home.exists { remote.press(.select) }
            let account = home.buttons["Switch or Add Account"].firstMatch
            let watchTogether = home.buttons["Watch Together"].firstMatch
            XCTAssertTrue(account.waitForExistence(timeout: 8), app.debugDescription)
            for _ in 0..<10 where !hasFocus(account) {
                if hasFocus(watchTogether) { remote.press(.left) }
                else if hasFocus(homeTab) { remote.press(.down) }
                else { remote.press(.up) }
            }
            expectFocus(account)
            remote.press(.select)
            let picker = app.navigationBars["Connect to a Server"].firstMatch
            XCTAssertTrue(picker.waitForExistence(timeout: 8), app.debugDescription)
            let peerName = NSPredicate(format: "label BEGINSWITH %@", stock.peerName + ",")
            let peerRow = app.cells.matching(peerName).firstMatch
            XCTAssertTrue(peerRow.waitForExistence(timeout: 8), app.debugDescription)
            func peerFocused() -> Bool {
                hasFocus(peerRow) || peerRow.otherElements.allElementsBoundByIndex.contains(where: \.hasFocus)
                    || peerRow.buttons.allElementsBoundByIndex.contains(where: hasFocus)
            }
            for _ in 0..<10 where !peerFocused() { remote.press(.up) }
            for _ in 0..<8 where !peerFocused() { remote.press(.down) }
            XCTAssertTrue(peerFocused(), app.debugDescription)
            remote.press(.select)
            XCTAssertTrue(picker.waitForNonExistence(timeout: 10) && home.exists, app.debugDescription)
        }

        app.launch()
        defer { app.terminate() }
        openStandaloneProgramGuide(in: app, with: remote)
        XCTAssertTrue(channel.waitForExistence(timeout: 10) && neighbor.exists, app.debugDescription)
        XCTAssertLessThan(neighbor.frame.minY, channel.frame.minY)
        focusGuideChannel(channel, in: app, with: remote)
        remote.press(.select)
        XCTAssertTrue(close.waitForExistence(timeout: 25), app.debugDescription)
        var playing = try await receipt()
        func positivePlayback(_ value: Receipt) -> Bool {
            value.segments > 0 && value.events.contains {
                $0.phase == "progress" && $0.item == stock.selected && ($0.ticks ?? 0) > 0 && $0.authorized
            }
        }
        for _ in 0..<110 where !positivePlayback(playing) {
            try await Task.sleep(for: .milliseconds(300))
            playing = try await receipt()
        }
        XCTAssertTrue(positivePlayback(playing), "The exact channel must establish a positive playback clock.")
        let start = try XCTUnwrap(playing.events.first { $0.phase == "start" })
        XCTAssertEqual(start.item, stock.selected)
        XCTAssertTrue(start.authorized && (200..<300).contains(start.status))
        XCTAssertNotNil(start.session)
        XCTAssertNotNil(start.source)
        XCTAssertNotNil(start.tuner)

        remote.press(.menu)
        XCTAssertTrue(close.waitForNonExistence(timeout: 12) && guide.exists, app.debugDescription)
        expectFocus(channel)
        var stopped = try await receipt()
        for _ in 0..<60 where !stopped.events.contains(where: { $0.phase == "close" }) {
            try await Task.sleep(for: .milliseconds(200))
            stopped = try await receipt()
        }
        let lifecycle = stopped.events.filter { $0.phase != "progress" }
        XCTAssertEqual(lifecycle.map(\.phase), ["start", "stop", "close"])
        let stop = try XCTUnwrap(lifecycle.first { $0.phase == "stop" })
        let release = try XCTUnwrap(lifecycle.first { $0.phase == "close" })
        XCTAssertEqual(stop.session, start.session)
        XCTAssertEqual(stop.source, start.source)
        XCTAssertEqual(stop.item, start.item)
        XCTAssertEqual(release.tuner, start.tuner)
        XCTAssertTrue(stop.authorized && release.authorized && (200..<300).contains(stop.status)
                      && (200..<300).contains(release.status))

        reenterGuide()
        expectFocus(channel)
        XCTAssertTrue(all.isSelected && neighbor.exists, app.debugDescription)

        app.terminate()
        app.launch()
        openStandaloneProgramGuide(in: app, with: remote)
        expectFocus(channel)
        selectStandaloneGuideFavorites(from: channel, in: app, with: remote)
        XCTAssertTrue(favorites.isSelected && neighbor.waitForExistence(timeout: 10) && !channel.exists, app.debugDescription)
        focusGuideChannel(neighbor, in: app, with: remote)
        let beforeRefusal = try await receipt()
        _ = try await receipt("deny-channel", method: "POST")
        remote.press(.select)
        let refused = app.alerts["Live TV Channel"]
        XCTAssertTrue(refused.waitForExistence(timeout: 8), app.debugDescription)
        expectFocus(refused.buttons["OK"].firstMatch)
        remote.press(.select)
        XCTAssertTrue(refused.waitForNonExistence(timeout: 8), app.debugDescription)
        let denied = try await receipt()
        XCTAssertEqual(denied.prepares.count, beforeRefusal.prepares.count)
        XCTAssertEqual(denied.events.count, beforeRefusal.events.count)
        XCTAssertEqual(denied.segments, beforeRefusal.segments)
        XCTAssertTrue(denied.viewerReads.dropFirst(beforeRefusal.viewerReads.count).contains {
            $0.path == "/LiveTv/Channels" && $0.viewer == stock.viewer && $0.status == 403 && $0.authorized
        })

        reenterGuide()
        expectFocus(channel)
        switchToPeer()
        openStandaloneProgramGuide(in: app, with: remote)
        XCTAssertTrue(neighbor.waitForExistence(timeout: 10) && channel.exists && all.isSelected, app.debugDescription)
        XCTAssertFalse(hasFocus(channel), "The same channel IDs under another viewer must not inherit owner focus.")
        focusGuideChannel(neighbor, in: app, with: remote)
        let finished = try await receipt()
        XCTAssertTrue(finished.viewerReads.contains {
            $0.viewer == stock.peer && $0.authorized && $0.status == 200
        })
        XCTAssertEqual(finished.events.filter { $0.phase != "progress" }.map(\.phase), ["start", "stop", "close"])
        XCTAssertEqual(finished.prepares.count, stopped.prepares.count)
        XCTAssertEqual(finished.favoriteWrites, 0)
        XCTAssertEqual(finished.recordingWrites, 0)
    }

    func testSiriRemoteStockJellyfinStandaloneGuideWatchesTheSelectedAiringsLiveChannel() async throws {
        struct Fixture: Decodable {
            let selected: String
            let neighbor: String
            let viewer: String
            let channel: String
            let current: String
            let future: String
            let past: String
        }

        struct Receipt: Decodable {
            struct ChannelRead: Decodable {
                let path: String
                let viewer: String?
                let status: Int
                let authorized: Bool
            }

            struct Prepare: Decodable {
                let item: String
                let status: Int
                let authorized: Bool
            }

            struct Event: Decodable {
                let phase: String
                let status: Int
                let item: String?
                let session: String?
                let source: String?
                let tuner: String?
                let authorized: Bool
            }

            struct Window: Decodable, Equatable {
                let start: String
                let end: String
            }

            let reads: [ChannelRead]
            let prepares: [Prepare]
            let guide: [Window]
            let events: [Event]
            let segments: Int
            let recordingWrites: Int
        }

        let env = ProcessInfo.processInfo.environment
        guard let url = env["MOONFIN_STANDALONE_GUIDE_WATCH_URL"].flatMap(URL.init(string:)), url.host == "127.0.0.1",
              let key = env["MOONFIN_STANDALONE_GUIDE_WATCH_KEY"],
              let raw = env["MOONFIN_STANDALONE_GUIDE_WATCH_AIRINGS"] else {
            throw XCTSkip("Run with the disposable stock Jellyfin Apple TV standalone Guide Watch Channel fixture.")
        }
        let stock = try JSONDecoder().decode(Fixture.self, from: Data(raw.utf8))
        let channelPath = "/LiveTv/Channels/" + stock.selected

        func receipt(_ phase: String = "state", method: String = "GET") async throws -> Receipt {
            var request = URLRequest(url: url.appending(path: "fixture/" + phase))
            request.httpMethod = method
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }

        continueAfterFailure = false
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launch()
        defer { app.terminate() }
        openStandaloneProgramGuide(in: app, with: remote)

        let guide = app.scrollViews["liveGuide.standalone.schedule"]
        let channel = guide.buttons["liveGuide.channel." + stock.selected]
        let neighbor = guide.buttons["liveGuide.channel." + stock.neighbor]
        let all = app.buttons["liveGuide.tvFilter.all"]
        let favorites = app.buttons["liveGuide.tvFilter.favorites"]
        let calendar = app.buttons["liveGuide.standalone.date"]
        let earlier = app.buttons["Earlier"]
        let now = app.buttons["Now"]
        let windowControls = [earlier, calendar, now, app.buttons["Later"], app.buttons["liveGuide.standalone.recordings"]]
        let watch = element("liveGuide.standalone.watchChannel", in: app)
        let close = element("playback-close", in: app)

        func expectFocus(_ target: XCUIElement) {
            let expectation = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in self.hasFocus(target) }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: 8), .completed, app.debugDescription)
        }

        func card(_ name: String) -> XCUIElement { guide.buttons[name + ", " + stock.channel].firstMatch }

        func alignChannel() {
            if hasFocus(channel) { return }
            if windowControls.contains(where: hasFocus) {
                remote.press(.up)
                for _ in 0..<8 where !hasFocus(all) && !hasFocus(favorites) { remote.press(.left) }
            }
            focusGuideChannel(channel, in: app, with: remote)
        }

        func focusCard(_ name: String) {
            let airing = card(name)
            if hasFocus(airing) { return }
            alignChannel()
            for _ in 0..<8 where !hasFocus(airing) { remote.press(.right) }
            expectFocus(airing)
        }

        func shiftWindow(to control: XCUIElement) {
            for _ in 0..<7 where !hasFocus(channel) { remote.press(.left) }
            expectFocus(channel)
            for _ in 0..<5 where !windowControls.contains(where: hasFocus) { remote.press(.up) }
            let destination = windowControls.firstIndex(of: control) ?? 0
            for _ in 0..<6 where !hasFocus(control) {
                let current = windowControls.firstIndex(where: hasFocus) ?? 0
                remote.press(current > destination ? .left : .right)
            }
            expectFocus(control)
            remote.press(.select)
        }

        func open(_ name: String, watchLabel: String) -> XCUIElement {
            focusCard(name)
            remote.press(.select)
            let title = app.navigationBars[name].firstMatch
            XCTAssertTrue(title.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(app.cells[watchLabel].firstMatch.waitForExistence(timeout: 8), app.debugDescription)
            return title
        }

        func back(_ detail: XCUIElement, to name: String) {
            remote.press(.menu)
            XCTAssertTrue(detail.waitForNonExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(guide.exists, app.debugDescription)
            expectFocus(card(name))
        }

        func focusWatchChannel() {
            let row = app.cells["Watch Channel Live"].firstMatch
            func canSelectWatch() -> Bool { hasFocus(watch) || hasFocus(row) }
            for _ in 0..<6 where !canSelectWatch() { remote.press(.down) }
            for _ in 0..<6 where !canSelectWatch() { remote.press(.up) }
            XCTAssertTrue(canSelectWatch(), app.debugDescription)
        }

        XCTAssertTrue(channel.waitForExistence(timeout: 10) && neighbor.exists, app.debugDescription)
        let current = open(stock.current, watchLabel: "Watch Live")
        XCTAssertFalse(app.cells["Watch Channel Live"].firstMatch.exists, app.debugDescription)
        back(current, to: stock.current)

        shiftWindow(to: earlier)
        let past = open(stock.past, watchLabel: "Watch Channel Live")
        XCTAssertFalse(app.cells["Watch Live"].firstMatch.exists, app.debugDescription)
        back(past, to: stock.past)

        shiftWindow(to: now)
        alignChannel()
        selectStandaloneGuideFavorites(from: channel, in: app, with: remote)
        XCTAssertTrue(channel.exists && !neighbor.exists && favorites.isSelected, app.debugDescription)
        let date = try XCTUnwrap(calendar.value as? String)
        let future = open(stock.future, watchLabel: "Watch Channel Live")
        let initial = try await receipt()
        XCTAssertTrue(initial.prepares.isEmpty && initial.events.isEmpty && initial.recordingWrites == 0)
        let window = try XCTUnwrap(initial.guide.last)

        _ = try await receipt("deny-channel", method: "POST")
        focusWatchChannel()
        remote.press(.select)
        let refused = app.alerts["Live TV Channel"]
        XCTAssertTrue(refused.waitForExistence(timeout: 8), app.debugDescription)
        expectFocus(refused.buttons["OK"].firstMatch)
        remote.press(.select)
        XCTAssertTrue(refused.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(future.exists && watch.exists && !close.exists, app.debugDescription)
        let denied = try await receipt()
        XCTAssertTrue(denied.prepares.isEmpty && denied.events.isEmpty && denied.segments == 0)
        XCTAssertTrue(denied.reads.dropFirst(initial.reads.count).contains {
            $0.path == channelPath && $0.viewer == stock.viewer && $0.status == 403 && $0.authorized
        })

        _ = try await receipt("allow-channel", method: "POST")
        focusWatchChannel()
        remote.press(.select)
        XCTAssertTrue(close.waitForExistence(timeout: 25), app.debugDescription)
        var playing = try await receipt()
        for _ in 0..<75 where playing.segments == 0 || !playing.events.contains(where: { $0.phase == "start" }) {
            try await Task.sleep(for: .milliseconds(250))
            playing = try await receipt()
        }
        XCTAssertGreaterThan(playing.segments, 0)
        let start = try XCTUnwrap(playing.events.first { $0.phase == "start" })
        XCTAssertEqual(start.item, stock.selected)
        XCTAssertTrue(start.authorized && (200..<300).contains(start.status))
        XCTAssertNotNil(start.session)
        XCTAssertNotNil(start.source)
        XCTAssertNotNil(start.tuner)
        XCTAssertTrue(playing.reads.dropFirst(denied.reads.count).contains {
            $0.path == channelPath && $0.viewer == stock.viewer && $0.status == 200 && $0.authorized
        })
        XCTAssertTrue(playing.prepares.contains {
            $0.item.replacingOccurrences(of: "-", with: "").lowercased() == stock.selected
                && (200..<300).contains($0.status) && $0.authorized
        })

        remote.press(.menu)
        XCTAssertTrue(future.waitForExistence(timeout: 12) && watch.exists, app.debugDescription)
        let returnedWatch = app.cells["Watch Channel Live"].firstMatch
        XCTAssertTrue(returnedWatch.exists, app.debugDescription)
        let watchReturn = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            self.hasFocus(returnedWatch) || self.hasFocus(watch)
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [watchReturn], timeout: 8), .completed, app.debugDescription)
        var finished = try await receipt()
        for _ in 0..<50 where !finished.events.contains(where: { $0.phase == "close" }) {
            try await Task.sleep(for: .milliseconds(200))
            finished = try await receipt()
        }
        let lifecycle = finished.events.filter { $0.phase != "progress" }
        XCTAssertEqual(lifecycle.map(\.phase), ["start", "stop", "close"])
        let stop = try XCTUnwrap(lifecycle.first { $0.phase == "stop" })
        let release = try XCTUnwrap(lifecycle.first { $0.phase == "close" })
        XCTAssertEqual(stop.item, start.item)
        XCTAssertEqual(stop.session, start.session)
        XCTAssertEqual(stop.source, start.source)
        if let tuner = stop.tuner { XCTAssertEqual(tuner, start.tuner) }
        XCTAssertEqual(release.tuner, start.tuner)
        XCTAssertTrue(lifecycle.allSatisfy { $0.authorized && (200..<300).contains($0.status) })

        back(future, to: stock.future)
        XCTAssertTrue(favorites.isSelected && channel.exists && !neighbor.exists, app.debugDescription)
        XCTAssertEqual(calendar.value as? String, date)
        let focusedAiring = app.staticTexts["liveGuide.standalone.focus.title"].firstMatch
        XCTAssertTrue(focusedAiring.wait(for: \.label, toEqual: stock.future, timeout: 8), app.debugDescription)
        let final = try await receipt()
        XCTAssertTrue(final.guide.dropFirst(initial.guide.count).allSatisfy { $0 == window })
        XCTAssertEqual(final.events.filter { $0.phase != "progress" }.map(\.phase), ["start", "stop", "close"])
        XCTAssertEqual(final.recordingWrites, 0)
    }

    // test/livetv/guide_dialog_test.dart and test/livetv/incomplete_recording_test.dart
    func testSiriRemoteStandaloneGuideRecordsAndRefreshesOnlyTheStockCurrentAiring() async throws {
        struct Airing: Decodable {
            let title: String
            let channel: String
            let channelID: String
            let program: String
        }

        struct Receipt: Decodable {
            struct Event: Decodable {
                let method: String
                let path: String
                let status: Int
                let authorized: Bool
                let program: String?
                let timer: String?
            }

            let reads: [Event]
            let writes: [Event]
            let laterRequests: [Event]
            let guide: [Event]
            let playback: [Event]
        }

        let env = ProcessInfo.processInfo.environment
        guard let address = env["MOONFIN_CURRENT_GUIDE_URL"].flatMap(URL.init(string:)), address.host == "127.0.0.1",
              let key = env["MOONFIN_CURRENT_GUIDE_KEY"], let raw = env["MOONFIN_CURRENT_GUIDE_AIRING"] else {
            throw XCTSkip("Run with the stock Jellyfin Apple TV current-airing Guide fixture.")
        }
        let airing = try JSONDecoder().decode(Airing.self, from: Data(raw.utf8))
        let programPath = "/LiveTv/Programs/" + airing.program

        func receipt(_ phase: String = "state", method: String = "GET") async throws -> Receipt {
            var request = URLRequest(url: address.appending(path: "fixture/" + phase))
            request.httpMethod = method
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }

        continueAfterFailure = false
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launch()
        defer { app.terminate() }
        openStandaloneProgramGuide(in: app, with: remote)

        let guide = app.scrollViews["liveGuide.standalone.schedule"]
        let guideBar = app.navigationBars["Program Guide"]
        let channel = guide.buttons["liveGuide.channel." + airing.channelID].firstMatch
        let card = guide.buttons[airing.title + ", " + airing.channel].firstMatch
        let details = app.navigationBars[airing.title].firstMatch
        let heading = app.cells.containing(.staticText, identifier: "liveGuide.standalone.programHeading").firstMatch
        let record = app.cells["Record"].firstMatch
        let watch = app.cells["Watch Live"].firstMatch
        let cancel = element("liveGuide.standalone.cancelRecording", in: app)
        let active = app.staticTexts["Recording in Progress"].firstMatch
        let nowOnly = app.buttons["Record Now Only"].firstMatch
        let laterOnly = app.buttons["Record Future Showing Only"].firstMatch
        let both = app.buttons["Record Now and Future Showing"].firstMatch
        let notification = app.alerts["Recording"]

        func expectFocus(_ target: XCUIElement) {
            let predicate = NSPredicate { _, _ in self.hasFocus(target) }
            XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: nil)],
                                          timeout: 8), .completed, app.debugDescription)
        }

        func openOptions() {
            XCTAssertTrue(record.waitForExistence(timeout: 8), app.debugDescription)
            for _ in 0..<6 where !hasFocus(record) { remote.press(.down) }
            for _ in 0..<6 where !hasFocus(record) { remote.press(.up) }
            expectFocus(record)
            remote.press(.select)
            XCTAssertTrue(nowOnly.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(laterOnly.exists && both.exists, app.debugDescription)
        }

        func choose(_ choice: XCUIElement) {
            func choiceHasFocus() -> Bool {
                guard choice.exists else { return false }
                let frame = choice.frame
                let buttons = app.buttons.matching(NSPredicate(format: "label == %@", choice.label))
                return buttons.allElementsBoundByIndex.contains { $0.hasFocus && $0.frame == frame }
            }

            for _ in 0..<4 where !choiceHasFocus() { remote.press(.up) }
            for _ in 0..<4 where !choiceHasFocus() { remote.press(.down) }
            XCTAssertTrue(choiceHasFocus(), app.debugDescription)
            remote.press(.select)
        }

        func dismissNotification() {
            let ok = notification.buttons["OK"].firstMatch
            expectFocus(ok)
            remote.press(.select)
            XCTAssertTrue(notification.waitForNonExistence(timeout: 8), app.debugDescription)
        }

        func backToAiring() {
            remote.press(.menu)
            XCTAssertTrue(details.waitForNonExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(guideBar.exists && guide.exists, app.debugDescription)
            expectFocus(card)
            let focusedTitle = app.staticTexts["liveGuide.standalone.focus.title"].firstMatch
            XCTAssertTrue(focusedTitle.wait(for: \.label, toEqual: airing.title, timeout: 8), app.debugDescription)
        }

        XCTAssertTrue(channel.waitForExistence(timeout: 12), app.debugDescription)
        focusGuideChannel(channel, in: app, with: remote)
        for _ in 0..<6 where !hasFocus(card) { remote.press(.right) }
        expectFocus(card)
        remote.press(.select)
        XCTAssertTrue(details.waitForExistence(timeout: 8) && watch.exists, app.debugDescription)
        XCTAssertFalse(cancel.exists || active.exists, app.debugDescription)

        openOptions()
        remote.press(.menu)
        XCTAssertTrue(nowOnly.waitForNonExistence(timeout: 8) && details.exists, app.debugDescription)
        let dismissed = try await receipt()
        XCTAssertTrue(dismissed.writes.isEmpty && dismissed.laterRequests.isEmpty && dismissed.playback.isEmpty)

        openOptions()
        choose(laterOnly)
        XCTAssertTrue(notification.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(notification.staticTexts["Later showing requested."].exists, app.debugDescription)
        dismissNotification()
        XCTAssertTrue(details.exists && record.exists && watch.exists && !cancel.exists, app.debugDescription)
        let later = try await receipt()
        XCTAssertTrue(later.writes.isEmpty && later.playback.isEmpty)
        XCTAssertEqual(later.laterRequests.count, 1)
        let request = try XCTUnwrap(later.laterRequests.first)
        XCTAssertEqual(request.program, airing.program)
        XCTAssertTrue(request.authorized && request.status == 204)

        openOptions()
        _ = try await receipt("deny-current", method: "POST")
        choose(nowOnly)
        XCTAssertTrue(notification.waitForExistence(timeout: 8), app.debugDescription)
        dismissNotification()
        XCTAssertTrue(details.exists && record.exists && !cancel.exists && !active.exists, app.debugDescription)
        let denied = try await receipt()
        XCTAssertTrue(denied.writes.isEmpty && denied.playback.isEmpty)
        XCTAssertEqual(denied.laterRequests.count, 1)
        XCTAssertTrue(denied.reads.dropFirst(later.reads.count).contains {
            $0.path == programPath && $0.status == 403 && $0.authorized
        })

        _ = try await receipt("allow-current", method: "POST")
        openOptions()
        choose(nowOnly)
        XCTAssertTrue(active.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertTrue(watch.exists && cancel.exists && !record.exists, app.debugDescription)
        let headingFocus = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            self.hasFocus(heading) || heading.staticTexts.allElementsBoundByIndex.contains(where: \.hasFocus)
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [headingFocus], timeout: 8), .completed, app.debugDescription)

        let saved = try await receipt()
        XCTAssertEqual(saved.writes.count, 1)
        let write = try XCTUnwrap(saved.writes.first)
        XCTAssertEqual(write.method, "POST")
        XCTAssertEqual(write.path, "/LiveTv/Timers")
        XCTAssertEqual(write.program, airing.program)
        XCTAssertTrue(write.authorized && write.status == 204)
        let reads = saved.reads.dropFirst(denied.reads.count)
        XCTAssertTrue(reads.contains { $0.path == "/Users/Me" && $0.authorized && $0.status == 200 })
        let confirmedProgram = try XCTUnwrap(reads.last {
            $0.path == programPath && $0.authorized && $0.status == 200 && $0.timer != nil
        })
        let timer = try XCTUnwrap(confirmedProgram.timer)
        XCTAssertTrue(reads.contains { $0.path == "/LiveTv/Timers/" + timer && $0.authorized && $0.status == 200 })
        XCTAssertEqual(saved.laterRequests.count, 1)
        XCTAssertTrue(saved.playback.isEmpty)

        backToAiring()
        remote.press(.select)
        XCTAssertTrue(details.waitForExistence(timeout: 8) && cancel.exists && watch.exists, app.debugDescription)
        backToAiring()
        let final = try await receipt()
        XCTAssertEqual(final.guide.count, denied.guide.count + 1)
        XCTAssertEqual(final.writes.count, 1)
        XCTAssertTrue(final.playback.isEmpty)
    }

    // test/livetv/guide_dialog_test.dart and test/livetv/schedule_timer_test.dart
    func testSiriRemoteStandaloneGuideCancelsOnlyTheSelectedStockActiveAndFutureTimer() async throws {
        struct Stock: Decodable {
            struct Airing: Decodable {
                let title: String
                let channel: String
                let channelID: String
                let timer: String
                let program: String
            }

            let active: Airing
            let future: Airing
            let neighbor: Airing
        }

        struct Receipt: Decodable {
            struct Event: Decodable {
                let method: String
                let path: String
                let status: Int
                let authorized: Bool
            }

            let reads: [Event]
            let writes: [Event]
            let playback: [Event]
        }

        let env = ProcessInfo.processInfo.environment
        guard let address = env["MOONFIN_STANDALONE_DVR_URL"].flatMap(URL.init(string:)), address.host == "127.0.0.1",
              let key = env["MOONFIN_STANDALONE_DVR_KEY"], let raw = env["MOONFIN_STANDALONE_DVR_STOCK"] else {
            throw XCTSkip("Run with the disposable stock Jellyfin Apple TV standalone Guide cancellation fixture.")
        }
        let stock = try JSONDecoder().decode(Stock.self, from: Data(raw.utf8))

        func receipt(_ phase: String = "state", method: String = "GET") async throws -> Receipt {
            var request = URLRequest(url: address.appending(path: "fixture/" + phase))
            request.httpMethod = method
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }

        continueAfterFailure = false
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launch()
        defer { app.terminate() }
        openStandaloneProgramGuide(in: app, with: remote)

        let guide = app.scrollViews["liveGuide.standalone.schedule"]
        let guideBar = app.navigationBars["Program Guide"]
        let cancel = element("liveGuide.standalone.cancelRecording", in: app)
        let cancelRow = app.cells["Cancel Recording"].firstMatch
        let confirm = element("liveGuide.standalone.confirmCancelRecording", in: app)
        func card(_ airing: Stock.Airing) -> XCUIElement { guide.buttons[airing.title + ", " + airing.channel].firstMatch }
        func channel(_ airing: Stock.Airing) -> XCUIElement { guide.buttons["liveGuide.channel." + airing.channelID].firstMatch }
        func expectFocus(_ control: XCUIElement) {
            let expectation = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in self.hasFocus(control) }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: 8), .completed, app.debugDescription)
        }

        func focus(_ airing: Stock.Airing, from previous: Stock.Airing) {
            if previous.channelID != airing.channelID {
                let source = channel(previous)
                let destination = channel(airing)
                for _ in 0..<5 where !hasFocus(source) { remote.press(.left) }
                expectFocus(source)
                remote.press(destination.frame.midY < source.frame.midY ? .up : .down)
                expectFocus(destination)
            }
            for _ in 0..<7 where !hasFocus(card(airing)) { remote.press(.right) }
            expectFocus(card(airing))
        }

        func open(_ airing: Stock.Airing) -> XCUIElement {
            expectFocus(card(airing))
            remote.press(.select)
            let details = app.navigationBars[airing.title]
            XCTAssertTrue(details.waitForExistence(timeout: 8), app.debugDescription)
            return details
        }
        func back(_ details: XCUIElement, to airing: Stock.Airing) {
            remote.press(.menu)
            XCTAssertTrue(details.waitForNonExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(guideBar.exists && guide.exists, app.debugDescription)
            expectFocus(card(airing))
            let focusedTitle = app.staticTexts["liveGuide.standalone.focus.title"].firstMatch
            XCTAssertTrue(focusedTitle.wait(for: \.label, toEqual: airing.title, timeout: 8), app.debugDescription)
        }
        func openConfirmation() {
            XCTAssertTrue(cancel.waitForExistence(timeout: 8), app.debugDescription)
            for _ in 0..<6 where !hasFocus(cancel) && !hasFocus(cancelRow) { remote.press(.down) }
            for _ in 0..<6 where !hasFocus(cancel) && !hasFocus(cancelRow) { remote.press(.up) }
            XCTAssertTrue(hasFocus(cancel) || hasFocus(cancelRow), app.debugDescription)
            remote.press(.select)
            XCTAssertTrue(confirm.waitForExistence(timeout: 8), app.debugDescription)
        }
        func confirmCancellation() {
            func confirmationHasFocus() -> Bool {
                guard confirm.exists else { return false }
                // tvOS puts identifier and focus on separate accessibility elements of the same action.
                let frame = confirm.frame
                let matching = app.buttons.matching(NSPredicate(format: "label == %@", confirm.label))
                return matching.allElementsBoundByIndex.contains { $0.hasFocus && $0.frame == frame }
            }

            for direction in [XCUIRemote.Button.up, .down, .up, .down] where !confirmationHasFocus() {
                remote.press(direction)
            }
            XCTAssertTrue(confirmationHasFocus(), app.debugDescription)
            remote.press(.select)
        }
        func assertCancellation(of airing: Stock.Airing, previous: Receipt) async throws -> Receipt {
            XCTAssertTrue(cancel.waitForNonExistence(timeout: 10), app.debugDescription)
            let state = try await receipt()
            XCTAssertEqual(state.writes.count, previous.writes.count + 1)
            let write = try XCTUnwrap(state.writes.last)
            XCTAssertEqual(write.method, "DELETE")
            XCTAssertEqual(write.path, "/LiveTv/Timers/" + airing.timer)
            XCTAssertEqual(write.status, 204)
            XCTAssertTrue(write.authorized)
            let reads = state.reads.dropFirst(previous.reads.count)
            XCTAssertTrue(reads.contains { $0.path == "/Users/Me" && $0.authorized && $0.status == 200 })
            XCTAssertTrue(reads.contains { $0.path == "/LiveTv/Programs/" + airing.program && $0.authorized && $0.status == 200 })
            XCTAssertEqual(reads.filter { $0.path == write.path && $0.authorized }.count, 2)
            XCTAssertTrue(state.playback.isEmpty)
            return state
        }

        XCTAssertTrue(channel(stock.active).waitForExistence(timeout: 12), app.debugDescription)
        focusGuideChannel(channel(stock.active), in: app, with: remote)
        focus(stock.active, from: stock.active)
        let active = open(stock.active)
        let before = try await receipt()
        openConfirmation()
        remote.press(.menu)
        XCTAssertTrue(confirm.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(active.exists && cancel.exists, app.debugDescription)
        let dismissed = try await receipt()
        XCTAssertEqual(dismissed.reads.count, before.reads.count)
        XCTAssertTrue(dismissed.writes.isEmpty && dismissed.playback.isEmpty)

        _ = try await receipt("deny-current", method: "POST")
        openConfirmation()
        confirmCancellation()
        let refusal = app.alerts["Recording"]
        XCTAssertTrue(refusal.waitForExistence(timeout: 8), app.debugDescription)
        expectFocus(refusal.buttons["OK"].firstMatch)
        remote.press(.select)
        XCTAssertTrue(refusal.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(active.exists && cancel.exists, app.debugDescription)
        let denied = try await receipt()
        XCTAssertTrue(denied.reads.dropFirst(dismissed.reads.count).contains {
            $0.path == "/LiveTv/Timers/" + stock.active.timer && $0.status == 403 && $0.authorized
        })
        XCTAssertTrue(denied.writes.isEmpty && denied.playback.isEmpty)

        _ = try await receipt("allow-current", method: "POST")
        openConfirmation()
        confirmCancellation()
        let activeSaved = try await assertCancellation(of: stock.active, previous: denied)
        back(active, to: stock.active)
        let activeAgain = open(stock.active)
        XCTAssertFalse(cancel.exists, app.debugDescription)
        back(activeAgain, to: stock.active)

        focus(stock.future, from: stock.active)
        let future = open(stock.future)
        openConfirmation()
        confirmCancellation()
        let futureSaved = try await assertCancellation(of: stock.future, previous: activeSaved)
        XCTAssertEqual(futureSaved.writes.map(\.path), [stock.active, stock.future].map { "/LiveTv/Timers/" + $0.timer })
        back(future, to: stock.future)
        let futureAgain = open(stock.future)
        XCTAssertFalse(cancel.exists, app.debugDescription)
        back(futureAgain, to: stock.future)

        focus(stock.neighbor, from: stock.future)
        let neighbor = open(stock.neighbor)
        XCTAssertTrue(cancel.waitForExistence(timeout: 8), app.debugDescription)
        back(neighbor, to: stock.neighbor)
        let finished = try await receipt()
        XCTAssertEqual(finished.writes.count, 2)
        XCTAssertTrue(finished.playback.isEmpty)
    }

    func testSiriRemoteStandaloneGuideCalendarConfirmsAnExactDayAndBackCancels() async throws {
        guard ProcessInfo.processInfo.environment["MOONFIN_LIVE_GUIDE_TV_CALENDAR"] == "1" else {
            throw XCTSkip("Run with the standalone Apple TV Guide calendar fixture.")
        }
        let url = try seededGuideFixture()
        continueAfterFailure = false
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launch()
        openStandaloneProgramGuide(in: app, with: remote)

        let grid = app.scrollViews["liveGuide.standalone.schedule"]
        let earlier = app.buttons["Earlier"]
        let now = app.buttons["Now"]
        let later = app.buttons["Later"]
        let calendarButton = app.buttons["liveGuide.standalone.date"]
        XCTAssertTrue(grid.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(earlier.exists && now.exists && later.exists, app.debugDescription)
        XCTAssertTrue(calendarButton.waitForExistence(timeout: 4),
                      "The standalone Apple TV Guide needs a Calendar button in its date controls. " + app.debugDescription)
        XCTAssertLessThan(earlier.frame.minX, calendarButton.frame.minX)
        XCTAssertLessThan(calendarButton.frame.minX, now.frame.minX)

        let all = app.buttons["liveGuide.tvFilter.all"]
        let favorites = app.buttons["liveGuide.tvFilter.favorites"]
        let alpha = grid.buttons["liveGuide.channel.alpha"]
        let beta = grid.buttons["liveGuide.channel.beta"]
        focusGuideFilters(all: all, favorites: favorites, in: app, with: remote)
        if !hasFocus(favorites) { remote.press(.right) }
        XCTAssertTrue(hasFocus(favorites), app.debugDescription)
        remote.press(.select)
        XCTAssertTrue(favorites.wait(for: \.isSelected, toEqual: true, timeout: 8), app.debugDescription)
        XCTAssertTrue(alpha.exists)
        XCTAssertFalse(beta.exists)
        let before = try await state(url)
        let windows = try XCTUnwrap(before.guideWindows)
        let format = ISO8601DateFormatter()
        let start = try XCTUnwrap(format.date(from: XCTUnwrap(windows.last).start))
        let calendar = Calendar.current
        let tomorrow = try XCTUnwrap(calendar.date(byAdding: .day, value: 1, to: start))
        let tomorrowStart = try XCTUnwrap(calendar.date(bySettingHour: calendar.component(.hour, from: start),
                                                        minute: 0, second: 0, of: tomorrow))
        let dateStyle = Date.FormatStyle().weekday(.wide).month(.wide).day()
        let days = app.buttons.matching(identifier: "liveGuide.date.day")
        let initialDay = days.matching(NSPredicate(format: "label == %@", start.formatted(dateStyle))).firstMatch
        let tomorrowDay = days.matching(NSPredicate(format: "label == %@", tomorrow.formatted(dateStyle))).firstMatch
        let done = app.buttons["liveGuide.date.done"]

        if !hasFocus(calendarButton) { remote.press(.down) }
        if hasFocus(earlier) { remote.press(.right) }
        if hasFocus(now) { remote.press(.left) }
        XCTAssertTrue(hasFocus(calendarButton), app.debugDescription)

        func stageTomorrow() {
            remote.press(.select)
            XCTAssertTrue(initialDay.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
            XCTAssertGreaterThanOrEqual(initialDay.frame.width, 128,
                                        "The day button must have room for readable date labels.")
            XCTAssertTrue(initialDay.isSelected, app.debugDescription)
            remote.press(.right)
            XCTAssertTrue(tomorrowDay.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
            XCTAssertTrue(initialDay.isSelected, "Moving focus through dates should leave the selection intact.")
            remote.press(.select)
            XCTAssertTrue(tomorrowDay.isSelected, app.debugDescription)
            XCTAssertTrue(done.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
        }

        stageTomorrow()
        let chooser = XCTAttachment(screenshot: app.screenshot())
        chooser.name = "Apple TV Guide Calendar with a date selected before confirmation"
        chooser.lifetime = .keepAlways
        add(chooser)
        remote.press(.menu)
        XCTAssertTrue(done.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(calendarButton.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
        XCTAssertTrue(favorites.isSelected)
        let canceled = try await state(url)
        XCTAssertEqual(canceled.guideWindows, windows)
        XCTAssertTrue(canceled.lifecycle.isEmpty)

        stageTomorrow()
        remote.press(.select)
        XCTAssertTrue(done.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(calendarButton.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
        let futureProgram = grid.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Alpha Calendar Program")).firstMatch
        XCTAssertTrue(futureProgram.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(favorites.isSelected)
        XCTAssertFalse(beta.exists)
        let confirmed = try await state(url)
        XCTAssertEqual(confirmed.guideWindows?.count, windows.count + 1)
        let selected = try XCTUnwrap(confirmed.guideWindows?.last)
        XCTAssertEqual(selected.channels, ["alpha"])
        XCTAssertEqual(format.date(from: selected.start), tomorrowStart)
        XCTAssertEqual(format.date(from: selected.end), tomorrowStart.addingTimeInterval(3 * 60 * 60))
        XCTAssertTrue(confirmed.lifecycle.isEmpty)
        XCTAssertTrue(confirmed.favoriteChanges.isEmpty)
        XCTAssertEqual(confirmed.recordingWrites, 0)
        XCTAssertEqual(confirmed.invalidRequests, 0)
        let updatedGuide = XCTAttachment(screenshot: app.screenshot())
        updatedGuide.name = "Apple TV Guide selected day with Favorites retained"
        updatedGuide.lifetime = .keepAlways
        add(updatedGuide)
    }

    private struct StockGuideWatchReceipt: Decodable {
        struct Entry: Decodable {
            let phase: String
            let item: String?
            let source: String?
            let tuner: String?
            let session: String?
            let viewer: String?
            let status: Int?
            let errorCode: String?
            let authorized: Bool?
            let paused: Bool?
            let ticks: Int64?
        }

        struct RecordingTimer: Decodable {
            let id: String
            let status: String
            let channel: String
            let bytes: Int64
        }

        let version: String
        let channel: String
        let recording: String
        let recordingTitle: String
        let viewer: String
        let runtime: Int64?
        let growingSource: String?
        let initialTimer: RecordingTimer?
        let recordingTimer: RecordingTimer?
        let tunerOpens: Int
        let recordedTunerOpens: Int
        let recordingWrites: Int
        let requests: [[String: String]]
        let events: [Entry]
    }

    private enum StockGuideWatchScenario: String {
        case accept, refuse, close
        case activeAccept = "active-accept"
        case activeRefuse = "active-refuse"
        case activeRetune = "active-retune"
    }

    func testAppleTVGuideWatchesTheExactCompletedStockRecordingAfterStop() async throws {
        try await verifyStockGuideRecordingWatch(.accept)
    }

    func testAppleTVGuideWatchKeepsTheOriginalStockTunerOnRefusedStop() async throws {
        try await verifyStockGuideRecordingWatch(.refuse)
    }

    func testAppleTVGuideWatchReleasesTheStockTunerOnceWhenClosedDuringStop() async throws {
        try await verifyStockGuideRecordingWatch(.close)
    }

    func testAppleTVGuideWatchesTheExactGrowingStockRecordingAfterStop() async throws {
        try await verifyStockGuideRecordingWatch(.activeAccept)
    }

    func testAppleTVGuideKeepsTheGrowingStockRecordingOnRefusedStop() async throws {
        try await verifyStockGuideRecordingWatch(.activeRefuse)
    }

    func testAppleTVGuideDeliberatelyRetunesTheSameStockChannelAfterWatch() async throws {
        try await verifyStockGuideRecordingWatch(.activeRetune)
    }

    private func verifyStockGuideRecordingWatch(_ scenario: StockGuideWatchScenario) async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let url = environment["MOONFIN_ACTIVE_DVR_URL"].flatMap(URL.init(string:)), url.host() == "127.0.0.1",
              let key = environment["MOONFIN_STOCK_GUIDE_WATCH_KEY"],
              environment["MOONFIN_STOCK_GUIDE_WATCH_CASE"] == scenario.rawValue else {
            throw XCTSkip("Run the isolated stock Apple TV Guide recording fixture.")
        }
        let watchesGrowingRecording = [.activeAccept, .activeRefuse, .activeRetune].contains(scenario)
        continueAfterFailure = false
        func load(_ path: String = "fixture/state", post: Bool = false) async throws -> StockGuideWatchReceipt {
            var request = URLRequest(url: url.appending(path: path))
            if post { request.httpMethod = "POST" }
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(StockGuideWatchReceipt.self, from: data)
        }
        func until(timeout: Duration = .seconds(18), file: StaticString = #filePath, line: UInt = #line,
                   _ predicate: (StockGuideWatchReceipt) -> Bool) async throws -> StockGuideWatchReceipt {
            let deadline = ContinuousClock.now + timeout
            var value = try await load()
            while !predicate(value), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(175))
                value = try await load()
            }
            XCTAssertTrue(predicate(value), "Stock Jellyfin did not report the expected recording handoff.",
                          file: file, line: line)
            return value
        }
        let stock = try await load()
        XCTAssertTrue(stock.version.hasPrefix("12.4"))
        XCTAssertEqual(stock.growingSource != nil, watchesGrowingRecording)
        if let initial = stock.initialTimer {
            XCTAssertEqual(initial.channel, stock.channel)
            XCTAssertEqual(initial.status, "InProgress")
            XCTAssertGreaterThan(initial.bytes, 0)
            XCTAssertNotEqual(stock.growingSource, stock.recording)
        } else {
            XCTAssertGreaterThan(stock.runtime ?? 0, 100_000_000)
        }
        XCTAssertGreaterThanOrEqual(stock.recordedTunerOpens, 1)
        func assertRecordingStillGrowing(_ receipt: StockGuideWatchReceipt, beyond bytes: Int64,
                                         file: StaticString = #filePath, line: UInt = #line) throws {
            guard watchesGrowingRecording else { return }
            let timer = try XCTUnwrap(receipt.recordingTimer, file: file, line: line)
            XCTAssertEqual(timer.id, stock.initialTimer?.id, file: file, line: line)
            XCTAssertEqual(timer.status, "InProgress", file: file, line: line)
            XCTAssertEqual(timer.channel, stock.channel, file: file, line: line)
            XCTAssertGreaterThan(timer.bytes, bytes, file: file, line: line)
            XCTAssertEqual(receipt.recordingWrites, 0, file: file, line: line)
        }
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launch()
        defer { app.terminate() }
        openLiveTVLibrary(in: app, with: remote)
        let channel = app.cells.matching(NSPredicate(format: "label BEGINSWITH %@", "DVR Channel")).firstMatch
        XCTAssertTrue(channel.waitForExistence(timeout: 12), app.debugDescription)
        for _ in 0..<8 where !hasFocus(channel) { remote.press(.down) }
        XCTAssertTrue(hasFocus(channel), app.debugDescription)
        remote.press(.select)
        let watchLive = app.cells["Watch Live"].firstMatch
        XCTAssertTrue(watchLive.waitForExistence(timeout: 12), app.debugDescription)
        for direction in [XCUIRemote.Button.up, .up, .up, .down] where !hasFocus(watchLive) { remote.press(direction) }
        XCTAssertTrue(hasFocus(watchLive), app.debugDescription)
        remote.press(.select)
        XCTAssertTrue(element("playback-close", in: app).waitForExistence(timeout: 16), app.debugDescription)
        let starting = try await until { $0.events.contains { $0.phase == "start" && $0.item == stock.channel } }
        let original = try XCTUnwrap(starting.events.first { $0.phase == "start" && $0.item == stock.channel })
        let liveSession = try XCTUnwrap(original.session)
        let liveSource = try XCTUnwrap(original.source)
        let liveTuner = try XCTUnwrap(original.tuner)
        XCTAssertEqual(original.status, 204)
        XCTAssertEqual(original.authorized, true)
        XCTAssertEqual(starting.tunerOpens, stock.recordedTunerOpens + (watchesGrowingRecording ? 0 : 1))
        openProgramGuide(in: app, with: remote)

        let preview = app.buttons["playback.guide.preview"]
        let grid = app.scrollViews["liveGuide.schedule"]
        let shortcut = app.buttons["liveGuide.player.recordings"]
        let recordings = app.navigationBars["Recordings"]
        let archive = app.buttons[stock.recordingTitle].firstMatch
        let detail = app.navigationBars[stock.recordingTitle]
        let all = app.buttons["liveGuide.tvFilter.all"]
        let favorites = app.buttons["liveGuide.tvFilter.favorites"]
        let guideChannel = grid.buttons["liveGuide.channel." + stock.channel]
        let guideTimes = grid.staticTexts.matching(NSPredicate(format: "label MATCHES %@", "[0-9]{1,2}:[0-9]{2}.*"))
        XCTAssertTrue(guideChannel.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(all.isSelected, app.debugDescription)
        let originalWindow = guideTimes.allElementsBoundByIndex.map(\.label)
        XCTAssertFalse(originalWindow.isEmpty, app.debugDescription)

        func openRecording() {
            XCTAssertTrue(shortcut.waitForExistence(timeout: 8), app.debugDescription)
            if !hasFocus(shortcut) {
                focusGuideFilters(all: all, favorites: favorites, in: app, with: remote)
                remote.press(.down)
                for _ in 0..<9 where !hasFocus(shortcut) { remote.press(.right) }
            }
            XCTAssertTrue(hasFocus(shortcut), app.debugDescription)
            remote.press(.select)
            XCTAssertTrue(recordings.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(archive.waitForExistence(timeout: 8), app.debugDescription)
            for _ in 0..<8 where !hasFocus(archive) { remote.press(.down) }
            XCTAssertTrue(hasFocus(archive), app.debugDescription)
            remote.press(.select)
            XCTAssertTrue(detail.waitForExistence(timeout: 8), app.debugDescription)
        }
        func backToGuide(retired: Bool = false) {
            remote.press(.menu)
            XCTAssertTrue(recordings.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertFalse(detail.exists, app.debugDescription)
            remote.press(.menu)
            XCTAssertTrue(grid.waitForExistence(timeout: 8), app.debugDescription)
            if retired {
                XCTAssertTrue(element("playback.guide.retiredChannel", in: app).exists, app.debugDescription)
                XCTAssertFalse(preview.exists, app.debugDescription)
            } else {
                XCTAssertTrue(preview.exists, app.debugDescription)
            }
            XCTAssertFalse(recordings.exists, app.debugDescription)
            XCTAssertTrue(shortcut.wait(for: \.hasFocus, toEqual: true, timeout: 8),
                          "One Back from Saved Recordings must restore the exact Recordings shortcut. \(app.debugDescription)")
            XCTAssertTrue(guideChannel.exists, app.debugDescription)
            XCTAssertTrue(all.isSelected, app.debugDescription)
            XCTAssertEqual(guideTimes.allElementsBoundByIndex.map(\.label), originalWindow)
            if retired {
                let capture = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
                capture.name = "Recordings is focused on Back to the retired Guide"
                capture.lifetime = .keepAlways
                add(capture)
            }
        }
        openRecording()
        backToGuide()
        let canceled = try await load()
        XCTAssertEqual(canceled.tunerOpens, starting.tunerOpens)
        XCTAssertEqual(canceled.events.filter { $0.phase == "start" }.map(\.session), [liveSession])
        XCTAssertFalse(canceled.events.contains { ["stopPending", "stop", "close", "recordingMedia"].contains($0.phase) })
        XCTAssertFalse(canceled.events.contains { $0.phase == "negotiate" && $0.item == stock.recording })
        XCTAssertTrue(canceled.events.contains {
            $0.phase == "recording" && $0.item == stock.recording && $0.viewer == stock.viewer
                && $0.status == 200 && $0.authorized == true
        })

        try assertRecordingStillGrowing(canceled, beyond: stock.initialTimer?.bytes ?? 0)

        openRecording()
        let play = app.buttons["dvr.recording.play"].firstMatch
        XCTAssertTrue(play.waitForExistence(timeout: 6), "The authorized stock recording should offer Watch from the in-player Guide.")
        func recordingPlayHasFocus() -> Bool {
            hasFocus(play) || app.cells.containing(.button, identifier: "dvr.recording.play")
                .allElementsBoundByIndex.contains(where: \.hasFocus)
        }
        for direction in [XCUIRemote.Button.down, .down, .up, .up, .down] where !recordingPlayHasFocus() { remote.press(direction) }
        XCTAssertTrue(recordingPlayHasFocus(), app.debugDescription)
        remote.press(.select)
        let pending = try await until { $0.events.contains { $0.phase == "stopPending" && $0.item == stock.channel } }
        let heldStop = try XCTUnwrap(pending.events.first { $0.phase == "stopPending" })
        XCTAssertEqual(heldStop.session, liveSession)
        XCTAssertEqual(heldStop.source, liveSource)
        XCTAssertEqual(heldStop.authorized, true)
        XCTAssertFalse(pending.events.contains { $0.phase == "close" || ($0.phase == "negotiate" && $0.item == stock.recording) })
        XCTAssertFalse(pending.events.contains { $0.phase == "recordingMedia" })
        XCTAssertGreaterThanOrEqual(pending.events.filter { $0.phase == "recording" && $0.status == 200 }.count, 3)
        if scenario == .close {
            backToGuide()
            remote.press(.menu)
            XCTAssertTrue(preview.waitForNonExistence(timeout: 8), app.debugDescription)
            remote.press(.menu)
            XCTAssertTrue(watchLive.waitForExistence(timeout: 8), app.debugDescription)
            let afterBack = try await load()
            XCTAssertFalse(afterBack.events.contains { $0.phase == "close" || $0.phase == "recordingMedia" })
            _ = try await load("fixture/release", post: true)
            _ = try await until { $0.events.contains { $0.phase == "close" && $0.tuner == liveTuner } }
            try await Task.sleep(for: .milliseconds(500))
            let closed = try await load()
            XCTAssertEqual(closed.events.filter { $0.phase == "stopPending" }.map(\.session), [liveSession])
            XCTAssertEqual(closed.events.filter { $0.phase == "stop" && $0.status == 204 }.map(\.session), [liveSession])
            XCTAssertEqual(closed.events.filter { $0.phase == "close" }.map(\.tuner), [liveTuner])
            XCTAssertEqual(closed.events.filter { $0.phase == "start" }.map(\.session), [liveSession])
            XCTAssertFalse(closed.events.contains { $0.phase == "recordingMedia" || ($0.phase == "negotiate" && $0.item == stock.recording) })
            XCTAssertEqual(closed.tunerOpens, starting.tunerOpens)
            return
        }
        _ = try await load("fixture/release", post: true)

        if scenario == .refuse || scenario == .activeRefuse {
            let dialog = app.alerts["Recordings"]
            XCTAssertTrue(dialog.waitForExistence(timeout: 10), app.debugDescription)
            remote.press(.select)
            XCTAssertTrue(detail.waitForExistence(timeout: 8), app.debugDescription)
            backToGuide()
            let resumed = try await until { receipt in
                guard let refused = receipt.events.firstIndex(where: {
                    $0.phase == "stop" && $0.session == liveSession && $0.status == 401
                }) else { return false }
                return receipt.events.suffix(from: refused).contains {
                    $0.phase == "progress" && $0.session == liveSession && $0.paused == false
                }
            }
            XCTAssertEqual(resumed.tunerOpens, starting.tunerOpens)
            XCTAssertEqual(resumed.events.filter { $0.phase == "start" }.map(\.session), [liveSession])
            XCTAssertFalse(resumed.events.contains {
                $0.phase == "close" || $0.phase == "recordingMedia" || ($0.phase == "negotiate" && $0.item == stock.recording)
            })
            XCTAssertEqual(resumed.recordingWrites, 0)
            try assertRecordingStillGrowing(resumed, beyond: pending.recordingTimer?.bytes ?? 0)
            return
        }

        let played = try await until(timeout: watchesGrowingRecording ? .seconds(35) : .seconds(18)) { receipt in
            guard let progress = receipt.events.first(where: {
                $0.phase == "progress" && $0.item == stock.recording && ($0.ticks ?? 0) > 0
                    && (!watchesGrowingRecording || $0.source == stock.growingSource)
            }) else { return false }
            return receipt.requests.contains {
                $0["mediasourceid"] == progress.source && $0["playsessionid"] == progress.session
            } || receipt.events.contains {
                $0.phase == "recordingMedia" && $0.item == stock.recording && $0.authorized == true
                    && $0.source == progress.source && $0.session == progress.session
            }
        }
        let events = played.events
        let oldStop = try XCTUnwrap(events.firstIndex { $0.phase == "stop" && $0.session == liveSession })
        let closedTuner = try XCTUnwrap(events.firstIndex { $0.phase == "close" && $0.tuner == liveTuner })
        let probes = events.indices.filter { events[$0].phase == "negotiate" && events[$0].item == stock.recording }
        let firstProbe = try XCTUnwrap(probes.first)
        let negotiate = try XCTUnwrap(probes.last)
        let started = try XCTUnwrap(events.firstIndex { $0.phase == "start" && $0.item == stock.recording })
        XCTAssertEqual(events[oldStop].status, 204)
        XCTAssertEqual(events[closedTuner].status, 204)
        XCTAssertTrue(oldStop < closedTuner && closedTuner < firstProbe && negotiate < started)
        XCTAssertTrue(probes.allSatisfy { events[$0].status == 200 && events[$0].authorized == true })
        if watchesGrowingRecording {
            XCTAssertEqual(probes.count, 2)
            XCTAssertEqual(events[firstProbe].source, stock.recording)
            XCTAssertEqual(events[firstProbe].errorCode, "NoCompatibleStream")
            XCTAssertNil(events[firstProbe].session)
            XCTAssertNil(events[negotiate].source)
        }
        XCTAssertNil(events[negotiate].errorCode)
        XCTAssertEqual(events[started].session, events[negotiate].session)
        XCTAssertEqual(events[started].source, stock.growingSource ?? stock.recording)
        XCTAssertNotEqual(events[started].session, liveSession)
        XCTAssertEqual(events[started].authorized, true)
        XCTAssertNil(events[started].tuner)
        XCTAssertEqual(events[started].ticks, 0)
        XCTAssertEqual(events.filter { $0.phase == "start" }.map(\.item), [stock.channel, stock.recording])
        XCTAssertEqual(events.filter { $0.phase == "close" }.map(\.tuner), [liveTuner])
        XCTAssertEqual(played.tunerOpens, starting.tunerOpens)
        XCTAssertEqual(played.recordingWrites, 0)
        try assertRecordingStillGrowing(played, beyond: pending.recordingTimer?.bytes ?? 0)
        if watchesGrowingRecording {
            let recordingSession = try XCTUnwrap(events[started].session)
            let first = try XCTUnwrap(events.first {
                $0.phase == "progress" && $0.item == stock.recording && $0.session == recordingSession
            }?.ticks)
            let advanced = try await until { receipt in
                receipt.events.contains {
                    $0.phase == "progress" && $0.item == stock.recording && $0.session == recordingSession
                        && $0.source == stock.growingSource && ($0.ticks ?? 0) > first + 10_000_000
                }
            }
            try assertRecordingStillGrowing(advanced, beyond: played.recordingTimer?.bytes ?? 0)
        }

        remote.press(.menu)
        XCTAssertTrue(detail.waitForExistence(timeout: 8), app.debugDescription)
        for _ in 0..<20 where !recordingPlayHasFocus() { try await Task.sleep(for: .milliseconds(200)) }
        XCTAssertTrue(recordingPlayHasFocus(), app.debugDescription)
        let recordingSession = try XCTUnwrap(events[started].session)
        let returned = try await until {
            $0.events.contains { $0.phase == "stop" && $0.session == recordingSession && $0.status == 204 }
        }
        XCTAssertEqual(returned.tunerOpens, starting.tunerOpens)
        backToGuide(retired: true)
        openRecording()
        backToGuide(retired: true)
        let oldGuide = try await load()
        XCTAssertEqual(oldGuide.events.filter { $0.phase == "start" }.map(\.session), [liveSession, recordingSession])
        XCTAssertEqual(oldGuide.events.filter { $0.phase == "close" }.map(\.tuner), [liveTuner])
        XCTAssertEqual(oldGuide.tunerOpens, starting.tunerOpens)
        XCTAssertEqual(oldGuide.recordingWrites, 0)
        try assertRecordingStillGrowing(oldGuide, beyond: played.recordingTimer?.bytes ?? 0)

        if scenario == .activeRetune {
            let channelRow = grid.buttons["liveGuide.channel." + stock.channel]
            XCTAssertTrue(channelRow.waitForExistence(timeout: 8), app.debugDescription)
            remote.press(.down)
            for _ in 0..<6 where !hasFocus(channelRow) { remote.press(.left) }
            XCTAssertTrue(hasFocus(channelRow), app.debugDescription)
            XCTAssertTrue(channelRow.isSelected, app.debugDescription)
            let beforeSelect = try await load()
            XCTAssertEqual(beforeSelect.events.filter { $0.phase == "start" }.map(\.session), [liveSession, recordingSession])
            XCTAssertEqual(beforeSelect.events.filter { $0.phase == "negotiate" && $0.item == stock.channel }.count, 1)
            XCTAssertEqual(beforeSelect.recordingWrites, 0)
            remote.press(.select)
            XCTAssertTrue(grid.waitForNonExistence(timeout: 8), app.debugDescription)
            let retuned = try await until { receipt in
                receipt.events.contains { $0.phase == "progress" && $0.item == stock.channel
                    && $0.session != liveSession && $0.paused == false }
            }
            let newStart = try XCTUnwrap(retuned.events.last { $0.phase == "start" && $0.item == stock.channel })
            let newSession = try XCTUnwrap(newStart.session)
            XCTAssertNotEqual(newSession, liveSession)
            XCTAssertNotEqual(newSession, recordingSession)
            XCTAssertEqual(newStart.authorized, true)
            XCTAssertEqual(newStart.status, 204)
            XCTAssertNotNil(newStart.tuner)
            XCTAssertEqual(retuned.events.filter { $0.phase == "negotiate" && $0.item == stock.channel }.map(\.session),
                           [liveSession, newSession])
            XCTAssertEqual(retuned.events.filter { $0.phase == "start" }.map(\.session),
                           [liveSession, recordingSession, newSession])
            XCTAssertEqual(retuned.events.filter { $0.phase == "stop" }.map(\.session), [liveSession, recordingSession])
            XCTAssertEqual(retuned.events.filter { $0.phase == "close" }.map(\.tuner), [liveTuner])
            XCTAssertEqual(retuned.tunerOpens, starting.tunerOpens)
            try assertRecordingStillGrowing(retuned, beyond: beforeSelect.recordingTimer?.bytes ?? 0)
        }
    }

    func testSiriRemoteInPlayerGuideBrowsesRecordingsWithoutChangingTheLiveTuner() async throws {
        guard ProcessInfo.processInfo.environment["MOONFIN_LIVE_GUIDE_TV_PLAYER_RECORDINGS"] == "1" else {
            throw XCTSkip("Run with the authenticated Apple TV in-player Guide recordings fixture.")
        }
        let url = try seededGuideFixture()
        continueAfterFailure = false
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launch()
        openAlpha(in: app, with: remote)
        openProgramGuide(in: app, with: remote)

        let expectedTuner = ["prepare:alpha", "start:alpha"]
        let preview = app.buttons["playback.guide.preview"]
        let grid = app.scrollViews["liveGuide.schedule"]
        let alpha = grid.buttons["liveGuide.channel.alpha"]
        let beta = grid.buttons["liveGuide.channel.beta"]
        let favorites = app.buttons["liveGuide.tvFilter.favorites"]
        let all = app.buttons["liveGuide.tvFilter.all"]
        let later = app.buttons["Later"]
        let shortcut = app.buttons["liveGuide.player.recordings"]
        XCTAssertTrue(beta.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertTrue(alpha.isSelected)
        try await assertMovingPreview(preview, in: app, name: "Live Alpha before browsing Recordings")
        let playing = try await state(url)
        XCTAssertEqual(playing.lifecycle, expectedTuner)
        XCTAssertGreaterThan(playing.media["alpha"] ?? 0, 0)
        XCTAssertEqual(playing.recordingReads, [])
        XCTAssertTrue(shortcut.waitForExistence(timeout: 4),
                      "The in-player Apple TV Guide should offer the existing Recordings list while Alpha plays.")

        focusGuideFilters(all: all, favorites: favorites, in: app, with: remote)
        if !hasFocus(favorites) { remote.press(.right) }
        XCTAssertTrue(hasFocus(favorites), app.debugDescription)
        remote.press(.select)
        XCTAssertTrue(favorites.wait(for: \.isSelected, toEqual: true, timeout: 8), app.debugDescription)
        XCTAssertTrue(beta.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertLessThan(favorites.frame.midY, later.frame.midY,
                          "The fitted player Guide needs a separate window row for complete button labels.")
        remote.press(.down)
        for _ in 0..<6 where !hasFocus(later) { remote.press(.right) }
        XCTAssertTrue(hasFocus(later), app.debugDescription)
        remote.press(.right)
        XCTAssertTrue(shortcut.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
        let focused = try await state(url)
        let window = try XCTUnwrap(focused.guideWindows?.last)
        let windowStart = try XCTUnwrap(ISO8601DateFormatter().date(from: window.start))
        let time = grid.staticTexts[windowStart.formatted(.dateTime.hour().minute())].firstMatch
        XCTAssertTrue(time.exists, app.debugDescription)
        XCTAssertEqual(focused.lifecycle, expectedTuner)
        XCTAssertEqual(focused.recordingReads, [])
        XCTAssertEqual(focused.recordingWrites, 0)

        remote.press(.select)
        let recordingsTitle = app.navigationBars["Recordings"]
        let archive = app.buttons["Guide Archive Recording"].firstMatch
        XCTAssertTrue(recordingsTitle.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(archive.waitForExistence(timeout: 8), app.debugDescription)
        let listed = try await state(url)
        let reads = try XCTUnwrap(listed.recordingReads)
        XCTAssertEqual(reads.count, 5)
        XCTAssertEqual(Set(reads), ["recent", "movies", "series", "sports", "kids"])
        XCTAssertEqual(listed.lifecycle, expectedTuner)
        let mediaAtOpen = listed.media["alpha"] ?? 0
        var inRecordings = listed
        for _ in 0..<40 where (inRecordings.media["alpha"] ?? 0) <= mediaAtOpen {
            try await Task.sleep(for: .milliseconds(200))
            inRecordings = try await state(url)
        }
        XCTAssertGreaterThan(inRecordings.media["alpha"] ?? 0, mediaAtOpen,
                             "Alpha must continue requesting live media while Recordings is open.")
        XCTAssertEqual(inRecordings.lifecycle, expectedTuner)
        let recordingsScreenshot = XCTAttachment(screenshot: app.screenshot())
        recordingsScreenshot.name = "Recordings while the original live tuner continues"
        recordingsScreenshot.lifetime = .keepAlways
        add(recordingsScreenshot)

        for _ in 0..<4 where !hasFocus(archive) { remote.press(.down) }
        XCTAssertTrue(hasFocus(archive), app.debugDescription)
        let focusedArchive = try await state(url)
        XCTAssertEqual(focusedArchive.recordingReads, reads)
        remote.press(.select)
        let detailTitle = app.navigationBars["Guide Archive Recording"]
        XCTAssertTrue(detailTitle.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.staticTexts["The confirmed guide archive programme."].exists, app.debugDescription)
        XCTAssertTrue(app.buttons["dvr.recording.play"].exists, app.debugDescription)
        XCTAssertFalse(app.buttons["dvr.recording.favorite"].exists, app.debugDescription)
        remote.press(.menu)
        XCTAssertTrue(recordingsTitle.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(detailTitle.exists, app.debugDescription)

        remote.press(.menu)
        XCTAssertTrue(grid.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(recordingsTitle.exists, app.debugDescription)
        XCTAssertTrue(shortcut.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
        XCTAssertTrue(alpha.isSelected)
        XCTAssertTrue(favorites.isSelected)
        XCTAssertFalse(beta.exists)
        XCTAssertTrue(time.exists)
        let guideFrame = app.screenshot()
        try assertRenderedGuideCaption("Recordings", in: shortcut.frame, screenshot: guideFrame, appFrame: app.frame)
        try assertRenderedGuideCaption("Now", in: app.buttons["Now"].frame, screenshot: guideFrame, appFrame: app.frame)
        let dateText = windowStart.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
        let date = app.staticTexts[dateText].firstMatch
        XCTAssertTrue(date.exists, app.debugDescription)
        try assertRenderedGuideCaption(dateText, in: date.frame, screenshot: guideFrame, appFrame: app.frame)
        let guideScreenshot = XCTAttachment(screenshot: guideFrame)
        guideScreenshot.name = "Back restores Recordings focus and the original live Guide"
        guideScreenshot.lifetime = .keepAlways
        add(guideScreenshot)
        try await assertMovingPreview(preview, in: app, name: "Same live Alpha after Back from Recordings")
        let returned = try await state(url)
        XCTAssertEqual(returned.guideWindows, focused.guideWindows)
        XCTAssertEqual(returned.recordingReads, reads + ["details"])
        XCTAssertEqual(returned.lifecycle, expectedTuner)
        XCTAssertEqual(returned.media["beta"], 0)
        XCTAssertTrue(returned.favoriteChanges.isEmpty)
        XCTAssertEqual(returned.recordingWrites, 0)
        XCTAssertEqual(returned.invalidRequests, 0)

        remote.press(.menu)
        XCTAssertTrue(preview.waitForNonExistence(timeout: 8), app.debugDescription)
        let fullscreen = try await state(url)
        XCTAssertEqual(fullscreen.lifecycle, expectedTuner)
    }

    func testSiriRemoteStandaloneGuideRecordingsReturnsToTheSameWindowAndFocus() async throws {
        guard ProcessInfo.processInfo.environment["MOONFIN_LIVE_GUIDE_TV_RECORDINGS"] == "1" else {
            throw XCTSkip("Run with the authenticated Apple TV Guide recordings fixture.")
        }
        let url = try seededGuideFixture()
        continueAfterFailure = false
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launch()
        openStandaloneProgramGuide(in: app, with: remote)

        let grid = app.scrollViews["liveGuide.standalone.schedule"]
        let alpha = grid.buttons["liveGuide.channel.alpha"]
        let beta = grid.buttons["liveGuide.channel.beta"]
        let all = app.buttons["liveGuide.tvFilter.all"]
        let favorites = app.buttons["liveGuide.tvFilter.favorites"]
        let later = app.buttons["Later"]
        let shortcut = app.buttons["liveGuide.standalone.recordings"]
        let windowControls = [app.buttons["Earlier"], app.buttons["liveGuide.standalone.date"], app.buttons["Now"], later]
        XCTAssertTrue(alpha.waitForExistence(timeout: 10), app.debugDescription)
        let initial = try await state(url)
        let initialWindow = try XCTUnwrap(initial.guideWindows?.last)
        XCTAssertEqual(initial.recordingReads, [])

        focusGuideFilters(all: all, favorites: favorites, in: app, with: remote)
        if !hasFocus(favorites) { remote.press(.right) }
        XCTAssertTrue(hasFocus(favorites), app.debugDescription)
        remote.press(.select)
        XCTAssertTrue(favorites.wait(for: \.isSelected, toEqual: true, timeout: 8), app.debugDescription)
        XCTAssertFalse(beta.exists)
        if !windowControls.contains(where: hasFocus) { remote.press(.down) }
        for _ in 0..<4 where !hasFocus(later) { remote.press(.right) }
        XCTAssertTrue(hasFocus(later), app.debugDescription)
        remote.press(.select)

        var shifted = try await state(url)
        for _ in 0..<30 where shifted.guideWindows?.last?.start == initialWindow.start {
            try await Task.sleep(for: .milliseconds(100))
            shifted = try await state(url)
        }
        let window = try XCTUnwrap(shifted.guideWindows?.last)
        XCTAssertNotEqual(window.start, initialWindow.start)
        let windowStart = try XCTUnwrap(ISO8601DateFormatter().date(from: window.start))
        let time = grid.staticTexts[windowStart.formatted(.dateTime.hour().minute())].firstMatch
        XCTAssertTrue(time.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(shortcut.waitForExistence(timeout: 4),
                      "The Apple TV Guide should offer the standard Recordings screen from its window controls.")
        XCTAssertEqual(app.buttons.matching(identifier: shortcut.identifier).count, 1)
        XCTAssertLessThan(later.frame.minX, shortcut.frame.minX)
        XCTAssertTrue(hasFocus(later), app.debugDescription)
        remote.press(.right)
        XCTAssertTrue(shortcut.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
        let beforeOpen = try await state(url)
        XCTAssertEqual(beforeOpen.recordingReads, [])
        XCTAssertTrue(beforeOpen.lifecycle.isEmpty)

        remote.press(.select)
        let recordingsTitle = app.navigationBars["Recordings"]
        let archive = app.buttons["Guide Archive Recording"].firstMatch
        XCTAssertTrue(recordingsTitle.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(archive.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.cells["All Recordings"].exists, app.debugDescription)
        let visibleRecordings = XCTAttachment(screenshot: app.screenshot())
        visibleRecordings.name = "Normal Recordings list opened from the Apple TV Guide"
        visibleRecordings.lifetime = .keepAlways
        add(visibleRecordings)
        let opened = try await state(url)
        let reads = try XCTUnwrap(opened.recordingReads)
        XCTAssertEqual(reads.count, 5)
        XCTAssertEqual(Set(reads), ["recent", "movies", "series", "sports", "kids"])
        XCTAssertTrue(opened.lifecycle.isEmpty)

        remote.press(.menu)
        XCTAssertTrue(grid.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(recordingsTitle.exists, app.debugDescription)
        XCTAssertTrue(shortcut.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
        XCTAssertTrue(favorites.isSelected, app.debugDescription)
        XCTAssertTrue(time.exists, app.debugDescription)
        XCTAssertFalse(beta.exists)
        let restoredGuide = XCTAttachment(screenshot: app.screenshot())
        restoredGuide.name = "Back restores Recordings focus in the exact Favorites window"
        restoredGuide.lifetime = .keepAlways
        add(restoredGuide)
        let returned = try await state(url)
        XCTAssertEqual(returned.guideWindows, shifted.guideWindows)
        XCTAssertEqual(returned.recordingReads, reads)
        XCTAssertTrue(returned.lifecycle.isEmpty)
        XCTAssertTrue(returned.media.values.allSatisfy { $0 == 0 })
        XCTAssertTrue(returned.favoriteChanges.isEmpty)
        XCTAssertEqual(returned.recordingWrites, 0)
        XCTAssertEqual(returned.invalidRequests, 0)
    }

    func testSiriRemoteStandaloneGuideUpFromLaterAiringReachesGuideControls() async throws {
        guard ProcessInfo.processInfo.environment["MOONFIN_LIVE_GUIDE_TV_STANDALONE_TOP_EDGE"] == "1" else {
            throw XCTSkip("Run with the standalone Apple TV guide top-edge fixture.")
        }
        let url = try seededGuideFixture()
        continueAfterFailure = false
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launch()
        openStandaloneProgramGuide(in: app, with: remote)

        let grid = app.scrollViews["liveGuide.standalone.schedule"]
        let all = app.buttons["liveGuide.tvFilter.all"]
        let favorites = app.buttons["liveGuide.tvFilter.favorites"]
        let filters = [all, favorites, app.buttons["liveGuide.tvFilter.movies"], app.buttons["liveGuide.tvFilter.series"],
                       app.buttons["liveGuide.tvFilter.genres"]]
        let windowControls = [app.buttons["Earlier"], app.buttons["liveGuide.standalone.date"],
                              app.buttons["Now"], app.buttons["Later"]]
        let alpha = grid.buttons["liveGuide.channel.alpha"]
        let beta = grid.buttons["liveGuide.channel.beta"]
        let alphaCurrent = grid.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Alpha Program")).firstMatch
        let alphaFuture = grid.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Alpha Upcoming")).firstMatch
        let betaFuture = grid.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Beta Upcoming")).firstMatch
        let title = app.staticTexts["liveGuide.standalone.focus.title"]
        XCTAssertTrue(beta.waitForExistence(timeout: 12), app.debugDescription)
        let initial = try await state(url)
        XCTAssertEqual(initial.guideWindows?.map(\.channels), [["alpha", "beta"]])

        focusGuideChannel(beta, in: app, with: remote)
        for _ in 0..<6 where !hasFocus(betaFuture) { remote.press(.right) }
        XCTAssertTrue(hasFocus(betaFuture), app.debugDescription)
        XCTAssertTrue(title.wait(for: \.label, toEqual: "Beta Upcoming", timeout: 6), app.debugDescription)

        remote.press(.up)
        XCTAssertTrue(hasFocus(alphaFuture), "One Up must move to the same time in the adjacent channel.\n" + app.debugDescription)
        XCTAssertTrue(title.wait(for: \.label, toEqual: "Alpha Upcoming", timeout: 6), app.debugDescription)

        remote.press(.up)
        XCTAssertTrue(windowControls.contains(where: hasFocus), "Up from the first channel's later airing must reach a guide date control.\n" + app.debugDescription)
        XCTAssertTrue(grid.exists, "Directional navigation must keep the standalone guide onscreen.")
        let windowCapture = XCTAttachment(screenshot: app.screenshot())
        windowCapture.name = "Date control above the later programme column accepts Siri Remote focus"
        windowCapture.lifetime = .keepAlways
        add(windowCapture)

        let focusedDateIndex = try XCTUnwrap(windowControls.firstIndex(where: hasFocus))
        let lastDateIndex = windowControls.count - 1
        let adjacentDateIndex = focusedDateIndex == lastDateIndex ? focusedDateIndex - 1 : focusedDateIndex + 1
        remote.press(focusedDateIndex == lastDateIndex ? .left : .right)
        XCTAssertTrue(hasFocus(windowControls[adjacentDateIndex]), "Left and Right must traverse the date controls.\n" + app.debugDescription)
        remote.press(focusedDateIndex == lastDateIndex ? .right : .left)
        XCTAssertTrue(hasFocus(windowControls[focusedDateIndex]), app.debugDescription)

        remote.press(.up)
        XCTAssertTrue(filters.contains(where: hasFocus), "Up from a guide date control must reach the filter rail.\n" + app.debugDescription)
        XCTAssertTrue(grid.exists, "Moving from the date controls to filters must keep the standalone guide onscreen.")
        let filtersCapture = XCTAttachment(screenshot: app.screenshot())
        filtersCapture.name = "Filter rail retains directional focus from the guide date controls"
        filtersCapture.lifetime = .keepAlways
        add(filtersCapture)

        for _ in 0..<8 where !hasFocus(all) && !hasFocus(favorites) { remote.press(.left) }
        if hasFocus(all) { remote.press(.right) }
        XCTAssertTrue(hasFocus(favorites), app.debugDescription)
        remote.press(.select)
        XCTAssertTrue(favorites.wait(for: \.isSelected, toEqual: true, timeout: 6), app.debugDescription)
        XCTAssertTrue(beta.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(alpha.exists)
        XCTAssertTrue(grid.exists)
        XCTAssertTrue(hasFocus(favorites), app.debugDescription)
        remote.press(.down)
        XCTAssertTrue(windowControls.contains(where: hasFocus), "Down from the filter rail must reach the date controls.\n" + app.debugDescription)
        remote.press(.down)
        XCTAssertTrue(hasFocus(alpha) || hasFocus(alphaCurrent), "Down from the date controls must return to the authorized channel row.\n" + app.debugDescription)
        XCTAssertTrue(title.wait(for: \.label, toEqual: "Alpha Program", timeout: 6), app.debugDescription)
        let scheduleCapture = app.screenshot()
        let channelCaption = alpha.staticTexts.firstMatch
        let programCaption = alphaCurrent.staticTexts.firstMatch
        try assertRenderedGuideCaption("12 Alpha Channel", in: channelCaption.exists ? channelCaption.frame : alpha.frame,
                                       screenshot: scheduleCapture, appFrame: app.frame)
        try assertRenderedGuideCaption("Alpha Program", in: programCaption.exists ? programCaption.frame : alphaCurrent.frame,
                                       screenshot: scheduleCapture, appFrame: app.frame)
        let legibleSchedule = XCTAttachment(screenshot: scheduleCapture)
        legibleSchedule.name = "Active guide filter, date controls, and complete authorized schedule row"
        legibleSchedule.lifetime = .keepAlways
        add(legibleSchedule)

        remote.press(.menu)
        XCTAssertTrue(app.cells["Program Guide"].firstMatch.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(grid.exists, "An explicit Back must leave the standalone guide.")
        let completed = try await state(url)
        XCTAssertEqual(completed.guideWindows, initial.guideWindows)
        XCTAssertTrue(completed.lifecycle.isEmpty)
        XCTAssertTrue(completed.media.values.allSatisfy { $0 == 0 })
        XCTAssertTrue(completed.favoriteChanges.isEmpty)
        XCTAssertEqual(completed.recordingWrites, 0)
        XCTAssertEqual(completed.invalidRequests, 0)
    }

    func testSiriRemoteStandaloneGuideShowsAuthorizedFocusDetailsBeforeExplicitTune() async throws {
        guard ProcessInfo.processInfo.environment["MOONFIN_LIVE_GUIDE_TV_STANDALONE_FOCUS"] == "1" else {
            throw XCTSkip("Run with the seeded standalone Apple TV guide focus fixture.")
        }
        let url = try seededGuideFixture()
        continueAfterFailure = false
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launch()
        openStandaloneProgramGuide(in: app, with: remote)

        let grid = app.scrollViews["liveGuide.standalone.schedule"]
        let alpha = grid.buttons["liveGuide.channel.alpha"]
        let beta = grid.buttons["liveGuide.channel.beta"]
        let betaCurrent = grid.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Beta Program")).firstMatch
        let betaFuture = grid.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Beta Upcoming")).firstMatch
        let title = app.staticTexts["liveGuide.standalone.focus.title"]
        let time = app.staticTexts["liveGuide.standalone.focus.time"]
        let channel = app.staticTexts["liveGuide.standalone.focus.channel"]
        let episode = app.staticTexts["liveGuide.standalone.focus.episode"]
        let overview = app.staticTexts["liveGuide.standalone.focus.overview"]

        XCTAssertTrue(beta.waitForExistence(timeout: 12), app.debugDescription)
        let initial = try await state(url)
        let schedule = try XCTUnwrap(initial.focusSchedule)
        let currentTime = try schedule.range(schedule.start, schedule.end)
        let nextTime = try schedule.range(schedule.end, schedule.upcomingEnd)
        let initialWindows = try XCTUnwrap(initial.guideWindows)
        XCTAssertEqual(initialWindows.map(\.channels), [["alpha", "beta"]])
        XCTAssertTrue(initial.lifecycle.isEmpty)
        XCTAssertTrue(initial.media.values.allSatisfy { $0 == 0 })
        focusGuideChannel(beta, in: app, with: remote)
        XCTAssertTrue(title.waitForExistence(timeout: 8), "The standalone guide must show the focused channel's current airing.")
        func assertDetails(title expectedTitle: String, time expectedTime: String,
                           channel expectedChannel: String, episode expectedEpisode: String?, overview expectedOverview: String) {
            XCTAssertTrue(title.wait(for: \.label, toEqual: expectedTitle, timeout: 6), app.debugDescription)
            XCTAssertEqual(time.label, expectedTime)
            XCTAssertTrue(channel.label.contains(expectedChannel))
            if let expectedEpisode { XCTAssertEqual(episode.label, expectedEpisode) }
            else { XCTAssertFalse(episode.exists) }
            XCTAssertEqual(overview.label, expectedOverview)
            XCTAssertFalse(hasFocus(title))
            XCTAssertLessThan(overview.frame.maxY, grid.frame.minY, "Read-only programme details must fit above the schedule.")
        }
        assertDetails(title: "Beta Program", time: currentTime, channel: "Beta Channel", episode: "Evening News (S2:E3)",
                      overview: "About the current Beta airing.")
        XCTAssertTrue(channel.label.contains("101.2"))

        for _ in 0..<5 where !hasFocus(betaCurrent) { remote.press(.right) }
        XCTAssertTrue(hasFocus(betaCurrent), app.debugDescription)
        assertDetails(title: "Beta Program", time: currentTime, channel: "Beta Channel", episode: "Evening News (S2:E3)",
                      overview: "About the current Beta airing.")
        for _ in 0..<4 where !hasFocus(betaFuture) { remote.press(.right) }
        XCTAssertTrue(hasFocus(betaFuture), app.debugDescription)
        assertDetails(title: "Beta Upcoming", time: nextTime, channel: "Beta Channel", episode: "Night Edition (S2:E4)",
                      overview: "About the next Beta airing.")
        let focusedFrame = app.screenshot()
        for caption in [title, time, channel, episode, overview] {
            try assertRenderedGuideCaption(caption.label, in: caption.frame, screenshot: focusedFrame, appFrame: app.frame)
        }
        let futureCapture = XCTAttachment(screenshot: focusedFrame)
        futureCapture.name = "Standalone guide shows the focused future airing with each complete caption"
        futureCapture.lifetime = .keepAlways
        add(futureCapture)
        let browsed = try await state(url)
        XCTAssertEqual(browsed.guideWindows, initialWindows)
        XCTAssertTrue(browsed.lifecycle.isEmpty)
        XCTAssertTrue(browsed.media.values.allSatisfy { $0 == 0 })
        XCTAssertEqual(browsed.invalidRequests, 0)

        selectStandaloneGuideFavorites(from: beta, in: app, with: remote)
        XCTAssertTrue(beta.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(title.waitForNonExistence(timeout: 4), "An excluded channel's focused airing must clear.")
        focusGuideChannel(alpha, in: app, with: remote)
        assertDetails(title: "Alpha Program", time: currentTime, channel: "Alpha Channel", episode: nil,
                      overview: "Description for the current program.")
        let filtered = try await state(url)
        XCTAssertEqual(filtered.guideWindows, initialWindows)
        XCTAssertTrue(filtered.lifecycle.isEmpty)
        XCTAssertTrue(filtered.media.values.allSatisfy { $0 == 0 })

        try await changeFavoriteGuideFixture("revoke-beta", at: url)
        app.terminate()
        app.launch()
        openStandaloneProgramGuide(in: app, with: remote)
        XCTAssertTrue(alpha.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertFalse(beta.exists)
        focusGuideChannel(alpha, in: app, with: remote)
        assertDetails(title: "Alpha Program", time: currentTime, channel: "Alpha Channel", episode: nil,
                      overview: "Description for the current program.")
        let allowed = try await state(url)
        XCTAssertEqual(allowed.guideWindows?.map(\.channels), [["alpha", "beta"], ["alpha"]])
        XCTAssertTrue(allowed.lifecycle.isEmpty)
        XCTAssertTrue(allowed.media.values.allSatisfy { $0 == 0 })
        XCTAssertTrue(hasFocus(alpha), app.debugDescription)
        remote.press(.select)
        XCTAssertTrue(element("playback-close", in: app).waitForExistence(timeout: 12), app.debugDescription)
        let tuner = ["prepare:alpha", "start:alpha"]
        var playing = try await state(url)
        for _ in 0..<60 where playing.lifecycle != tuner || (playing.media["alpha"] ?? 0) == 0 {
            try await Task.sleep(for: .milliseconds(100))
            playing = try await state(url)
        }
        XCTAssertEqual(playing.lifecycle, tuner)
        XCTAssertGreaterThan(playing.media["alpha"] ?? 0, 0)
        XCTAssertEqual(playing.media["beta"], 0)
        remote.press(.menu)
        var closed = try await state(url)
        for _ in 0..<50 where closed.lifecycle.last != "close:alpha" {
            try await Task.sleep(for: .milliseconds(100))
            closed = try await state(url)
        }
        XCTAssertEqual(closed.lifecycle, tuner + ["stop:alpha", "close:alpha"])
        XCTAssertTrue(closed.favoriteChanges.isEmpty)
        XCTAssertEqual(closed.recordingWrites, 0)
        XCTAssertEqual(closed.invalidRequests, 0)
    }

    func testSiriRemoteStandaloneGuideUsesAuthorizedThumbOnlyAfterPrimaryArtwork() async throws {
        guard ProcessInfo.processInfo.environment["MOONFIN_LIVE_GUIDE_TV_STANDALONE_PARENT_THUMB"] == "1" else {
            throw XCTSkip("Run with the standalone Apple TV parent Thumb artwork fixture.")
        }
        let url = try seededGuideFixture()
        continueAfterFailure = false
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launch()
        openStandaloneProgramGuide(in: app, with: remote)

        let grid = app.scrollViews["liveGuide.standalone.schedule"]
        let beta = grid.buttons["liveGuide.channel.beta"]
        let title = app.staticTexts["liveGuide.standalone.focus.title"]
        let artwork = app.images["liveGuide.standalone.focus.artwork"]
        let betaCurrent = grid.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Beta Program")).firstMatch
        let betaUpcoming = grid.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Beta Upcoming")).firstMatch
        let alphaCurrent = grid.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Alpha Program")).firstMatch
        let alphaUpcoming = grid.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Alpha Upcoming")).firstMatch
        let alphaGap = grid.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "liveGuide.gap.alpha.")).firstMatch

        func waitForArtwork(_ message: String, until ready: (ProgramArtworkReceipt) -> Bool) async throws -> ProgramArtworkReceipt {
            let initial = try await state(url)
            var receipt = try XCTUnwrap(initial.programArtwork)
            for _ in 0..<80 where !ready(receipt) {
                try await Task.sleep(for: .milliseconds(100))
                let latest = try await state(url)
                receipt = try XCTUnwrap(latest.programArtwork)
            }
            XCTAssertTrue(ready(receipt), message + " \(receipt)")
            return receipt
        }

        func assertColors(_ colors: [[Int]]) throws {
            XCTAssertTrue(artwork.waitForExistence(timeout: 8), app.debugDescription)
            let pixels = try livePreviewSample(artwork.screenshot()).rgb
            for color in colors {
                let count = stride(from: 0, to: pixels.count, by: 3).filter { index in
                    zip(pixels[index..<index + 3], color).allSatisfy { abs(Int($0) - $1) <= 26 }
                }.count
                XCTAssertGreaterThan(count, 24, "The exact artwork must contain the recognizable color \(color).")
            }
        }

        func refocusAlphaUpcoming() {
            remote.press(.right)
            XCTAssertTrue(hasFocus(alphaGap), app.debugDescription)
            remote.press(.left)
            XCTAssertTrue(hasFocus(alphaUpcoming), app.debugDescription)
        }

        XCTAssertTrue(beta.waitForExistence(timeout: 12), app.debugDescription)
        let initial = try await state(url)
        XCTAssertEqual(initial.guideWindows?.map(\.channels), [["alpha", "beta"]])
        focusGuideChannel(beta, in: app, with: remote)
        XCTAssertTrue(title.wait(for: \.label, toEqual: "Beta Program", timeout: 6), app.debugDescription)
        let held = try await waitForArtwork("An airing without Primary artwork must check the exact advertised Thumb owner.") {
            $0.held && $0.thumbOwners?.contains("held-thumb") == true
        }
        XCTAssertEqual(held.thumbOwners, ["held-thumb"])
        XCTAssertTrue(held.images.isEmpty)
        XCTAssertFalse(artwork.exists)

        for _ in 0..<7 where !hasFocus(betaUpcoming) { remote.press(.right) }
        XCTAssertTrue(hasFocus(betaUpcoming), app.debugDescription)
        XCTAssertTrue(title.wait(for: \.label, toEqual: "Beta Upcoming", timeout: 6), app.debugDescription)
        let ownColors = [[236, 59, 37], [44, 182, 88], [39, 119, 222], [239, 199, 58]]
        try assertColors(ownColors)
        try await changeFavoriteGuideFixture("release-program-artwork", at: url)
        let own = try await waitForArtwork("The older Thumb owner response should release while the new own Primary is visible.") { $0.released }
        try assertColors(ownColors)
        XCTAssertEqual(own.seriesOwners, [])
        XCTAssertEqual(own.parentOwners, [])
        XCTAssertEqual(own.thumbOwners, ["held-thumb"])
        XCTAssertEqual(own.thumbImages, [])
        XCTAssertEqual(own.images, ["beta-upcoming"])

        let primaryStages = [
            ("beta-series", [[153, 38, 173], [31, 194, 201], [196, 97, 25], [63, 182, 92]]),
            ("beta-parent", [[216, 61, 125], [37, 141, 182], [228, 205, 35], [91, 70, 197]]),
        ]
        for (owner, colors) in primaryStages {
            remote.press(.left)
            XCTAssertTrue(hasFocus(betaCurrent), app.debugDescription)
            let primary = try await waitForArtwork("The verified Primary must win over a competing Thumb.") { $0.images.contains(owner) }
            try assertColors(colors)
            XCTAssertEqual(primary.thumbOwners, ["held-thumb"])
            XCTAssertEqual(primary.thumbImages, [])
            remote.press(.right)
            XCTAssertTrue(hasFocus(betaUpcoming), app.debugDescription)
        }

        remote.press(.left)
        XCTAssertTrue(hasFocus(betaCurrent), app.debugDescription)
        XCTAssertTrue(title.wait(for: \.label, toEqual: "Beta Program", timeout: 6), app.debugDescription)
        let verified = try await waitForArtwork("The verified parent without a Primary tag must provide its exact Thumb.") {
            $0.thumbOwners?.contains("beta-thumb") == true && $0.thumbImages?.contains("beta-thumb") == true
        }
        XCTAssertEqual(verified.thumbOwners, ["held-thumb", "beta-thumb"])
        try assertColors([[171, 79, 27], [58, 220, 164], [95, 44, 157], [49, 106, 212]])
        let thumbCapture = XCTAttachment(screenshot: app.screenshot())
        thumbCapture.name = "Verified parent Thumb artwork beside the exact focused programme"
        thumbCapture.lifetime = .keepAlways
        add(thumbCapture)

        remote.press(.up)
        XCTAssertTrue(hasFocus(alphaCurrent), app.debugDescription)
        let deniedPrimary = try await waitForArtwork("An advertised parent Primary gets explicit audience-specific denial.") {
            $0.parentOwners?.contains("denied-parent") == true
        }
        XCTAssertTrue(artwork.waitForNonExistence(timeout: 4), "The denied Primary must clear the old Thumb.")
        XCTAssertEqual(deniedPrimary.thumbOwners, verified.thumbOwners)

        remote.press(.right)
        XCTAssertTrue(hasFocus(alphaUpcoming), app.debugDescription)
        let redirect = try await waitForArtwork("The exact Thumb image offers the isolated alternate-origin redirect.") {
            $0.thumbImages?.contains("redirect-thumb") == true
        }
        XCTAssertFalse(artwork.waitForExistence(timeout: 1), "A redirected Thumb must leave no picture.")
        XCTAssertEqual(redirect.redirectTargetHits, 0)

        refocusAlphaUpcoming()
        let decoy = try await waitForArtwork("The owner's Primary tag matches the advertisement, but its Thumb tag differs.") {
            $0.mismatched && $0.thumbOwners?.contains("wrong-thumb") == true
        }
        XCTAssertFalse(artwork.waitForExistence(timeout: 1), "The owner's matching Primary tag cannot authorize a different Thumb.")
        XCTAssertEqual(decoy.thumbImages, redirect.thumbImages)

        refocusAlphaUpcoming()
        let denied = try await waitForArtwork("The fixture explicitly refuses access to the advertised Thumb owner.") {
            $0.thumbOwners?.contains("denied-thumb") == true
        }
        XCTAssertFalse(artwork.waitForExistence(timeout: 1), "An explicitly denied Thumb cannot supply a picture.")
        XCTAssertEqual(denied.thumbImages, redirect.thumbImages)

        refocusAlphaUpcoming()
        _ = try await waitForArtwork("The fourth Alpha Upcoming detail advertises a non-item Thumb alias.") {
            $0.details.filter { $0 == "alpha-upcoming" }.count == 4
        }
        XCTAssertFalse(artwork.waitForExistence(timeout: 1), "A non-item Thumb alias cannot authorize artwork.")

        remote.press(.left)
        XCTAssertTrue(hasFocus(alphaCurrent), app.debugDescription)
        _ = try await waitForArtwork("The second Alpha Program detail advertises a malformed higher-priority parent.") {
            $0.details.filter { $0 == "alpha-program" }.count == 2
        }
        XCTAssertFalse(artwork.waitForExistence(timeout: 1), "A malformed Primary identity cannot broaden to a Thumb.")

        let final = try await state(url)
        XCTAssertEqual(final.programArtwork?.seriesOwners, ["beta-series"])
        XCTAssertEqual(final.programArtwork?.parentOwners, ["beta-parent", "denied-parent"])
        XCTAssertEqual(final.programArtwork?.thumbOwners, ["held-thumb", "beta-thumb", "redirect-thumb", "wrong-thumb", "denied-thumb"])
        XCTAssertEqual(final.programArtwork?.thumbImages, ["beta-thumb", "redirect-thumb"])
        XCTAssertEqual(final.programArtwork?.images.filter { $0 != "beta-upcoming" }, ["beta-series", "beta-parent", "beta-thumb", "redirect-thumb"])
        XCTAssertEqual(final.programArtwork?.redirectTargetHits, 0)
        XCTAssertEqual(final.guideWindows, initial.guideWindows)
        XCTAssertTrue(final.lifecycle.isEmpty)
        XCTAssertTrue(final.media.values.allSatisfy { $0 == 0 })
        XCTAssertTrue(final.favoriteChanges.isEmpty)
        XCTAssertEqual(final.recordingWrites, 0)
        XCTAssertEqual(final.invalidRequests, 0)
    }

    func testSiriRemoteStandaloneGuideUsesOnlyTheConfirmedParentPrimary() async throws {
        guard ProcessInfo.processInfo.environment["MOONFIN_LIVE_GUIDE_TV_STANDALONE_PARENT_PRIMARY"] == "1" else {
            throw XCTSkip("Run with the standalone Apple TV parent Primary artwork fixture.")
        }
        let url = try seededGuideFixture()
        continueAfterFailure = false
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launch()
        openStandaloneProgramGuide(in: app, with: remote)

        let grid = app.scrollViews["liveGuide.standalone.schedule"]
        let beta = grid.buttons["liveGuide.channel.beta"]
        let title = app.staticTexts["liveGuide.standalone.focus.title"]
        let artwork = app.images["liveGuide.standalone.focus.artwork"]
        let betaCurrent = grid.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Beta Program")).firstMatch
        let betaUpcoming = grid.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Beta Upcoming")).firstMatch
        let alphaCurrent = grid.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Alpha Program")).firstMatch
        let alphaUpcoming = grid.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Alpha Upcoming")).firstMatch
        let alphaGap = grid.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "liveGuide.gap.alpha.")).firstMatch
        let ownColors = [[236, 59, 37], [44, 182, 88], [39, 119, 222], [239, 199, 58]]
        let seriesColors = [[153, 38, 173], [31, 194, 201], [196, 97, 25], [63, 182, 92]]
        let parentColors = [[216, 61, 125], [37, 141, 182], [228, 205, 35], [91, 70, 197]]

        func waitForArtwork(_ message: String, until ready: (ProgramArtworkReceipt) -> Bool) async throws -> ProgramArtworkReceipt {
            let initial = try await state(url)
            var receipt = try XCTUnwrap(initial.programArtwork)
            for _ in 0..<80 where !ready(receipt) {
                try await Task.sleep(for: .milliseconds(100))
                let latest = try await state(url)
                receipt = try XCTUnwrap(latest.programArtwork)
            }
            XCTAssertTrue(ready(receipt), message + " \(receipt)")
            return receipt
        }

        func assertArtworkColors(_ colors: [[Int]]) throws {
            XCTAssertTrue(artwork.waitForExistence(timeout: 8), app.debugDescription)
            let pixels = try livePreviewSample(artwork.screenshot()).rgb
            for color in colors {
                let count = stride(from: 0, to: pixels.count, by: 3).filter { index in
                    zip(pixels[index..<index + 3], color).allSatisfy { abs(Int($0) - $1) <= 26 }
                }.count
                XCTAssertGreaterThan(count, 24, "The exact artwork must contain the recognizable color \(color).")
            }
        }

        func refocusAlphaUpcoming() {
            remote.press(.right)
            XCTAssertTrue(hasFocus(alphaGap), app.debugDescription)
            remote.press(.left)
            XCTAssertTrue(hasFocus(alphaUpcoming), app.debugDescription)
        }

        XCTAssertTrue(beta.waitForExistence(timeout: 12), app.debugDescription)
        let initial = try await state(url)
        XCTAssertEqual(initial.guideWindows?.map(\.channels), [["alpha", "beta"]])
        focusGuideChannel(beta, in: app, with: remote)
        XCTAssertTrue(title.wait(for: \.label, toEqual: "Beta Program", timeout: 6), app.debugDescription)
        let held = try await waitForArtwork("An airing without own or Series Primary must check its exact parent in this user's library.") {
            $0.held && $0.parentOwners?.contains("held-parent") == true
        }
        XCTAssertEqual(held.parentOwners, ["held-parent"])
        XCTAssertTrue(held.images.isEmpty)
        XCTAssertFalse(artwork.exists)

        for _ in 0..<7 where !hasFocus(betaUpcoming) { remote.press(.right) }
        XCTAssertTrue(hasFocus(betaUpcoming), app.debugDescription)
        XCTAssertTrue(title.wait(for: \.label, toEqual: "Beta Upcoming", timeout: 6), app.debugDescription)
        try assertArtworkColors(ownColors)
        try await changeFavoriteGuideFixture("release-program-artwork", at: url)
        let released = try await waitForArtwork("The older parent's response should be released after moving focus.") { $0.released }
        try assertArtworkColors(ownColors)
        XCTAssertEqual(released.seriesOwners, [])
        XCTAssertEqual(released.parentOwners, ["held-parent"])
        XCTAssertEqual(released.images, ["beta-upcoming"], "The stale parent's authorization must never start an image request.")

        remote.press(.left)
        XCTAssertTrue(hasFocus(betaCurrent), app.debugDescription)
        _ = try await waitForArtwork("An exact Series Primary must win ahead of a competing parent Primary.") {
            $0.seriesOwners?.contains("beta-series") == true && $0.images.contains("beta-series")
        }
        try assertArtworkColors(seriesColors)
        let trustedSeries = try await state(url)
        XCTAssertEqual(trustedSeries.programArtwork?.parentOwners, ["held-parent"])

        remote.press(.right)
        XCTAssertTrue(hasFocus(betaUpcoming), app.debugDescription)
        remote.press(.left)
        XCTAssertTrue(hasFocus(betaCurrent), app.debugDescription)
        XCTAssertTrue(title.wait(for: \.label, toEqual: "Beta Program", timeout: 6), app.debugDescription)
        _ = try await waitForArtwork("A Series ID without an image tag must permit the exact authorized parent Primary.") {
            $0.parentOwners?.contains("beta-parent") == true && $0.images.contains("beta-parent")
        }
        try assertArtworkColors(parentColors)
        let parentCapture = XCTAttachment(screenshot: app.screenshot())
        parentCapture.name = "Exact verified parent Primary pixels beside the current Beta programme"
        parentCapture.lifetime = .keepAlways
        add(parentCapture)

        remote.press(.up)
        XCTAssertTrue(hasFocus(alphaCurrent), app.debugDescription)
        let deniedSeries = try await waitForArtwork("The competing Series owner receives an explicit access denial.") {
            $0.seriesOwners?.contains("denied-series") == true
        }
        XCTAssertTrue(artwork.waitForNonExistence(timeout: 4), "A denied Series owner must clear the old picture.")
        XCTAssertEqual(deniedSeries.parentOwners, ["held-parent", "beta-parent"])

        remote.press(.right)
        XCTAssertTrue(hasFocus(alphaUpcoming), app.debugDescription)
        let redirected = try await waitForArtwork("A confirmed parent offers a Primary that redirects to a different local origin.") {
            $0.images.contains("redirect-parent")
        }
        XCTAssertFalse(artwork.waitForExistence(timeout: 1), "The parent image must not follow its redirect.")
        XCTAssertEqual(redirected.redirectTargetHits, 0)

        refocusAlphaUpcoming()
        let mismatched = try await waitForArtwork("The fixture should report a different Primary tag for the exact parent.") {
            $0.mismatched && $0.parentOwners?.contains("wrong-parent") == true
        }
        XCTAssertFalse(artwork.waitForExistence(timeout: 1), "A mismatched tag must not open the parent's image.")
        XCTAssertEqual(mismatched.images, redirected.images)

        refocusAlphaUpcoming()
        let mismatchedID = try await waitForArtwork("The owner response returns a different item ID with the advertised tag.") {
            $0.parentOwners?.contains("wrong-id-parent") == true
        }
        XCTAssertFalse(artwork.waitForExistence(timeout: 1), "A different owner item must not provide artwork.")
        XCTAssertEqual(mismatchedID.images, redirected.images)

        refocusAlphaUpcoming()
        let deniedParent = try await waitForArtwork("The advertised parent itself must be checked under the active user.") {
            $0.parentOwners?.contains("denied-parent") == true
        }
        XCTAssertFalse(artwork.waitForExistence(timeout: 1), "A denied parent must not produce artwork.")
        XCTAssertEqual(deniedParent.images, redirected.images)

        refocusAlphaUpcoming()
        _ = try await waitForArtwork("The fifth Alpha Upcoming detail should advertise a non-item parent alias.") {
            $0.details.filter { $0 == "alpha-upcoming" }.count == 5
        }
        XCTAssertFalse(artwork.waitForExistence(timeout: 1), "A non-item parent alias cannot authorize a lower fallback.")

        remote.press(.left)
        XCTAssertTrue(hasFocus(alphaCurrent), app.debugDescription)
        _ = try await waitForArtwork("The second Alpha Program detail should advertise a malformed Series identity.") {
            $0.details.filter { $0 == "alpha-program" }.count == 2
        }
        XCTAssertFalse(artwork.waitForExistence(timeout: 1), "A malformed Series identity cannot broaden to a different owner.")

        let final = try await state(url)
        XCTAssertEqual(final.programArtwork?.seriesOwners, ["beta-series", "denied-series"])
        XCTAssertEqual(final.programArtwork?.parentOwners, ["held-parent", "beta-parent", "redirect-parent", "wrong-parent", "wrong-id-parent", "denied-parent"])
        XCTAssertEqual(final.programArtwork?.images, redirected.images)
        XCTAssertEqual(final.programArtwork?.redirectTargetHits, 0)
        XCTAssertEqual(final.guideWindows, initial.guideWindows)
        XCTAssertTrue(final.lifecycle.isEmpty)
        XCTAssertTrue(final.media.values.allSatisfy { $0 == 0 })
        XCTAssertTrue(final.favoriteChanges.isEmpty)
        XCTAssertEqual(final.recordingWrites, 0)
        XCTAssertEqual(final.invalidRequests, 0)
    }

    func testSiriRemoteStandaloneGuideUsesOnlyTheConfirmedSeriesPrimaryFallback() async throws {
        guard ProcessInfo.processInfo.environment["MOONFIN_LIVE_GUIDE_TV_STANDALONE_SERIES_ARTWORK"] == "1" else {
            throw XCTSkip("Run with the standalone Apple TV Series artwork fixture.")
        }
        let url = try seededGuideFixture()
        continueAfterFailure = false
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launch()
        openStandaloneProgramGuide(in: app, with: remote)

        let grid = app.scrollViews["liveGuide.standalone.schedule"]
        let beta = grid.buttons["liveGuide.channel.beta"]
        let title = app.staticTexts["liveGuide.standalone.focus.title"]
        let artwork = app.images["liveGuide.standalone.focus.artwork"]
        let betaCurrent = grid.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Beta Program")).firstMatch
        let betaUpcoming = grid.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Beta Upcoming")).firstMatch
        let alphaCurrent = grid.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Alpha Program")).firstMatch
        let alphaUpcoming = grid.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Alpha Upcoming")).firstMatch
        let alphaGap = grid.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "liveGuide.gap.alpha.")).firstMatch
        let ownColors = [[236, 59, 37], [44, 182, 88], [39, 119, 222], [239, 199, 58]]
        let seriesColors = [[153, 38, 173], [31, 194, 201], [196, 97, 25], [63, 182, 92]]

        func waitForArtwork(_ message: String, until ready: (ProgramArtworkReceipt) -> Bool) async throws -> ProgramArtworkReceipt {
            let initial = try await state(url)
            var receipt = try XCTUnwrap(initial.programArtwork)
            for _ in 0..<80 where !ready(receipt) {
                try await Task.sleep(for: .milliseconds(100))
                let latest = try await state(url)
                receipt = try XCTUnwrap(latest.programArtwork)
            }
            XCTAssertTrue(ready(receipt), message + " \(receipt)")
            return receipt
        }

        func assertArtworkColors(_ colors: [[Int]]) throws {
            XCTAssertTrue(artwork.waitForExistence(timeout: 8), app.debugDescription)
            let pixels = try livePreviewSample(artwork.screenshot()).rgb
            for color in colors {
                let count = stride(from: 0, to: pixels.count, by: 3).filter { index in
                    zip(pixels[index..<index + 3], color).allSatisfy { abs(Int($0) - $1) <= 26 }
                }.count
                XCTAssertGreaterThan(count, 24, "The exact artwork must contain the recognizable color \(color).")
            }
        }

        XCTAssertTrue(beta.waitForExistence(timeout: 12), app.debugDescription)
        let initial = try await state(url)
        XCTAssertEqual(initial.guideWindows?.map(\.channels), [["alpha", "beta"]])
        focusGuideChannel(beta, in: app, with: remote)
        XCTAssertTrue(title.wait(for: \.label, toEqual: "Beta Program", timeout: 6), app.debugDescription)
        let held = try await waitForArtwork("The absent own Primary must request the exact advertised series in this user library.") {
            $0.held && $0.seriesOwners?.contains("held-series") == true
        }
        XCTAssertFalse(held.images.contains("held-series"))
        XCTAssertFalse(artwork.exists)

        for _ in 0..<7 where !hasFocus(betaUpcoming) { remote.press(.right) }
        XCTAssertTrue(hasFocus(betaUpcoming), app.debugDescription)
        XCTAssertTrue(title.wait(for: \.label, toEqual: "Beta Upcoming", timeout: 6), app.debugDescription)
        try assertArtworkColors(ownColors)
        try await changeFavoriteGuideFixture("release-program-artwork", at: url)
        let released = try await waitForArtwork("Release the older series authorization after focus changed.") { $0.released }
        try assertArtworkColors(ownColors)
        XCTAssertFalse(released.seriesOwners?.contains("unused-series") ?? true, "A valid own Primary must win before requesting a series owner.")
        XCTAssertEqual(released.images, ["beta-upcoming"], "The superseded owner must never start an image request.")

        for _ in 0..<4 where !hasFocus(betaCurrent) { remote.press(.left) }
        XCTAssertTrue(hasFocus(betaCurrent), app.debugDescription)
        XCTAssertTrue(title.wait(for: \.label, toEqual: "Beta Program", timeout: 6), app.debugDescription)
        _ = try await waitForArtwork("Only the confirmed current series should supply the programme picture.") {
            $0.seriesOwners?.contains("beta-series") == true && $0.images.contains("beta-series")
        }
        try assertArtworkColors(seriesColors)
        let captured = XCTAttachment(screenshot: app.screenshot())
        captured.name = "Exact verified Series Primary pixels beside the current Beta programme"
        captured.lifetime = .keepAlways
        add(captured)

        remote.press(.up)
        XCTAssertTrue(hasFocus(alphaCurrent), app.debugDescription)
        XCTAssertTrue(title.wait(for: \.label, toEqual: "Alpha Program", timeout: 6), app.debugDescription)
        _ = try await waitForArtwork("Alpha's advertised series must be checked under this user's library access.") {
            $0.seriesOwners?.contains("denied-series") == true
        }
        XCTAssertFalse(artwork.waitForExistence(timeout: 1), "A denied owner provides no artwork.")

        remote.press(.right)
        XCTAssertTrue(hasFocus(alphaUpcoming), app.debugDescription)
        XCTAssertTrue(title.wait(for: \.label, toEqual: "Alpha Upcoming", timeout: 6), app.debugDescription)
        let redirected = try await waitForArtwork("Request the exact confirmed series image once before refusing its redirect.") {
            $0.images.contains("redirect-series")
        }
        XCTAssertFalse(artwork.waitForExistence(timeout: 1), "The redirect must not provide artwork.")
        XCTAssertEqual(redirected.redirectTargetHits, 0)

        remote.press(.right)
        XCTAssertTrue(hasFocus(alphaGap), app.debugDescription)
        XCTAssertTrue(title.wait(for: \.label, toEqual: "Alpha Channel", timeout: 6), app.debugDescription)
        remote.press(.left)
        XCTAssertTrue(hasFocus(alphaUpcoming), app.debugDescription)
        let wrongOwner = try await waitForArtwork("The fixture must return the wrong owner for the second advertisement.") { $0.mismatched }
        XCTAssertFalse(artwork.waitForExistence(timeout: 1), "Requiring a matching owner must keep stale artwork out of the guide.")
        XCTAssertEqual(wrongOwner.images, ["beta-upcoming", "beta-series", "redirect-series"])
        XCTAssertEqual(wrongOwner.redirectTargetHits, 0)
        XCTAssertFalse(wrongOwner.seriesOwners?.contains("unused-series") ?? true)

        remote.press(.down)
        XCTAssertTrue(hasFocus(betaUpcoming), app.debugDescription)
        XCTAssertTrue(title.wait(for: \.label, toEqual: "Beta Upcoming", timeout: 6), app.debugDescription)
        _ = try await waitForArtwork("Malformed fallback hints must preserve a valid own Primary.") {
            $0.images.filter { $0 == "beta-upcoming" }.count == 2
        }
        try assertArtworkColors(ownColors)

        remote.press(.up)
        XCTAssertTrue(hasFocus(alphaUpcoming), app.debugDescription)
        XCTAssertTrue(title.wait(for: \.label, toEqual: "Alpha Upcoming", timeout: 6), app.debugDescription)
        _ = try await waitForArtwork("The fixture must advertise malformed fallback data for an airing without its own Primary.") {
            $0.details.filter { $0 == "alpha-upcoming" }.count == 3
        }
        XCTAssertFalse(artwork.waitForExistence(timeout: 1), "Malformed fallback data must leave the programme without artwork.")
        let malformedFallback = try await state(url)
        XCTAssertEqual(malformedFallback.programArtwork?.seriesOwners, wrongOwner.seriesOwners)
        XCTAssertEqual(malformedFallback.programArtwork?.images, wrongOwner.images + ["beta-upcoming"])

        let final = try await state(url)
        XCTAssertEqual(final.programArtwork?.images, ["beta-upcoming", "beta-series", "redirect-series", "beta-upcoming"])
        XCTAssertEqual(final.programArtwork?.seriesOwners, wrongOwner.seriesOwners)
        XCTAssertEqual(final.guideWindows, initial.guideWindows)
        XCTAssertTrue(final.lifecycle.isEmpty)
        XCTAssertTrue(final.media.values.allSatisfy { $0 == 0 })
        XCTAssertTrue(final.favoriteChanges.isEmpty)
        XCTAssertEqual(final.recordingWrites, 0)
        XCTAssertEqual(final.invalidRequests, 0)
    }

    func testSiriRemoteStandaloneGuideArtworkKeepsOnlyTheFocusedAuthorizedPrimary() async throws {
        guard ProcessInfo.processInfo.environment["MOONFIN_LIVE_GUIDE_TV_STANDALONE_ARTWORK"] == "1" else {
            throw XCTSkip("Run with the standalone Apple TV programme artwork fixture.")
        }
        let url = try seededGuideFixture()
        continueAfterFailure = false
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launch()
        openStandaloneProgramGuide(in: app, with: remote)

        let grid = app.scrollViews["liveGuide.standalone.schedule"]
        let alpha = grid.buttons["liveGuide.channel.alpha"]
        let beta = grid.buttons["liveGuide.channel.beta"]
        let betaCurrent = grid.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Beta Program")).firstMatch
        let betaUpcoming = grid.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Beta Upcoming")).firstMatch
        let betaGap = grid.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "liveGuide.gap.beta.")).firstMatch
        let alphaCurrent = grid.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Alpha Program")).firstMatch
        let title = app.staticTexts["liveGuide.standalone.focus.title"]
        let overview = app.staticTexts["liveGuide.standalone.focus.overview"]
        let artwork = app.images["liveGuide.standalone.focus.artwork"]

        func waitForReceipt(_ explanation: String, until ready: (ProgramArtworkReceipt) -> Bool) async throws -> ProgramArtworkReceipt {
            let initial = try await state(url)
            var current = try XCTUnwrap(initial.programArtwork)
            for _ in 0..<80 where !ready(current) {
                try await Task.sleep(for: .milliseconds(100))
                let latest = try await state(url)
                current = try XCTUnwrap(latest.programArtwork)
            }
            XCTAssertTrue(ready(current), explanation + " \(current)")
            return current
        }
        func assertRecognizablePrimary() throws {
            let pixels = try livePreviewSample(artwork.screenshot()).rgb
            let colors = [[236, 59, 37], [44, 182, 88], [39, 119, 222], [239, 199, 58]]
            for color in colors {
                let count = stride(from: 0, to: pixels.count, by: 3).filter { index in
                    zip(pixels[index..<index + 3], color).allSatisfy { abs(Int($0) - $1) <= 26 }
                }.count
                XCTAssertGreaterThan(count, 24, "The exact next-airing Primary's four recognizable colors must be visible.")
            }
        }

        XCTAssertTrue(beta.waitForExistence(timeout: 12), app.debugDescription)
        let initial = try await state(url)
        XCTAssertEqual(initial.guideWindows?.map(\.channels), [["alpha", "beta"]])
        XCTAssertTrue(initial.lifecycle.isEmpty)
        focusGuideChannel(beta, in: app, with: remote)
        XCTAssertTrue(title.wait(for: \.label, toEqual: "Beta Program", timeout: 8), app.debugDescription)
        let held = try await waitForReceipt("The focused current airing must request its own authorized programme metadata.") { $0.held }
        XCTAssertEqual(held.details, ["beta-program"])
        XCTAssertTrue(held.images.isEmpty)
        XCTAssertFalse(artwork.exists)

        for _ in 0..<7 where !hasFocus(betaUpcoming) { remote.press(.right) }
        XCTAssertTrue(hasFocus(betaUpcoming), app.debugDescription)
        XCTAssertTrue(title.wait(for: \.label, toEqual: "Beta Upcoming", timeout: 6), app.debugDescription)
        XCTAssertTrue(artwork.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(overview.label, "About the next Beta airing.")
        try assertRecognizablePrimary()
        let capture = XCTAttachment(screenshot: app.screenshot())
        capture.name = "Exact next-airing Primary beside readable standalone guide details"
        capture.lifetime = .keepAlways
        add(capture)
        try await changeFavoriteGuideFixture("release-program-artwork", at: url)
        let released = try await waitForReceipt("The held previous metadata response should be released.") { $0.released }
        XCTAssertEqual(released.details, ["beta-program", "beta-upcoming"])
        XCTAssertEqual(released.images, ["beta-upcoming"])
        try assertRecognizablePrimary()

        for _ in 0..<4 where !hasFocus(betaGap) { remote.press(.right) }
        XCTAssertTrue(hasFocus(betaGap), app.debugDescription)
        XCTAssertTrue(title.wait(for: \.label, toEqual: "Beta Channel", timeout: 6), app.debugDescription)
        XCTAssertTrue(artwork.waitForNonExistence(timeout: 3), app.debugDescription)
        try await Task.sleep(for: .milliseconds(800))
        let gap = try await state(url)
        XCTAssertEqual(gap.programArtwork?.details, released.details)
        XCTAssertEqual(gap.programArtwork?.images, released.images)

        for _ in 0..<4 where !hasFocus(betaCurrent) { remote.press(.left) }
        XCTAssertTrue(hasFocus(betaCurrent), app.debugDescription)
        XCTAssertTrue(title.wait(for: \.label, toEqual: "Beta Program", timeout: 6), app.debugDescription)
        _ = try await waitForReceipt("The fixture should return a different channel on that programme detail.") { $0.mismatched }
        XCTAssertFalse(artwork.waitForExistence(timeout: 1), app.debugDescription)

        for _ in 0..<3 where !hasFocus(alphaCurrent) { remote.press(.up) }
        XCTAssertTrue(hasFocus(alphaCurrent), app.debugDescription)
        XCTAssertTrue(title.wait(for: \.label, toEqual: "Alpha Program", timeout: 6), app.debugDescription)
        _ = try await waitForReceipt("The exact Alpha Primary endpoint should attempt the redirect fixture.") { $0.images.contains("alpha-program") }
        XCTAssertFalse(artwork.waitForExistence(timeout: 1), app.debugDescription)
        let final = try await state(url)
        let receipt = try XCTUnwrap(final.programArtwork)
        XCTAssertFalse(receipt.images.contains("beta-program"), "Neither stale nor mismatched Beta metadata can authorize an image request.")
        XCTAssertEqual(receipt.redirectTargetHits, 0, "Programme artwork must not follow the alternate-origin redirect.")
        XCTAssertTrue(receipt.images.allSatisfy { ["beta-upcoming", "alpha-program"].contains($0) })
        XCTAssertEqual(final.guideWindows, initial.guideWindows)
        XCTAssertTrue(final.lifecycle.isEmpty)
        XCTAssertTrue(final.media.values.allSatisfy { $0 == 0 })
        XCTAssertEqual(final.invalidRequests, 0)

        for _ in 0..<6 where !hasFocus(alpha) { remote.press(.left) }
        XCTAssertTrue(hasFocus(alpha), app.debugDescription)
        remote.press(.down)
        XCTAssertTrue(hasFocus(beta), app.debugDescription)
        for _ in 0..<7 where !hasFocus(betaUpcoming) { remote.press(.right) }
        XCTAssertTrue(hasFocus(betaUpcoming), app.debugDescription)
        XCTAssertTrue(artwork.waitForExistence(timeout: 8), app.debugDescription)
        try assertRecognizablePrimary()

        selectStandaloneGuideFavorites(from: beta, in: app, with: remote)
        XCTAssertTrue(beta.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(title.waitForNonExistence(timeout: 4), "The filtered-out airing's details must clear.")
        XCTAssertTrue(artwork.waitForNonExistence(timeout: 4), "The filtered-out airing's image must clear.")
        XCTAssertTrue(alpha.exists, app.debugDescription)
        let filtered = try await state(url)
        XCTAssertEqual(filtered.guideWindows, final.guideWindows)
        XCTAssertTrue(filtered.lifecycle.isEmpty)
        XCTAssertTrue(filtered.media.values.allSatisfy { $0 == 0 })
        XCTAssertEqual(filtered.invalidRequests, 0)
    }

    func testSiriRemoteGuideShowsTheFocusedChannelAndAiringWithoutTuning() async throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_LIVE_PLAYER_GUIDE_TV_URL"],
              let url = URL(string: address), url.host == "127.0.0.1" else {
            throw XCTSkip("Run with the seeded Apple TV guide focus HLS fixture.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        app.launch()
        openAlpha(in: app, with: remote)
        openProgramGuide(in: app, with: remote)

        let preview = app.buttons["playback.guide.preview"]
        let current = app.buttons["playback.guide.current"]
        let betaRow = app.buttons["liveGuide.channel.beta"]
        let betaNow = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Beta Program")).firstMatch
        let betaNext = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Beta Upcoming")).firstMatch
        let focusedTitle = app.staticTexts["playback.guide.focus.title"]
        let focusedChannel = app.staticTexts["playback.guide.focus.channel"]
        let focusedTime = app.staticTexts["playback.guide.focus.time"]
        let focusedEpisode = app.staticTexts["playback.guide.focus.episode"]
        let focusedOverview = app.staticTexts["playback.guide.focus.overview"]
        let expectedAlpha = ["prepare:alpha", "start:alpha"]

        XCTAssertTrue(current.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(current.label.contains("Alpha Program"))
        XCTAssertTrue(preview.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
        if ProcessInfo.processInfo.environment["MOONFIN_LIVE_PLAYER_GUIDE_TV_PROVIDER"] == "emby" {
            XCTAssertTrue(app.buttons["liveGuide.tvFilter.all"].exists)
            XCTAssertTrue(app.buttons["liveGuide.tvFilter.favorites"].exists)
            XCTAssertFalse(app.buttons["liveGuide.tvFilter.movies"].exists)
            XCTAssertFalse(app.buttons["liveGuide.tvFilter.series"].exists)
            XCTAssertFalse(app.buttons["liveGuide.tvFilter.genres"].exists)
        }
        XCTAssertTrue(betaRow.waitForExistence(timeout: 8), app.debugDescription)
        focusGuideChannel(betaRow, in: app, with: remote)
        XCTAssertTrue(app.buttons["liveGuide.channel.alpha"].isSelected)

        let initial = try await state(url)
        let schedule = try XCTUnwrap(initial.focusSchedule)
        XCTAssertTrue(focusedTitle.waitForExistence(timeout: 8),
                      "The focused channel's current airing should appear beside the active video. \(app.debugDescription)")
        XCTAssertEqual(focusedTitle.label, "Beta Program")
        XCTAssertTrue(focusedChannel.label.contains("101.2"))
        XCTAssertTrue(focusedChannel.label.contains("Beta Channel"))
        XCTAssertEqual(focusedTime.label, try schedule.range(schedule.start, schedule.end))
        XCTAssertEqual(focusedEpisode.label, "Evening News (S2:E3)")
        XCTAssertEqual(focusedOverview.label, "About the current Beta airing.")
        XCTAssertTrue(app.images["playback.guide.focus.recording"].exists)

        for _ in 0..<4 where !hasFocus(betaNow) { remote.press(.right) }
        XCTAssertTrue(hasFocus(betaNow), app.debugDescription)
        XCTAssertEqual(focusedTitle.label, "Beta Program")
        for _ in 0..<3 where !hasFocus(betaNext) { remote.press(.right) }
        XCTAssertTrue(hasFocus(betaNext), app.debugDescription)
        XCTAssertTrue(focusedTitle.wait(for: \.label, toEqual: "Beta Upcoming", timeout: 6), app.debugDescription)
        let upcomingTime = try schedule.range(schedule.end, schedule.upcomingEnd)
        XCTAssertEqual(focusedTime.label, upcomingTime)
        XCTAssertEqual(focusedEpisode.label, "Night Edition (S2:E4)")
        XCTAssertEqual(focusedOverview.label, "About the next Beta airing.")
        XCTAssertFalse(app.images["playback.guide.focus.recording"].exists)
        XCTAssertGreaterThan(app.navigationBars["Program Guide"].frame.width - preview.frame.width, 450,
                             "The TV guide must provide enough room for both the live picture and legible program details.")
        XCTAssertTrue(app.buttons["liveGuide.channel.alpha"].isSelected)
        let focusedFrame = app.screenshot()
        let browse = XCTAttachment(screenshot: focusedFrame)
        browse.name = "Focused Beta Upcoming with Alpha still playing"
        browse.lifetime = .keepAlways
        add(browse)
        try assertRenderedGuideCaption(upcomingTime, in: focusedTime.frame, screenshot: focusedFrame, appFrame: app.frame)
        try assertRenderedGuideCaption("101.2 Beta Channel", in: focusedChannel.frame, screenshot: focusedFrame, appFrame: app.frame)
        try await assertMovingPreview(preview, in: app, name: "Alpha preview while focused on Beta")

        let browsing = try await state(url)
        XCTAssertEqual(browsing.lifecycle, expectedAlpha)
        XCTAssertGreaterThan(browsing.media["alpha"] ?? 0, 0)
        XCTAssertEqual(browsing.media["beta"], 0)
        XCTAssertEqual(browsing.recordingWrites, 0)
        XCTAssertEqual(browsing.invalidRequests, 0)

        remote.press(.menu)
        XCTAssertTrue(preview.waitForNonExistence(timeout: 8), app.debugDescription)
        openProgramGuide(in: app, with: remote)
        XCTAssertTrue(preview.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
        XCTAssertTrue(current.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(current.label.contains("Alpha Program"))
        XCTAssertFalse(focusedTitle.exists)
        let returned = try await state(url)
        XCTAssertEqual(returned.lifecycle, expectedAlpha)

        remote.press(.menu)
        XCTAssertTrue(preview.waitForNonExistence(timeout: 8), app.debugDescription)
        remote.press(.menu)
        var closed = try await state(url)
        for _ in 0..<50 where closed.lifecycle.last != "close:alpha" {
            try await Task.sleep(for: .milliseconds(100))
            closed = try await state(url)
        }
        XCTAssertEqual(closed.lifecycle, expectedAlpha + ["stop:alpha", "close:alpha"])
        XCTAssertEqual(closed.media["beta"], 0)
        XCTAssertEqual(closed.recordingWrites, 0)
        XCTAssertEqual(closed.invalidRequests, 0)
    }

    private func assertRenderedGuideCaption(_ expected: String, in caption: CGRect, screenshot: XCUIScreenshot,
                                            appFrame: CGRect, alternateRecognition: String? = nil) throws {
        XCTAssertTrue(appFrame.contains(caption), "The guide caption must fit inside the visible app.")
        let image = try XCTUnwrap(screenshot.image.cgImage)
        let scaleX = CGFloat(image.width) / appFrame.width
        let scaleY = CGFloat(image.height) / appFrame.height
        let area = caption.insetBy(dx: -4, dy: -4).intersection(appFrame)
        let region = CGRect(x: (area.minX - appFrame.minX) * scaleX, y: (area.minY - appFrame.minY) * scaleY,
                            width: area.width * scaleX, height: area.height * scaleY).integral
        let crop = try XCTUnwrap(image.cropping(to: region))
        let recognition = VNRecognizeTextRequest()
        recognition.recognitionLanguages = ["en-US"]
        recognition.usesLanguageCorrection = false
        try VNImageRequestHandler(cgImage: crop).perform([recognition])
        let visible = (recognition.results ?? []).sorted { $0.boundingBox.minX < $1.boundingBox.minX }
            .compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
        func normalized(_ text: String) -> String {
            text.lowercased().filter { $0.isLetter || $0.isNumber }
        }
        let accepted = [expected, alternateRecognition].compactMap { $0 }.map(normalized)
        XCTAssertTrue(accepted.contains(normalized(visible)),
                      "The complete guide caption \(expected) must be visible. Recognized text: \(visible)")
    }

    private struct FocusSchedule: Decodable {
        let start: String
        let end: String
        let upcomingEnd: String

        func range(_ start: String, _ end: String) throws -> String {
            let first = try Date.ISO8601FormatStyle(includingFractionalSeconds: start.contains(".")).parse(start)
            let last = try Date.ISO8601FormatStyle(includingFractionalSeconds: end.contains(".")).parse(end)
            return Date.IntervalFormatStyle(date: .omitted, time: .shortened).format(first..<last)
        }
    }

    private func assertMovingPreview(_ preview: XCUIElement, in app: XCUIApplication, name: String) async throws {
        let live = NSPredicate(format: "value == %@", "Live video")
        let readiness = XCTNSPredicateExpectation(predicate: live, object: preview)
        XCTAssertEqual(XCTWaiter.wait(for: [readiness], timeout: 12), .completed,
                       "The guide should show the playing tuner's video beside its schedule. \(app.debugDescription)")
        let firstScreenshot = preview.screenshot()
        let first = try livePreviewSample(firstScreenshot)
        XCTAssertGreaterThan(first.colored, 40, "The preview must contain a visible HLS picture.")
        for _ in 0..<12 {
            try await Task.sleep(for: .milliseconds(200))
            let nextScreenshot = preview.screenshot()
            let next = try livePreviewSample(nextScreenshot)
            let changedChannels = zip(first.rgb, next.rgb).filter { abs(Int($0.0) - Int($0.1)) > 25 }.count
            if next.colored > 40, changedChannels > 24 {
                for (label, image) in [("first", firstScreenshot), ("later", nextScreenshot)] {
                    let attachment = XCTAttachment(screenshot: image)
                    attachment.name = "\(name) \(label)"
                    attachment.lifetime = .keepAlways
                    add(attachment)
                }
                return
            }
        }
        XCTFail("Changing color pixels inside the miniature distinguish live HLS from static artwork.")
    }

    private func openProgramGuide(in app: XCUIApplication, with remote: XCUIRemote) {
        let guide = app.cells["Program Guide"].firstMatch
        let channels = app.cells["Channels"].firstMatch
        let more = app.cells["Show more options."].firstMatch
        let audio = app.cells["Audio"].firstMatch
        // After Back, the first Up can reveal AVKit transport without moving its focus yet.
        for _ in 0..<3 where !hasFocus(guide) && !hasFocus(channels) && !hasFocus(more) && !hasFocus(audio) {
            remote.press(.up)
        }
        XCTAssertTrue(guide.waitForExistence(timeout: 12), app.debugDescription)
        for _ in 0..<8 where !hasFocus(guide) {
            remote.press(hasFocus(more) || hasFocus(audio) ? .left : .right)
        }
        XCTAssertTrue(hasFocus(guide), app.debugDescription)
        remote.press(.select)
    }

    private func openLiveTVLibrary(in app: XCUIApplication, with remote: XCUIRemote) {
        let home = element("Home", in: app)
        let libraries = element("Libraries", in: app)
        XCTAssertTrue(libraries.waitForExistence(timeout: 12), app.debugDescription)
        for _ in 0..<5 where !hasFocus(home) && !hasFocus(libraries) { remote.press(.up) }
        if !hasFocus(libraries) { remote.press(.right) }
        XCTAssertTrue(hasFocus(libraries), app.debugDescription)
        let live = app.navigationBars["Libraries"].buttons.matching(NSPredicate(format: "label IN %@", ["tv", "Live TV"])).firstMatch
        if !live.waitForExistence(timeout: 2) { remote.press(.select) }
        XCTAssertTrue(live.waitForExistence(timeout: 8), app.debugDescription)
        if !hasFocus(live), hasFocus(libraries) { remote.press(.down) }
        if !hasFocus(live) { remote.press(.up) }
        for _ in 0..<3 where !hasFocus(live) { remote.press(.left) }
        XCTAssertTrue(hasFocus(live), app.debugDescription)
        remote.press(.select)
    }

    private func openAlpha(in app: XCUIApplication, with remote: XCUIRemote) {
        openLiveTVLibrary(in: app, with: remote)
        let alpha = app.cells.matching(NSPredicate(format: "label CONTAINS %@", "Alpha Channel")).firstMatch
        XCTAssertTrue(alpha.waitForExistence(timeout: 12), app.debugDescription)
        for _ in 0..<8 where !hasFocus(alpha) { remote.press(.down) }
        XCTAssertTrue(hasFocus(alpha), app.debugDescription)
        remote.press(.select)

        let watch = app.cells["Watch Live"].firstMatch
        XCTAssertTrue(watch.waitForExistence(timeout: 12), app.debugDescription)
        for _ in 0..<4 where !hasFocus(watch) { remote.press(.up) }
        if !hasFocus(watch) { remote.press(.down) }
        XCTAssertTrue(hasFocus(watch), app.debugDescription)
        remote.press(.select)
        XCTAssertTrue(element("playback-close", in: app).waitForExistence(timeout: 12), app.debugDescription)
    }

    private func openCarousel(in app: XCUIApplication, with remote: XCUIRemote) {
        let alpha = app.buttons["playback.channel.carousel.alpha"]
        let beta = app.buttons["playback.channel.carousel.beta"]
        remote.press(.up)
        if alpha.waitForExistence(timeout: 3) || beta.exists { return }
        let channels = app.cells["Channels"].firstMatch
        XCTAssertTrue(channels.waitForExistence(timeout: 10), app.debugDescription)
        if !hasFocus(channels) { remote.press(.up) }
        for _ in 0..<8 where !hasFocus(channels) { remote.press(.right) }
        XCTAssertTrue(hasFocus(channels), app.debugDescription)
        remote.press(.select)
    }

    private func element(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    private func hasFocus(_ element: XCUIElement) -> Bool {
        guard element.exists else { return false }
        let focusHost = element.otherElements.firstMatch
        return element.hasFocus || (focusHost.exists && focusHost.hasFocus)
    }

    private struct ProgramArtworkReceipt: Decodable {
        let details: [String]
        let seriesOwners: [String]?
        let parentOwners: [String]?
        let thumbOwners: [String]?
        let thumbImages: [String]?
        let images: [String]
        let held: Bool
        let released: Bool
        let mismatched: Bool
        let redirectTargetHits: Int
    }

    private struct FixtureState: Decodable {
        let lifecycle: [String]
        let favoriteChanges: [String]
        let media: [String: Int]
        let artwork: [String: Int]?
        let playerFavoriteReceipts: [String]?
        let playerRecordReceipts: [String]?
        let invalidRequests: Int
        let recordingWrites: Int
        let recordingReads: [String]?
        let programArtwork: ProgramArtworkReceipt?
        let focusSchedule: FocusSchedule?
        let guideWindows: [GuideWindowReceipt]?
    }

    private struct GuideWindowReceipt: Decodable, Equatable {
        let channels: [String]
        let start: String
        let end: String
    }

    private func state(_ url: URL) async throws -> FixtureState {
        let (data, _) = try await URLSession.shared.data(from: url.appending(path: "fixture/state"))
        return try JSONDecoder().decode(FixtureState.self, from: data)
    }
}
#endif
