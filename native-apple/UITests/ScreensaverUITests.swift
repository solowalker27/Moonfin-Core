import XCTest

#if os(iOS)
final class ScreensaverUITests: XCTestCase {
    // test/ui/screensaver_settings_screen_test.dart
    func testPreviewDismissesBackToTheSameSettings() {
        continueAfterFailure = false
        let app = openSettings()
        let preview = app.buttons["screensaver.preview"]
        tap(preview, in: app)
        let saver = app.buttons["screensaver.dismiss"]
        XCTAssertTrue(saver.waitForExistence(timeout: 8), app.debugDescription)
        saver.tap()
        XCTAssertTrue(saver.waitForNonExistence(timeout: 8))
        XCTAssertTrue(app.navigationBars["Screensaver"].exists)
        XCTAssertTrue(preview.isHittable)
    }

    // Flutter shows Position for a stationary component and remembers it when switching modes.
    func testPositionIsOnlyAvailableForAStationaryComponent() {
        continueAfterFailure = false
        let app = openSettings()
        choose("Moonfin Logo", from: "Component", in: app)
        choose("Fast", from: "Movement", in: app)
        XCTAssertTrue(picker("Size", in: app).exists)
        XCTAssertFalse(picker("Position", in: app).exists)

        choose("Stationary", from: "Movement", in: app)
        choose("Top Left", from: "Position", in: app)
        choose("Moderate", from: "Movement", in: app)
        XCTAssertFalse(picker("Position", in: app).exists)
        choose("Stationary", from: "Movement", in: app)
        XCTAssertEqual(picker("Position", in: app).value as? String, "Top Left")

        choose("None", from: "Component", in: app)
        for label in ["Movement", "Position", "Size"] {
            XCTAssertFalse(picker(label, in: app).exists)
        }
    }

    // The Flutter Runner stays centered in stationary mode and is contained by the fullscreen preview.
    func testRunnerPreviewUsesTheStationaryAnchorAndDismissesWithASwipe() {
        continueAfterFailure = false
        let app = openSettings()
        choose("Runner", from: "Component", in: app)
        choose("Stationary", from: "Movement", in: app)
        choose("Center", from: "Position", in: app)

        let preview = app.buttons["screensaver.preview"]
        for _ in 0..<4 where !preview.isHittable { app.swipeDown() }
        tap(preview, in: app)
        let saver = app.buttons["screensaver.dismiss"]
        let runner = app.descendants(matching: .any)["screensaver.runner"].firstMatch
        XCTAssertTrue(runner.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(runner.label, "Runner")
        XCTAssertEqual(runner.frame.midX, saver.frame.midX, accuracy: 10)
        XCTAssertEqual(runner.frame.midY, saver.frame.midY, accuracy: 10)
        XCTAssertTrue(saver.frame.contains(runner.frame))

        saver.swipeRight()
        XCTAssertTrue(saver.waitForNonExistence(timeout: 8))
        XCTAssertTrue(preview.isHittable)

        choose("Fast", from: "Movement", in: app)
        for _ in 0..<4 where !preview.isHittable { app.swipeDown() }
        tap(preview, in: app)
        XCTAssertTrue(runner.waitForExistence(timeout: 8))
        XCTAssertTrue(saver.frame.contains(runner.frame))
        saver.tap()
        XCTAssertTrue(saver.waitForNonExistence(timeout: 8))
    }

    private func openSettings() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--demo"]
        app.launch()

        let settings = app.tabBars.buttons["Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 8), app.debugDescription)
        settings.tap()
        let link = app.descendants(matching: .any)["settings.screensaver"].firstMatch
        for _ in 0..<4 where !link.isHittable { app.swipeUp() }
        XCTAssertTrue(link.isHittable, app.debugDescription)
        link.tap()
        return app
    }

    private func choose(_ option: String, from label: String, in app: XCUIApplication) {
        tap(picker(label, in: app), in: app)
        let value = app.buttons[option].firstMatch
        XCTAssertTrue(value.waitForExistence(timeout: 8), app.debugDescription)
        value.tap()
    }

    private func picker(_ label: String, in app: XCUIApplication) -> XCUIElement {
        // System menus may combine the setting's label and its current value in one accessibility label.
        app.buttons.matching(NSPredicate(format: "label == %@ OR label BEGINSWITH %@", label, label + ",")).firstMatch
    }

    private func tap(_ control: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<4 where !control.isHittable { app.swipeUp() }
        XCTAssertTrue(control.isHittable, app.debugDescription)
        control.tap()
    }
}
#elseif os(tvOS)
final class ScreensaverUITests: XCTestCase {
    func testStationaryRunnerPreviewReturnsToSettingsWithTheSiriRemote() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--demo", "-screensaver.backdrop", "Black", "-screensaver.component", "Runner",
                               "-screensaver.movement", "Stationary", "-screensaver.position", "Center"]
        app.launch()

        openTVScreensaverSettings(in: app)
        let remote = XCUIRemote.shared
        let preview = element("screensaver.preview", in: app)
        XCTAssertTrue(preview.waitForExistence(timeout: 8), app.debugDescription)
        let previewRow = app.cells.containing(.button, identifier: "screensaver.preview").firstMatch
        for _ in 0..<4 {
            if hasFocus(preview, or: previewRow) { break }
            remote.press(.up)
        }
        XCTAssertTrue(hasFocus(preview, or: previewRow), app.debugDescription)
        remote.press(.select)

        let runner = element("screensaver.runner", in: app)
        let dismiss = element("screensaver.dismiss", in: app)
        XCTAssertTrue(runner.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(runner.frame.midX, dismiss.frame.midX, accuracy: 18)
        XCTAssertEqual(runner.frame.midY, dismiss.frame.midY, accuracy: 18)
        remote.press(.menu)
        XCTAssertTrue(dismiss.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(preview.waitForExistence(timeout: 8), app.debugDescription)
    }

    func testSelectsTVSleepAfterWithTheSiriRemoteAndRetainsTheSetting() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--demo"]
        app.launch()
        openTVScreensaverSettings(in: app)
        let picker = element("screensaver.sleepAfterIdle", in: app)
        let row = app.cells.containing(.any, identifier: "screensaver.sleepAfterIdle").firstMatch
        XCTAssertTrue(picker.waitForExistence(timeout: 8), app.debugDescription)
        let remote = XCUIRemote.shared
        for _ in 0..<10 where !hasFocus(picker, or: row) { remote.press(.down) }
        XCTAssertTrue(hasFocus(picker, or: row), app.debugDescription)
        remote.press(.select)
        let off = element("screensaver.sleepAfterIdle.0", in: app)
        let offRow = app.cells.containing(.button, identifier: "screensaver.sleepAfterIdle.0").firstMatch
        let fifteen = element("screensaver.sleepAfterIdle.15", in: app)
        let fifteenRow = app.cells.containing(.button, identifier: "screensaver.sleepAfterIdle.15").firstMatch
        XCTAssertTrue(fifteen.waitForExistence(timeout: 8), app.debugDescription)
        for _ in 0..<5 where !hasFocus(fifteen, or: fifteenRow) { remote.press(.down) }
        XCTAssertTrue(hasFocus(fifteen, or: fifteenRow), app.debugDescription)
        remote.press(.select)
        XCTAssertTrue(fifteen.isSelected || fifteenRow.isSelected, app.debugDescription)

        app.terminate()
        app.launch()
        openTVScreensaverSettings(in: app)
        for _ in 0..<10 where !hasFocus(picker, or: row) { remote.press(.down) }
        XCTAssertTrue(hasFocus(picker, or: row), app.debugDescription)
        remote.press(.select)
        XCTAssertTrue(fifteen.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(fifteen.isSelected || fifteenRow.isSelected, app.debugDescription)
        for _ in 0..<5 where !hasFocus(off, or: offRow) { remote.press(.up) }
        XCTAssertTrue(hasFocus(off, or: offRow), app.debugDescription)
        remote.press(.select)
        XCTAssertTrue(off.isSelected || offRow.isSelected, app.debugDescription)
    }

    private func openTVScreensaverSettings(in app: XCUIApplication) {
        let remote = XCUIRemote.shared
        let home = element("Home", in: app)
        let settings = element("Settings", in: app)
        XCTAssertTrue(home.waitForExistence(timeout: 8), app.debugDescription)
        for _ in 0..<5 where !hasFocus(home) && !hasFocus(settings) { remote.press(.up) }
        for _ in 0..<4 where !hasFocus(settings) { remote.press(.right) }
        XCTAssertTrue(hasFocus(settings), app.debugDescription)

        let settingsContent = element("settings.quickConnect", in: app)
        if !settingsContent.waitForExistence(timeout: 2) { remote.press(.select) }
        let screensaver = element("settings.screensaver", in: app)
        let screensaverRow = app.cells.containing(.button, identifier: "settings.screensaver").firstMatch
        for _ in 0..<15 {
            if hasFocus(screensaver, or: screensaverRow) { break }
            remote.press(.down)
        }
        XCTAssertTrue(hasFocus(screensaver, or: screensaverRow), app.debugDescription)
        remote.press(.select)
    }

    private func element(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    private func hasFocus(_ element: XCUIElement) -> Bool {
        guard element.exists else { return false }
        let focusTarget = element.otherElements.firstMatch
        return element.hasFocus || (focusTarget.exists && focusTarget.hasFocus)
    }

    private func hasFocus(_ element: XCUIElement, or row: XCUIElement) -> Bool {
        (element.exists && element.hasFocus) || (row.exists && row.hasFocus)
    }
}
#endif
