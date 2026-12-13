#if os(iOS)
import XCTest

final class SettingsSearchUITests: XCTestCase {
    @MainActor
    func testSearchNavigatesToExistingPreferencesAndHidesServerOnlyResultsInDemo() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--demo"]
        app.launch()
        let settings = app.tabBars.buttons["Settings"].firstMatch
        XCTAssertTrue(settings.waitForExistence(timeout: 10))
        settings.tap()
        XCTAssertFalse(app.keyboards.firstMatch.exists)

        search("resume rewind", in: app)
        tapResult("resume-rewind", in: app)
        XCTAssertTrue(app.navigationBars["Playback"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.descendants(matching: .any)["settings.playback.resumeRewind"].firstMatch.waitForExistence(timeout: 8))
        app.navigationBars["Playback"].buttons.firstMatch.tap()

        search("wifi downloads", in: app)
        tapResult("wifi-downloads", in: app)
        XCTAssertTrue(app.navigationBars["Download Settings"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.switches["settings.downloads.wifiOnly"].firstMatch.exists)
        app.navigationBars["Download Settings"].buttons.firstMatch.tap()

        search("cover flow", in: app)
        tapResult("home-rows", in: app)
        XCTAssertTrue(app.navigationBars["Home Rows"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.buttons["settings.homeRows.style.v1"].firstMatch.exists)
        app.navigationBars["Home Rows"].buttons.firstMatch.tap()

        search("server administration", in: app)
        XCTAssertTrue(app.staticTexts["No Settings Found"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(app.buttons["settings.search.result.administration"].exists)
    }

    @MainActor
    func testSearchRetiresAdministrationAfterSwitchingToViewer() throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_ADMIN_BACKUPS_FIXTURE_URL"],
              let url = URL(string: address), url.host == "127.0.0.1" else {
            throw XCTSkip("Run with the local administrator and viewer fixture.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-alwaysAuthenticateSavedProfiles", "NO", "-showServerMessagesButton", "NO"]
        app.launch()

        func connect(_ username: String) {
            for (field, value) in [(app.textFields["login.address"], address), (app.textFields["login.username"], username)] {
                for _ in 0..<8 where !field.isHittable { app.swipeUp() }
                XCTAssertTrue(field.waitForExistence(timeout: 8), app.debugDescription)
                field.tap()
                field.typeText(value)
            }
            app.buttons["login.signIn"].tap()
            let tab = app.tabBars.buttons["Settings"].firstMatch
            XCTAssertTrue(tab.waitForExistence(timeout: 12), app.debugDescription)
            tab.tap()
        }

        connect("admin")
        search("server dashboard", in: app)
        tapResult("administration", in: app)
        XCTAssertTrue(app.navigationBars["Server Administration"].waitForExistence(timeout: 10), app.debugDescription)
        app.navigationBars["Server Administration"].buttons.firstMatch.tap()

        let switchAccount = app.buttons["Switch or Add Account"].firstMatch
        XCTAssertTrue(switchAccount.waitForExistence(timeout: 8), app.debugDescription)
        switchAccount.tap()
        connect("viewer")
        search("server dashboard", in: app)
        XCTAssertTrue(app.staticTexts["No Settings Found"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(app.buttons["settings.search.result.administration"].exists)
    }

    @MainActor
    private func search(_ term: String, in app: XCUIApplication) {
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10), app.debugDescription)
        field.tap()
        field.typeText(term)
    }

    @MainActor
    private func tapResult(_ id: String, in app: XCUIApplication) {
        let result = app.buttons["settings.search.result.\(id)"].firstMatch
        XCTAssertTrue(result.waitForExistence(timeout: 8), app.debugDescription)
        result.tap()
    }
}
#endif
