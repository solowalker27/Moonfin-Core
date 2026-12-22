import Foundation
import XCTest

#if os(iOS)
final class StreamingQualityUITests: XCTestCase {
    @MainActor
    func testSignedInEmbyUserCanChooseAQualityAndReturnToAutomatic() async throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_EMBY_QUALITY_FIXTURE_URL"],
              let url = URL(string: address), url.host() == "127.0.0.1" else {
            throw XCTSkip("Run with the authenticated Emby HLS fixture.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime", "-maximumBitrate", "0"]
        app.launch()
        tap(app.buttons["login.type"], in: app)
        tap(app.buttons["Emby"], in: app)
        for (field, value) in [(app.textFields["login.address"], address), (app.textFields["login.username"], "viewer")] {
            tap(field, in: app)
            field.typeText(value)
        }
        tap(app.buttons["login.signIn"], in: app)
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 10))
        tap(app.tabBars.buttons["Search"], in: app)
        let search = app.searchFields.firstMatch
        tap(search, in: app)
        search.typeText("Native Track Fixture")
        tap(app.buttons["catalog.item.11111111111111111111111111111111"], in: app)
        tap(app.buttons["detail.play"], in: app)

        let quality = app.buttons["playback.streamingQuality"]
        XCTAssertTrue(quality.waitForExistence(timeout: 12))
        quality.tap()
        let limited = app.buttons["2 Mbps"]
        XCTAssertTrue(limited.waitForExistence(timeout: 6))
        limited.tap()
        XCTAssertTrue(awaitValue(of: quality, containing: "2 Mbps"))
        quality.tap()
        app.buttons["Automatic"].tap()
        XCTAssertTrue(awaitValue(of: quality, containing: "Automatic"))
        XCTAssertTrue(app.playerCloseControl.exists)

        let (data, _) = try await URLSession.shared.data(from: url.appending(path: "fixture/quality-state"))
        let fixture = try JSONDecoder().decode(FixtureState.self, from: data)
        XCTAssertEqual(fixture.bitrates, [nil, 2_000_000, nil])
        XCTAssertGreaterThan(fixture.manifestReads, 0)
    }

    private struct FixtureState: Decodable {
        let bitrates: [Int?]
        let manifestReads: Int
    }

    @MainActor
    private func tap(_ element: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<5 where !element.isHittable { app.swipeUp() }
        XCTAssertTrue(element.waitForExistence(timeout: 10), element.debugDescription)
        element.tap()
    }

    @MainActor
    private func awaitValue(of element: XCUIElement, containing value: String) -> Bool {
        let selected = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value CONTAINS[c] %@", value), object: element)
        return XCTWaiter.wait(for: [selected], timeout: 12) == .completed
    }
}
#endif

#if os(tvOS)
final class StreamingQualityUITests: XCTestCase {
    private struct Event: Decodable {
        let event: String
        let item: String
        let source: String?
        let session: String?
        let ticks: Int64?
        let paused: Bool?
        let bitrate: Int?
        let videoBitrate: Int?
        let method: String?
        let status: Int
        let authorized: Bool
    }

    // The pinned tvOS Quality action reopens the current media at the selected cap or Auto.
    @MainActor
    func testStockJellyfinQualityResolvesOnlyThePlayingEdition() async throws {
        let fixture = ProcessInfo.processInfo.environment
        guard let address = fixture["MOONFIN_BROWSE_SEARCH_URL"].flatMap(URL.init(string:)),
              address.host == "127.0.0.1", let key = fixture["MOONFIN_BROWSE_SEARCH_KEY"],
              let item = fixture["MOONFIN_TV_PLAYBACK_INFO_ITEM"], let source = fixture["MOONFIN_TV_PLAYBACK_INFO_SOURCE"],
              let edition = fixture["MOONFIN_TV_PLAYBACK_INFO_CUT"], !edition.isEmpty,
              let stopMode = fixture["MOONFIN_TV_QUALITY_STOP"], ["held", "refused"].contains(stopMode) else {
            throw XCTSkip("Run against the disposable stock Jellyfin Apple TV quality fixture.")
        }
        continueAfterFailure = false
        struct Receipt: Decodable { let events: [Event] }
        func receipt(_ action: String = "state") async throws -> [Event] {
            var request = URLRequest(url: address.appending(path: "fixture/\(action)"))
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            if action == "release" { request.httpMethod = "POST" }
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data).events
        }
        func until(_ ready: ([Event]) -> Bool) async throws -> [Event] {
            let deadline = ContinuousClock.now + .seconds(24)
            var events = try await receipt()
            while !ready(events), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(120))
                events = try await receipt()
            }
            XCTAssertTrue(ready(events), "\(events)")
            return events
        }

        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        func element(_ identifier: String) -> XCUIElement {
            app.descendants(matching: .any).matching(identifier: identifier).firstMatch
        }
        func focused(_ control: XCUIElement) -> Bool {
            guard control.exists else { return false }
            if control.hasFocus || (control.otherElements.firstMatch.exists && control.otherElements.firstMatch.hasFocus) { return true }
            guard control.elementType == .button else { return false }
            let identifier = control.identifier.isEmpty ? control.label : control.identifier
            return app.cells.containing(.button, identifier: identifier).allElementsBoundByIndex.contains { $0.hasFocus }
        }
        func move(to control: XCUIElement, directions: [XCUIRemote.Button]) {
            for direction in directions where !focused(control) { remote.press(direction) }
        }
        func select(_ control: XCUIElement, directions: [XCUIRemote.Button]) {
            XCTAssertTrue(control.waitForExistence(timeout: 8), app.debugDescription)
            move(to: control, directions: directions)
            XCTAssertTrue(focused(control), app.debugDescription)
            remote.press(.select)
        }
        let speed = app.cells["Playback Speed"].firstMatch
        let playbackOptions = app.cells["Playback Options"].firstMatch
        let close = app.playerCloseControl
        func focusTransport(_ control: XCUIElement) {
            if !speed.exists { remote.press(.up) }
            XCTAssertTrue(speed.waitForExistence(timeout: 8), app.debugDescription)
            let controls = [app.cells["Episodes"].firstMatch, app.cells["Playback Timeline"].firstMatch, playbackOptions, speed,
                            app.cells["Playback Info"].firstMatch, app.cells["Quality"].firstMatch,
                            app.cells["AVAudibleSettings"].firstMatch, app.cells["AVLegibleSettings"].firstMatch]
            // AVKit can first return focus to the video or scrubber after replacing the player item.
            for direction in [XCUIRemote.Button.up, .up, .down, .up] where !controls.contains(where: focused) {
                remote.press(direction)
            }
            if !controls.contains(where: focused), speed.exists {
                remote.press(.menu)
                XCTAssertTrue(close.exists, app.debugDescription)
                for direction in [XCUIRemote.Button.up, .up, .down, .up] where !controls.contains(where: focused) {
                    remote.press(direction)
                }
            }
            for _ in 0..<8 where !focused(control) {
                guard let current = controls.first(where: focused) else { break }
                remote.press(current.frame.midX < control.frame.midX ? .right : .left)
            }
        }
        func openTransport(_ title: String, overlay: XCUIElement) {
            if !speed.exists { remote.press(.up) }
            XCTAssertTrue(speed.waitForExistence(timeout: 8), app.debugDescription)
            let standalone = app.cells[title].firstMatch
            if standalone.exists {
                focusTransport(standalone)
                XCTAssertTrue(focused(standalone), app.debugDescription)
                remote.press(.select)
                return
            }
            if playbackOptions.exists {
                focusTransport(playbackOptions)
                XCTAssertTrue(focused(playbackOptions), app.debugDescription)
                remote.press(.select)
                let action = app.cells.containing(.staticText, identifier: title).firstMatch
                if action.waitForExistence(timeout: 2) {
                    select(action, directions: Array(repeating: .down, count: 8))
                    return
                }
                remote.press(.menu)
            }
            move(to: overlay, directions: [.up, .up, .up, .left, .right, .down, .up])
            XCTAssertTrue(focused(overlay), "Siri Remote cannot reach \(title) in the AVKit transport or overlay. \(app.debugDescription)")
            remote.press(.select)
        }
        let limited = app.buttons["2 Mbps"].firstMatch
        let automatic = app.buttons["Automatic"].firstMatch
        func showQuality() {
            openTransport("Quality", overlay: app.buttons["playback.streamingQuality"].firstMatch)
            XCTAssertTrue(limited.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(automatic.exists, app.debugDescription)
        }
        func dismissPanel(_ control: XCUIElement) {
            remote.press(.menu)
            XCTAssertTrue(control.waitForNonExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(close.exists, "One Back should return to the playing edition.")
        }

        app.launchArguments = ["-resumePlayback", "YES", "-applyEDL", "YES", "-maximumBitrate", "0"]
        app.launch()
        defer { app.terminate() }
        let featured = element("catalog.featured")
        XCTAssertTrue(featured.waitForExistence(timeout: 12), app.debugDescription)
        let card = featured.label.contains("Playback Diagnostics Fixture") && !featured.label.contains("Unplayed")
            ? featured : element("catalog.item.\(item)")
        select(card, directions: Array(repeating: .down, count: 7))
        let version = app.buttons["detail.version"].firstMatch
        select(version, directions: Array(repeating: .down, count: 7))
        let choice = app.buttons[edition].firstMatch
        select(choice, directions: Array(repeating: .down, count: 6))
        XCTAssertTrue(choice.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(version.value as? String, edition)
        select(app.buttons["detail.play"].firstMatch, directions: [.up, .left, .left, .up, .left])
        XCTAssertTrue(close.waitForExistence(timeout: 16), app.debugDescription)

        func starts(_ events: [Event]) -> [Event] { events.filter { $0.event == "start" } }
        func stops(_ events: [Event]) -> [Event] { events.filter { $0.event == "stop" } }
        func negotiations(_ events: [Event]) -> [Event] { events.filter { $0.event == "negotiate" } }
        let opened = try await until { starts($0).count == 1 }
        let initial = try XCTUnwrap(starts(opened).first)
        let initialSession = try XCTUnwrap(initial.session)
        XCTAssertEqual(initial.source, source)
        XCTAssertEqual(initial.method, "DirectPlay")
        XCTAssertEqual(Double(try XCTUnwrap(initial.ticks)) / 10_000_000, 4, accuracy: 0.7)
        XCTAssertTrue(opened.contains { $0.event == "edl" && $0.source == source && $0.status == 200 })
        var paused: Int64?
        if stopMode == "held" {
            remote.press(.playPause)
            let originallyPaused = try await until {
                $0.contains { $0.event == "progress" && $0.session == initialSession && $0.paused == true }
            }
            paused = originallyPaused.last { $0.event == "progress" && $0.paused == true }?.ticks
        }

        showQuality()
        dismissPanel(limited)
        let cancelled = try await receipt()
        XCTAssertEqual(negotiations(cancelled).count, 1)
        XCTAssertEqual(starts(cancelled).count, 1)
        XCTAssertTrue(stops(cancelled).isEmpty)
        showQuality()
        select(limited, directions: Array(repeating: .down, count: 10))
        let pending = try await until { $0.contains { $0.event == "stopPending" } }
        XCTAssertEqual(pending.first { $0.event == "stopPending" }?.session, initialSession)
        XCTAssertEqual(starts(pending).count, 1)

        if stopMode == "refused" {
            let refused = try await until { stops($0).contains { $0.status == 409 } }
            XCTAssertEqual(stops(refused).map { $0.session }, [initialSession])
            let error = app.staticTexts.matching(NSPredicate(
                format: "label BEGINSWITH %@", "Jellyfin did not confirm the previous playback session ended"
            )).firstMatch
            XCTAssertTrue(error.waitForExistence(timeout: 10), app.debugDescription)
            XCTAssertTrue(automatic.isSelected, app.debugDescription)
            dismissPanel(automatic)
            let stillOriginal = try await until { events in
                guard let index = events.firstIndex(where: { $0.event == "stop" && $0.status == 409 }),
                      let position = events[index].ticks else { return false }
                return events.dropFirst(index + 1).contains {
                    $0.event == "progress" && $0.session == initialSession && $0.paused == false
                        && ($0.ticks ?? 0) > position
                }
            }
            XCTAssertEqual(starts(stillOriginal).map { $0.session }, [initialSession])
            let candidate = try XCTUnwrap(negotiations(stillOriginal).first { $0.bitrate == 2_000_000 }?.session)
            XCTAssertNotEqual(candidate, initialSession)
            XCTAssertTrue(stillOriginal.contains { $0.event == "encoderRelease" && $0.session == candidate && $0.status == 204 })
        } else {
            let paused = try XCTUnwrap(paused)
            let preparing = app.staticTexts["Preparing Playback"]
            XCTAssertTrue(preparing.waitForExistence(timeout: 6), app.debugDescription)
            let awaitingAcceptance = try await receipt()
            XCTAssertEqual(starts(awaitingAcceptance).count, 1)
            _ = try await receipt("release")
            let switched = try await until { starts($0).count == 2 }
            XCTAssertTrue(automatic.waitForNonExistence(timeout: 8), app.debugDescription)
            let capped = try XCTUnwrap(starts(switched).last)
            XCTAssertNotEqual(capped.session, initialSession)
            XCTAssertEqual(capped.source, source)
            XCTAssertEqual(capped.method, "Transcode")
            XCTAssertEqual(capped.paused, true)
            XCTAssertEqual(Double(try XCTUnwrap(capped.ticks)) / 10_000_000, Double(paused) / 10_000_000, accuracy: 0.25)
            let oldStop = try XCTUnwrap(switched.firstIndex { $0.event == "stop" && $0.session == initialSession && $0.status == 204 })
            let cappedStart = try XCTUnwrap(switched.firstIndex { $0.event == "start" && $0.session == capped.session })
            XCTAssertLessThan(oldStop, cappedStart)
            XCTAssertEqual(negotiations(switched).map { $0.bitrate }, [nil, 2_000_000])
            XCTAssertTrue(switched.contains { $0.event == "hls" && $0.session == capped.session
                && ($0.videoBitrate ?? Int.max) <= 2_000_000 })

            openTransport("Playback Info", overlay: app.buttons["playback.information.open"].firstMatch)
            let method = element("playback.information.method")
            XCTAssertTrue(method.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(["Server Stream", "Transcoding Requested"].contains(method.value as? String ?? ""))
            XCTAssertEqual(element("playback.information.videoCodec").value as? String, "H.264")
            dismissPanel(method)

            showQuality()
            XCTAssertTrue(limited.isSelected, app.debugDescription)
            select(automatic, directions: [.up, .up, .down])
            let restored = try await until { starts($0).count == 3 }
            XCTAssertTrue(automatic.waitForNonExistence(timeout: 8), app.debugDescription)
            let direct = try XCTUnwrap(starts(restored).last)
            XCTAssertEqual(direct.source, source)
            XCTAssertEqual(direct.method, "DirectPlay")
            XCTAssertEqual(direct.paused, true)
            XCTAssertEqual(Double(try XCTUnwrap(direct.ticks)) / 10_000_000, Double(paused) / 10_000_000, accuracy: 0.25)
            XCTAssertEqual(Set(starts(restored).compactMap { $0.session }).count, 3)
            XCTAssertEqual(negotiations(restored).map { $0.bitrate }, [nil, 2_000_000, nil])
            let cappedStop = try XCTUnwrap(restored.firstIndex { $0.event == "stop" && $0.session == capped.session && $0.status == 204 })
            let restoredStart = try XCTUnwrap(restored.firstIndex { $0.event == "start" && $0.session == direct.session })
            XCTAssertLessThan(cappedStop, restoredStart)
            showQuality()
            XCTAssertTrue(automatic.isSelected, app.debugDescription)
            dismissPanel(limited)
        }

        remote.press(.menu)
        if close.exists { remote.press(.menu) }
        if close.exists { remote.press(.menu) }
        XCTAssertTrue(close.waitForNonExistence(timeout: 8), app.debugDescription)
        let expectedStopCount = stopMode == "refused" ? 2 : 3
        let final = try await until { stops($0).count == expectedStopCount }
        XCTAssertEqual(stops(final).filter { $0.status == 204 }.map { $0.session }, starts(final).map { $0.session })
        XCTAssertEqual(final.filter { $0.event == "edl" }.count, 1)
        func normalized(_ id: String) -> String { id.replacingOccurrences(of: "-", with: "").lowercased() }
        XCTAssertTrue(final.allSatisfy { normalized($0.item) == normalized(item) && $0.authorized })
        XCTAssertTrue(final.allSatisfy { $0.source == nil || $0.source.map(normalized) == normalized(source) })
    }
}
#endif
