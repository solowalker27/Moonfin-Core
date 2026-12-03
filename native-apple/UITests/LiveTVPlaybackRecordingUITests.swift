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

        let record = app.buttons["playback.liveRecording"]
        tap(record)
        XCTAssertTrue(app.navigationBars["Original Airing"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["Recording in Progress"].exists)
        XCTAssertTrue(app.buttons["Series Settings"].exists)
        tap(app.buttons["Cancel Current Recording"])
        tap(app.buttons["Cancel Recording"])
        tap(app.alerts.buttons["OK"])

        tap(record)
        tap(app.buttons["Record Current Episode"])
        XCTAssertTrue(app.alerts.staticTexts["The current program or recording changed. Open Record to see its latest options."]
            .waitForExistence(timeout: 8), app.debugDescription)
        tap(app.alerts.buttons["OK"])
        tap(app.buttons["dvr.player.close"])

        tap(record)
        XCTAssertTrue(app.navigationBars["New Airing"].waitForExistence(timeout: 8))
        tap(app.buttons["Record Series"])
        tap(app.buttons["New Episodes Only"])
        tap(app.alerts.buttons["OK"])

        tap(record)
        tap(app.buttons["Cancel Series Recording"])
        tap(app.buttons["Cancel Series"])
        tap(app.alerts.buttons["OK"])

        tap(record)
        tap(app.buttons["Record Current Episode"])
        tap(app.alerts.buttons["OK"])
        XCTAssertTrue(app.buttons["playback-close"].exists)
        let beforeClose = try await state(url)
        XCTAssertEqual(beforeClose.actions, ["cancel:active", "series:new:NewOnly", "cancelSeries:new-series", "record:new"])
        XCTAssertEqual(beforeClose.rejectedWrites, 0)
        XCTAssertEqual(beforeClose.started, 1)
        XCTAssertEqual(beforeClose.stopped, 0)
        XCTAssertGreaterThan(beforeClose.mediaReads, 0)

        tap(app.buttons["playback-close"])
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
    }

    private func state(_ url: URL) async throws -> FixtureState {
        let (data, _) = try await URLSession.shared.data(from: url.appending(path: "fixture/state"))
        return try JSONDecoder().decode(FixtureState.self, from: data)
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
