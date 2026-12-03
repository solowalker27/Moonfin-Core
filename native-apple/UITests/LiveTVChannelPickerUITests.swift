import Foundation
import XCTest

#if os(iOS)
final class LiveTVChannelPickerUITests: XCTestCase {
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
    private func launchChannel(provider: String, address: String) -> XCUIApplication {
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
        let username = app.textFields["login.username"]
        reveal(username, in: app)
        if username.frame.midY > app.frame.midY {
            let from = app.coordinate(withNormalizedOffset: CGVector(dx: 0.48, dy: 0.45))
            let to = app.coordinate(withNormalizedOffset: CGVector(dx: 0.48, dy: 0.20))
            from.press(forDuration: 0.05, thenDragTo: to)
        }
        tap(username)
        username.typeText("viewer")
        let submit = app.buttons["login.signIn"]
        reveal(submit, in: app)
        tap(submit)
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 15))
        tap(app.tabBars.buttons["Libraries"])
        tap(app.buttons["Live TV"])
        tap(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Alpha Channel")).firstMatch)
        tap(app.buttons["Watch Live"])

        return app
    }

    private struct FixtureState: Decodable {
        let lifecycle: [String]
        let favoriteChanges: [String]
        let media: [String: Int]
        let invalidRequests: Int
        let recordingWrites: Int?
    }

    private func state(_ url: URL) async throws -> FixtureState {
        let (data, _) = try await URLSession.shared.data(from: url.appending(path: "fixture/state"))
        return try JSONDecoder().decode(FixtureState.self, from: data)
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
#endif
