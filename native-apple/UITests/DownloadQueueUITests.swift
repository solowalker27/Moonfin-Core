#if os(iOS)
import Foundation
import XCTest

final class DownloadQueueUITests: XCTestCase {
    @MainActor
    func testSavedLimitShowsAnOwnedCancelableQueuedDownload() async throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_DOWNLOAD_QUEUE_FIXTURE_URL"],
              let url = URL(string: address), url.host() == "127.0.0.1" else {
            throw XCTSkip("Run with the disposable download queue fixture.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        let defaults = ["-finishedWelcome", "YES", "-downloadWiFiOnly", "NO", "-downloadStorageLimitMB", "0"]
        app.launchArguments = defaults + ["-startupAccountBehavior", "chooseEveryTime"]
        app.launch()
        for (field, value) in [(app.textFields["login.address"], address), (app.textFields["login.username"], "viewer")] {
            for _ in 0..<30 where !field.isHittable { app.swipeUp(velocity: .fast) }
            tap(field, in: app)
            field.typeText(value)
        }
        tap(app.buttons["login.signIn"], in: app)
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 15), app.debugDescription)
        clearPreviousFixtureTransfers(in: app)

        let limit = openSettings(in: app)
        let previous = selection(in: limit)
        XCTAssertFalse(previous.isEmpty)
        if previous == "1" { choose("2", in: limit, app: app) }
        choose("1", in: limit, app: app)
        XCTAssertEqual(selection(in: limit), "1")
        app.terminate()
        app.launchArguments = defaults + ["-startupAccountBehavior", "lastUsed"]
        app.launch()
        XCTAssertEqual(selection(in: openSettings(in: app)), "1")
        tap(app.navigationBars.buttons["BackButton"].firstMatch, in: app)
        let previousRequests = try await requestStarts(at: url).count

        selectTab("Search", in: app)
        let search = app.searchFields.firstMatch
        tap(search, in: app)
        search.typeText("Queue Fixture")
        download("queue-first", in: app)
        download("queue-second", in: app)
        let closeSearch = app.navigationBars["Search"].buttons["Close"].firstMatch
        if closeSearch.isHittable {
            tap(closeSearch, in: app)
        } else {
            let clear = app.searchFields.firstMatch.buttons["Clear text"].firstMatch
            if clear.isHittable { tap(clear, in: app) }
            let hideKeyboard = app.keyboards.buttons["Hide keyboard"].firstMatch
            if hideKeyboard.isHittable { tap(hideKeyboard, in: app) }
        }

        selectTab("Downloads", in: app)
        tap(app.buttons["downloads.active.open"].firstMatch, in: app)
        XCTAssertTrue(app.navigationBars["Active Downloads"].waitForExistence(timeout: 8), app.debugDescription)
        let queued = app.staticTexts["Queued"].firstMatch
        XCTAssertTrue(queued.waitForExistence(timeout: 8), app.debugDescription)
        let first = app.buttons["Cancel First Queue Fixture"].firstMatch
        XCTAssertTrue(first.exists)
        let second = app.buttons["Cancel Second Queue Fixture"].firstMatch
        tap(second, in: app)
        XCTAssertFalse(second.exists, app.debugDescription)
        XCTAssertFalse(queued.exists, app.debugDescription)
        XCTAssertTrue(first.exists, app.debugDescription)

        let newRequests = try await requestStarts(at: url).dropFirst(previousRequests)
        XCTAssertEqual(Array(newRequests), ["queue-first"])
        tap(first, in: app)
        XCTAssertTrue(app.descendants(matching: .any)["downloads.active.empty"].firstMatch.waitForExistence(timeout: 8))
        if previous != "1" {
            tap(app.navigationBars.buttons["BackButton"].firstMatch, in: app)
            let preference = openSettings(in: app)
            choose(previous, in: preference, app: app)
            XCTAssertEqual(selection(in: preference), previous)
        }
    }

    @MainActor
    private func clearPreviousFixtureTransfers(in app: XCUIApplication) {
        selectTab("Downloads", in: app)
        tap(app.buttons["downloads.active.open"].firstMatch, in: app)
        for title in ["Second Queue Fixture", "First Queue Fixture"] {
            let previous = app.buttons["Cancel \(title)"].firstMatch
            if previous.isHittable { tap(previous, in: app) }
        }
        XCTAssertTrue(app.descendants(matching: .any)["downloads.active.empty"].firstMatch.waitForExistence(timeout: 8))
        tap(app.navigationBars.buttons["BackButton"].firstMatch, in: app)
    }

    private func requestStarts(at url: URL) async throws -> [String] {
        struct RequestState: Decodable { let starts: [String] }
        let (payload, _) = try await URLSession.shared.data(from: url.appending(path: "fixture/requests"))
        return try JSONDecoder().decode(RequestState.self, from: payload).starts
    }

    @MainActor
    private func openSettings(in app: XCUIApplication) -> XCUIElement {
        selectTab("Settings", in: app)
        let limit = app.buttons["settings.downloads.maximumConcurrent"].firstMatch
        if !limit.exists {
            let link = app.buttons["settings.downloads"].firstMatch
            for _ in 0..<9 where !link.isHittable { app.swipeUp() }
            tap(link, in: app)
        }
        XCTAssertTrue(limit.waitForExistence(timeout: 8), app.debugDescription)
        return limit
    }

    @MainActor
    private func selection(in control: XCUIElement) -> String {
        if let value = control.value as? String, !value.isEmpty { return value }
        let prefix = "Concurrent Downloads, "
        return control.label.hasPrefix(prefix) ? String(control.label.dropFirst(prefix.count)) : ""
    }

    @MainActor
    private func choose(_ selection: String, in control: XCUIElement, app: XCUIApplication) {
        tap(control, in: app)
        tap(app.buttons[selection].firstMatch, in: app)
    }

    @MainActor
    private func download(_ item: String, in app: XCUIApplication) {
        tap(app.buttons["catalog.item.\(item)"].firstMatch, in: app)
        let action = app.buttons["detail.download"].firstMatch
        for _ in 0..<5 where !action.isHittable { app.swipeUp() }
        tap(action, in: app)
        tap(app.buttons["Original"].firstMatch, in: app)
        let close = app.buttons["detail.quickLook.close"].firstMatch
        tap(close.exists ? close : app.navigationBars.buttons["BackButton"].firstMatch, in: app)
    }

    @MainActor
    private func selectTab(_ name: String, in app: XCUIApplication) {
        let phoneTab = app.tabBars.buttons[name].firstMatch
        let tab = phoneTab.exists ? phoneTab : app.buttons[name].firstMatch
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
