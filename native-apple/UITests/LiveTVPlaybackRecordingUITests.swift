import Foundation
import XCTest

#if os(iOS)
final class LiveTVPlaybackRecordingUITests: XCTestCase {
    // The pinned player refreshes the airing and recording badges after an existing rule changes.
    @MainActor
    func testStockJellyfinEditsTheExactSeriesDuringLivePlayback() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_PLAYER_SERIES_URL"], let url = URL(string: address), url.host() == "127.0.0.1",
              let key = environment["MOONFIN_PLAYER_SERIES_KEY"] else {
            throw XCTSkip("Run with the disposable stock in-player Jellyfin series fixture.")
        }
        continueAfterFailure = false
        let password = try XCTUnwrap(environment["MOONFIN_PLAYER_SERIES_PASSWORD"])
        let title = try XCTUnwrap(environment["MOONFIN_PLAYER_SERIES_TITLE"])
        let channel = try XCTUnwrap(environment["MOONFIN_PLAYER_SERIES_CHANNEL"])
        let channelID = try XCTUnwrap(environment["MOONFIN_PLAYER_SERIES_CHANNEL_ID"])
        let rule = try XCTUnwrap(environment["MOONFIN_PLAYER_SERIES_RULE"])
        let viewer = try XCTUnwrap(environment["MOONFIN_PLAYER_SERIES_VIEWER"])
        func dateLabel(_ key: String) throws -> String {
            let value = try XCTUnwrap(environment[key])
            return try Date.ISO8601FormatStyle(includingFractionalSeconds: value.contains(".")).parse(value)
                .formatted(date: .abbreviated, time: .shortened)
        }
        let later = try dateLabel("MOONFIN_PLAYER_SERIES_DATE_BEFORE")
        let sooner = try dateLabel("MOONFIN_PLAYER_SERIES_DATE_AFTER")
        XCTAssertNotEqual(later, sooner)

        struct Receipt: Decodable {
            struct Event: Decodable {
                let phase: String
                let status: Int
                let item: String?
                let session: String?
                let source: String?
                let tuner: String?
                let authorized: Bool
            }
            struct Transaction: Decodable {
                let kind: String
                let status: Int
                let rule: String?
                let outcome: String?
                let authorized: Bool
                let viewer: String?
                let newOnly: Bool?
                let postPadding: Int?
                let channel: String?
            }
            let events: [Event]
            let transactions: [Transaction]
            let segments: Int
            var writes: [Transaction] { transactions.filter { $0.kind == "write" } }
            var lifecycle: [Event] { events.filter { $0.phase != "progress" } }
        }
        func state(until predicate: (Receipt) -> Bool = { _ in true }) async throws -> Receipt {
            var request = URLRequest(url: url.appending(path: "fixture/state"))
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let deadline = ContinuousClock.now + .seconds(14)
            repeat {
                let (data, response) = try await URLSession.shared.data(for: request)
                XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
                let receipt = try JSONDecoder().decode(Receipt.self, from: data)
                if predicate(receipt) { return receipt }
                try await Task.sleep(for: .milliseconds(150))
            } while ContinuousClock.now < deadline
            return try XCTUnwrap(nil as Receipt?, "The expected exact Jellyfin recording receipt didn’t arrive.")
        }

        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime"]
        app.launch()
        defer { app.terminate() }
        func nextRecordingDate(_ expected: String) -> XCUIElement {
            app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@ AND label CONTAINS %@",
                                                  "Next Series Recording, ", expected)).firstMatch
        }
        for (field, value) in [(app.textFields["login.address"], address), (app.textFields["login.username"], "dvr-viewer"),
                               (app.secureTextFields["login.password"], password)] {
            reveal(field, in: app)
            tap(field)
            field.typeText(value)
        }
        let signIn = app.buttons["login.signIn"]
        reveal(signIn, in: app)
        tap(signIn)
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 15))
        let passwordPrompt = app.sheets["Save Password?"].buttons["Not Now"]
        if passwordPrompt.waitForExistence(timeout: 3) { tap(passwordPrompt) }
        tap(app.tabBars.buttons["Libraries"])
        tap(app.navigationBars["Libraries"].buttons["Live TV"].firstMatch)
        tap(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", channel)).firstMatch)
        tap(app.buttons["Watch Live"].firstMatch)

        let started = try await state { $0.lifecycle.count == 1 && $0.segments > 0 }
        let playing = try XCTUnwrap(started.lifecycle.first)
        XCTAssertEqual(playing.phase, "start")
        XCTAssertTrue(playing.authorized)
        XCTAssertEqual(playing.item?.replacingOccurrences(of: "-", with: "").lowercased(), channelID)
        XCTAssertNotNil(playing.session)
        XCTAssertNotNil(playing.source)
        XCTAssertNotNil(playing.tuner)

        openRecording(in: app)
        XCTAssertTrue(app.navigationBars[title].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["This series rule skips the current airing."].exists)
        XCTAssertTrue(nextRecordingDate(later).exists, app.debugDescription)
        tap(app.buttons["Series Settings"].firstMatch)
        tap(app.buttons["dvr.series.episodes"].firstMatch)
        tap(app.buttons["All Episodes"].firstMatch)
        let save = app.buttons["dvr.series.save"].firstMatch
        tap(save)
        let notConfirmed = app.alerts["Series Recording"]
        XCTAssertTrue(notConfirmed.staticTexts["The server hasn’t confirmed the updated series settings."]
            .waitForExistence(timeout: 8), app.debugDescription)
        var receipt = try await state()
        XCTAssertEqual(receipt.writes.map(\.outcome), ["acknowledged-only"])
        XCTAssertEqual(receipt.lifecycle.map(\.phase), ["start"])
        XCTAssertEqual(receipt.writes.first?.rule, rule)
        XCTAssertTrue(receipt.transactions.drop(while: { $0.kind != "write" }).dropFirst()
            .contains { $0.kind == "rule" && $0.status == 200 && $0.authorized })
        tap(notConfirmed.buttons["OK"])

        tap(save)
        let success = app.alerts["Recording"]
        let edited = success.staticTexts["Series recording updated"]
        XCTAssertTrue(edited.waitForExistence(timeout: 12), app.debugDescription)
        tap(success.buttons["OK"])
        let recordingBadge = app.buttons["playback.liveRecording"].firstMatch
        if !recordingBadge.isHittable { app.coordinate(withNormalizedOffset: CGVector(dx: 0.53, dy: 0.41)).tap() }
        let confirmedBadge = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "Recording in Progress"),
                                                         object: recordingBadge)
        XCTAssertEqual(XCTWaiter.wait(for: [confirmedBadge], timeout: 5), .completed, app.debugDescription)
        openRecording(in: app)
        XCTAssertTrue(app.navigationBars[title].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["Recording in Progress"].exists)
        XCTAssertTrue(nextRecordingDate(sooner).exists, app.debugDescription)
        XCTAssertFalse(nextRecordingDate(later).exists)
        XCTAssertFalse(app.staticTexts["This series rule skips the current airing."].exists)
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "The same live channel shows its confirmed recording and earlier next episode"
        attachment.lifetime = .keepAlways
        add(attachment)
        receipt = try await state()
        XCTAssertEqual(receipt.writes.map(\.outcome), ["acknowledged-only", "stock"])
        XCTAssertEqual(receipt.writes.map(\.newOnly), [false, false])
        XCTAssertEqual(receipt.lifecycle.map(\.phase), ["start"])
        tap(app.buttons["dvr.player.close"])

        let guide = app.navigationBars["Program Guide"]
        activatePlayerControl(app.buttons["playback.liveGuide"], in: app) { guide.waitForExistence(timeout: 3) }
        let current = app.buttons["playback.guide.current"].firstMatch
        XCTAssertTrue(current.waitForExistence(timeout: 8), app.debugDescription)
        tap(current)
        XCTAssertTrue(app.navigationBars[title].waitForExistence(timeout: 8))
        tap(app.buttons["Series Settings"].firstMatch)
        let padding = app.buttons["dvr.series.postPadding"].firstMatch
        for _ in 0..<3 where !padding.isHittable { app.swipeUp() }
        tap(padding)
        tap(app.buttons["2 minutes"].firstMatch)
        tap(save)
        XCTAssertTrue(edited.waitForExistence(timeout: 12), app.debugDescription)
        tap(success.buttons["OK"])
        XCTAssertTrue(app.navigationBars[title].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["Recording in Progress"].exists)
        let refreshed = try await state { receipt in
            guard receipt.writes.count == 3, let position = receipt.transactions.lastIndex(where: { $0.kind == "write" })
            else { return false }
            let following = receipt.transactions.dropFirst(position + 1)
            return following.contains { $0.kind == "rule" && $0.status == 200 && $0.authorized }
                && following.contains { $0.kind == "airing" && $0.status == 200 && $0.viewer == viewer && $0.authorized }
                && following.contains { $0.kind == "channel-schedule" && $0.status == 200 && $0.viewer == viewer && $0.authorized }
        }
        XCTAssertEqual(refreshed.writes.map(\.outcome), ["acknowledged-only", "stock", "stock"])
        XCTAssertEqual(refreshed.writes.map(\.postPadding), [0, 0, 120])
        XCTAssertTrue(refreshed.writes.allSatisfy { $0.authorized && $0.rule == rule && $0.channel == channelID })
        XCTAssertEqual(refreshed.lifecycle.map(\.phase), ["start"])

        tap(app.navigationBars[title].buttons.firstMatch)
        XCTAssertTrue(guide.waitForExistence(timeout: 8), app.debugDescription)
        _ = try await state { receipt in
            guard let position = receipt.transactions.lastIndex(where: { $0.kind == "write" }) else { return false }
            return receipt.transactions.dropFirst(position + 1)
                .contains { $0.kind == "guide-grid" && $0.status == 200 && $0.viewer == viewer && $0.authorized }
        }
        tap(app.buttons["playback.guide.close"].firstMatch)
        tap(app.revealPlayerCloseControl())
        let closed = try await state { $0.lifecycle.count == 3 }
        XCTAssertEqual(closed.lifecycle.map(\.phase), ["start", "stop", "close"])
        XCTAssertEqual(closed.lifecycle[1].session, playing.session)
        XCTAssertEqual(closed.lifecycle[1].source, playing.source)
        XCTAssertEqual(closed.lifecycle[2].tuner, playing.tuner)
        XCTAssertTrue(closed.lifecycle.allSatisfy { $0.status == 204 && $0.authorized })
    }

    @MainActor
    func testJellyfinRecordingActionsKeepTheLivePlayerRunning() async throws {
        try await exercise(provider: "Jellyfin", variable: "MOONFIN_JELLYFIN_PLAYER_DVR_URL")
    }

    @MainActor
    func testEmbyRecordingActionsKeepTheLivePlayerRunning() async throws {
        try await exercise(provider: "Emby", variable: "MOONFIN_EMBY_PLAYER_DVR_URL")
    }

    @MainActor
    func testJellyfinTimelineBatchesRewindWhilePausedAndJumpsLiveWithTheSameTuner() async throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_JELLYFIN_PLAYER_DVR_URL"],
              let url = URL(string: address), url.host() == "127.0.0.1" else {
            throw XCTSkip("Run with the authenticated loopback Live TV fixture.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-playback.skipBackSeconds", "10"]
        app.launch()
        let server = app.textFields["login.address"]
        reveal(server, in: app)
        tap(server)
        server.typeText(address)
        let login = app.textFields["login.username"]
        reveal(login, in: app)
        tap(login)
        login.typeText("viewer")
        let signIn = app.buttons["login.signIn"]
        reveal(signIn, in: app)
        tap(signIn)
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 15))
        let libraries = app.tabBars.buttons["Libraries"]
        let liveTV = app.navigationBars["Libraries"].buttons["Live TV"]
        for _ in 0..<3 where !liveTV.exists {
            tap(libraries)
            if liveTV.waitForExistence(timeout: 2) { break }
        }
        tap(liveTV)
        tap(app.buttons["Fixture Channel"])
        tap(app.buttons["Watch Live"])

        let timeline = app.buttons["playback.liveTVTimeline"]
        let picture = app.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.42))
        let pause = app.buttons["Pause"].firstMatch
        if !pause.isHittable { picture.tap() }
        tap(pause)
        let paused = try await waitForState(at: url) { $0.reports.last?.paused == true }
        let anchor = try XCTUnwrap(paused.reports.last)
        if !timeline.isHittable { picture.tap() }
        tap(timeline)
        let rewind = app.buttons["playback.liveTVRewind"]
        XCTAssertTrue(rewind.waitForExistence(timeout: 8))
        rewind.doubleTap()

        let shifted = try await waitForState(at: url) { state in
            state.reports.dropFirst(paused.reports.count).contains { $0.paused && $0.position < anchor.position }
        }
        let seeks = shifted.reports.dropFirst(paused.reports.count).filter { $0.position < anchor.position }
        XCTAssertEqual(seeks.count, 1)
        let rewindPosition = try XCTUnwrap(seeks.first?.position)
        XCTAssertLessThanOrEqual(abs(rewindPosition - anchor.position + 200_000_000), 5_000_000)
        XCTAssertTrue(try XCTUnwrap(shifted.reports.last).paused)

        tap(app.buttons["playback.liveTVGoLive"])
        let live = try await waitForState(at: url) { state in
            state.reports.dropFirst(shifted.reports.count).contains { !$0.paused && $0.position >= anchor.position }
        }
        XCTAssertEqual(live.started, 1)
        XCTAssertEqual(live.negotiations, 1)
        XCTAssertEqual(live.stopped, 0)
        XCTAssertEqual(live.tunersClosed, 0)

        picture.tap()
        tap(app.revealPlayerCloseControl())
        let closed = try await waitForState(at: url) { $0.tunersClosed == 1 }
        XCTAssertEqual(closed.stopped, 1)
        XCTAssertEqual(closed.negotiations, 1)
        XCTAssertTrue(app.navigationBars["Fixture Channel"].waitForExistence(timeout: 8))
    }

    private func waitForState(at url: URL, until condition: (FixtureState) -> Bool) async throws -> FixtureState {
        let deadline = ContinuousClock.now + .seconds(16)
        repeat {
            let current = try await state(url)
            if condition(current) { return current }
            try await Task.sleep(for: .milliseconds(100))
        } while ContinuousClock.now < deadline
        return try XCTUnwrap(nil, "The expected live playback report did not arrive.")
    }

    @MainActor
    private func exercise(provider: String, variable: String) async throws {
        guard let address = ProcessInfo.processInfo.environment[variable],
              let url = URL(string: address), url.host() == "127.0.0.1" else {
            throw XCTSkip("Run with the authenticated live player DVR fixture.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime"]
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
        let login = app.textFields["login.username"]
        reveal(login, in: app)
        tap(login)
        login.typeText("viewer")
        let signIn = app.buttons["login.signIn"]
        reveal(signIn, in: app)
        tap(signIn)
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 15))
        tap(app.tabBars.buttons["Libraries"])
        tap(app.buttons["Live TV"])
        tap(app.buttons["Fixture Channel"])
        tap(app.buttons["Watch Live"])

        openRecording(in: app)
        XCTAssertTrue(app.navigationBars["Original Airing"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["Recording in Progress"].exists)
        XCTAssertTrue(app.buttons["Series Settings"].exists)
        tap(app.buttons["Cancel Current Recording"])
        tap(app.buttons["Cancel Recording"])
        tap(app.alerts.buttons["OK"])

        openRecording(in: app)
        tap(app.buttons["Record Current Episode"])
        XCTAssertTrue(app.alerts.staticTexts["The current program or recording changed. Open Record to see its latest options."]
            .waitForExistence(timeout: 8), app.debugDescription)
        tap(app.alerts.buttons["OK"])
        tap(app.buttons["dvr.player.close"])

        openRecording(in: app)
        XCTAssertTrue(app.navigationBars["New Airing"].waitForExistence(timeout: 8))
        tap(app.buttons["Record Series"])
        tap(app.buttons["New Episodes Only"])
        tap(app.alerts.buttons["OK"])

        openRecording(in: app)
        tap(app.buttons["Cancel Series Recording"])
        tap(app.buttons["Cancel Series"])
        tap(app.alerts.buttons["OK"])

        openRecording(in: app)
        tap(app.buttons["Record Current Episode"])
        tap(app.alerts.buttons["OK"])
        XCTAssertTrue(app.buttons["playback-close"].exists)
        let beforeClose = try await state(url)
        XCTAssertEqual(beforeClose.actions, ["cancel:active", "series:new:NewOnly", "cancelSeries:new-series", "record:new"])
        XCTAssertEqual(beforeClose.rejectedWrites, 0)
        XCTAssertEqual(beforeClose.started, 1)
        XCTAssertEqual(beforeClose.stopped, 0)
        XCTAssertGreaterThan(beforeClose.mediaReads, 0)

        let closePlayer = app.playerCloseControl
        activatePlayerControl(closePlayer, in: app) {
            closePlayer.waitForNonExistence(timeout: 2)
        }
        var final = try await state(url)
        for _ in 0..<50 where final.tunersClosed == 0 {
            try await Task.sleep(for: .milliseconds(100))
            final = try await state(url)
        }
        XCTAssertEqual(final.stopped, 1)
        XCTAssertEqual(final.tunersClosed, 1)
    }

    private struct FixtureState: Decodable {
        let actions: [String]
        let rejectedWrites: Int
        let started: Int
        let stopped: Int
        let mediaReads: Int
        let tunersClosed: Int
        let negotiations: Int
        let reports: [Report]

        struct Report: Decodable {
            let position: Int64
            let paused: Bool
        }
    }

    private func state(_ url: URL) async throws -> FixtureState {
        let (data, _) = try await URLSession.shared.data(from: url.appending(path: "fixture/state"))
        return try JSONDecoder().decode(FixtureState.self, from: data)
    }

    @MainActor
    private func openRecording(in app: XCUIApplication) {
        let close = app.buttons["dvr.player.close"]
        activatePlayerControl(app.buttons["playback.liveRecording"], in: app) {
            close.waitForExistence(timeout: 2)
        }
    }

    @MainActor
    private func activatePlayerControl(_ control: XCUIElement, in app: XCUIApplication, completed: () -> Bool) {
        let picture = app.coordinate(withNormalizedOffset: CGVector(dx: 0.53, dy: 0.41))
        let origin = app.coordinate(withNormalizedOffset: .zero)
        for _ in 0..<4 {
            if control.exists, control.isEnabled {
                let viewport = app.frame
                let frame = control.frame
                let center = CGPoint(x: frame.midX, y: frame.midY)
                if !frame.isEmpty, center.x.isFinite, center.y.isFinite, viewport.contains(center) {
                    origin.withOffset(CGVector(dx: center.x - viewport.minX, dy: center.y - viewport.minY)).tap()
                    if completed() { return }
                    continue
                }
            }
            picture.tap()
        }
        XCTFail("The live player control must complete its action. \(control.debugDescription)")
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
#endif
