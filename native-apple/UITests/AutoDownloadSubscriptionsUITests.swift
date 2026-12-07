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
