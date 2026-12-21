import XCTest

#if os(iOS)
final class StillWatchingPromptUITests: XCTestCase {
    func testStillWatchingHoldsTheThirdEpisodeUntilContinue() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--demo", "-autoplayNextEpisode", "NO"]
        app.launch()
        let settings = app.tabBars.buttons["Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 8), app.debugDescription)
        settings.tap()
        let picker = app.descendants(matching: .any)["settings.stillWatching"].firstMatch
        XCTAssertTrue(picker.waitForExistence(timeout: 8), app.debugDescription)
        picker.tap()
        let afterTwo = app.buttons["After 2 Episodes"].firstMatch
        XCTAssertTrue(afterTwo.waitForExistence(timeout: 6), app.debugDescription)
        afterTwo.tap()
        app.tabBars.buttons["Home"].tap()
        let episode = app.buttons["catalog.item.harbor-lights-pilot"]
        XCTAssertTrue(episode.waitForExistence(timeout: 10))
        episode.tap()
        let play = app.buttons["detail.play"]
        XCTAssertTrue(play.waitForExistence(timeout: 8))
        play.tap()

        let queue = app.buttons["playback.queue"]
        let next = app.buttons["playback.next-up.play"]
        XCTAssertTrue(next.waitForExistence(timeout: 25), app.debugDescription)
        next.tap()
        let second = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "Night Watch"), object: queue)
        XCTAssertEqual(XCTWaiter.wait(for: [second], timeout: 8), .completed)
        XCTAssertTrue(next.waitForExistence(timeout: 25), app.debugDescription)
        next.tap()

        let prompt = app.alerts["Still Watching?"]
        XCTAssertTrue(prompt.waitForExistence(timeout: 8), app.debugDescription)
        prompt.buttons["Continue"].tap()
        let third = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "The Breakwater"), object: queue)
        XCTAssertEqual(XCTWaiter.wait(for: [third], timeout: 8), .completed)
    }
}
#elseif os(tvOS)
@MainActor
final class StillWatchingPromptUITests: XCTestCase {
    private struct Receipt: Decodable {
        struct Event: Decodable {
            let event: String
            let item: String
            let ticks: Int64?
            let paused: Bool?
        }

        let events: [Event]

        var transport: [String] {
            events.filter { ["negotiate", "start", "stop"].contains($0.event) }.map { "\($0.event)/\($0.item)" }
        }
    }

    private let firstID = "11111111111111111111111111111111"
    private let secondID = "22222222222222222222222222222222"
    private let thirdID = "33333333333333333333333333333333"
    private let remote = XCUIRemote.shared

    // test/playback/appletv_prompt_controller_test.dart — the short threshold allows two
    // unattended completions. The focused prompt gates access to the exact next episode.
    func testJellyfinStillWatchingContinueStartsOnlyTheAuthorizedThirdEpisode() async throws {
        let (app, address, afterTwo) = try await reachStillWatching()
        defer { app.terminate() }
        remote.press(.select)
        let third = try await receipt(at: address) { $0.transport.last == "start/\(self.thirdID)" }
        XCTAssertEqual(third.transport, afterTwo.transport + ["negotiate/\(thirdID)", "start/\(thirdID)"])
        XCTAssertEqual(third.events.filter { $0.event == "start" }.map(\.ticks), [0, 0, 0])
        XCTAssertFalse(app.alerts["Still Watching?"].firstMatch.exists)
        XCTAssertTrue(element("playback-close", in: app).exists)
    }

    func testJellyfinStillWatchingStopClosesWithoutOpeningTheThirdEpisode() async throws {
        try await verifyStopsWithoutAdvance(useBack: false)
    }

    func testJellyfinStillWatchingBackUsesStopEvenWhileContinueHasFocus() async throws {
        try await verifyStopsWithoutAdvance(useBack: true)
    }

    private func verifyStopsWithoutAdvance(useBack: Bool) async throws {
        let (app, address, afterTwo) = try await reachStillWatching()
        defer { app.terminate() }
        if useBack {
            remote.press(.menu)
        } else {
            let stop = app.alerts["Still Watching?"].buttons["Stop"].firstMatch
            XCTAssertTrue(stop.exists)
            remote.press(.left)
            XCTAssertTrue(stop.hasFocus, app.debugDescription)
            remote.press(.select)
        }
        XCTAssertTrue(element("playback-close", in: app).waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(element("detail.play-container", in: app).waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["Tide Lines"].exists)
        let stopped = try await receipt(at: address)
        XCTAssertEqual(stopped.transport, afterTwo.transport)
        XCTAssertEqual(stopped.events.filter { $0.event == "stopping" }.map(\.item), [firstID, secondID])
    }

    private func reachStillWatching() async throws -> (XCUIApplication, URL, Receipt) {
        guard let value = ProcessInfo.processInfo.environment["MOONFIN_JELLYFIN_TV_STILL_WATCHING_URL"],
              let address = URL(string: value), address.host == "127.0.0.1", let port = address.port else {
            throw XCTSkip("Run the authorized short Jellyfin episode fixture and seed the Apple TV profile.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "useThisProfile",
                               "-preferredStartupAccount", "jellyfin|\(address.appending(path: "scope").absoluteString)|fixture",
                               "-alwaysAuthenticateSavedProfiles", "NO", "-resumePlayback", "YES",
                               "-autoplayNextEpisode", "YES", "-playback.nextUpDisplay", "disabled",
                               "-playback.nextUpTimeout", "0", "-stillWatchingBehavior", "2"]
        app.launch()
        let featured = element("catalog.featured", in: app)
        if !featured.waitForExistence(timeout: 4) {
            let account = app.cells["Viewer, Jellyfin Still Watching Fixture \(port)"].firstMatch
            XCTAssertTrue(account.waitForExistence(timeout: 8), app.debugDescription)
            focus(account, in: app, direction: .down)
            remote.press(.select)
        }
        XCTAssertTrue(featured.waitForExistence(timeout: 12), app.debugDescription)
        focus(featured, in: app, direction: .down)
        remote.press(.select)
        let play = element("detail.play-container", in: app)
        XCTAssertTrue(play.waitForExistence(timeout: 8), app.debugDescription)
        if !play.hasFocus { remote.press(.down) }
        focus(play, in: app, direction: .left)
        remote.press(.select)

        let beforeSecondStop = try await receipt(at: address) {
            $0.events.contains { $0.event == "stopping" && $0.item == self.secondID }
        }
        XCTAssertEqual(beforeSecondStop.transport, ["negotiate/\(firstID)", "start/\(firstID)", "stop/\(firstID)",
                                                     "negotiate/\(secondID)", "start/\(secondID)"])
        let finishing = beforeSecondStop.events.filter { $0.event == "stopping" }
        XCTAssertEqual(finishing.map(\.item), [firstID, secondID])
        XCTAssertEqual(finishing.map(\.ticks), [60_000_000, 60_000_000])
        XCTAssertEqual(finishing.map(\.paused), [true, true])
        XCTAssertFalse(app.alerts["Still Watching?"].firstMatch.exists)

        var release = URLRequest(url: address.appending(path: "next-up-fixture/release"))
        release.httpMethod = "POST"
        release.setValue("release-next-up", forHTTPHeaderField: "X-Moonfin-Fixture")
        let (_, response) = try await URLSession.shared.data(for: release)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        let afterTwo = try await receipt(at: address) { $0.transport.contains("stop/\(self.secondID)") }
        let question = app.alerts["Still Watching?"].firstMatch
        XCTAssertTrue(question.waitForExistence(timeout: 8), app.debugDescription)
        let actions = try await receipt(at: address)
        XCTAssertEqual(actions.transport, beforeSecondStop.transport + ["stop/\(secondID)"])
        let keepWatching = question.buttons["Continue"].firstMatch
        let focused = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in keepWatching.hasFocus }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [focused], timeout: 4), .completed, app.debugDescription)
        let capture = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        capture.name = "Still Watching with Siri Remote focus on Continue"
        capture.lifetime = .keepAlways
        add(capture)
        return (app, address, afterTwo)
    }

    private func element(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any)[identifier].firstMatch
    }

    private func focus(_ target: XCUIElement, in app: XCUIApplication, direction: XCUIRemote.Button) {
        for _ in 0..<8 where !target.hasFocus { remote.press(direction) }
        XCTAssertTrue(target.hasFocus, app.debugDescription)
    }

    private func receipt(at address: URL, until condition: (Receipt) -> Bool = { _ in true }) async throws -> Receipt {
        let deadline = ContinuousClock.now + .seconds(22)
        var latest: Receipt
        repeat {
            let (data, response) = try await URLSession.shared.data(from: address.appending(path: "episode-browser-state"))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            latest = try JSONDecoder().decode(Receipt.self, from: data)
            if condition(latest) { return latest }
            try await Task.sleep(for: .milliseconds(120))
        } while ContinuousClock.now < deadline
        XCTFail("Jellyfin did not report the Still Watching workflow state. \(latest.events)")
        return latest
    }
}
#endif
