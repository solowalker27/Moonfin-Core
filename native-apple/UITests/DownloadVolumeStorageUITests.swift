#if os(iOS)
import Foundation
import XCTest

final class DownloadVolumeStorageUITests: XCTestCase {
    @MainActor
    func testNoLimitProfileShowsDeviceSpaceFailureAndStillOpensSmallOfflineFile() async throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_DOWNLOAD_VOLUME_FIXTURE_URL"],
              let url = URL(string: address), url.host() == "127.0.0.1" else {
            throw XCTSkip("Run with the disposable volume-capacity fixture.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-downloadWiFiOnly", "NO", "-downloadStorageLimitMB", "0"]
        app.launch()
        for (field, value) in [(app.textFields["login.address"], address), (app.textFields["login.username"], "viewer")] {
            for _ in 0..<30 where !field.isHittable { app.swipeUp(velocity: .fast) }
            tap(field, in: app)
            field.typeText(value)
        }
        tap(app.buttons["login.signIn"], in: app)
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 15), app.debugDescription)

        selectTab("Search", in: app)
        let search = app.searchFields.firstMatch
        tap(search, in: app)
        search.typeText("Volume Fixture")
        download("volume-oversized", in: app)
        // The catalog can be in a sheet or in the navigation stack.
        dismissFailureAlert(in: app)
        closeDetails(in: app)
        dismissFailureAlert(in: app)
        download("volume-small", in: app)
        closeDetails(in: app)
        closeSearch(in: app)
        selectTab("Downloads", in: app)

        let failure = app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "Not enough storage")).firstMatch
        XCTAssertTrue(failure.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.buttons["downloads.retry.volume-oversized"].exists, app.debugDescription)
        XCTAssertFalse(app.buttons["downloads.item.volume-oversized"].exists)
        let limited = app.buttons["downloads.item.volume-small"].firstMatch
        XCTAssertTrue(limited.waitForExistence(timeout: 20), app.debugDescription)
        tap(limited, in: app)
        tap(app.buttons["playback-close"].firstMatch, in: app)

        struct RequestState: Decodable { let downloads: [String] }
        let (payload, _) = try await URLSession.shared.data(from: url.appending(path: "fixture/requests"))
        XCTAssertEqual(try JSONDecoder().decode(RequestState.self, from: payload).downloads, ["volume-small"])
    }

    @MainActor
    private func download(_ id: String, in app: XCUIApplication) {
        tap(app.buttons["catalog.item.\(id)"].firstMatch, in: app)
        let action = app.buttons["detail.download"].firstMatch
        for _ in 0..<5 where !action.isHittable { app.swipeUp() }
        tap(action, in: app)
        tap(app.buttons["Original"].firstMatch, in: app)
    }

    @MainActor
    private func closeDetails(in app: XCUIApplication) {
        let close = app.buttons["detail.quickLook.close"].firstMatch
        tap(close.exists ? close : app.navigationBars.buttons["BackButton"].firstMatch, in: app)
    }

    @MainActor
    private func dismissFailureAlert(in app: XCUIApplication) {
        let alert = app.alerts["Downloads"].firstMatch
        if alert.waitForExistence(timeout: 2) {
            XCTAssertTrue(alert.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "Not enough storage")).firstMatch.exists)
            tap(alert.buttons["OK"], in: app)
        }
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
