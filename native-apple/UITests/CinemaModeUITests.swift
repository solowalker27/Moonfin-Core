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
        tap(app.playerCloseControl)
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
        tap(app.playerCloseControl)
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
#elseif os(tvOS)

@MainActor
final class CinemaModeUITests: XCTestCase {
    private struct Receipt: Decodable {
        struct Event: Decodable {
            let kind: String
            let item: String
            let source: String
            let session: String?
            let ticks: Int64?
            let paused: Bool?
            let status: Int?
            let method: String?
        }

        let intros: [String]
        let transport: [Event]
        var playbackEvents: [Event] { transport.filter { $0.kind != "intros" } }
    }

    private struct Stock: Decodable {
        let version: String
        let feature: String
        let selected: String
        let preroll: String
        let prerollSource: String
    }

    private let remote = XCUIRemote.shared
    private var feature = "11111111111111111111111111111111"
    private var preroll = "33333333333333333333333333333333"
    private var selected = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
    private var preview = "cccccccccccccccccccccccccccccccc"
    private let usesStockJellyfin = ProcessInfo.processInfo.environment["MOONFIN_TV_CINEMA_STOCK"] == "1"

    // The pinned TV host allows Back to dismiss the offer, Right to show it, and Select to skip.
    func testAppleTVCinemaRemoteSkipsIntoTheExactEditedFeatureAfterAcceptedStop() async throws {
        let address = try fixture()
        if usesStockJellyfin { try await useStockIDs(at: address) }
        let app = launch()
        defer { app.terminate() }
        try await openSelectedVersion(in: app, at: address)
        let skip = skipButton(in: app)
        XCTAssertTrue(skip.waitForExistence(timeout: 5), app.debugDescription)
        remote.press(.menu)
        XCTAssertTrue(skip.waitForNonExistence(timeout: 4), "Back must hide only the preroll offer.")
        XCTAssertTrue(app.descendants(matching: .any)["playback-screen"].firstMatch.exists, app.debugDescription)
        XCTAssertFalse(app.buttons["detail.play"].firstMatch.isEnabled, app.debugDescription)
        let dismissed = try await receipt(at: address)
        XCTAssertFalse(dismissed.playbackEvents.contains { $0.kind == "stop-request" || $0.item == feature })

        remote.press(.playPause)
        let paused = try await receipt(at: address) {
            $0.transport.contains { $0.kind == "progress" && $0.item == preroll && $0.paused == true }
        }
        let pauseIndex = paused.transport.count
        XCTAssertEqual(paused.transport.last { $0.kind == "progress" }?.paused, true)
        remote.press(.playPause)
        let resumed = try await receipt(at: address) {
            $0.transport.dropFirst(pauseIndex).contains { $0.kind == "progress" && $0.item == preroll && $0.paused == false }
        }
        XCTAssertTrue(resumed.transport.dropFirst(pauseIndex).contains { $0.kind == "progress" && $0.paused == false })

        remote.press(.right)
        XCTAssertTrue(skip.waitForExistence(timeout: 4), "Right must restore the skip offer.")
        XCTAssertTrue(skip.wait(for: \.hasFocus, toEqual: true, timeout: 4), app.debugDescription)
        remote.press(.select)

        let held = try await receipt(at: address) { $0.transport.contains { $0.kind == "stop-request" } }
        let oldSession = try XCTUnwrap(held.transport.first { $0.kind == "start" }?.session)
        XCTAssertEqual(held.transport.filter { $0.kind == "stop-request" }.map(\.session), [oldSession])
        XCTAssertFalse(held.playbackEvents.contains { $0.item == feature })
        try await Task.sleep(for: .milliseconds(500))
        let stillHeld = try await receipt(at: address)
        XCTAssertFalse(stillHeld.playbackEvents.contains { $0.item == feature })
        try await releaseStop(at: address)

        let completed = try await receipt(at: address) {
            $0.transport.contains { $0.kind == "start" && $0.item == self.feature }
        }
        let handoff = completed.transport.filter { ["stop-request", "stop", "negotiate", "edl", "start"].contains($0.kind) }
        XCTAssertEqual(handoff.map { "\($0.kind)/\($0.source)" }, [
            "negotiate/\(preview)", "start/\(preview)", "stop-request/\(preview)", "stop/\(preview)",
            "negotiate/\(selected)", "edl/\(selected)", "start/\(selected)"
        ])
        let featureStart = try XCTUnwrap(handoff.last)
        XCTAssertNotEqual(featureStart.session, oldSession)
        if usesStockJellyfin {
            XCTAssertEqual(completed.transport.first { $0.kind == "intros" }?.status, 200)
            XCTAssertEqual(handoff.first { $0.kind == "stop" && $0.session == oldSession }?.status, 204)
            XCTAssertEqual(handoff.first { $0.kind == "edl" && $0.item == feature }?.status, 200)
            XCTAssertEqual(featureStart.status, 204)
            XCTAssertEqual(featureStart.method, "DirectPlay")
            XCTAssertTrue(completed.transport.contains {
                $0.kind == "media" && $0.item == feature && $0.source == selected
                    && $0.session == featureStart.session && ($0.status == 200 || $0.status == 206)
            })
        }
        XCTAssertEqual(featureStart.ticks, 60_000_000)
        XCTAssertTrue(completed.transport.contains { $0.kind == "media" && $0.item == feature && $0.session == featureStart.session })
        XCTAssertTrue(skip.waitForNonExistence(timeout: 2))
        remote.press(.playPause)
        let featurePaused = try await receipt(at: address) {
            $0.transport.contains { $0.kind == "progress" && $0.item == self.feature && $0.paused == true }
        }
        XCTAssertTrue(featurePaused.transport.contains {
            $0.kind == "progress" && $0.session == featureStart.session && $0.paused == true
        })
        let playbackInfo = app.cells["Playback Info"].firstMatch
        if !playbackInfo.exists { remote.press(.up) }
        XCTAssertTrue(playbackInfo.waitForExistence(timeout: 5), app.debugDescription)
        remote.press(.menu)
        let detail = app.buttons["detail.play"].firstMatch
        if !detail.wait(for: \.isEnabled, toEqual: true, timeout: 2) { remote.press(.menu) }
        XCTAssertTrue(detail.wait(for: \.isEnabled, toEqual: true, timeout: 6), app.debugDescription)
    }

    func testAppleTVCinemaKeepsThePrerollWhenStopIsRefused() async throws {
        let address = try fixture("rejected")
        let app = launch()
        defer { app.terminate() }
        try await openSelectedVersion(in: app, at: address)
        let skip = skipButton(in: app)
        XCTAssertTrue(skip.waitForExistence(timeout: 5), app.debugDescription)
        if !skip.hasFocus { remote.press(.right) }
        XCTAssertTrue(skip.wait(for: \.hasFocus, toEqual: true, timeout: 4), app.debugDescription)
        remote.press(.select)
        let waiting = try await receipt(at: address) { $0.transport.contains { $0.kind == "stop-request" } }
        let oldSession = try XCTUnwrap(waiting.transport.first { $0.kind == "start" }?.session)
        XCTAssertEqual(waiting.transport.filter { $0.kind == "stop-request" }.map(\.session), [oldSession])
        try await releaseStop(at: address)
        let rejection = try await receipt(at: address) { $0.transport.contains { $0.kind == "stop-rejected" } }
        XCTAssertEqual(rejection.transport.filter { $0.kind == "stop-rejected" }.map(\.session), [oldSession])
        let later = try await receipt(at: address) {
            $0.transport.dropFirst(rejection.transport.count).contains {
                $0.kind == "progress" && $0.session == oldSession && $0.paused == false
            } || $0.transport.contains { $0.item == self.feature }
        }
        XCTAssertFalse(later.playbackEvents.contains { $0.item == feature }, "Refused preroll Stop must not open the feature.")
        XCTAssertTrue(later.transport.dropFirst(rejection.transport.count).contains {
            $0.kind == "progress" && $0.session == oldSession && $0.paused == false
        }, "The exact preroll must resume after its rejected skip.")
    }

    func testAppleTVCinemaSecondBackClosesAfterDismissingSkip() async throws {
        let address = try fixture("close")
        let app = launch()
        defer { app.terminate() }
        try await openSelectedVersion(in: app, at: address)
        let skip = skipButton(in: app)
        XCTAssertTrue(skip.waitForExistence(timeout: 5), app.debugDescription)
        remote.press(.menu)
        XCTAssertTrue(skip.waitForNonExistence(timeout: 4))
        let detail = app.buttons["detail.play"].firstMatch
        XCTAssertFalse(detail.isEnabled)
        let dismissed = try await receipt(at: address)
        XCTAssertFalse(dismissed.transport.contains { $0.kind == "stop-request" })
        try await releaseStop(at: address)
        remote.press(.menu)
        XCTAssertTrue(detail.wait(for: \.isEnabled, toEqual: true, timeout: 6), app.debugDescription)
        let exited = try await receipt(at: address) { $0.transport.contains { $0.kind == "stop" } }
        XCTAssertEqual(exited.transport.filter { $0.kind == "stop" }.map(\.item), [preroll])
        XCTAssertFalse(exited.playbackEvents.contains { $0.item == feature })
    }

    func testAppleTVCinemaWithoutSkipUsesOrdinaryRemotePlayback() async throws {
        let address = try fixture("disabled")
        let app = launch()
        defer { app.terminate() }
        try await openSelectedVersion(in: app, at: address)
        XCTAssertFalse(skipButton(in: app).exists)
        remote.press(.playPause)
        let paused = try await receipt(at: address) {
            $0.transport.contains { $0.kind == "progress" && $0.item == self.preroll && $0.paused == true }
        }
        XCTAssertTrue(paused.transport.contains { $0.kind == "progress" && $0.item == preroll && $0.paused == true })
        XCTAssertFalse(skipButton(in: app).exists)
        try await releaseStop(at: address)
        remote.press(.menu)
        let detail = app.buttons["detail.play"].firstMatch
        if !detail.wait(for: \.isEnabled, toEqual: true, timeout: 2) { remote.press(.menu) }
        XCTAssertTrue(detail.wait(for: \.isEnabled, toEqual: true, timeout: 6), app.debugDescription)
        let exited = try await receipt(at: address) { $0.transport.contains { $0.kind == "stop" } }
        XCTAssertEqual(exited.transport.filter { $0.kind == "stop" }.map(\.item), [preroll])
        XCTAssertFalse(exited.playbackEvents.contains { $0.item == feature })
    }

    private func useStockIDs(at address: URL) async throws {
        let (data, response) = try await URLSession.shared.data(from: address.appending(path: "fixture/cinema-stock"))
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        let stock = try JSONDecoder().decode(Stock.self, from: data)
        XCTAssertTrue(stock.version.hasPrefix("12.4"))
        feature = stock.feature
        selected = stock.selected
        preroll = stock.preroll
        preview = stock.prerollSource
    }

    private func skipButton(in app: XCUIApplication) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "identifier == %@ OR label == %@",
                                        "playback.cinema.skip", "Skip")).firstMatch
    }

    private func openSelectedVersion(in app: XCUIApplication, at address: URL) async throws {
        let featured = app.descendants(matching: .any)["catalog.featured"].firstMatch
        focus(featured, directions: Array(repeating: .down, count: 6))
        remote.press(.select)

        let version = app.buttons["detail.version"].firstMatch
        focus(version, directions: Array(repeating: .down, count: 8))
        remote.press(.select)
        let edition = app.buttons["Selected Version"].firstMatch
        focus(edition, directions: [.down, .down, .down])
        remote.press(.select)

        XCTAssertTrue(edition.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(version.wait(for: \.hasFocus, toEqual: true, timeout: 8), app.debugDescription)
        XCTAssertEqual(version.value as? String, "Selected Version")
        let play = app.buttons["detail.play"].firstMatch
        focus(play, directions: [.up, .left, .left])
        remote.press(.select)
        let opened = try await receipt(at: address) {
            $0.transport.contains { $0.kind == "start" && $0.item == self.preroll }
        }
        XCTAssertEqual(opened.intros, [feature])
        XCTAssertEqual(opened.transport.filter { $0.kind == "start" }.map(\.source), [preview])
        XCTAssertTrue(opened.transport.contains { $0.kind == "media" && $0.item == preroll })
        XCTAssertFalse(opened.playbackEvents.contains { $0.item == feature })
    }

    private func fixture(_ scenario: String = "accepted") throws -> URL {
        let environment = ProcessInfo.processInfo.environment
        guard environment["MOONFIN_TV_CINEMA_CASE", default: "accepted"] == scenario,
              let address = environment["MOONFIN_TV_CINEMA_URL"].flatMap(URL.init(string:)),
              address.host == "127.0.0.1", address.port != nil else {
            throw XCTSkip("Run with the authenticated Apple TV Cinema Mode fixture and seed its viewer.")
        }
        return address
    }

    private func launch() -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-alwaysAuthenticateSavedProfiles", "NO",
                               "-resumePlayback", "YES", "-applyEDL", "YES"]
        app.launch()
        return app
    }

    private func focus(_ target: XCUIElement, directions: [XCUIRemote.Button]) {
        XCTAssertTrue(target.waitForExistence(timeout: 12), target.debugDescription)
        for direction in directions where !target.hasFocus { remote.press(direction) }
        XCTAssertTrue(target.hasFocus, target.debugDescription)
    }

    private func receipt(at address: URL, until condition: (Receipt) -> Bool = { _ in true }) async throws -> Receipt {
        let deadline = ContinuousClock.now + .seconds(12)
        var latest: Receipt
        repeat {
            let (data, response) = try await URLSession.shared.data(from: address.appending(path: "fixture/cinema-transport"))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            latest = try JSONDecoder().decode(Receipt.self, from: data)
            if condition(latest) { return latest }
            try await Task.sleep(for: .milliseconds(125))
        } while ContinuousClock.now < deadline
        return latest
    }

    private func releaseStop(at address: URL) async throws {
        var request = URLRequest(url: address.appending(path: "fixture/release-preroll-stop"))
        request.httpMethod = "POST"
        let (_, response) = try await URLSession.shared.data(for: request)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 204)
    }
}
#endif
