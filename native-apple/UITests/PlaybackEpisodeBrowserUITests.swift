#if os(iOS)
import XCTest

@MainActor
final class PlaybackEpisodeBrowserUITests: XCTestCase {
    private struct Receipt: Decodable {
        struct Event: Decodable {
            let event: String
            let item: String
            let ticks: Int64?
        }

        let events: [Event]

        var transport: [String] {
            events.filter { ["negotiate", "start", "stop"].contains($0.event) }.map { "\($0.event)/\($0.item)" }
        }
    }

    func testJellyfinEpisodePickerKeepsPlaybackOnDeniedSelectionAndResumesTheAuthorizedEpisode() async throws {
        let address = try fixture("MOONFIN_EPISODE_BROWSER_FIXTURE_URL")
        let app = openPlayer(at: address, provider: "Jellyfin")
        let initial = try await receipt(at: address) { $0.transport.last == "start/episode-current" }
        let openEpisodes = app.buttons["playback.episodes.open"]
        let selectedSeason = app.buttons["playback.episodes.season.season-2"]

        XCTAssertTrue(openEpisodes.waitForExistence(timeout: 10), "Playing a series episode should expose Episodes.")
        openEpisodes.tap()
        let current = app.buttons["playback.episodes.item.episode-current"]
        XCTAssertTrue(current.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.buttons["playback.episodes.item.episode-mid"].exists)
        XCTAssertFalse(app.buttons["playback.episodes.item.episode-picked"].exists)
        current.tap()
        XCTAssertTrue(current.waitForNonExistence(timeout: 8))
        let afterCurrent = try await receipt(at: address)
        XCTAssertEqual(afterCurrent.transport, initial.transport)

        openEpisodes.tap()
        XCTAssertTrue(selectedSeason.waitForExistence(timeout: 8))
        selectedSeason.tap()
        let denied = app.buttons["playback.episodes.item.episode-denied"]
        let picked = app.buttons["playback.episodes.item.episode-picked"]
        XCTAssertTrue(picked.waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["playback.episodes.item.episode-missing"].exists)
        XCTAssertFalse(app.buttons["playback.episodes.item.episode-unaired"].exists)
        XCTAssertFalse(app.buttons["playback.episodes.item.foreign-episode"].exists)
        tap(denied)
        XCTAssertTrue(app.descendants(matching: .any)["playback.episodes.selection-error"].firstMatch.waitForExistence(timeout: 8))
        let afterDenied = try await receipt(at: address) { $0.events.contains { $0.event == "details" && $0.item == "episode-denied" } }
        XCTAssertEqual(afterDenied.transport, initial.transport)

        tap(picked)
        XCTAssertTrue(picked.waitForNonExistence(timeout: 8))
        let afterPick = try await receipt(at: address) { $0.transport.last == "start/episode-picked" }
        XCTAssertEqual(afterPick.transport, initial.transport + ["stop/episode-current", "negotiate/episode-picked", "start/episode-picked"])
        XCTAssertEqual(Double(afterPick.events.last(where: { $0.event == "start" })?.ticks ?? 0), 70_000_000, accuracy: 1_000_000)

        let queue = app.buttons["playback.queue"]
        tap(queue)
        XCTAssertTrue(app.buttons["playback.queue.item.episode-next"].waitForExistence(timeout: 8))
        tap(app.navigationBars["Playback Queue"].buttons["Done"])

        tap(openEpisodes)
        let planDenied = app.buttons["playback.episodes.item.episode-plan-denied"]
        tap(planDenied)
        XCTAssertTrue(app.staticTexts["Playback Unavailable"].waitForExistence(timeout: 10), app.debugDescription)
        let failedPlan = try await receipt(at: address) { $0.transport.last == "negotiate/episode-plan-denied" }
        XCTAssertEqual(failedPlan.transport, afterPick.transport + ["stop/episode-picked", "negotiate/episode-plan-denied"])
        tap(app.alerts["Playback Unavailable"].buttons["Close Player"])
        XCTAssertTrue(app.buttons["detail.play-container"].waitForExistence(timeout: 8))
    }

    func testEmbyEpisodePickerWorksWhenSeasonIndexIsDeniedAndStartsUnwatchedEpisodeAtZero() async throws {
        let address = try fixture("MOONFIN_EPISODE_BROWSER_DENIED_INDEX_FIXTURE_URL")
        let app = openPlayer(at: address, provider: "Emby")
        let initial = try await receipt(at: address) { $0.transport.last == "start/episode-current" }

        tap(app.buttons["playback.episodes.open"])
        let current = app.buttons["playback.episodes.item.episode-current"]
        XCTAssertTrue(current.waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["playback.episodes.season.season-2"].exists)
        tap(app.navigationBars["Episodes"].buttons["Done"])
        XCTAssertTrue(current.waitForNonExistence(timeout: 8))
        let afterDismissal = try await receipt(at: address)
        XCTAssertEqual(afterDismissal.transport, initial.transport)

        tap(app.buttons["playback.episodes.open"])
        tap(app.buttons["playback.episodes.item.episode-mid"])
        let afterPick = try await receipt(at: address) { $0.transport.last == "start/episode-mid" }
        XCTAssertEqual(afterPick.transport, initial.transport + ["stop/episode-current", "negotiate/episode-mid", "start/episode-mid"])
        XCTAssertEqual(Double(afterPick.events.last(where: { $0.event == "start" })?.ticks ?? -1), 0, accuracy: 1_000_000)
        tap(app.buttons["playback-close"])
    }

    func testEmbyOffersTheNativeIntroButtonAndSeeksToItsAuthorizedChapter() async throws {
        let address = try fixture("MOONFIN_PROVIDER_MARKER_EMBY_URL")
        let app = openPlayer(at: address, provider: "Emby")
        let intro = app.buttons["Skip Intro"]
        XCTAssertTrue(intro.waitForExistence(timeout: 8), app.debugDescription)
        intro.tap()
        XCTAssertTrue(intro.waitForNonExistence(timeout: 8))
        tap(app.buttons["playback-close"])
        let reports = try await receipt(at: address) { $0.transport.last == "stop/episode-current" }
        let position = try XCTUnwrap(reports.events.last(where: { $0.event == "stop" })?.ticks)
        XCTAssertGreaterThanOrEqual(position, 80_000_000)
        XCTAssertLessThan(position, 180_000_000, "The skip must use the selected edition’s chapter, not the default marker.")
    }

    func testStockJellyfinBrowsesItsAuthorizedEpisodesAndPlaysTheSecondEpisode() throws {
        let env = ProcessInfo.processInfo.environment
        guard let rawAddress = env["MOONFIN_LIVE_JELLYFIN_URL"],
              let address = URL(string: rawAddress), address.host == "127.0.0.1",
              let username = env["MOONFIN_LIVE_JELLYFIN_USER"], let password = env["MOONFIN_LIVE_JELLYFIN_PASSWORD"],
              let library = env["MOONFIN_LIVE_EPISODE_BROWSER_LIBRARY"], let seriesID = env["MOONFIN_LIVE_EPISODE_BROWSER_SERIES"],
              let first = env["MOONFIN_LIVE_EPISODE_BROWSER_FIRST"], let second = env["MOONFIN_LIVE_EPISODE_BROWSER_SECOND"],
              let secondTitle = env["MOONFIN_LIVE_EPISODE_BROWSER_SECOND_TITLE"] else {
            throw XCTSkip("Run the disposable stock Jellyfin episode-browser suite.")
        }
        let app = signIn(at: address, provider: "Jellyfin", username: username, password: password)
        let libraries = app.tabBars.buttons["Libraries"].firstMatch
        tap(libraries.exists ? libraries : app.buttons["Libraries"].firstMatch)
        tap(app.buttons["catalog.library.\(library)"].firstMatch)
        tap(app.buttons["catalog.item.\(seriesID)"].firstMatch)
        tap(app.buttons["detail.play-container"])

        let open = app.buttons["playback.episodes.open"]
        tap(open)
        XCTAssertTrue(app.buttons["playback.episodes.item.\(first)"].waitForExistence(timeout: 10), app.debugDescription)
        tap(app.buttons["playback.episodes.item.\(second)"])
        let queue = app.buttons["playback.queue"]
        let selected = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", secondTitle), object: queue)
        XCTAssertEqual(XCTWaiter.wait(for: [selected], timeout: 15), .completed, app.debugDescription)
        XCTAssertTrue(app.buttons["playback.speed"].waitForExistence(timeout: 12), app.debugDescription)
        tap(app.buttons["playback-close"])
        XCTAssertTrue(app.buttons["detail.play-container"].waitForExistence(timeout: 8))
    }

    func testCarriesExplicitAudioAndFullCaptionsToNewAuthorizedStreamIDs() async throws {
        let address = try fixture("MOONFIN_EPISODE_TRACK_CARRY_FIXTURE_URL")
        let app = openPlayer(at: address, provider: "Jellyfin")
        let initial = try await receipt(at: address) { $0.transport.last == "start/episode-current" }
        let audio = app.buttons["playback.audioTracks"]
        let subtitle = app.buttons["playback.externalSubtitles"]

        expectValue("English", on: audio)
        tap(audio)
        tap(app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", "Japanese")).firstMatch)
        expectValue("Japanese", on: audio)
        tap(subtitle)
        tap(app.buttons["French Full Captions"].firstMatch)
        let oldCue = app.staticTexts.matching(NSPredicate(format: "label == %@", "Full French cue from the first episode")).firstMatch
        XCTAssertTrue(oldCue.waitForExistence(timeout: 8), app.debugDescription)

        pickSecondSeasonEpisode("episode-picked", in: app)
        let changed = try await receipt(at: address) { $0.transport.last == "start/episode-picked" }
        XCTAssertEqual(changed.transport, initial.transport + ["stop/episode-current", "negotiate/episode-picked", "start/episode-picked"])
        let oldStart = try XCTUnwrap(changed.events.first(where: { $0.event == "start" && $0.item == "episode-current" })?.ticks)
        let oldStop = try XCTUnwrap(changed.events.first(where: { $0.event == "stop" && $0.item == "episode-current" })?.ticks)
        let newStart = try XCTUnwrap(changed.events.first(where: { $0.event == "start" && $0.item == "episode-picked" })?.ticks)
        XCTAssertEqual(Double(oldStart), 20_000_000, accuracy: 1_000_000)
        XCTAssertGreaterThan(oldStop, oldStart)
        XCTAssertEqual(Double(newStart), 70_000_000, accuracy: 1_000_000)
        expectValue("Japanese", on: audio)
        expectValue("French Full Captions", on: subtitle)
        let newCue = app.staticTexts.matching(NSPredicate(format: "label == %@", "Full French cue from the second episode")).firstMatch
        XCTAssertTrue(newCue.waitForExistence(timeout: 8), app.debugDescription)
        let delivered = try await receipt(at: address)
        XCTAssertEqual(delivered.events.filter { $0.event == "caption" }.map(\.item),
                       ["episode-current/12", "episode-picked/32"])
        tap(app.buttons["playback-close"])
    }

    func testUnchangedTracksUseIncomingDefaultsAndExplicitOffContinues() async throws {
        let address = try fixture("MOONFIN_EPISODE_TRACK_DEFAULT_FIXTURE_URL")
        let app = openPlayer(at: address, provider: "Emby")
        let audio = app.buttons["playback.audioTracks"]
        let subtitle = app.buttons["playback.externalSubtitles"]
        expectValue("Japanese", on: audio)
        expectValue("Off", on: subtitle)

        pickSecondSeasonEpisode("episode-picked", in: app)
        _ = try await receipt(at: address) { $0.transport.last == "start/episode-picked" }
        expectValue("English", on: audio)
        expectValue("Off", on: subtitle)
        tap(subtitle)
        tap(app.buttons["French Full Captions"].firstMatch)
        expectValue("French Full Captions", on: subtitle)
        tap(subtitle)
        tap(app.buttons["Off"].firstMatch)
        expectValue("Off", on: subtitle)

        pickSecondSeasonEpisode("episode-next", in: app)
        let changed = try await receipt(at: address) { $0.transport.last == "start/episode-next" }
        expectValue("English", on: audio)
        expectValue("Off", on: subtitle)
        XCTAssertEqual(changed.events.filter { $0.event == "caption" }.map(\.item), ["episode-picked/32"])
        tap(app.buttons["playback-close"])
    }

    private func pickSecondSeasonEpisode(_ id: String, in app: XCUIApplication) {
        tap(app.buttons["playback.episodes.open"])
        let row = app.buttons["playback.episodes.item.\(id)"]
        if !row.waitForExistence(timeout: 2) {
            tap(app.buttons["playback.episodes.season.season-2"])
        }
        tap(row)
    }

    private func expectValue(_ value: String, on button: XCUIElement) {
        XCTAssertTrue(button.waitForExistence(timeout: 12), button.debugDescription)
        let selected = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value CONTAINS[c] %@", value), object: button)
        XCTAssertEqual(XCTWaiter.wait(for: [selected], timeout: 12), .completed, button.debugDescription)
    }

    private func fixture(_ name: String) throws -> URL {
        guard let value = ProcessInfo.processInfo.environment[name], let url = URL(string: value), url.host == "127.0.0.1" else {
            throw XCTSkip("Run the local authenticated Episodes fixture.")
        }
        return url
    }

    private func openPlayer(at address: URL, provider: String) -> XCUIApplication {
        let app = signIn(at: address.appendingPathComponent("scope"), provider: provider, username: "fixture-viewer")
        let featured = app.buttons["catalog.featured"]
        XCTAssertTrue(featured.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertEqual(featured.label, "Tide Lines")
        tap(featured)
        tap(app.buttons["detail.play-container"])
        XCTAssertTrue(app.buttons["playback-close"].waitForExistence(timeout: 10), app.debugDescription)
        return app
    }

    private func signIn(at address: URL, provider: String, username: String, password: String? = nil) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-resumePlayback", "YES", "-autoplayNextEpisode", "NO"]
        app.launch()
        let server = app.textFields["login.address"]
        reveal(server, in: app, attempts: 22)
        if provider == "Emby" {
            let picker = app.descendants(matching: .any)["login.type"].firstMatch
            reveal(picker, in: app)
            tap(picker)
            tap(app.buttons["Emby"].firstMatch)
        }
        tap(server)
        server.typeText(address.absoluteString)
        let user = app.textFields["login.username"]
        reveal(user, in: app)
        tap(user)
        user.typeText(username)
        if let password {
            let field = app.secureTextFields["login.password"]
            reveal(field, in: app)
            tap(field)
            field.typeText(password)
        }
        let signIn = app.buttons["login.signIn"]
        reveal(signIn, in: app)
        tap(signIn)
        if password != nil {
            let decline = app.sheets["Save Password?"].buttons["Not Now"]
            if decline.waitForExistence(timeout: 6) { decline.tap() }
        }
        return app
    }

    private func reveal(_ element: XCUIElement, in app: XCUIApplication, attempts: Int = 6) {
        for _ in 0..<attempts where !element.exists || !element.isHittable { app.swipeUp(velocity: .fast) }
    }

    private func tap(_ element: XCUIElement) {
        XCTAssertTrue(element.waitForExistence(timeout: 10), element.debugDescription)
        element.tap()
    }

    private func receipt(at address: URL, until condition: (Receipt) -> Bool = { _ in true }) async throws -> Receipt {
        let deadline = ContinuousClock.now + .seconds(10)
        var result: Receipt
        repeat {
            let (data, _) = try await URLSession.shared.data(from: address.appendingPathComponent("episode-browser-state"))
            result = try JSONDecoder().decode(Receipt.self, from: data)
            if condition(result) { return result }
            try await Task.sleep(for: .milliseconds(100))
        } while ContinuousClock.now < deadline
        XCTFail("The fixture did not reach the requested playback state.")
        return result
    }
}
#endif
