import XCTest

#if os(iOS)
final class DownloadWiFiPolicyUITests: XCTestCase {
    // The signed simulator walkthrough covers persistence and local-media exemption.
    // Cellular and Wi-Fi states are exercised using injected path events in the unit tests.
    @MainActor
    func testWiFiOnlyDownloadPreferencePersistsAndDoesNotBlockLocalFiles() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--demo"]
        app.launch()

        let toggle = openSettings(in: app)
        let wasEnabled = toggle.value as? String == "1"
        if !wasEnabled { togglePreference(toggle, in: app) }
        XCTAssertEqual(toggle.value as? String, "1", app.debugDescription)
        app.terminate()
        app.launch()
        XCTAssertEqual(openSettings(in: app).value as? String, "1", app.debugDescription)

        tap(app.navigationBars.buttons["BackButton"].firstMatch, in: app)
        selectTab("Home", in: app)
        tap(app.buttons["catalog.featured"].firstMatch, in: app)
        let download = app.buttons["detail.download"].firstMatch
        for _ in 0..<5 where !download.isHittable { app.swipeUp() }
        tap(download, in: app)
        let closeQuickLook = app.buttons["detail.quickLook.close"].firstMatch
        tap(closeQuickLook.exists ? closeQuickLook : app.navigationBars.buttons["BackButton"].firstMatch, in: app)
        selectTab("Downloads", in: app)
        XCTAssertTrue(app.navigationBars["Downloads"].waitForExistence(timeout: 8), app.debugDescription)
        let saved = app.buttons["downloads.item.silent-coast"].firstMatch
        tap(saved, in: app)
        let close = app.buttons["playback-close"].firstMatch
        tap(close, in: app)

        if !wasEnabled {
            let preference = openSettings(in: app)
            togglePreference(preference, in: app)
            XCTAssertEqual(preference.value as? String, "0", app.debugDescription)
        }
    }

    @MainActor
    private func openSettings(in app: XCUIApplication) -> XCUIElement {
        selectTab("Settings", in: app)
        let toggle = app.switches["settings.downloads.wifiOnly"].firstMatch
        if !toggle.exists {
            let link = app.buttons["settings.downloads"].firstMatch
            for _ in 0..<9 where !link.isHittable { app.swipeUp() }
            tap(link, in: app)
        }
        XCTAssertTrue(toggle.waitForExistence(timeout: 8), app.debugDescription)
        return toggle
    }

    @MainActor
    private func togglePreference(_ row: XCUIElement, in app: XCUIApplication) {
        let control = row.switches.firstMatch
        if control.exists {
            tap(control, in: app)
        } else {
            XCTAssertTrue(row.isHittable, app.debugDescription)
            row.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        }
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
