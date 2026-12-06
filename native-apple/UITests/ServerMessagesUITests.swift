#if os(iOS)
import XCTest

final class ServerMessagesUITests: XCTestCase {
    @MainActor
    func testPopupOpensOnceAndInboxReadStateSurvivesRestart() async throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_SERVER_MESSAGES_FIXTURE_URL"],
              let fixture = URL(string: address), fixture.host == "127.0.0.1" else {
            throw XCTSkip("Run with the loopback server messages fixture.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-alwaysAuthenticateSavedProfiles", "NO", "-showServerMessagesButton", "YES"]
        app.launch()
        let server = app.textFields["login.address"]
        for _ in 0..<35 {
            if server.exists { break }
            app.swipeUp(velocity: .fast)
        }
        for (field, value) in [(server, address),
                               (app.textFields["login.username"], "viewer")] {
            tap(field, in: app, scroll: true)
            field.typeText(value)
        }
        tap(app.buttons["login.signIn"], in: app, scroll: true)
        XCTAssertTrue(app.staticTexts["Fixture maintenance"].waitForExistence(timeout: 12))
        tap(app.buttons["Done"], in: app)
        XCTAssertTrue(app.buttons["Done"].waitForNonExistence(timeout: 8), app.debugDescription)

        let inbox = app.buttons["serverMessages.home"]
        XCTAssertTrue(inbox.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(inbox.isHittable, app.debugDescription)
        inbox.tap()
        let quiet = app.buttons["serverMessages.message.news"]
        XCTAssertTrue(quiet.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(quiet.value as? String, "Unread")
        quiet.tap()
        XCTAssertTrue(app.staticTexts["There is a new library."].waitForExistence(timeout: 8))
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertEqual(quiet.value as? String, "Read")
        tap(app.buttons["Done"], in: app)

        app.terminate()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "lastUsed",
                               "-alwaysAuthenticateSavedProfiles", "NO", "-showServerMessagesButton", "YES"]
        app.launch()
        XCTAssertTrue(inbox.waitForExistence(timeout: 15))
        XCTAssertFalse(app.buttons["Done"].exists)
        inbox.tap()
        XCTAssertTrue(quiet.waitForExistence(timeout: 8))
        XCTAssertEqual(quiet.value as? String, "Read")
        XCTAssertEqual(app.buttons["serverMessages.message.alert"].value as? String, "Read")
        tap(app.buttons["Done"], in: app)

        var publish = URLRequest(url: fixture.appending(path: "fixture/publish"))
        publish.httpMethod = "POST"
        let (_, response) = try await URLSession.shared.data(for: publish)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 204)
        XCTAssertTrue(app.staticTexts["New broadcast"].waitForExistence(timeout: 8), app.debugDescription)
    }

    @MainActor
    private func tap(_ element: XCUIElement, in app: XCUIApplication, scroll: Bool = false) {
        if scroll { for _ in 0..<6 where !element.isHittable { app.swipeUp() } }
        XCTAssertTrue(element.waitForExistence(timeout: 10), app.debugDescription)
        element.tap()
    }
}
#endif
