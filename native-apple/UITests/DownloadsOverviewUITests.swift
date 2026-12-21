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

    // test/ui/screens/downloads/saved_show_screen_test.dart and downloads_home_test.dart
    @MainActor
    func testStockSavedShowSelectsOneSeasonAndKeepsItAfterOfflineResume() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_SAVED_SHOW_URL"],
              let url = URL(string: address), url.host() == "127.0.0.1" else {
            throw XCTSkip("Run the signed stock Saved Shows fixture on iPhone.")
        }
        continueAfterFailure = false
        let payload = try XCTUnwrap(environment["MOONFIN_SAVED_SHOW_EPISODES"])
        let episodes = try JSONDecoder().decode([String: String].self, from: Data(payload.utf8))
        let group = try XCTUnwrap(environment["MOONFIN_SAVED_SHOW_GROUP"])
        let single = try XCTUnwrap(environment["MOONFIN_SAVED_SHOW_SOLO"])
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime"]
        app.launch()
        let user = try XCTUnwrap(environment["MOONFIN_SAVED_SHOW_USER"])
        let password = try XCTUnwrap(environment["MOONFIN_SAVED_SHOW_PASSWORD"])
        for (field, value) in [(app.textFields["login.address"], address), (app.textFields["login.username"], user),
                               (app.secureTextFields["login.password"], password)] {
            for _ in 0..<12 where !field.isHittable { app.swipeUp(velocity: .fast) }
            tap(field, in: app)
            field.typeText(value)
        }
        tap(app.buttons["login.signIn"], in: app)
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 15), app.debugDescription)
        let passwordSave = app.sheets["Save Password?"]
        let postpone = passwordSave.buttons["Not Now"]
        if postpone.waitForExistence(timeout: 4) {
            postpone.tap()
            if !passwordSave.waitForNonExistence(timeout: 2), postpone.isHittable {
                postpone.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            }
            XCTAssertTrue(passwordSave.waitForNonExistence(timeout: 5))
        }

        func row(_ key: String) throws -> XCUIElement {
            let id = try XCTUnwrap(episodes[key])
            return app.buttons["downloads.item.\(id)"].firstMatch
        }

        let special = try row("special")
        let first = try row("first")
        let secondStart = try row("secondStart")
        let secondResume = try row("secondResume")
        let foreign = try row("foreign")
        let solo = try row("solo")
        let picker = app.descendants(matching: .any)["downloads.series.season"].firstMatch
        let count = app.staticTexts["downloads.series.episode-count"]
        let show = app.navigationBars["Offline Atlas"]

        selectTab("Downloads", in: app)
        XCTAssertFalse(first.exists, "Default Downloads keep saved episodes inside the show group.")
        tap(app.buttons["downloads.series.\(group)"], in: app)
        XCTAssertTrue(show.waitForExistence(timeout: 8))
        XCTAssertTrue(picker.waitForExistence(timeout: 4), "A multi-season saved show offers a local season picker.")
        XCTAssertTrue(special.waitForExistence(timeout: 8))
        XCTAssertFalse(first.exists)
        XCTAssertFalse(secondStart.exists)
        XCTAssertFalse(foreign.exists)
        XCTAssertEqual(count.label, "4 episodes")

        func selectSeason(_ label: String) {
            tap(picker, in: app)
            XCTAssertTrue(app.buttons["Specials"].firstMatch.waitForExistence(timeout: 8))
            tap(app.buttons[label].firstMatch, in: app)
        }

        selectSeason("Season 1")
        XCTAssertTrue(first.waitForExistence(timeout: 8))
        XCTAssertFalse(special.exists)
        XCTAssertFalse(secondResume.exists)
        selectSeason("Season 2")
        XCTAssertTrue(secondResume.waitForExistence(timeout: 8))
        XCTAssertTrue(secondStart.exists)
        XCTAssertFalse(first.exists)
        XCTAssertFalse(foreign.exists, "The other profile’s saved episode never enters this season.")
        XCTAssertEqual(count.label, "4 episodes")

        tap(secondResume, in: app)
        let timeline = app.buttons["playback.timeline.open"]
        if !timeline.waitForExistence(timeout: 3) { _ = app.revealPlayerCloseControl() }
        tap(timeline, in: app)
        let elapsed = app.staticTexts["playback.timeline.elapsed"]
        XCTAssertTrue(elapsed.waitForExistence(timeout: 10), app.debugDescription)
        let digits = elapsed.label.split(separator: ":").compactMap { Int($0) }
        XCTAssertFalse(digits.isEmpty)
        let seconds = digits.reduce(0) { $0 * 60 + $1 }
        XCTAssertTrue((23...40).contains(seconds), "The local player resumed near the saved 24-second bookmark, got \(elapsed.label).")
        tap(app.buttons["Done"].firstMatch, in: app)
        let close = app.revealPlayerCloseControl()
        if !close.waitForExistence(timeout: 2) { _ = app.revealPlayerCloseControl() }
        tap(close, in: app)

        XCTAssertTrue(secondResume.waitForExistence(timeout: 8))
        XCTAssertTrue(secondStart.exists)
        XCTAssertFalse(first.exists)
        XCTAssertFalse(foreign.exists)
        tap(show.buttons["BackButton"].firstMatch, in: app)
        tap(app.buttons["downloads.series.\(single)"], in: app)
        XCTAssertTrue(solo.waitForExistence(timeout: 8))
        XCTAssertFalse(picker.exists, "A show with one saved season needs no season picker.")
        XCTAssertEqual(count.label, "1 episode")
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
