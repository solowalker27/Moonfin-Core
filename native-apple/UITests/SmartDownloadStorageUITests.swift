#if os(iOS)
import Foundation
import XCTest

final class SmartDownloadStorageUITests: XCTestCase {
    @MainActor
    func testFollowingEpisodeWaitsForTheEarlierEpisodeAndBothRecoverWhenTheLimitChanges() async throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_SMART_BUDGET_FIXTURE_URL"],
              let url = URL(string: address), url.host() == "127.0.0.1" else {
            throw XCTSkip("Run with the disposable Smart Downloads storage fixture.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-downloadWiFiOnly", "NO", "-defaultDownloadQuality", "original",
                               "-downloadConcurrentCount", "1"]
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

        let previousLimit = setLimit("1 GB", in: app)
        selectTab("Search", in: app)
        let search = app.searchFields.firstMatch
        tap(search, in: app)
        search.typeText("Smart Budget Fixture")
        tap(app.buttons["catalog.item.budget-series"].firstMatch, in: app)
        let smart = app.buttons["detail.smartDownloads"].firstMatch
        for _ in 0..<5 where !smart.isHittable { app.swipeUp() }
        tap(smart, in: app)
        tap(app.buttons["smartDownloads.save"].firstMatch, in: app)
        let close = app.buttons["detail.quickLook.close"].firstMatch
        tap(close.exists ? close : app.navigationBars.buttons["BackButton"].firstMatch, in: app)
        closeSearch(in: app)
        selectTab("Downloads", in: app)

        let setting = app.buttons["downloads.smart.budget-series"].firstMatch
        XCTAssertTrue(setting.waitForExistence(timeout: 10), app.debugDescription)
        assertHold(in: setting, app: app)
        let before = try await requestState(at: url)
        XCTAssertTrue(before.transfers.isEmpty)

        tap(setting, in: app)
        tap(app.buttons["smartDownloads.save"].firstMatch, in: app)
        var repeated = try await requestState(at: url)
        for _ in 0..<12 where repeated.checks <= before.checks {
            try await Task.sleep(for: .milliseconds(300))
            repeated = try await requestState(at: url)
        }
        XCTAssertGreaterThan(repeated.checks, before.checks)
        XCTAssertTrue(repeated.transfers.isEmpty)
        assertHold(in: setting, app: app)
        XCTAssertFalse(app.alerts.firstMatch.exists)

        _ = setLimit("5 GB", in: app)
        selectTab("Downloads", in: app)
        tap(setting, in: app)
        tap(app.buttons["smartDownloads.save"].firstMatch, in: app)

        let saved = app.buttons["downloads.series.budget-series"].firstMatch
        XCTAssertTrue(saved.waitForExistence(timeout: 20), app.debugDescription)
        XCTAssertFalse(rowText(setting).contains("waiting for storage"))
        tap(saved, in: app)
        XCTAssertTrue(app.buttons["downloads.item.budget-heavy"].waitForExistence(timeout: 12), app.debugDescription)
        let last = app.buttons["downloads.item.budget-small"].firstMatch
        tap(last, in: app)
        tap(app.buttons["playback-close"].firstMatch, in: app)
        let state = try await requestState(at: url)
        XCTAssertEqual(state.transfers, ["budget-heavy", "budget-small"])
        if previousLimit != "5 GB" {
            _ = setLimit(previousLimit, in: app)
        }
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

    private struct RequestState: Decodable {
        let transfers: [String]
        let checks: Int
    }

    private func requestState(at url: URL) async throws -> RequestState {
        let (payload, _) = try await URLSession.shared.data(from: url.appending(path: "fixture/state"))
        return try JSONDecoder().decode(RequestState.self, from: payload)
    }

    @MainActor
    private func assertHold(in row: XCUIElement, app: XCUIApplication) {
        let text = rowText(row)
        XCTAssertTrue(text.contains("2 episodes are waiting for storage"), app.debugDescription)
        XCTAssertTrue(text.contains("Heavy Budget Episode"), app.debugDescription)
    }

    @MainActor
    private func rowText(_ row: XCUIElement) -> String {
        ([row.label] + row.staticTexts.allElementsBoundByIndex.map(\.label)).joined(separator: " ")
    }

    @MainActor
    private func setLimit(_ value: String, in app: XCUIApplication) -> String {
        selectTab("Settings", in: app)
        let limit = app.buttons["settings.downloads.storageLimit"].firstMatch
        if !limit.exists {
            let link = app.buttons["settings.downloads"].firstMatch
            for _ in 0..<9 where !link.isHittable { app.swipeUp() }
            tap(link, in: app)
        }
        XCTAssertTrue(limit.waitForExistence(timeout: 8), app.debugDescription)
        let previous = selection(in: limit)
        XCTAssertFalse(previous.isEmpty, app.debugDescription)
        if previous != value {
            tap(limit, in: app)
            tap(app.buttons[value].firstMatch, in: app)
        }
        XCTAssertEqual(selection(in: limit), value, app.debugDescription)
        tap(app.navigationBars.buttons["BackButton"].firstMatch, in: app)
        return previous
    }

    @MainActor
    private func selection(in control: XCUIElement) -> String {
        if let value = control.value as? String, !value.isEmpty { return value }
        let prefix = "Storage Limit, "
        return control.label.hasPrefix(prefix) ? String(control.label.dropFirst(prefix.count)) : ""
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
