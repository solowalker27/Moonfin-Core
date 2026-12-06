import XCTest

#if os(iOS)
final class DownloadsSearchUITests: XCTestCase {
    @MainActor
    func testSavedDownloadsChangeSortAndSearchWithoutChangingTheirMediaFilter() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--demo"]
        app.launch()
        selectTab("Libraries", in: app)
        tap(app.buttons["catalog.library.movies"], in: app)
        saveTitle("last-observatory", in: app)
        saveTitle("silent-coast", in: app)

        selectTab("Downloads", in: app)
        XCTAssertTrue(app.navigationBars["Downloads"].waitForExistence(timeout: 8), app.debugDescription)
        let observatory = app.buttons["downloads.item.last-observatory"].firstMatch
        let coast = app.buttons["downloads.item.silent-coast"].firstMatch
        XCTAssertTrue(observatory.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(coast.waitForExistence(timeout: 8), app.debugDescription)

        choose("Movies", from: "downloads.filter", in: app)
        choose("Date Added", from: "downloads.sort", in: app)
        XCTAssertLessThan(coast.frame.midY, observatory.frame.midY)
        choose("Name", from: "downloads.sort", in: app)
        XCTAssertLessThan(observatory.frame.midY, coast.frame.midY)

        let search = app.searchFields.firstMatch
        tap(search, in: app)
        search.typeText("sílent")
        XCTAssertTrue(coast.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(observatory.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.descendants(matching: .any)["downloads.storage.summary"].firstMatch.exists)

        tap(search.buttons["Clear text"].firstMatch, in: app)
        XCTAssertTrue(observatory.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertLessThan(observatory.frame.midY, coast.frame.midY)
    }

    @MainActor
    private func saveTitle(_ id: String, in app: XCUIApplication) {
        tap(app.buttons["catalog.item.\(id)"].firstMatch, in: app)
        tap(app.buttons["detail.download"].firstMatch, in: app)
        let closeQuickLook = app.buttons["detail.quickLook.close"].firstMatch
        let leaveTitle = closeQuickLook.exists ? closeQuickLook : app.navigationBars.buttons["BackButton"].firstMatch
        tap(leaveTitle, in: app)
    }

    @MainActor
    private func selectTab(_ name: String, in app: XCUIApplication) {
        let phoneTab = app.tabBars.buttons[name].firstMatch
        let tab = phoneTab.exists ? phoneTab : app.buttons[name].firstMatch
        for _ in 0..<4 where !tab.isHittable { app.swipeDown() }
        tap(tab, in: app)
    }

    @MainActor
    private func choose(_ title: String, from menu: String, in app: XCUIApplication) {
        tap(app.buttons[menu].firstMatch, in: app)
        let option = app.buttons[title].firstMatch
        if !option.exists, menu == "downloads.filter" { tap(app.buttons["Media Type"].firstMatch, in: app) }
        tap(option, in: app)
    }

    @MainActor
    private func tap(_ element: XCUIElement, in app: XCUIApplication) {
        XCTAssertTrue(element.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(element.isHittable, app.debugDescription)
        element.tap()
    }
}
#endif
