#if os(iOS)
import Foundation
import XCTest

final class GlobalSmartDownloadUITests: XCTestCase {
    private struct History: Decodable {
        let owner: String
        let offset: Int
        let filter: String
    }

    private struct State: Decodable {
        let history: [History]
        let episodes: [String]
        let transfers: [String]
        let connected: Int
        let remoteCapabilities: Int
    }

    @MainActor
    func testFreshOwnWatchQueuesOnceAcrossRelaunchWithHistoryAndPausedWatchesExcluded() async throws {
        let (app, url, base) = try openFixture()

        let initial = try await state(url)
        XCTAssertTrue(initial.history.isEmpty)
        XCTAssertTrue(initial.transfers.isEmpty)
        openSettings(in: app)
        let global = app.switches["settings.downloads.smart.enabled"].firstMatch
        XCTAssertTrue(global.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(global.value as? String, "0")
        set(global, enabled: true, in: app)
        let ready = app.buttons["settings.downloads.smart.keepReady"].firstMatch
        XCTAssertTrue(ready.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(ready.label.contains("1") || ready.value as? String == "1")
        closeSettings(in: app)
        _ = try await waitForState(url) { $0.connected == 1 }
        try await record("foreign", url: url)
        try await record("fresh", url: url)
        let afterWatch = try await waitForState(url, timeout: .seconds(50)) { $0.transfers == ["fresh-2"] }
        XCTAssertTrue(afterWatch.history.allSatisfy { $0.owner == "viewer" && $0.offset == 0 && $0.filter == "IsPlayed" })
        XCTAssertFalse(afterWatch.history.isEmpty)
        XCTAssertEqual(afterWatch.episodes, ["fresh"])
        XCTAssertEqual(afterWatch.remoteCapabilities, 0, "The watch socket must not register remote control")
        selectTab("Downloads", in: app)
        let series = app.buttons["downloads.series.fresh"].firstMatch
        tap(series, in: app)
        XCTAssertTrue(app.buttons["downloads.item.fresh-2"].firstMatch.waitForExistence(timeout: 15), app.debugDescription)

        app.terminate()
        app.launchArguments = base + ["-startupAccountBehavior", "lastUsed"]
        app.launch()
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 15), app.debugDescription)
        let again = try await waitForState(url) { $0.history.count > afterWatch.history.count }
        XCTAssertEqual(again.transfers, ["fresh-2"])
        XCTAssertEqual(again.episodes, ["fresh"], "Handled watches must not request the series again after relaunch")
        openSettings(in: app)
        XCTAssertEqual(global.value as? String, "1")
        set(global, enabled: false, in: app)
        let paused = try await waitForState(url) { $0.connected == 0 }
        try await record("paused", url: url)
        set(global, enabled: true, in: app)
        closeSettings(in: app)
        let resumed = try await waitForState(url) { $0.connected == 1 && $0.history.count > paused.history.count }
        XCTAssertEqual(resumed.episodes, ["fresh"])
        XCTAssertEqual(resumed.transfers, ["fresh-2"])
        openSettings(in: app)
        set(global, enabled: false, in: app)
    }

    @MainActor
    func testRaisingReadyTopsUpAnAlreadySavedOwnSeriesAndLoweringPreservesItsFiles() async throws {
        guard ProcessInfo.processInfo.environment["MOONFIN_GLOBAL_SMART_READY_FIXTURE"] == "1" else {
            throw XCTSkip("Run with the disposable four-episode Ready top-up fixture.")
        }
        let (app, url, _) = try openFixture()
        openSettings(in: app)
        let global = app.switches["settings.downloads.smart.enabled"].firstMatch
        set(global, enabled: true, in: app)
        closeSettings(in: app)
        _ = try await waitForState(url) { $0.connected == 1 }
        try await record("fresh", url: url)
        let afterWatch = try await waitForState(url, timeout: .seconds(50)) { $0.transfers == ["fresh-2"] }
        showSavedEpisodes(["fresh-2"], in: app)

        openSettings(in: app)
        let ready = app.buttons["settings.downloads.smart.keepReady"].firstMatch
        tap(ready, in: app)
        tap(app.buttons["3"].firstMatch, in: app)
        closeSettings(in: app)

        let afterRaise = try await waitForState(url) {
            Set($0.transfers) == ["fresh-2", "fresh-3", "fresh-4"] && $0.history.count > afterWatch.history.count
        }
        XCTAssertEqual(afterRaise.transfers.count, 3)
        XCTAssertEqual(afterRaise.episodes, ["fresh", "fresh"])
        showSavedEpisodes(["fresh-2", "fresh-3", "fresh-4"], in: app)

        openSettings(in: app)
        tap(ready, in: app)
        tap(app.buttons["1"].firstMatch, in: app)
        closeSettings(in: app)
        let afterLower = try await waitForState(url) { $0.history.count > afterRaise.history.count }
        XCTAssertEqual(Set(afterLower.transfers), ["fresh-2", "fresh-3", "fresh-4"])
        XCTAssertEqual(afterLower.episodes, ["fresh", "fresh"])
        showSavedEpisodes(["fresh-2", "fresh-3", "fresh-4"], in: app)
        openSettings(in: app)
        set(global, enabled: false, in: app)
    }

    @MainActor
    func testWatchedSmartFileIsReplacedAfterTheProviderRefusalAndRelaunch() async throws {
        guard ProcessInfo.processInfo.environment["MOONFIN_GLOBAL_SMART_REPLACE_FIXTURE"] == "1" else {
            throw XCTSkip("Run with the disposable Smart Downloads replacement fixture.")
        }
        let (app, url, base) = try openFixture()
        openSettings(in: app)
        let global = app.switches["settings.downloads.smart.enabled"].firstMatch
        set(global, enabled: true, in: app)
        closeSettings(in: app)
        _ = try await waitForState(url) { $0.connected == 1 }
        try await record("fresh", url: url)
        _ = try await waitForState(url, timeout: .seconds(55)) { $0.transfers == ["fresh-2"] }
        showSavedEpisodes(["fresh-2"], in: app)

        var finishSaved = URLRequest(url: url.appending(path: "fixture/global-smart-watch-saved-episode"))
        finishSaved.httpMethod = "POST"
        let (_, response) = try await URLSession.shared.data(for: finishSaved)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 204)
        _ = try await waitForState(url, timeout: .seconds(55)) { $0.transfers == ["fresh-2", "fresh-3"] }
        XCTAssertTrue(app.buttons["downloads.series.fresh"].firstMatch.waitForNonExistence(timeout: 12), app.debugDescription)

        app.terminate()
        app.launchArguments = base + ["-startupAccountBehavior", "lastUsed"]
        app.launch()
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 20), app.debugDescription)
        let restored = try await waitForState(url, timeout: .seconds(25)) {
            $0.transfers == ["fresh-2", "fresh-3", "fresh-3"]
        }
        XCTAssertEqual(restored.remoteCapabilities, 0)
        XCTAssertTrue(restored.history.allSatisfy { $0.owner == "viewer" && $0.filter == "IsPlayed" })
        selectTab("Downloads", in: app)
        let series = app.buttons["downloads.series.fresh"].firstMatch
        tap(series, in: app)
        XCTAssertFalse(app.buttons["downloads.item.fresh-2"].firstMatch.exists)
        XCTAssertTrue(app.buttons["downloads.item.fresh-3"].firstMatch.waitForExistence(timeout: 18), app.debugDescription)
        tap(app.navigationBars.buttons["BackButton"].firstMatch, in: app)
        openSettings(in: app)
        set(global, enabled: false, in: app)
    }

    @MainActor
    func testBackgroundRefreshIsAvailableForOriginalSmartWithFollowPaused() throws {
        let (app, _, _) = try openFixture(settings: ["-autoDownloadEnabled", "NO", "-autoDownloadBackgroundRefresh", "NO"])
        openSettings(in: app)

        let global = app.switches["settings.downloads.smart.enabled"].firstMatch
        let follow = app.switches["settings.downloads.auto.enabled"].firstMatch
        let refresh = app.switches["settings.downloads.auto.background"].firstMatch
        set(global, enabled: true, in: app)
        for _ in 0..<7 where !refresh.isHittable { app.swipeUp() }

        XCTAssertTrue(refresh.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(follow.value as? String, "0")
        XCTAssertEqual(refresh.value as? String, "0")
        XCTAssertTrue(refresh.isEnabled)
        for _ in 0..<7 where !global.isHittable { app.swipeDown() }
        set(global, enabled: false, in: app)
    }

    @MainActor
    private func showSavedEpisodes(_ ids: [String], in app: XCUIApplication) {
        selectTab("Downloads", in: app)
        let series = app.buttons["downloads.series.fresh"].firstMatch
        tap(series, in: app)
        for id in ids {
            XCTAssertTrue(app.buttons["downloads.item.\(id)"].firstMatch.waitForExistence(timeout: 15), app.debugDescription)
        }
        tap(app.navigationBars.buttons["BackButton"].firstMatch, in: app)
    }

    @MainActor
    private func openFixture(settings: [String] = []) throws -> (XCUIApplication, URL, [String]) {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_GLOBAL_SMART_FIXTURE_URL"],
              let url = URL(string: address), url.host() == "127.0.0.1" else {
            throw XCTSkip("Run with the disposable global Smart Downloads fixture.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        let base = ["-finishedWelcome", "YES", "-downloadWiFiOnly", "NO", "-downloadStorageLimitMB", "0",
                    "-defaultDownloadQuality", "original", "-receiveMediaServerRemoteControl", "NO"]
        app.launchArguments = base + settings + ["-startupAccountBehavior", "chooseEveryTime"]
        app.launch()
        let serverAddress = app.textFields["login.address"]
        revealLoginControl(serverAddress, in: app)
        tap(serverAddress, in: app)
        serverAddress.typeText(address)
        if ProcessInfo.processInfo.environment["MOONFIN_GLOBAL_SMART_FIXTURE_PROVIDER"] == "emby" {
            let type = app.buttons["login.type"]
            revealLoginControl(type, in: app)
            tap(type, in: app)
            tap(app.buttons["Emby"].firstMatch, in: app)
        }
        let username = app.textFields["login.username"]
        revealLoginControl(username, in: app)
        tap(username, in: app)
        username.typeText("viewer")
        let signIn = app.buttons["login.signIn"]
        revealLoginControl(signIn, in: app)
        tap(signIn, in: app)
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 15), app.debugDescription)
        return (app, url, base)
    }

    private func state(_ url: URL) async throws -> State {
        let (data, _) = try await URLSession.shared.data(from: url.appending(path: "fixture/global-smart-state"))
        return try JSONDecoder().decode(State.self, from: data)
    }

    private func record(_ episode: String, url: URL) async throws {
        var request = URLRequest(url: url.appending(path: "fixture/global-smart-watch"))
        request.httpMethod = "POST"
        request.httpBody = try JSONEncoder().encode(episode)
        let (_, response) = try await URLSession.shared.data(for: request)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 204)
    }

    private func waitForState(_ url: URL, timeout: Duration = .seconds(15), _ condition: (State) -> Bool) async throws -> State {
        let deadline = ContinuousClock.now.advanced(by: timeout)
        repeat {
            let value = try await state(url)
            if condition(value) { return value }
            try await Task.sleep(for: .milliseconds(250))
        } while ContinuousClock.now < deadline
        XCTFail("The fixture did not observe the expected watch or transfer")
        throw URLError(.timedOut)
    }

    @MainActor
    private func openSettings(in app: XCUIApplication) {
        selectTab("Settings", in: app)
        let downloads = app.buttons["settings.downloads"].firstMatch
        for _ in 0..<10 where !downloads.isHittable { app.swipeUp() }
        tap(downloads, in: app)
    }

    @MainActor
    private func closeSettings(in app: XCUIApplication) {
        tap(app.navigationBars.buttons["BackButton"].firstMatch, in: app)
    }

    @MainActor
    private func set(_ row: XCUIElement, enabled: Bool, in app: XCUIApplication) {
        let expected = enabled ? "1" : "0"
        if row.value as? String != expected {
            let control = row.switches.firstMatch
            if control.exists { tap(control, in: app) }
            else { row.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap() }
        }
        XCTAssertEqual(row.value as? String, expected, app.debugDescription)
    }

    @MainActor
    private func selectTab(_ title: String, in app: XCUIApplication) {
        let phone = app.tabBars.buttons[title].firstMatch
        let tab = phone.exists ? phone : app.buttons[title].firstMatch
        for _ in 0..<4 where !tab.isHittable { app.swipeDown() }
        tap(tab, in: app)
    }

    @MainActor
    private func revealLoginControl(_ control: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<36 where !control.exists { app.swipeUp(velocity: .fast) }
        let form = app.collectionViews.firstMatch
        let upper = form.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.26))
        let lower = form.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.51))
        let navigationBottom = app.navigationBars.firstMatch.frame.maxY
        let keyboard = app.keyboards.firstMatch
        for _ in 0..<8 {
            let midpoint = control.frame.midY
            let keyboardTop = keyboard.exists ? keyboard.frame.minY : app.frame.maxY
            let fieldBottom = keyboardTop > navigationBottom ? min(keyboardTop, app.frame.maxY) : app.frame.maxY
            if control.isHittable, midpoint > navigationBottom + 24, midpoint < fieldBottom - 24 { break }
            if midpoint <= navigationBottom + 24 {
                upper.press(forDuration: 0.05, thenDragTo: lower)
            } else {
                lower.press(forDuration: 0.05, thenDragTo: upper)
            }
        }
    }

    @MainActor
    private func tap(_ element: XCUIElement, in app: XCUIApplication) {
        XCTAssertTrue(element.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(element.isHittable, app.debugDescription)
        element.tap()
    }
}
#endif
