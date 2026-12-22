import Foundation
import XCTest

#if os(iOS)
final class RemoteSubtitleDownloadUITests: XCTestCase {
    @MainActor
    func testDownloadsAndDisplaysTheSelectedVersionsSubtitleWithoutRestarting() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["MOONFIN_REMOTE_SUBTITLE_FIXTURE_DENIED"] != "1" else {
            throw XCTSkip("Run this case against the permission-granted fixture.")
        }
        let address = try fixtureAddress()
        let app = openPlayer(address)
        let subtitles = app.buttons["playback.externalSubtitles"]
        tap(subtitles)
        let remote = app.buttons["playback.subtitles.download"]
        tap(remote)
        let result = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Fixture French")).firstMatch
        tap(result)
        XCTAssertTrue(app.staticTexts["Bonjour from the selected version"].waitForExistence(timeout: 12))
        let state = try await fixtureState(address)
        XCTAssertEqual(state.searches.count, 1)
        XCTAssertEqual(state.downloads, ["local_provider+fr=opaque"])
        XCTAssertEqual(state.captionRequests, ["99999999999999999999999999999999"])
        XCTAssertEqual(state.polls, 2)
        XCTAssertEqual(state.sessions, 1)
        if environment["MOONFIN_REMOTE_SUBTITLE_FIXTURE_PROVIDER"] != "emby" {
            XCTAssertEqual(state.edlSources, ["99999999999999999999999999999999"])
        }
        let close = app.playerCloseControl
        if !close.exists || !close.isHittable {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.53, dy: 0.42)).tap()
        }
        tap(close)
    }

    @MainActor
    func testAccountWithoutSubtitlePermissionCannotOpenDownloads() async throws {
        guard ProcessInfo.processInfo.environment["MOONFIN_REMOTE_SUBTITLE_FIXTURE_DENIED"] == "1" else {
            throw XCTSkip("Run this case against the permission-denied fixture.")
        }
        let address = try fixtureAddress()
        let app = openPlayer(address)
        let subtitles = app.buttons["playback.externalSubtitles"]
        tap(subtitles)
        XCTAssertFalse(app.buttons["playback.subtitles.download"].exists)
        let state = try await fixtureState(address)
        XCTAssertTrue(state.searches.isEmpty)
        XCTAssertTrue(state.downloads.isEmpty)
    }

    @MainActor
    func testPrimaryTextTimingChangesWithoutLeavingThePlayingVersion() async throws {
        let address = try fixtureAddress()
        let app = openPlayer(address)
        let subtitles = app.buttons["playback.externalSubtitles"]
        tap(subtitles)
        tap(app.buttons["Existing English"])
        let caption = app.staticTexts["playback.subtitleText"]
        XCTAssertTrue(caption.waitForExistence(timeout: 10))

        tap(subtitles)
        tap(app.buttons["playback.primarySubtitleDelay.open"])
        let value = app.staticTexts["playback.primarySubtitleDelay.value"]
        XCTAssertTrue(value.waitForExistence(timeout: 5))
        tap(app.buttons["playback.primarySubtitleDelay.later"])
        XCTAssertEqual(value.label, "+100 ms")
        let earlier = app.buttons["playback.primarySubtitleDelay.earlier"]
        tap(earlier)
        tap(earlier)
        XCTAssertEqual(value.label, "-100 ms")
        tap(app.buttons["playback.primarySubtitleDelay.reset"])
        XCTAssertEqual(value.label, "0 ms")
        XCTAssertTrue(app.otherElements["playback.primarySubtitleDelay.timeline"].exists
                      || app.staticTexts["playback.primarySubtitleDelay.timeline"].exists)
        XCTAssertTrue(caption.exists)
        tap(app.buttons["playback.primarySubtitleDelay.done"])
        XCTAssertTrue(app.playerCloseControl.exists)
        let state = try await fixtureState(address)
        XCTAssertEqual(state.sessions, 1)
    }

    private struct State: Decodable {
        let searches: [String]
        let downloads: [String]
        let captionRequests: [String]
        let sessions: Int
        let edlSources: [String]
        let polls: Int
    }

    private func fixtureAddress() throws -> URL {
        guard let value = ProcessInfo.processInfo.environment["MOONFIN_REMOTE_SUBTITLE_FIXTURE_URL"],
              let address = URL(string: value), address.host() == "127.0.0.1" else {
            throw XCTSkip("Run with the authenticated remote subtitle fixture.")
        }
        return address
    }

    private func fixtureState(_ url: URL) async throws -> State {
        let (data, _) = try await URLSession.shared.data(from: url.appending(path: "fixture/remote-subtitles"))
        return try JSONDecoder().decode(State.self, from: data)
    }

    @MainActor
    private func openPlayer(_ address: URL) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-alwaysAuthenticateSavedProfiles", "NO", "-startupAccountBehavior",
                               "chooseEveryTime", "-resumePlayback", "YES", "-applyEDL", "YES"]
        app.launch()
        if ProcessInfo.processInfo.environment["MOONFIN_REMOTE_SUBTITLE_FIXTURE_PROVIDER"] == "emby" {
            let provider = app.buttons["login.type"]
            for _ in 0..<12 where !provider.isHittable { app.swipeUp() }
            tap(provider)
            tap(app.buttons["Emby"].firstMatch)
        }
        for (field, value) in [(app.textFields["login.address"], address.absoluteString),
                               (app.textFields["login.username"], "viewer")] {
            for _ in 0..<12 where !field.isHittable { app.swipeUp() }
            tap(field)
            field.typeText(value)
        }
        let signIn = app.buttons["login.signIn"]
        for _ in 0..<12 where !signIn.isHittable { app.swipeUp() }
        tap(signIn)
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 10))
        tap(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Remote Subtitle Fixture")).firstMatch)
        let version = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Version")).firstMatch
        for _ in 0..<10 where !version.isHittable { app.swipeUp() }
        tap(version)
        tap(app.buttons["Selected Version"].firstMatch)
        tap(app.buttons["detail.play"])
        XCTAssertTrue(app.buttons["playback.information.open"].waitForExistence(timeout: 10))
        return app
    }

    @MainActor
    private func tap(_ element: XCUIElement) {
        XCTAssertTrue(element.waitForExistence(timeout: 10), element.debugDescription)
        element.tap()
    }
}
#endif
