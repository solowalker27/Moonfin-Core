import XCTest

#if os(iOS)
final class NativeMediaBarUITests: XCTestCase {
    // Flutter setup_wizard_screen_test.dart previews the chosen mode and holds the draft until setup completes.
    @MainActor
    func testSetupPreviewChangesFeaturedHeightAndOffKeepsHomeRows() {
        continueAfterFailure = false
        let app = launch(arguments: ["--demo", "--fresh"])
        let testsTabletLayout = app.frame.width >= 700
        if testsTabletLayout { XCUIDevice.shared.orientation = .landscapeLeft }
        defer { if testsTabletLayout { XCUIDevice.shared.orientation = .portrait } }
        openMediaBarSetup(in: app)
        let preview = element("setup.mediaBar.preview", in: app)
        XCTAssertTrue(preview.waitForExistence(timeout: 8))
        tap(app.buttons["setup.mediaBar.mode.moonfin"], in: app)
        XCTAssertEqual(preview.value as? String, "Moonfin")
        tap(app.buttons["setup.mediaBar.mode.banner"], in: app)
        XCTAssertEqual(preview.value as? String, "Banner")
        tap(app.buttons["setup.mediaBar.continue"], in: app)
        tap(app.buttons["setup.homeRows.back"], in: app)
        XCTAssertEqual(preview.value as? String, "Banner")
        for id in ["setup.mediaBar.continue", "setup.homeRows.continue", "setup.detailStyle.continue"] {
            tap(app.buttons[id], in: app)
        }

        let featured = app.buttons["catalog.featured"]
        XCTAssertTrue(featured.waitForExistence(timeout: 8))
        let bannerHeight = featured.frame.height
        XCTAssertGreaterThan(bannerHeight, 44)
        tap(featured, in: app)
        XCTAssertTrue(app.buttons["detail.play"].waitForExistence(timeout: 8))
        let previewClose = app.buttons["detail.quickLook.close"]
        let back = app.navigationBars["Details"].buttons["BackButton"]
        tap(previewClose.exists ? previewClose : back, in: app)
        XCTAssertTrue(featured.waitForExistence(timeout: 8))

        setHomeMode("moonfin", from: "Banner", in: app)
        XCTAssertTrue(featured.waitForExistence(timeout: 8))
        XCTAssertGreaterThan(featured.frame.height, bannerHeight * 1.2)
        setHomeMode("off", from: "Moonfin", in: app)
        XCTAssertTrue(app.staticTexts["Continue Watching"].waitForExistence(timeout: 8))
        XCTAssertFalse(featured.exists)
        setHomeMode("moonfin", from: "Off", in: app)
        XCTAssertTrue(featured.waitForExistence(timeout: 8))
    }

    @MainActor
    func testMediaBarSkipDiscardsTheDraftAtLargestTextSize() {
        continueAfterFailure = false
        let app = launch(arguments: ["--demo", "--fresh", "-UIPreferredContentSizeCategoryName",
                                     "UICTContentSizeCategoryAccessibilityXXXL"])
        openMediaBarSetup(in: app)
        let preview = element("setup.mediaBar.preview", in: app)
        XCTAssertTrue(preview.waitForExistence(timeout: 8))
        let initial = preview.value as? String
        let replacement = initial == "Off" ? "Banner" : "Off"
        let menu = app.buttons["setup.mediaBar.mode.menu"]
        tap(menu, in: app)
        let option = app.buttons["setup.mediaBar.mode.\(replacement.lowercased())"]
        tap(option.exists ? option : app.buttons[replacement], in: app)
        XCTAssertEqual(preview.value as? String, replacement)
        tap(app.buttons["setup.mediaBar.skip"], in: app)
        let saved = openMediaBarSetting(in: app)
        XCTAssertEqual(saved.value as? String, initial)
    }

    @MainActor
    func testAuthenticatedHomeKeepsServerShelvesWhenMediaBarIsOff() throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_MEDIA_BAR_FIXTURE_URL"],
              let url = URL(string: address), url.host == "127.0.0.1" else {
            throw XCTSkip("Run with the local authenticated Home fixture.")
        }
        continueAfterFailure = false
        let app = launch(arguments: ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime"])
        let server = app.textFields["login.address"]
        let username = app.textFields["login.username"]
        tap(server, in: app)
        server.typeText(url.appendingPathComponent("scope").absoluteString)
        tap(username, in: app)
        username.typeText("fixture-viewer")
        tap(app.buttons["login.signIn"], in: app)
        let featured = app.buttons["catalog.featured"]
        XCTAssertTrue(featured.waitForExistence(timeout: 12))
        XCTAssertEqual(featured.label, "Regular Home Film")
        let setting = openMediaBarSetting(in: app)
        XCTAssertEqual(setting.value as? String, "Moonfin")
        tap(setting, in: app)
        tap(app.buttons["settings.mediaBar.mode.off"], in: app)

        app.terminate()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "lastUsed"]
        app.launch()
        XCTAssertTrue(app.buttons["catalog.item.regular-home"].waitForExistence(timeout: 12))
        XCTAssertFalse(featured.exists)
    }

    @MainActor
    private func openMediaBarSetup(in app: XCUIApplication) {
        tap(app.buttons["setup.continue"], in: app)
        tap(app.buttons["setup.appearance.continue"], in: app)
    }

    @MainActor
    private func openMediaBarSetting(in app: XCUIApplication) -> XCUIElement {
        openTab("Settings", in: app)
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 8))
        let setting = element("settings.mediaBar", in: app)
        for _ in 0..<4 where !setting.isHittable { app.swipeDown() }
        for _ in 0..<8 where !setting.isHittable { app.swipeUp() }
        XCTAssertTrue(setting.isHittable, setting.debugDescription)
        return setting
    }

    @MainActor
    private func setHomeMode(_ mode: String, from previous: String, in app: XCUIApplication) {
        let setting = openMediaBarSetting(in: app)
        XCTAssertEqual(setting.value as? String, previous)
        tap(setting, in: app)
        tap(app.buttons["settings.mediaBar.mode.\(mode)"], in: app)
        let settingsBack = app.navigationBars["Media Bar"].buttons.firstMatch
        if settingsBack.isHittable { settingsBack.tap() }
        openTab("Home", in: app)
    }

    @MainActor
    private func launch(arguments: [String]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = arguments
        app.launch()
        return app
    }

    @MainActor
    private func openTab(_ title: String, in app: XCUIApplication) {
        let symbol = title == "Home" ? "house" : "gearshape"
        let destinations = [app.buttons[symbol].firstMatch, app.cells[symbol].firstMatch,
                            app.tabBars.buttons[title].firstMatch, app.staticTexts[title].firstMatch]
        for _ in 0..<5 {
            if let destination = destinations.first(where: { $0.exists && $0.isHittable }) {
                destination.tap()
                return
            }
            let sidebar = app.buttons["Show Sidebar"].firstMatch
            if sidebar.exists && sidebar.isHittable { sidebar.tap() }
            else { app.swipeDown() }
        }
        XCTFail("Could not open the \(title) destination.")
    }

    @MainActor
    private func element(_ id: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    @MainActor
    private func tap(_ element: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<8 where !element.isHittable { app.swipeUp() }
        XCTAssertTrue(element.waitForExistence(timeout: 8), element.debugDescription)
        element.tap()
    }
}
#endif
