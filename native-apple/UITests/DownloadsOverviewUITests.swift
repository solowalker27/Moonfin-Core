import XCTest

#if os(iOS)
final class DownloadsOverviewUITests: XCTestCase {
    // test/ui/screens/downloads/downloads_home_test.dart
    @MainActor
    func testCompletedStorageSummaryAndIdleActiveDownloadsUseTheNativeDownloadsScreen() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--demo"]
        app.launch()

        selectTab("Downloads", in: app)
        let summary = app.descendants(matching: .any)["downloads.storage.summary"].firstMatch
        XCTAssertTrue(summary.waitForExistence(timeout: 8), app.debugDescription)
        let emptyStorage = summary.value as? String
        XCTAssertNotNil(emptyStorage)
        XCTAssertTrue(app.descendants(matching: .any)["downloads.empty"].firstMatch.exists)

        let active = app.buttons["downloads.active.open"].firstMatch
        tap(active, in: app)
        XCTAssertTrue(app.navigationBars["Active Downloads"].waitForExistence(timeout: 8), app.debugDescription)
        let idle = app.descendants(matching: .any)["downloads.active.empty"].firstMatch
        XCTAssertTrue(idle.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(app.buttons["downloads.active.cancel-all"].exists)

        tap(app.navigationBars.buttons["BackButton"].firstMatch, in: app)
        selectTab("Home", in: app)
        tap(app.buttons["catalog.featured"].firstMatch, in: app)
        tap(app.buttons["detail.download"].firstMatch, in: app)
        let closeQuickLook = app.buttons["detail.quickLook.close"].firstMatch
        let leaveTitle = closeQuickLook.exists ? closeQuickLook : app.navigationBars.buttons["BackButton"].firstMatch
        tap(leaveTitle, in: app)

        selectTab("Downloads", in: app)
        XCTAssertTrue(app.navigationBars["Downloads"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.buttons["downloads.item.silent-coast"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(summary.label.contains("1 item"), app.debugDescription)
        XCTAssertNotNil(summary.value as? String)
        XCTAssertNotEqual(summary.value as? String, emptyStorage)

        tap(active, in: app)
        XCTAssertTrue(idle.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(app.buttons["downloads.item.silent-coast"].exists)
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
