import XCTest

#if os(iOS)
final class RemoteControlUITests: XCTestCase {
    @MainActor
    func testRemoteSearchUsesTheKeyboardAndTargetsOnlyTheExplicitlySelectedDevice() async throws {
        guard let input = ProcessInfo.processInfo.environment["MOONFIN_REMOTE_SEARCH_FIXTURE_URL"],
              let address = URL(string: input), address.host == "127.0.0.1" else {
            throw XCTSkip("Run with the loopback remote Search fixture.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime"]
        app.launch()
        for (field, value) in [(app.textFields["login.address"], input), (app.textFields["login.username"], "viewer")] {
            focusLoginField(field, in: app)
            field.typeText(value)
        }
        tap(app.buttons["login.signIn"], in: app, scroll: true)
        tap(app.tabBars.buttons["Settings"], in: app)
        tap(app.buttons["settings.remoteControl"], in: app, scroll: true)

        let search = app.buttons["remote.search.open"]
        tap(app.buttons["remote.device.partial"], in: app)
        XCTAssertFalse(search.exists)
        tap(app.navigationBars["Partial TV"].buttons.firstMatch, in: app)
        tap(app.buttons["remote.device.receiver"], in: app)
        tap(search, in: app, scroll: true)
        let field = app.textFields["remote.search.text"]
        XCTAssertTrue(field.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 8), app.debugDescription)
        field.typeText("Alien")
        let live = try await waitForSearchCommand(destination: "receiver", name: "SendString", text: "Alien", at: address)
        let inputID = try XCTUnwrap(live.arguments["MoonfinInputId"])
        XCTAssertNotNil(UUID(uuidString: inputID))
        tap(app.buttons["remote.search.clear"], in: app)
        let clear = try await waitForSearchCommand(destination: "receiver", name: "SendString", text: "", at: address)
        XCTAssertEqual(clear.arguments["MoonfinInputId"], inputID)
        XCTAssertGreaterThan(Int(clear.arguments["MoonfinRevision"] ?? "") ?? 0, Int(live.arguments["MoonfinRevision"] ?? "") ?? 0)
        tap(app.buttons["remote.search.finish"], in: app)
        XCTAssertTrue(field.waitForNonExistence(timeout: 8), app.debugDescription)

        tap(app.navigationBars["Fixture TV"].buttons.firstMatch, in: app)
        tap(app.buttons["remote.device.explicit"], in: app)
        tap(search, in: app)
        XCTAssertTrue(field.waitForExistence(timeout: 8), app.debugDescription)
        field.typeText("Dune")
        _ = try await waitForSearchCommand(destination: "explicit", name: "GoToSearch", at: address)
        let pending = try await searchCommands(at: address)
        XCTAssertFalse(pending.contains { $0.destination == "explicit" && $0.name == "SendString" })
        tap(app.buttons["remote.search.finish"], in: app)
        let sent = try await waitForSearchCommand(destination: "explicit", name: "SendString", text: "Dune", at: address)
        XCTAssertEqual(sent.arguments, ["String": "Dune"])
        XCTAssertTrue(field.waitForNonExistence(timeout: 8), app.debugDescription)
        let commands = try await searchCommands(at: address)
        XCTAssertEqual(commands.filter { $0.destination == "explicit" }.map(\.name), ["GoToSearch", "SendString"])
    }

    private struct RecordedSearch: Decodable {
        let destination: String
        let name: String
        let arguments: [String: String]
    }

    private func searchCommands(at address: URL) async throws -> [RecordedSearch] {
        let (data, _) = try await URLSession.shared.data(from: address.appending(path: "fixture/search-commands"))
        return try JSONDecoder().decode([RecordedSearch].self, from: data)
    }

    @MainActor
    private func focusLoginField(_ field: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<3 {
            tap(field, in: app, scroll: true)
            let focused = app.textFields.matching(NSPredicate(format: "identifier == %@ AND hasKeyboardFocus == true", field.identifier))
                .firstMatch
            if focused.waitForExistence(timeout: 3) { return }
        }
        XCTFail("The login field did not receive keyboard focus.\n\(app.debugDescription)")
    }

    private func waitForSearchCommand(destination: String, name: String, text: String? = nil,
                                      at address: URL) async throws -> RecordedSearch {
        for _ in 0..<24 {
            let commands = try await searchCommands(at: address)
            if let command = commands.first(where: { $0.destination == destination && $0.name == name && $0.arguments["String"] == text }) {
                return command
            }
            try await Task.sleep(for: .milliseconds(250))
        }
        return try XCTUnwrap(nil, "The fixture did not receive \(name) with the expected text on \(destination).")
    }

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
