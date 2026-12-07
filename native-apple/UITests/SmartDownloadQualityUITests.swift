#if os(iOS)
import Foundation
import XCTest

final class SmartDownloadQualityUITests: XCTestCase {
    @MainActor
    func testPersistedDefaultQualityAppliesWhenEnablingSmartDownloads() async throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_SMART_QUALITY_FIXTURE_URL"],
              let url = URL(string: address), url.host() == "127.0.0.1" else {
            throw XCTSkip("Run with the disposable Smart Download quality fixture.")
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
        let quality = openQualitySettings(in: app)
        let previous = selection(in: quality)
        XCTAssertFalse(previous.isEmpty)
        if previous == "Mobile (360p)" { choose("Original", in: quality, app: app) }
        choose("Mobile (360p)", in: quality, app: app)
        XCTAssertEqual(selection(in: quality), "Mobile (360p)")
        app.terminate()
        app.launchArguments = defaults + ["-startupAccountBehavior", "lastUsed"]
        app.launch()
        XCTAssertEqual(selection(in: openQualitySettings(in: app)), "Mobile (360p)")
        tap(app.navigationBars.buttons["BackButton"].firstMatch, in: app)
        switchTab("Search", in: app)
        let search = app.searchFields.firstMatch
        tap(search, in: app)
        search.typeText("Smart Quality Fixture")
        tap(app.buttons["catalog.item.smart-quality-series"].firstMatch, in: app)
        let smart = app.buttons["detail.smartDownloads"].firstMatch
        for _ in 0..<7 where !smart.isHittable { app.swipeUp() }
        tap(smart, in: app)
        tap(app.buttons["smartDownloads.save"].firstMatch, in: app)
        let detailClose = app.buttons["detail.quickLook.close"].firstMatch
        tap(detailClose.exists ? detailClose : app.navigationBars.buttons["BackButton"].firstMatch, in: app)
        closeSearch(in: app)
        switchTab("Downloads", in: app)
        let series = app.buttons["downloads.series.smart-quality-series"].firstMatch
        XCTAssertTrue(series.waitForExistence(timeout: 25), app.debugDescription)
        tap(series, in: app)
        let episode = app.buttons["downloads.item.smart-quality-episode"].firstMatch
        XCTAssertTrue(episode.waitForExistence(timeout: 10), app.debugDescription)
        let visibleText = ([episode.label] + episode.staticTexts.allElementsBoundByIndex.map(\.label)).joined(separator: " ")
        XCTAssertTrue(visibleText.contains("Mobile (360p)"), app.debugDescription)
        tap(episode, in: app)
        tap(app.buttons["playback-close"].firstMatch, in: app)
        struct State: Decodable { let transfers: [String] }
        let (payload, _) = try await URLSession.shared.data(from: url.appending(path: "fixture/transfers"))
        XCTAssertEqual(try JSONDecoder().decode(State.self, from: payload).transfers, ["mobile360p"])
        if previous != "Mobile (360p)" {
            let preference = openQualitySettings(in: app)
            choose(previous, in: preference, app: app)
        }
    }

    @MainActor
    private func openQualitySettings(in app: XCUIApplication) -> XCUIElement {
        switchTab("Settings", in: app)
        let quality = app.buttons["settings.downloads.defaultQuality"].firstMatch
        if !quality.exists {
            let downloads = app.buttons["settings.downloads"].firstMatch
            for _ in 0..<9 where !downloads.isHittable { app.swipeUp() }
            tap(downloads, in: app)
        }
        XCTAssertTrue(quality.waitForExistence(timeout: 8), app.debugDescription)
        return quality
    }

    @MainActor
    private func selection(in control: XCUIElement) -> String {
        if let value = control.value as? String, !value.isEmpty { return value }
        let prefix = "Default Download Quality, "
        return control.label.hasPrefix(prefix) ? String(control.label.dropFirst(prefix.count)) : ""
    }

    @MainActor
    private func choose(_ name: String, in control: XCUIElement, app: XCUIApplication) {
        tap(control, in: app)
        tap(app.buttons[name].firstMatch, in: app)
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
    private func switchTab(_ name: String, in app: XCUIApplication) {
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
