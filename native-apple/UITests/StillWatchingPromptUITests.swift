import XCTest

#if os(iOS)
final class StillWatchingPromptUITests: XCTestCase {
    @MainActor
    func testStillWatchingHoldsTheThirdEpisodeUntilContinue() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--demo", "-autoplayNextEpisode", "NO"]
        app.launch()
        enableAfterTwo(in: app)
        selectTab("Home", in: app)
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

    private struct Stock: Decodable {
        struct Episode: Decodable {
            let item: String
            let source: String
            let title: String
            let cut: Int64
            let duration: Int64
        }

        let series: String
        let title: String
        let episodes: [Episode]
    }

    private struct StockReceipt: Decodable {
        struct Report: Decodable {
            let event: String
            let item: String
            let source: String?
            let session: String?
            let status: Int
            let position: Int64?
            let paused: Bool?
            let method: String?
            let authorized: Bool
        }

        let transport: [Report]
    }

    // still_watching_dialog_test.dart checks that Continue and Stop answer the
    // prompt without popping its presenting route. Stock playback also gates the
    // new episode on the exact previous Stop acknowledgement.
    @MainActor
    func testStockJellyfinHeldSecondStopGatesStillWatching() async throws {
        let fixture = ProcessInfo.processInfo.environment
        guard let address = fixture["MOONFIN_STILL_WATCHING_URL"].flatMap(URL.init(string:)), address.host == "127.0.0.1",
              let key = fixture["MOONFIN_STILL_WATCHING_KEY"], let encoded = fixture["MOONFIN_STILL_WATCHING_STOCK"],
              let username = fixture["MOONFIN_STILL_WATCHING_USER"], let password = fixture["MOONFIN_STILL_WATCHING_PASSWORD"],
              let mode = fixture["MOONFIN_STILL_WATCHING_CASE"] else {
            throw XCTSkip("Run the disposable stock Jellyfin iPhone Still Watching fixture.")
        }
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let stock = try JSONDecoder().decode(Stock.self, from: Data(encoded.utf8))
        XCTAssertEqual(stock.episodes.count, 3)
        let first = stock.episodes[0], second = stock.episodes[1], third = stock.episodes[2]
        let automatic = ["timed", "off"].contains(mode)

        func receipt(_ action: String = "state", method: String = "GET") async throws -> [StockReceipt.Report] {
            var request = URLRequest(url: address.appending(path: "fixture/" + action))
            request.httpMethod = method
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(StockReceipt.self, from: data).transport
        }

        func wait(_ message: String, matching predicate: ([StockReceipt.Report]) -> Bool) async throws -> [StockReceipt.Report] {
            let deadline = ContinuousClock.now + .seconds(32)
            repeat {
                let events = try await receipt()
                if predicate(events) { return events }
                try await Task.sleep(for: .milliseconds(150))
            } while ContinuousClock.now < deadline
            return try XCTUnwrap(nil as [StockReceipt.Report]?, message)
        }

        func assertStart(_ episode: Stock.Episode, from events: [StockReceipt.Report]) throws -> String {
            let start = try XCTUnwrap(events.first { $0.event == "start" && $0.item == episode.item })
            XCTAssertEqual(start.source, episode.source)
            XCTAssertEqual(start.method, "DirectPlay")
            XCTAssertEqual(start.status, 204)
            XCTAssertTrue(start.authorized)
            XCTAssertEqual(Double(try XCTUnwrap(start.position)), Double(episode.cut), accuracy: 2_500_000)
            XCTAssertTrue(events.contains {
                $0.event == "edl" && $0.item == episode.item && $0.source == episode.source && $0.status == 200 && $0.authorized
            })
            XCTAssertTrue(events.contains {
                $0.event == "stream" && $0.item == episode.item && [200, 206].contains($0.status) && $0.authorized
            })
            return try XCTUnwrap(start.session)
        }

        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-resumePlayback", "NO", "-applyEDL", "YES", "-maximumBitrate", "0",
                               "-autoplayNextEpisode", automatic ? "YES" : "NO", "-playback.nextUpDisplay", "extended",
                               "-playback.nextUpTimeout", automatic ? "7" : "0"]
        if mode != "continue" { app.launchArguments += ["-stillWatchingBehavior", mode == "off" ? "0" : "2"] }
        app.launch()
        defer { app.terminate() }
        signInToStock(in: app, address: address, username: username, password: password)
        if mode == "continue" { enableAfterTwo(in: app) }
        selectTab("Search", in: app)
        let search = app.searchFields.firstMatch
        tap(search)
        search.typeText(stock.title)
        tap(app.buttons["catalog.item." + stock.series].firstMatch)
        let detailPlay = app.buttons["detail.play-container"].firstMatch
        tap(detailPlay)
        let question = app.descendants(matching: .any).matching(NSPredicate(
            format: "identifier == %@ OR (elementType == %@ AND label == %@)",
            "playback.still-watching", NSNumber(value: XCUIElement.ElementType.alert.rawValue), "Still Watching?"
        )).firstMatch
        let next = app.buttons["playback.next-up.play"].firstMatch

        let opening = try await wait("The authorized opening episode must start.") { $0.contains { $0.event == "start" } }
        let firstSession = try assertStart(first, from: opening)
        if !automatic { tapNext(next, title: second.title) }
        let middle = try await wait("The second authorized episode must start after the first accepted Stop.") {
            $0.contains { $0.event == "start" && $0.item == second.item }
        }
        let firstStop = try XCTUnwrap(middle.first { $0.event == "stop" && $0.session == firstSession })
        XCTAssertEqual(firstStop.status, 204)
        XCTAssertEqual(firstStop.source, first.source)
        let secondSession = try assertStart(second, from: middle)
        XCTAssertNotEqual(secondSession, firstSession)
        XCTAssertFalse(question.exists)
        if !automatic { tapNext(next, title: third.title) }

        let held = try await wait("The relay must hold the exact second episode Stop.") {
            $0.contains { $0.event == "stopPending" && $0.session == secondSession }
        }
        let pending = try XCTUnwrap(held.first { $0.event == "stopPending" })
        XCTAssertEqual(pending.source, second.source)
        XCTAssertEqual(pending.item, second.item)
        XCTAssertTrue(pending.authorized)
        XCTAssertEqual(pending.paused, true)
        XCTAssertEqual(Double(try XCTUnwrap(pending.position)), Double(second.duration), accuracy: 2_500_000)
        try await Task.sleep(for: automatic ? .milliseconds(8_250) : .milliseconds(850))
        if question.exists { attachScreen(in: app, name: "Premature Still Watching while the exact stock Stop is held") }
        XCTAssertFalse(question.exists, "The second Jellyfin Stop is still held. Still Watching must wait for acceptance.")
        let whileHeld = try await receipt()
        XCTAssertFalse(whileHeld.contains { $0.event == "stop" && $0.session == secondSession })
        XCTAssertFalse(whileHeld.contains { $0.item == third.item }, "The offer must not negotiate or read the next file.")
        _ = try await receipt("release", method: "POST")

        if mode == "refused" {
            let failure = app.alerts["Playback Unavailable"].firstMatch
            XCTAssertTrue(failure.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertFalse(question.exists)
            tap(failure.buttons["Close Player"])
        } else if mode != "off" {
            XCTAssertTrue(question.waitForExistence(timeout: 12), app.debugDescription)
            let accepted = try await receipt()
            XCTAssertEqual(accepted.filter { $0.event == "stop" && $0.status == 204 }.map(\.session), [firstSession, secondSession])
            XCTAssertFalse(accepted.contains { $0.item == third.item })
            XCTAssertTrue(question.buttons["Continue"].isHittable)
            XCTAssertTrue(question.buttons["Stop"].isHittable)
            attachScreen(in: app, name: "Still Watching after the exact second stock Stop was accepted")
            if mode == "continue" {
                app.coordinate(withNormalizedOffset: CGVector(dx: 0.52, dy: 0.36)).tap()
                XCTAssertTrue(question.exists, "Tapping the backdrop must leave the decision pending.")
            }
            switch mode {
            case "stop": question.buttons["Stop"].tap()
            case "back": dismissStillWatchingSheet(in: app)
            default: question.buttons["Continue"].tap()
            }
        }

        var sessions = [firstSession, secondSession]
        if ["continue", "timed", "off"].contains(mode) {
            let advanced = try await wait("Only Continue, or an Off setting, may start the authorized third episode.") {
                $0.contains { $0.event == "start" && $0.item == third.item }
            }
            sessions.append(try assertStart(third, from: advanced))
            XCTAssertEqual(Set(sessions).count, 3)
            XCTAssertFalse(question.exists)
            closeStockPlayer(in: app)
        }
        XCTAssertTrue(question.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(detailPlay.wait(for: \.isHittable, toEqual: true, timeout: 8), app.debugDescription)
        XCTAssertTrue(app.staticTexts[stock.title].firstMatch.exists, app.debugDescription)
        let ended = try await wait("The fixture must record exactly the original sessions and their single Stops.") {
            $0.filter { $0.event == "stop" }.count >= sessions.count
        }
        let sought = sessions.count == 3 ? [first.item, second.item, third.item] : [first.item, second.item]
        for type in ["negotiate", "start", "stop"] {
            XCTAssertEqual(ended.filter { $0.event == type }.map(\.item), sought)
        }
        for (previous, next) in zip(sought, sought.dropFirst()) {
            let accepted = try XCTUnwrap(ended.firstIndex { $0.event == "stop" && $0.item == previous && $0.status == 204 })
            let newPlan = try XCTUnwrap(ended.firstIndex { $0.event == "negotiate" && $0.item == next })
            XCTAssertLessThan(accepted, newPlan)
        }
        XCTAssertEqual(ended.filter { $0.event == "stop" }.map(\.session), sessions)
        XCTAssertEqual(ended.filter { $0.event == "stop" }.map(\.status), mode == "refused" ? [204, 409] : sessions.map { _ in 204 })
        XCTAssertTrue(ended.allSatisfy(\.authorized))
        if sessions.count == 2 { XCTAssertFalse(ended.contains { $0.item == third.item }) }
    }

    @MainActor
    private func signInToStock(in app: XCUIApplication, address: URL, username: String, password: String) {
        for (field, value) in [(app.textFields["login.address"], address.absoluteString),
                               (app.textFields["login.username"], username),
                               (app.secureTextFields["login.password"], password)] {
            for _ in 0..<4 where !field.isHittable { app.swipeUp() }
            tap(field)
            field.typeText(value)
        }
        let signIn = app.buttons["login.signIn"]
        for _ in 0..<4 where !signIn.isHittable { app.swipeUp() }
        tap(signIn)
        let postpone = app.buttons["Not Now"].firstMatch
        if postpone.waitForExistence(timeout: 4) { postpone.tap() }
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 12), app.debugDescription)
    }

    @MainActor
    private func selectTab(_ name: String, in app: XCUIApplication) {
        let tab = app.tabBars.buttons[name].firstMatch
        XCTAssertTrue(tab.waitForExistence(timeout: 8), app.debugDescription)
        let destination = app.navigationBars[name]
        let window = app.windows.firstMatch
        for _ in 0..<4 where !destination.exists {
            let frame = tab.frame
            window.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: frame.midX - window.frame.minX, dy: frame.midY - window.frame.minY)).tap()
            if destination.waitForExistence(timeout: 2) { return }
        }
        XCTAssertTrue(destination.exists, app.debugDescription)
    }

    @MainActor
    private func enableAfterTwo(in app: XCUIApplication) {
        selectTab("Settings", in: app)
        let search = app.searchFields.firstMatch
        tap(search)
        search.typeText("Still Watching")
        tap(app.buttons["settings.search.result.still-watching"].firstMatch)
        let picker = app.descendants(matching: .any)["settings.stillWatching"].firstMatch
        XCTAssertEqual(picker.value as? String, "Off")
        tap(picker)
        tap(app.buttons["After 2 Episodes"].firstMatch)
        let saved = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value CONTAINS[c] %@", "After 2 Episodes"), object: picker)
        let result = XCTWaiter.wait(for: [saved], timeout: 8)
        if result != .completed { attachScreen(in: app, name: "Still Watching Settings after choosing After 2 Episodes") }
        XCTAssertEqual(result, .completed, picker.debugDescription)
    }

    @MainActor
    private func tapNext(_ button: XCUIElement, title: String) {
        let offer = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            button.exists && button.isHittable && button.label.contains(title)
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [offer], timeout: 24), .completed, "Expected the native Next Up offer for \(title).")
        button.tap()
    }

    @MainActor
    private func tap(_ element: XCUIElement) {
        XCTAssertTrue(element.wait(for: \.isHittable, toEqual: true, timeout: 8), element.debugDescription)
        element.tap()
    }

    @MainActor
    private func closeStockPlayer(in app: XCUIApplication) {
        // The SwiftUI fallback Close can still be present in accessibility while
        // the replacement AVKit picture is becoming ready for display.
        let close = app.buttons["Close Button"].firstMatch
        let picture = app.coordinate(withNormalizedOffset: CGVector(dx: 0.52, dy: 0.42))
        for _ in 0..<4 {
            let visible = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                close.exists && app.showsPlaybackControl(in: close.frame)
            }, object: nil)
            if XCTWaiter.wait(for: [visible], timeout: 2) == .completed {
                close.tap()
                return
            }
            picture.tap()
        }
        XCTFail("The new episode never displayed its native Close control. " + app.debugDescription)
    }

    @MainActor
    private func dismissStillWatchingSheet(in app: XCUIApplication) {
        let grabber = app.buttons["Sheet Grabber"].firstMatch
        XCTAssertTrue(grabber.waitForExistence(timeout: 6), app.debugDescription)
        let start = grabber.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.97))
        start.press(forDuration: 0.15, thenDragTo: end, withVelocity: .fast, thenHoldForDuration: 0)
    }

    @MainActor
    private func attachScreen(in app: XCUIApplication, name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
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
