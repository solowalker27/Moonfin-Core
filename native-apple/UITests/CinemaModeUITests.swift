import Foundation
import XCTest

#if os(iOS)
final class CinemaModeUITests: XCTestCase {
    @MainActor
    func testFreshPlaybackSkipsItsPrerollAndNegotiatesOnlyTheSelectedFeatureVersion() async throws {
        let address = try fixtureAddress()
        let app = launch()
        continueAfterFailure = false
        signIn(app, to: address)
        tap(app.tabBars.buttons["Settings"])
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 8))
        let skipPreference = app.switches["settings.playback.cinema.skip"]
        reveal(skipPreference, in: app)
        XCTAssertTrue(skipPreference.waitForExistence(timeout: 8))
        XCTAssertEqual(skipPreference.value as? String, "0")
        let switchControl = skipPreference.switches.firstMatch
        if switchControl.exists { tap(switchControl) }
        else { skipPreference.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap() }
        XCTAssertEqual(skipPreference.value as? String, "1")
        app.terminate()
        app.launch()
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 10))

        tap(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Cinema Feature")).firstMatch)
        let version = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Version")).firstMatch
        reveal(version, in: app)
        tap(version)
        tap(app.buttons["Selected Version"].firstMatch)
        tap(app.buttons["detail.play"])

        let skip = app.buttons["playback.cinema.skip"]
        XCTAssertTrue(skip.waitForExistence(timeout: 8))
        var before = try await state(address)
        for _ in 0..<20 where before.events.isEmpty {
            try await Task.sleep(for: .milliseconds(125))
            before = try await state(address)
        }
        XCTAssertEqual(before.introRequests, ["11111111111111111111111111111111"])
        XCTAssertTrue(before.events.contains { $0.phase == "start" && $0.item == "33333333333333333333333333333333" })
        XCTAssertTrue(before.events.allSatisfy { $0.item == "33333333333333333333333333333333" })
        tap(skip)

        var after = try await state(address)
        for _ in 0..<20 where !after.events.contains(where: { $0.phase == "start" && $0.source == "selected-version" }) {
            try await Task.sleep(for: .milliseconds(125))
            after = try await state(address)
        }
        XCTAssertEqual(after.events.filter { $0.phase != "progress" }, [
            Event(phase: "start", item: "33333333333333333333333333333333", source: "preroll-version"),
            Event(phase: "stop", item: "33333333333333333333333333333333", source: "preroll-version"),
            Event(phase: "start", item: "11111111111111111111111111111111", source: "selected-version"),
        ])
        XCTAssertFalse(skip.exists)
        tap(app.buttons["playback-close"])
    }

    @MainActor
    func testResumingAnExistingBookmarkBypassesTheCinemaEndpoint() async throws {
        let address = try fixtureAddress()
        let app = launch()
        continueAfterFailure = false
        signIn(app, to: address)
        tap(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Resumed Feature")).firstMatch)
        let resume = app.buttons["detail.play"]
        XCTAssertTrue(resume.waitForExistence(timeout: 8))
        XCTAssertEqual(resume.label, "Resume")
        tap(resume)
        XCTAssertTrue(app.buttons["playback.information.open"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["playback.cinema.skip"].exists)
        let current = try await state(address)
        XCTAssertFalse(current.introRequests.contains("22222222222222222222222222222222"))
        tap(app.buttons["playback-close"])
    }

    private struct Event: Codable, Equatable {
        let phase: String
        let item: String
        let source: String
    }

    private struct State: Decodable {
        let introRequests: [String]
        let events: [Event]
    }

    private func fixtureAddress() throws -> URL {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_CINEMA_FIXTURE_URL"],
              let url = URL(string: address), url.host() == "127.0.0.1" else {
            throw XCTSkip("Run with the authenticated Cinema Mode fixture.")
        }
        return url
    }

    private func state(_ url: URL) async throws -> State {
        let (data, _) = try await URLSession.shared.data(from: url.appending(path: "fixture/cinema-state"))
        return try JSONDecoder().decode(State.self, from: data)
    }

    @MainActor
    private func launch() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-alwaysAuthenticateSavedProfiles", "NO",
                               "-startupAccountBehavior", "chooseEveryTime", "-resumePlayback", "YES"]
        app.launch()
        return app
    }

    @MainActor
    private func signIn(_ app: XCUIApplication, to address: URL) {
        if ProcessInfo.processInfo.environment["MOONFIN_CINEMA_FIXTURE_PROVIDER"] == "emby" {
            let provider = app.buttons["login.type"]
            reveal(provider, in: app)
            tap(provider)
            tap(app.buttons["Emby"].firstMatch)
        }
        for (field, value) in [(app.textFields["login.address"], address.absoluteString),
                               (app.textFields["login.username"], "viewer")] {
            reveal(field, in: app)
            tap(field)
            field.typeText(value)
        }
        let signIn = app.buttons["login.signIn"]
        reveal(signIn, in: app)
        tap(signIn)
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 10))
        app.terminate()
        app.launchArguments = ["-finishedWelcome", "YES", "-alwaysAuthenticateSavedProfiles", "NO",
                               "-startupAccountBehavior", "lastUsed", "-resumePlayback", "YES"]
        app.launch()
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 10))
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
