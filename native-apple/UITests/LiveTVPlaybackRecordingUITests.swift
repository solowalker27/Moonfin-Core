import Foundation
import XCTest

#if os(iOS)
final class LiveTVPlaybackRecordingUITests: XCTestCase {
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
