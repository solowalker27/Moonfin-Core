import XCTest

#if os(iOS)
final class RemoteControlUITests: XCTestCase {
    @MainActor
    func testPausesResumesAndNavigatesAnAuthorizedReceiver() async throws {
        guard let input = ProcessInfo.processInfo.environment["MOONFIN_REMOTE_CONTROL_FIXTURE_URL"],
              let address = URL(string: input), address.host == "127.0.0.1" else {
            throw XCTSkip("Run with the loopback remote control fixture.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime"]
        app.launch()
        for (field, value) in [(app.textFields["login.address"], input), (app.textFields["login.username"], "viewer")] {
            tap(field, in: app, scroll: true)
            field.typeText(value)
        }
        tap(app.buttons["login.signIn"], in: app, scroll: true)
        tap(app.tabBars.buttons["Settings"], in: app)
        tap(app.buttons["settings.remoteControl"], in: app, scroll: true)
        XCTAssertFalse(app.buttons["remote.device.local"].exists)
        tap(app.buttons["remote.device.receiver"], in: app)
        XCTAssertTrue(app.staticTexts["Fixture Movie"].waitForExistence(timeout: 10))
        tap(app.buttons["Pause"], in: app)
        tap(app.buttons["Resume"], in: app)
        tap(app.buttons["Up"], in: app, scroll: true)
        for _ in 0..<10 {
            let (data, _) = try await URLSession.shared.data(from: address.appending(path: "fixture/commands"))
            let commands = try JSONDecoder().decode([String].self, from: data)
            if commands == ["Pause", "Unpause", "MoveUp"] { return }
            try await Task.sleep(for: .milliseconds(250))
        }
        XCTFail("The fixture receiver did not receive the expected remote commands.")
    }

    @MainActor
    private func tap(_ element: XCUIElement, in app: XCUIApplication, scroll: Bool = false) {
        if scroll { for _ in 0..<6 where !element.isHittable { app.swipeUp() } }
        XCTAssertTrue(element.waitForExistence(timeout: 12), app.debugDescription)
        element.tap()
    }
}
#endif
