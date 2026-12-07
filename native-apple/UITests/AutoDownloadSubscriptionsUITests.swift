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
    func testForegroundFollowEventsDebounceAndCancelOnPauseAndSignOut() async throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_FOLLOWED_EVENTS_FIXTURE_URL"],
              let url = URL(string: address), url.host() == "127.0.0.1" else {
            throw XCTSkip("Run with the disposable followed-episode event fixture.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-downloadWiFiOnly", "NO", "-downloadStorageLimitMB", "0",
                               "-receiveMediaServerRemoteControl", "NO"]
        app.launch()
        let addressField = app.textFields["login.address"]
        revealLoginControl(addressField, in: app)
        tap(addressField, in: app)
        addressField.typeText(address)
        if ProcessInfo.processInfo.environment["MOONFIN_FOLLOWED_EVENTS_FIXTURE_PROVIDER"] == "emby" {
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
        let previousAuto = setAutoDownloadEnabled(true, in: app)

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

        struct EventState: Decodable {
            let checks: Int
            let transfers: [Transfer]
            let connected: Int
            let peakConnections: Int
            let dispatched: Int
            let remoteCapabilities: Int
        }
        func readEvents() async throws -> EventState {
            let (data, _) = try await URLSession.shared.data(from: url.appending(path: "fixture/event-state"))
            return try JSONDecoder().decode(EventState.self, from: data)
        }
        func waitForEvents(timeout: Duration, where predicate: (EventState) -> Bool,
                           line: UInt = #line) async throws -> EventState {
            let deadline = ContinuousClock.now.advanced(by: timeout)
            var status = try await readEvents()
            while !predicate(status), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(200))
                status = try await readEvents()
            }
            XCTAssertTrue(predicate(status), app.debugDescription, line: line)
            return status
        }
        func sendEvents(_ packets: [[String: Any]]) async throws {
            var request = URLRequest(url: url.appending(path: "fixture/events"))
            request.httpMethod = "POST"
            request.httpBody = try JSONSerialization.data(withJSONObject: packets)
            let (_, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 204)
        }
        func libraryAdded(_ item: String) -> [String: Any] {
            ["MessageType": "LibraryChanged", "Data": ["ItemsAdded": [item]]]
        }
        func userChanged(_ user: String) -> [String: Any] {
            ["MessageType": "UserDataChanged", "Data": ["UserId": user, "UserDataList": [["ItemId": "follow-import"]]]]
        }

        let initial = try await waitForEvents(timeout: .seconds(12)) { $0.connected == 1 }
        XCTAssertTrue(initial.transfers.isEmpty)
        XCTAssertEqual(initial.remoteCapabilities, 0)
        try await publish(at: url)
        let start = ContinuousClock.now
        try await sendEvents([libraryAdded("follow-import"), libraryAdded("follow-premiere"), userChanged("other"),
                              ["MessageType": "GeneralCommand", "Data": ["Name": "GoHome"]]])
        let added = try await waitForEvents(timeout: .seconds(39)) { $0.transfers.count == 2 }
        XCTAssertGreaterThanOrEqual(start.duration(to: .now), .seconds(29))
        XCTAssertEqual(added.checks, initial.checks + 1)
        XCTAssertEqual(added.transfers, [Transfer(item: "follow-import", quality: "original"),
                                         Transfer(item: "follow-premiere", quality: "original")])
        XCTAssertEqual(added.dispatched, 4)
        XCTAssertEqual(added.remoteCapabilities, 0)
        XCTAssertTrue(app.navigationBars["Downloads"].exists, app.debugDescription)

        selectTab("Settings", in: app)
        let downloadsSettings = app.buttons["settings.downloads"].firstMatch
        for _ in 0..<9 where !downloadsSettings.isHittable { app.swipeUp() }
        tap(downloadsSettings, in: app)
        let automatic = app.switches["settings.downloads.auto.enabled"].firstMatch
        for _ in 0..<6 where !automatic.isHittable { app.swipeUp() }
        func toggleFollowing() {
            let control = automatic.switches.firstMatch
            if control.isHittable {
                control.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            } else {
                automatic.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
            }
        }
        try await sendEvents([userChanged("viewer")])
        toggleFollowing()
        XCTAssertEqual(automatic.value as? String, "0")
        _ = try await waitForEvents(timeout: .seconds(10)) { $0.connected == 0 }
        try await Task.sleep(for: .seconds(31))
        let paused = try await readEvents()
        XCTAssertEqual(paused.checks, added.checks)

        toggleFollowing()
        XCTAssertEqual(automatic.value as? String, "1")
        _ = try await waitForEvents(timeout: .seconds(12)) { $0.connected == 1 }
        try await sendEvents([userChanged("viewer")])
        let watched = try await waitForEvents(timeout: .seconds(37)) { $0.checks > paused.checks }
        XCTAssertEqual(watched.checks, paused.checks + 1)
        XCTAssertEqual(watched.transfers, added.transfers)
        XCTAssertEqual(watched.peakConnections, 1)
        XCTAssertEqual(watched.remoteCapabilities, 0)

        tap(app.navigationBars.buttons["BackButton"].firstMatch, in: app)
        let remove = app.buttons["Remove Account"].firstMatch
        for _ in 0..<9 where !remove.isHittable { app.swipeDown() }
        try await sendEvents([userChanged("viewer")])
        tap(remove, in: app)
        let prompt = app.staticTexts["Remove this account from Moonfin?"].firstMatch
        XCTAssertTrue(prompt.waitForExistence(timeout: 8), app.debugDescription)
        let confirmations = app.buttons.matching(identifier: "Remove Account").allElementsBoundByIndex
        let confirmation = try XCTUnwrap(confirmations.last(where: \.isHittable), app.debugDescription)
        tap(confirmation, in: app)
        XCTAssertTrue(app.navigationBars["Connect to a Server"].waitForExistence(timeout: 12), app.debugDescription)
        _ = try await waitForEvents(timeout: .seconds(10)) { $0.connected == 0 }
        try await Task.sleep(for: .seconds(31))
        let signedOut = try await readEvents()
        XCTAssertEqual(signedOut.checks, watched.checks)
        XCTAssertEqual(signedOut.remoteCapabilities, 0)

        if !previousAuto {
            app.terminate()
            app.launchArguments = ["--demo"]
            app.launch()
            _ = setAutoDownloadEnabled(false, in: app)
        }
    }

    @MainActor
    func testStorageHoldRemainsVisibleWithOptionalSystemNotificationPermission() async throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_FOLLOWED_STORAGE_ALERT_FIXTURE_URL"],
              let url = URL(string: address), url.host() == "127.0.0.1" else {
            throw XCTSkip("Run with the disposable followed-episode storage fixture.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-downloadWiFiOnly", "NO", "-downloadStorageLimitMB", "1"]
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

        let downloadsSettings = app.buttons["settings.downloads"].firstMatch
        for _ in 0..<9 where !downloadsSettings.isHittable { app.swipeUp() }
        tap(downloadsSettings, in: app)
        let permission = app.buttons["settings.downloads.notifications.permission"].firstMatch
        let allowed = app.descendants(matching: .any)["settings.downloads.notifications.allowed"].firstMatch
        for _ in 0..<6 where !permission.exists && !allowed.exists { app.swipeUp() }
        XCTAssertTrue(permission.exists || allowed.exists, app.debugDescription)
        if permission.exists && permission.label == "Enable Download Notifications" {
            tap(permission, in: app)
            let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
            let deny = springboard.alerts.buttons.matching(NSPredicate(format: "label MATCHES[c] %@", "Don.?t Allow")).firstMatch
            if deny.waitForExistence(timeout: 5) { deny.tap() }
            let changed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "Open Notification Settings"),
                                                   object: permission)
            await fulfillment(of: [changed], timeout: 8)
        }
        tap(app.navigationBars.buttons["BackButton"].firstMatch, in: app)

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
        let check = app.buttons["downloads.auto.checkNow"].firstMatch
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: check)
        await fulfillment(of: [ready], timeout: 12)
        try await publish(at: url)
        tap(check, in: app)
        let hold = app.staticTexts.containing(NSPredicate(format: "label CONTAINS[c] %@", "waiting for storage")).firstMatch
        XCTAssertTrue(hold.waitForExistence(timeout: 12), app.debugDescription)
        let blocked = try await state(at: url)
        XCTAssertTrue(blocked.transfers.isEmpty)
        XCTAssertFalse(app.buttons["downloads.series.follow-series"].exists, app.debugDescription)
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
