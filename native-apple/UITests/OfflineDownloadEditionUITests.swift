#if os(iOS)
import Foundation
import XCTest

final class OfflineDownloadEditionUITests: XCTestCase {
    @MainActor
    func testSelectingAlternateOriginalDownloadsAndOpensItOffline() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_EDITION_URL"],
              let url = URL(string: address), url.host() == "127.0.0.1" else {
            throw XCTSkip("Run with the disposable alternate-edition fixture.")
        }
        let title = try XCTUnwrap(environment["MOONFIN_EDITION_TITLE"])
        let item = try XCTUnwrap(environment["MOONFIN_EDITION_ITEM"])
        let version = try XCTUnwrap(environment["MOONFIN_EDITION_SELECTION"])
        let app = XCUIApplication()
        continueAfterFailure = false
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-downloadWiFiOnly", "NO", "-downloadStorageLimitMB", "0"]
        app.launch()
        let user = try XCTUnwrap(environment["MOONFIN_EDITION_USER"])
        let password = environment["MOONFIN_EDITION_PASSWORD"] ?? ""
        for (field, value) in [(app.textFields["login.address"], address), (app.textFields["login.username"], user),
                               (app.secureTextFields["login.password"], password)] where !value.isEmpty {
            for _ in 0..<28 where !field.isHittable { app.swipeUp(velocity: .fast) }
            tap(field, in: app)
            field.typeText(value)
        }
        tap(app.buttons["login.signIn"], in: app)
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 15), app.debugDescription)
        let passwordSave = app.sheets["Save Password?"]
        let postponePasswordSave = passwordSave.buttons["Not Now"]
        if postponePasswordSave.waitForExistence(timeout: 3) {
            postponePasswordSave.tap()
            if !passwordSave.waitForNonExistence(timeout: 2), postponePasswordSave.isHittable {
                postponePasswordSave.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            }
            XCTAssertTrue(passwordSave.waitForNonExistence(timeout: 5), app.debugDescription)
        }
        selectTab("Search", in: app)
        let search = app.searchFields.firstMatch
        tap(search, in: app)
        search.typeText(title)
        tap(app.buttons["catalog.item.\(item)"].firstMatch, in: app)

        let versions = app.buttons["detail.version"].firstMatch
        for _ in 0..<5 where !versions.isHittable { app.swipeUp() }
        tap(versions, in: app)
        tap(app.buttons[version].firstMatch, in: app)
        XCTAssertTrue(versions.label.contains(version) || (versions.value as? String)?.contains(version) == true)

        let download = app.buttons["detail.download"].firstMatch
        for _ in 0..<6 where !download.isHittable { app.swipeDown() }
        tap(download, in: app)
        tap(app.buttons["Original"].firstMatch, in: app)
        let closeQuickLook = app.buttons["detail.quickLook.close"].firstMatch
        tap(closeQuickLook.exists ? closeQuickLook : app.navigationBars.buttons["BackButton"].firstMatch, in: app)
        let closeSearch = app.navigationBars.buttons["Close"].firstMatch
        if closeSearch.isHittable { closeSearch.tap() }
        selectTab("Downloads", in: app)
        let saved = app.buttons["downloads.item.\(item)"].firstMatch
        XCTAssertTrue(saved.waitForExistence(timeout: 30), app.debugDescription)
        tap(saved, in: app)
        XCTAssertTrue(app.buttons["playback.information.open"].waitForExistence(timeout: 10), app.debugDescription)
        let close = app.revealPlayerCloseControl()
        if !close.waitForExistence(timeout: 2) { _ = app.revealPlayerCloseControl() }
        tap(close, in: app)
    }

    @MainActor
    private func selectTab(_ name: String, in app: XCUIApplication) {
        let nativeTab = app.tabBars.buttons[name].firstMatch
        let tab = nativeTab.exists ? nativeTab : app.buttons[name].firstMatch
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
