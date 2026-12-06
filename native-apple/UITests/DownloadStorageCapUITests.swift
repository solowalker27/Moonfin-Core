import XCTest

#if os(iOS)
final class DownloadStorageCapUITests: XCTestCase {
    @MainActor
    func testStorageLimitPersistsAndCappedDemoCanStillPlayASmallSavedFile() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--demo"]
        app.launch()

        let limit = openSettings(in: app)
        let previousChoice = selection(in: limit)
        XCTAssertFalse(previousChoice.isEmpty)
        if previousChoice == "1 GB" { choose("No Limit", in: limit, app: app) }
        choose("1 GB", in: limit, app: app)
        XCTAssertEqual(selection(in: limit), "1 GB", app.debugDescription)
        app.terminate()
        app.launch()
        XCTAssertEqual(selection(in: openSettings(in: app)), "1 GB", app.debugDescription)

        tap(app.navigationBars.buttons["BackButton"].firstMatch, in: app)
        selectTab("Home", in: app)
        tap(app.buttons["catalog.featured"].firstMatch, in: app)
        let download = app.buttons["detail.download"].firstMatch
        for _ in 0..<5 where !download.isHittable { app.swipeUp() }
        tap(download, in: app)
        let closeQuickLook = app.buttons["detail.quickLook.close"].firstMatch
        tap(closeQuickLook.exists ? closeQuickLook : app.navigationBars.buttons["BackButton"].firstMatch, in: app)
        selectTab("Downloads", in: app)
        let saved = app.buttons["downloads.item.silent-coast"].firstMatch
        tap(saved, in: app)
        tap(app.buttons["playback-close"].firstMatch, in: app)

        if previousChoice != "1 GB" {
            let preference = openSettings(in: app)
            choose(previousChoice, in: preference, app: app)
            XCTAssertEqual(selection(in: preference), previousChoice, app.debugDescription)
        }
    }

    @MainActor
    private func openSettings(in app: XCUIApplication) -> XCUIElement {
        selectTab("Settings", in: app)
        let limit = app.buttons["settings.downloads.storageLimit"].firstMatch
        if !limit.exists {
            let link = app.buttons["settings.downloads"].firstMatch
            for _ in 0..<9 where !link.isHittable { app.swipeUp() }
            tap(link, in: app)
        }
        XCTAssertTrue(limit.waitForExistence(timeout: 8), app.debugDescription)
        return limit
    }

    @MainActor
    private func selection(in limit: XCUIElement) -> String {
        if let value = limit.value as? String, !value.isEmpty { return value }
        let prefix = "Storage Limit, "
        return limit.label.hasPrefix(prefix) ? String(limit.label.dropFirst(prefix.count)) : ""
    }

    @MainActor
    private func choose(_ title: String, in limit: XCUIElement, app: XCUIApplication) {
        tap(limit, in: app)
        tap(app.buttons[title].firstMatch, in: app)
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
        XCTAssertTrue(element.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(element.isHittable, app.debugDescription)
        element.tap()
    }
}
#endif
