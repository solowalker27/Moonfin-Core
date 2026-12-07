#if os(iOS)
import Foundation
import XCTest

final class DownloadTerminalNoticeUITests: XCTestCase {
    @MainActor
    func testExplicitConsentAndNativeSaveFailureCancellationProduceSystemNotices() async throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_TERMINAL_NOTICE_FIXTURE_URL"],
              let url = URL(string: address), url.host() == "127.0.0.1" else {
            throw XCTSkip("Run on the task-owned simulator with the disposable terminal notice fixture.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-downloadWiFiOnly", "NO", "-downloadStorageLimitMB", "0"]
        app.launch()
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        for (field, value) in [(app.textFields["login.address"], address), (app.textFields["login.username"], "viewer")] {
            for _ in 0..<8 where !field.isHittable { app.swipeUp(velocity: .fast) }
            tap(field, in: app)
            field.typeText(value)
        }
        tap(app.buttons["login.signIn"], in: app)
        let localNetwork = springboard.alerts.containing(.staticText, identifier: "Moonfin Would Like to Find and Connect to Devices on Your Local Network").firstMatch
        if localNetwork.exists { localNetwork.buttons["Allow"].firstMatch.tap() }
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 15), app.debugDescription)

        tab("Settings", in: app)
        let settings = app.buttons["settings.downloads"].firstMatch
        for _ in 0..<10 where !settings.isHittable { app.swipeUp() }
        tap(settings, in: app)
        let permission = app.buttons["settings.downloads.notifications.permission"].firstMatch
        XCTAssertFalse(springboard.alerts.buttons["Allow"].firstMatch.exists)
        for _ in 0..<8 where !permission.isHittable { app.swipeUp() }
        XCTAssertEqual(permission.label, "Enable Download Notifications")
        tap(permission, in: app)
        let grant = springboard.alerts.buttons["Allow"].firstMatch
        XCTAssertTrue(grant.waitForExistence(timeout: 8))
        grant.tap()
        XCTAssertTrue(app.descendants(matching: .any)["settings.downloads.notifications.allowed"].firstMatch.waitForExistence(timeout: 10))
        tap(app.navigationBars.buttons["BackButton"].firstMatch, in: app)

        download("notice-saved", title: "Notice Saved", in: app)
        tab("Downloads", in: app)
        XCTAssertTrue(app.buttons["downloads.item.notice-saved"].firstMatch.waitForExistence(timeout: 20), app.debugDescription)

        download("notice-failed", title: "Notice Failed", in: app)

        download("notice-canceled", title: "Notice Canceled", in: app)
        tab("Downloads", in: app)
        tap(app.buttons["downloads.active.open"].firstMatch, in: app)
        tap(app.buttons["Cancel Notice Canceled"].firstMatch, in: app)
        XCTAssertTrue(app.descendants(matching: .any)["downloads.active.empty"].firstMatch.waitForExistence(timeout: 10))

        let (payload, _) = try await URLSession.shared.data(from: url.appending(path: "fixture/outcomes"))
        struct State: Decodable { let requests: [String] }
        XCTAssertEqual(Set(try JSONDecoder().decode(State.self, from: payload).requests),
                       ["notice-saved", "notice-failed", "notice-canceled"])
    }

    @MainActor
    private func download(_ id: String, title: String, in app: XCUIApplication) {
        tab("Search", in: app)
        let search = app.searchFields.firstMatch
        tap(search, in: app)
        let clear = search.buttons["Clear text"].firstMatch
        if clear.isHittable { clear.tap() }
        search.coordinate(withNormalizedOffset: CGVector(dx: 0.18, dy: 0.5)).tap()
        search.typeText(title)
        tap(app.buttons["catalog.item.\(id)"].firstMatch, in: app)
        let action = app.buttons["detail.download"].firstMatch
        for _ in 0..<6 where !action.isHittable { app.swipeUp() }
        tap(action, in: app)
        tap(app.buttons["Original"].firstMatch, in: app)
        if id == "notice-failed" {
            tap(app.alerts["Downloads"].buttons["OK"].firstMatch, in: app)
        }
        let quickLook = app.buttons["detail.quickLook.close"].firstMatch
        tap(quickLook.exists ? quickLook : app.navigationBars.buttons["BackButton"].firstMatch, in: app)
        let close = app.navigationBars["Search"].buttons["Close"].firstMatch
        if close.isHittable { close.tap() }
    }

    @MainActor
    private func tab(_ title: String, in app: XCUIApplication) {
        let phone = app.tabBars.buttons[title].firstMatch
        let tab = phone.exists ? phone : app.buttons[title].firstMatch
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
