import Foundation
import XCTest

#if os(iOS)
final class PlaybackResumeRewindUITests: XCTestCase {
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

    private func reportedPosition(at url: URL, authorization: String) async throws -> Int64 {
        var request = URLRequest(url: url.appending(path: "Sessions"))
        request.setValue(authorization, forHTTPHeaderField: "Authorization")
        let deadline = ContinuousClock.now + .seconds(8)
        repeat {
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            let sessions = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
            for session in sessions where session["Client"] as? String == "Moonfin" {
                guard let title = session["NowPlayingItem"] as? [String: Any],
                      title["Name"] as? String == "Moonfin EDL Fixture",
                      let state = session["PlayState"] as? [String: Any],
                      let ticks = state["PositionTicks"] as? Int64 else { continue }
                return ticks
            }
            try await Task.sleep(for: .milliseconds(100))
        } while ContinuousClock.now < deadline
        return try XCTUnwrap(nil as Int64?, "Jellyfin never received the signed player's start position.")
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
