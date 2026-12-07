#if os(iOS)
import Foundation
import XCTest

final class AutoDownloadSubscriptionsUITests: XCTestCase {
    @MainActor
    func testFollowingUsesPinnedQualityAfterRelaunchAndStoppingKeepsSavedEpisodes() async throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_AUTO_DOWNLOAD_FIXTURE_URL"],
              let url = URL(string: address), url.host() == "127.0.0.1" else {
            throw XCTSkip("Run with the disposable Auto-download series fixture.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        let defaults = ["-finishedWelcome", "YES", "-downloadWiFiOnly", "NO", "-defaultDownloadQuality", "original",
                        "-downloadStorageLimitMB", "0", "-downloadConcurrentCount", "1"]
        app.launchArguments = defaults + ["-startupAccountBehavior", "chooseEveryTime"]
        app.launch()
        for (field, value) in [(app.textFields["login.address"], address), (app.textFields["login.username"], "viewer")] {
            revealLoginControl(field, in: app)
            tap(field, in: app)
            field.typeText(value)
        }
        let signIn = app.buttons["login.signIn"]
        revealLoginControl(signIn, in: app)
        tap(signIn, in: app)
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 15), app.debugDescription)

        selectTab("Search", in: app)
        let search = app.searchFields.firstMatch
        tap(search, in: app)
        search.typeText("Followed Episodes Fixture")
        tap(app.buttons["catalog.item.follow-series"].firstMatch, in: app)
        let follow = app.buttons["detail.autoDownloadNewEpisodes"].firstMatch
        for _ in 0..<6 where !follow.isHittable { app.swipeUp() }
        tap(follow, in: app)
        tap(app.buttons["Mobile (360p)"].firstMatch, in: app)
        var check = try await state(at: url)
        for _ in 0..<15 where check.checks == 0 {
            try await Task.sleep(for: .milliseconds(250))
            check = try await state(at: url)
        }
        XCTAssertGreaterThan(check.checks, 0)
        XCTAssertTrue(check.transfers.isEmpty)

        app.terminate()
        try await publish(at: url)
        app.launchArguments = defaults + ["-startupAccountBehavior", "lastUsed"]
        app.launch()
        selectTab("Downloads", in: app)
        let subscription = app.buttons["downloads.auto.follow-series"].firstMatch
        XCTAssertTrue(subscription.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertTrue(rowText(subscription).contains("Mobile (360p)"), app.debugDescription)
        let savedSeries = app.buttons["downloads.series.follow-series"].firstMatch
        XCTAssertTrue(savedSeries.waitForExistence(timeout: 20), app.debugDescription)
        tap(savedSeries, in: app)
        let imported = app.buttons["downloads.item.follow-import"].firstMatch
        let premiere = app.buttons["downloads.item.follow-premiere"].firstMatch
        XCTAssertTrue(imported.waitForExistence(timeout: 10), app.debugDescription)
        tap(premiere, in: app)
        tap(app.buttons["playback-close"].firstMatch, in: app)
        tap(app.navigationBars.buttons["BackButton"].firstMatch, in: app)

        let launched = try await state(at: url)
        XCTAssertGreaterThan(launched.checks, check.checks)
        XCTAssertEqual(launched.transfers, [Transfer(item: "follow-import", quality: "mobile360p"),
                                            Transfer(item: "follow-premiere", quality: "mobile360p")])
        tap(subscription, in: app)
        tap(app.buttons["autoDownloads.stop"].firstMatch, in: app)
        let confirm = app.alerts.buttons["Stop Auto-download"].firstMatch
        if confirm.exists { tap(confirm, in: app) }
        XCTAssertFalse(subscription.exists, app.debugDescription)
        XCTAssertTrue(savedSeries.exists, app.debugDescription)

        try await publish(at: url)
        app.terminate()
        app.launch()
        selectTab("Downloads", in: app)
        XCTAssertFalse(subscription.exists, app.debugDescription)
        tap(savedSeries, in: app)
        XCTAssertTrue(imported.exists, app.debugDescription)
        XCTAssertTrue(premiere.exists, app.debugDescription)
        let afterStop = try await state(at: url)
        XCTAssertEqual(afterStop.transfers, launched.transfers)
    }

    @MainActor
    func testPausedAutoDownloadKeepsStatusAndCheckNowQueuesNewEpisodesAfterResume() async throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_AUTO_DOWNLOAD_FIXTURE_URL"],
              let url = URL(string: address), url.host() == "127.0.0.1" else {
            throw XCTSkip("Run with the disposable Auto-download series fixture.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        let defaults = ["-finishedWelcome", "YES", "-downloadWiFiOnly", "NO",
                        "-downloadStorageLimitMB", "0", "-downloadConcurrentCount", "1"]
        app.launchArguments = defaults + ["-startupAccountBehavior", "chooseEveryTime"]
        app.launch()
        for (field, value) in [(app.textFields["login.address"], address), (app.textFields["login.username"], "viewer")] {
            revealLoginControl(field, in: app)
            tap(field, in: app)
            field.typeText(value)
        }
        let signIn = app.buttons["login.signIn"]
        revealLoginControl(signIn, in: app)
        tap(signIn, in: app)
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 15), app.debugDescription)
        let previous = setAutoDownloadEnabled(true, in: app)

        selectTab("Search", in: app)
        let search = app.searchFields.firstMatch
        tap(search, in: app)
        search.typeText("Followed Episodes Fixture")
        tap(app.buttons["catalog.item.follow-series"].firstMatch, in: app)
        let follow = app.buttons["detail.autoDownloadNewEpisodes"].firstMatch
        for _ in 0..<6 where !follow.isHittable { app.swipeUp() }
        tap(follow, in: app)
        tap(app.buttons["Original"].firstMatch, in: app)
        let close = app.buttons["detail.quickLook.close"].firstMatch
        tap(close.exists ? close : app.navigationBars.buttons["BackButton"].firstMatch, in: app)
        closeSearch(in: app)
        selectTab("Downloads", in: app)

        let subscription = app.buttons["downloads.auto.follow-series"].firstMatch
        XCTAssertTrue(subscription.waitForExistence(timeout: 10), app.debugDescription)
        try await waitForRow(subscription, text: "nothing new", in: app)
        let initial = try await state(at: url)
        XCTAssertTrue(initial.transfers.isEmpty)

        _ = setAutoDownloadEnabled(false, in: app)
        try await publish(at: url)
        app.terminate()
        app.launchArguments = defaults + ["-startupAccountBehavior", "lastUsed"]
        app.launch()
        selectTab("Downloads", in: app)
        XCTAssertTrue(subscription.waitForExistence(timeout: 10), app.debugDescription)
        let pause = app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "Auto-download is paused")).firstMatch
        XCTAssertTrue(pause.waitForExistence(timeout: 5), app.debugDescription)
        let check = app.buttons["downloads.auto.checkNow"].firstMatch
        XCTAssertTrue(!check.exists || !check.isEnabled, app.debugDescription)
        try await waitForRow(subscription, text: "nothing new", in: app)
        let paused = try await state(at: url)
        XCTAssertEqual(paused.checks, initial.checks)
        XCTAssertTrue(paused.transfers.isEmpty)

        _ = setAutoDownloadEnabled(true, in: app)
        selectTab("Downloads", in: app)
        tap(check, in: app)
        try await waitForRow(subscription, text: "2 episodes queued", in: app)
        let savedSeries = app.buttons["downloads.series.follow-series"].firstMatch
        XCTAssertTrue(savedSeries.waitForExistence(timeout: 20), app.debugDescription)
        tap(savedSeries, in: app)
        XCTAssertTrue(app.buttons["downloads.item.follow-premiere"].firstMatch.waitForExistence(timeout: 12), app.debugDescription)
        tap(app.navigationBars.buttons["BackButton"].firstMatch, in: app)
        let resumed = try await state(at: url)
        XCTAssertEqual(resumed.checks, paused.checks + 1)
        XCTAssertEqual(resumed.transfers, [Transfer(item: "follow-import", quality: "original"),
                                            Transfer(item: "follow-premiere", quality: "original")])

        _ = setAutoDownloadEnabled(false, in: app)
        app.terminate()
        app.launch()
        selectTab("Downloads", in: app)
        XCTAssertTrue(subscription.waitForExistence(timeout: 10), app.debugDescription)
        try await waitForRow(subscription, text: "2 episodes queued", in: app)
        let reopened = try await state(at: url)
        XCTAssertEqual(reopened.checks, resumed.checks)
        XCTAssertEqual(reopened.transfers, resumed.transfers)
        if previous { _ = setAutoDownloadEnabled(true, in: app) }
    }

    @MainActor
    func testBackgroundRefreshIsOptInAndRemainsPausedWithAutoDownloadOff() throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_AUTO_DOWNLOAD_FIXTURE_URL"],
              let url = URL(string: address), url.host() == "127.0.0.1" else {
            throw XCTSkip("Run with the disposable Auto-download series fixture.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime"]
        app.launch()
        for (field, value) in [(app.textFields["login.address"], address), (app.textFields["login.username"], "viewer")] {
            revealLoginControl(field, in: app)
            tap(field, in: app)
            field.typeText(value)
        }
        let signIn = app.buttons["login.signIn"]
        revealLoginControl(signIn, in: app)
        tap(signIn, in: app)
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 15), app.debugDescription)
        let automatic = app.switches["settings.downloads.auto.enabled"].firstMatch
        let refresh = app.switches["settings.downloads.auto.background"].firstMatch

        func openBackgroundPreference() {
            selectTab("Settings", in: app)
            let link = app.buttons["settings.downloads"].firstMatch
            for _ in 0..<9 where !link.isHittable { app.swipeUp() }
            tap(link, in: app)
            for _ in 0..<7 where !automatic.isHittable || !refresh.exists { app.swipeUp() }
            XCTAssertTrue(automatic.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(refresh.waitForExistence(timeout: 8), app.debugDescription)
        }

        func set(_ option: XCUIElement, to enabled: Bool) {
            let value = enabled ? "1" : "0"
            guard option.value as? String != value else { return }
            XCTAssertTrue(option.isHittable, app.debugDescription)
            let control = option.switches.firstMatch
            if control.isHittable {
                control.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            } else {
                option.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
            }
            let changed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", value), object: option)
            XCTAssertEqual(XCTWaiter.wait(for: [changed], timeout: 4), .completed, app.debugDescription)
        }

        openBackgroundPreference()
        let previousAuto = automatic.value as? String == "1"
        let previousRefresh = refresh.value as? String == "1"
        set(automatic, to: true)
        set(refresh, to: false)
        set(refresh, to: true)
        set(automatic, to: false)
        XCTAssertFalse(refresh.isEnabled)

        app.terminate()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "lastUsed"]
        app.launch()
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 15), app.debugDescription)
        openBackgroundPreference()
        XCTAssertEqual(refresh.value as? String, "1")
        XCTAssertFalse(refresh.isEnabled)
        set(automatic, to: true)
        XCTAssertTrue(refresh.isEnabled)
        set(refresh, to: previousRefresh)
        set(automatic, to: previousAuto)
    }

    @MainActor
    func testWatchedCleanupKeepsSavedEpisodesByDefaultAndRetainsUnwatchedFilesAfterOptIn() async throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_FOLLOWED_CLEANUP_FIXTURE_URL"],
              let url = URL(string: address), url.host() == "127.0.0.1" else {
            throw XCTSkip("Run with the disposable followed-episode cleanup fixture.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-downloadWiFiOnly", "NO", "-downloadStorageLimitMB", "0"]
        app.launch()
        for (field, value) in [(app.textFields["login.address"], address), (app.textFields["login.username"], "viewer")] {
            revealLoginControl(field, in: app)
            tap(field, in: app)
            field.typeText(value)
        }
        let signIn = app.buttons["login.signIn"]
        revealLoginControl(signIn, in: app)
        tap(signIn, in: app)
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 15), app.debugDescription)
        let previousAuto = setAutoDownloadEnabled(true, in: app)

        func pickDelay(_ name: String) {
            selectTab("Settings", in: app)
            let settings = app.buttons["settings.downloads"].firstMatch
            for _ in 0..<9 where !settings.isHittable { app.swipeUp() }
            tap(settings, in: app)
            let picker = app.buttons["settings.downloads.auto.removeWatched"].firstMatch
            for _ in 0..<7 where !picker.isHittable { app.swipeUp() }
            tap(picker, in: app)
            XCTAssertTrue(app.buttons["Never"].firstMatch.waitForExistence(timeout: 5), app.debugDescription)
            XCTAssertTrue(app.buttons["1 day after watching"].firstMatch.exists, app.debugDescription)
            XCTAssertTrue(app.buttons["1 week after watching"].firstMatch.exists, app.debugDescription)
            tap(app.buttons[name].firstMatch, in: app)
            tap(app.navigationBars.buttons["BackButton"].firstMatch, in: app)
        }

        pickDelay("Never")
        selectTab("Search", in: app)
        let search = app.searchFields.firstMatch
        tap(search, in: app)
        search.typeText("Followed Episodes Fixture")
        tap(app.buttons["catalog.item.follow-series"].firstMatch, in: app)
        let follow = app.buttons["detail.autoDownloadNewEpisodes"].firstMatch
        for _ in 0..<6 where !follow.isHittable { app.swipeUp() }
        tap(follow, in: app)
        tap(app.buttons["Original"].firstMatch, in: app)
        let close = app.buttons["detail.quickLook.close"].firstMatch
        tap(close.exists ? close : app.navigationBars.buttons["BackButton"].firstMatch, in: app)
        closeSearch(in: app)
        selectTab("Downloads", in: app)

        let subscription = app.buttons["downloads.auto.follow-series"].firstMatch
        let check = app.buttons["downloads.auto.checkNow"].firstMatch
        XCTAssertTrue(subscription.waitForExistence(timeout: 10), app.debugDescription)
        try await waitForRow(subscription, text: "nothing new", in: app)
        try await publish(at: url)
        tap(check, in: app)
        let series = app.buttons["downloads.series.follow-series"].firstMatch
        let watched = app.buttons["downloads.item.follow-import"].firstMatch
        let unwatched = app.buttons["downloads.item.follow-premiere"].firstMatch
        XCTAssertTrue(series.waitForExistence(timeout: 20), app.debugDescription)
        tap(series, in: app)
        XCTAssertTrue(watched.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertTrue(unwatched.waitForExistence(timeout: 15), app.debugDescription)
        tap(app.navigationBars.buttons["BackButton"].firstMatch, in: app)

        var watch = URLRequest(url: url.appending(path: "fixture/watch-oldest"))
        watch.httpMethod = "POST"
        let (_, result) = try await URLSession.shared.data(for: watch)
        XCTAssertEqual((result as? HTTPURLResponse)?.statusCode, 200)
        tap(check, in: app)
        try await waitForRow(subscription, text: "nothing new", in: app)
        tap(series, in: app)
        XCTAssertTrue(watched.exists, app.debugDescription)
        XCTAssertTrue(unwatched.exists, app.debugDescription)
        tap(app.navigationBars.buttons["BackButton"].firstMatch, in: app)

        let previousCheck = try await state(at: url).checks
        pickDelay("Right after watching")
        selectTab("Downloads", in: app)
        tap(check, in: app)
        for _ in 0..<18 {
            if try await state(at: url).checks > previousCheck { break }
            try await Task.sleep(for: .milliseconds(250))
        }
        let completedCheck = try await state(at: url).checks
        XCTAssertGreaterThan(completedCheck, previousCheck)
        tap(series, in: app)
        let removed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: watched)
        await fulfillment(of: [removed], timeout: 5)
        XCTAssertTrue(unwatched.exists, app.debugDescription)
        tap(app.navigationBars.buttons["BackButton"].firstMatch, in: app)
        pickDelay("Never")
        if !previousAuto { _ = setAutoDownloadEnabled(false, in: app) }
    }

    @MainActor
    private func waitForRow(_ row: XCUIElement, text: String, in app: XCUIApplication) async throws {
        for _ in 0..<18 where !rowText(row).localizedCaseInsensitiveContains(text) {
            try await Task.sleep(for: .milliseconds(350))
        }
        XCTAssertTrue(rowText(row).localizedCaseInsensitiveContains(text), app.debugDescription)
    }

    @MainActor
    private func setAutoDownloadEnabled(_ enabled: Bool, in app: XCUIApplication) -> Bool {
        selectTab("Settings", in: app)
        let option = app.switches["settings.downloads.auto.enabled"].firstMatch
        if !option.exists {
            let link = app.buttons["settings.downloads"].firstMatch
            for _ in 0..<9 where !link.isHittable { app.swipeUp() }
            tap(link, in: app)
        }
        for _ in 0..<6 where !option.isHittable { app.swipeUp() }
        XCTAssertTrue(option.waitForExistence(timeout: 8), app.debugDescription)
        let previous = option.value as? String == "1"
        if previous != enabled {
            let control = option.switches.firstMatch
            if control.exists {
                tap(control, in: app)
            } else {
                XCTAssertTrue(option.isHittable, app.debugDescription)
                option.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
            }
        }
        XCTAssertEqual(option.value as? String, enabled ? "1" : "0", app.debugDescription)
        tap(app.navigationBars.buttons["BackButton"].firstMatch, in: app)
        return previous
    }

    @MainActor
    private func closeSearch(in app: XCUIApplication) {
        let close = app.navigationBars["Search"].buttons["Close"].firstMatch
        if close.isHittable {
            tap(close, in: app)
        } else {
            let clear = app.searchFields.firstMatch.buttons["Clear text"].firstMatch
            if clear.isHittable { tap(clear, in: app) }
            let hide = app.keyboards.buttons["Hide keyboard"].firstMatch
            if hide.isHittable { tap(hide, in: app) }
        }
    }

    private struct Transfer: Decodable, Equatable {
        let item: String
        let quality: String
    }

    private struct FixtureState: Decodable {
        let checks: Int
        let transfers: [Transfer]
    }

    private func state(at url: URL) async throws -> FixtureState {
        let (payload, _) = try await URLSession.shared.data(from: url.appending(path: "fixture/state"))
        return try JSONDecoder().decode(FixtureState.self, from: payload)
    }

    private func publish(at url: URL) async throws {
        var request = URLRequest(url: url.appending(path: "fixture/publish"))
        request.httpMethod = "POST"
        let (_, response) = try await URLSession.shared.data(for: request)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
    }

    @MainActor
    private func rowText(_ row: XCUIElement) -> String {
        ([row.label] + row.staticTexts.allElementsBoundByIndex.map(\.label)).joined(separator: " ")
    }

    @MainActor
    private func revealLoginControl(_ control: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<36 where !control.exists { app.swipeUp(velocity: .fast) }
        let form = app.collectionViews.firstMatch
        let upper = form.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.26))
        let lower = form.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.51))
        let navigationBottom = app.navigationBars.firstMatch.frame.maxY
        for _ in 0..<5 where !control.isHittable {
            if control.frame.midY <= navigationBottom + 24 {
                upper.press(forDuration: 0.05, thenDragTo: lower)
            } else {
                lower.press(forDuration: 0.05, thenDragTo: upper)
            }
        }
    }

    @MainActor
    private func selectTab(_ name: String, in app: XCUIApplication) {
        let regular = app.tabBars.buttons[name].firstMatch
        let tab = regular.exists ? regular : app.buttons[name].firstMatch
        for _ in 0..<4 where !tab.isHittable { app.swipeDown() }
        tap(tab, in: app)
    }

    @MainActor
    private func tap(_ element: XCUIElement, in app: XCUIApplication) {
        XCTAssertTrue(element.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(element.isHittable, app.debugDescription)
        element.tap()
    }
}
#endif
