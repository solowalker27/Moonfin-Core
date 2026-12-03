import Foundation
import XCTest

#if os(iOS)
final class MoonbaseCompleteShowingUITests: XCTestCase {
    @MainActor
    func testLaterShowingChoicesForJellyfinKeepPlayback() async throws {
        try await exercise(provider: "Jellyfin", variable: "MOONFIN_JELLYFIN_COMPLETE_SHOWING_URL")
    }

    @MainActor
    func testLaterShowingChoicesForEmbyKeepPlayback() async throws {
        try await exercise(provider: "Emby", variable: "MOONFIN_EMBY_COMPLETE_SHOWING_URL")
    }

    @MainActor
    private func exercise(provider: String, variable: String) async throws {
        guard let address = ProcessInfo.processInfo.environment[variable],
              let url = URL(string: address), url.host() == "127.0.0.1" else {
            throw XCTSkip("Run with the authenticated Moonbase complete-showing fixture.")
        }
        continueAfterFailure = false
        let app = signInAndOpenChannel(provider: provider, address: address)
        tap(app.buttons["Watch Live"])

        let record = app.buttons["playback.liveRecording"]
        tap(record)
        tap(app.buttons["Record Current Episode"])
        tap(app.buttons["Record Future Showing Only"])
        tap(app.alerts.buttons["OK"])
        let afterLater = try await state(url)
        XCTAssertEqual(afterLater.later, ["first"])
        XCTAssertEqual(afterLater.current, [])

        try await stage("combined", url: url)
        tap(record)
        tap(app.buttons["Record Current Episode"])
        tap(app.buttons["Record Now and Future Showing"])
        XCTAssertTrue(app.alerts.staticTexts["The current airing is scheduled. The later showing could not be requested."]
            .waitForExistence(timeout: 10), app.debugDescription)
        tap(app.alerts.buttons["OK"])
        let afterBoth = try await state(url)
        XCTAssertEqual(afterBoth.later, ["first", "combined"])
        XCTAssertEqual(afterBoth.current, ["combined"])

        try await stage("stale", url: url)
        tap(record)
        tap(app.buttons["Record Current Episode"])
        XCTAssertTrue(app.buttons["Record Future Showing Only"].waitForExistence(timeout: 10))
        try await stage("new", url: url)
        tap(app.buttons["Record Future Showing Only"])
        XCTAssertTrue(app.alerts.staticTexts["The current program or recording changed. Open Record to see its latest options."]
            .waitForExistence(timeout: 10), app.debugDescription)
        tap(app.alerts.buttons["OK"])
        tap(app.buttons["dvr.player.close"])

        tap(record)
        tap(app.buttons["Record Current Episode"])
        tap(app.buttons["Record Now Only"])
        tap(app.alerts.buttons["OK"])
        let beforeClose = try await state(url)
        XCTAssertEqual(beforeClose.later, ["first", "combined"])
        XCTAssertEqual(beforeClose.current, ["combined", "new"])
        XCTAssertEqual(beforeClose.rejected, 0)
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

    @MainActor
    func testGuideLaterOnlyKeepsTheCurrentAiringUnscheduled() async throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_JELLYFIN_GUIDE_LATER_URL"],
              let url = URL(string: address), url.host() == "127.0.0.1" else {
            throw XCTSkip("Run with the authenticated guide complete-showing fixture.")
        }
        continueAfterFailure = false
        let app = signInAndOpenChannel(provider: "Jellyfin", address: address)
        tap(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Current Episode")).firstMatch)
        tap(app.buttons["Record"])
        tap(app.buttons["Record Future Showing Only"])
        tap(app.alerts.buttons["OK"])
        XCTAssertFalse(app.staticTexts["Recording Scheduled"].exists)
        XCTAssertTrue(app.buttons["Record"].exists)
        let fixture = try await state(url)
        XCTAssertEqual(fixture.later, ["first"])
        XCTAssertEqual(fixture.current, [])
        XCTAssertEqual(fixture.rejected, 0)
        XCTAssertEqual(fixture.started, 0)
    }

    @MainActor
    private func signInAndOpenChannel(provider: String, address: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime"]
        app.launch()
        let addressField = app.textFields["login.address"]
        reveal(addressField, in: app)
        tap(addressField)
        addressField.typeText(address)
        if provider == "Emby" {
            let picker = app.buttons["login.type"]
            reveal(picker, in: app)
            tap(picker)
            tap(app.buttons["Emby"])
        }
        let username = app.textFields["login.username"]
        reveal(username, in: app)
        if username.frame.midY > app.frame.midY {
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.48, dy: 0.45))
            let stop = app.coordinate(withNormalizedOffset: CGVector(dx: 0.48, dy: 0.20))
            start.press(forDuration: 0.05, thenDragTo: stop)
        }
        tap(username)
        username.typeText("viewer")
        let signIn = app.buttons["login.signIn"]
        reveal(signIn, in: app)
        tap(signIn)
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 15))
        tap(app.tabBars.buttons["Libraries"])
        tap(app.buttons["Live TV"])
        tap(app.buttons["Fixture Channel"])
        return app
    }

    private struct FixtureState: Decodable {
        let current: [String]
        let later: [String]
        let rejected: Int
        let started: Int
        let stopped: Int
        let mediaReads: Int
        let tunersClosed: Int
    }

    private func state(_ url: URL) async throws -> FixtureState {
        let (data, _) = try await URLSession.shared.data(from: url.appending(path: "fixture/state"))
        return try JSONDecoder().decode(FixtureState.self, from: data)
    }

    private func stage(_ stage: String, url: URL) async throws {
        var request = URLRequest(url: url.appending(path: "fixture/stage/" + stage))
        request.httpMethod = "POST"
        let (_, response) = try await URLSession.shared.data(for: request)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 204)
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
