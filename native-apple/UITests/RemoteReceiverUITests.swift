import XCTest

#if os(iOS)
final class RemoteReceiverUITests: XCTestCase {
    @MainActor
    func testReceivesAMessageStartsNativePlaybackAndStops() async throws {
        guard let input = ProcessInfo.processInfo.environment["MOONFIN_REMOTE_RECEIVER_FIXTURE_URL"],
              let address = URL(string: input), address.host == "127.0.0.1" else {
            throw XCTSkip("Run with the loopback remote receiver fixture.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-receiveMediaServerRemoteControl", "YES"]
        app.launch()
        for (field, value) in [(app.textFields["login.address"], input), (app.textFields["login.username"], "viewer")] {
            tap(field, in: app)
            field.typeText(value)
        }
        tap(app.buttons["login.signIn"], in: app)
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 12))
        let ready = try await waitForState(address) { $0.registered }
        XCTAssertTrue(ready)

        try await publish(#"{"MessageType":"GeneralCommand","Data":{"Name":"DisplayMessage","Arguments":{"Header":"Family","Text":"Dinner is ready"}}}"#, to: address)
        let alert = app.alerts["Family"]
        XCTAssertTrue(alert.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertTrue(alert.staticTexts["Dinner is ready"].exists)
        alert.buttons["OK"].tap()

        try await publish(#"{"MessageType":"Play","Data":{"PlayCommand":"PlayNow","ItemIds":["feature"],"MediaSourceId":"fixture-source"}}"#, to: address)
        let player = app.descendants(matching: .any)["playback-close"].firstMatch
        XCTAssertTrue(player.waitForExistence(timeout: 15), app.debugDescription)
        let fetchedMedia = try await waitForState(address) { $0.mediaRequests > 0 }
        XCTAssertTrue(fetchedMedia)
        try await publish(#"{"MessageType":"Playstate","Data":{"Command":"Stop"}}"#, to: address)
        XCTAssertTrue(player.waitForNonExistence(timeout: 12))
    }

    private struct State: Decodable {
        let registered: Bool
        let mediaRequests: Int
    }

    private func waitForState(_ address: URL, until ready: (State) -> Bool) async throws -> Bool {
        for _ in 0..<32 {
            let (data, _) = try await URLSession.shared.data(from: address.appending(path: "fixture/state"))
            if ready(try JSONDecoder().decode(State.self, from: data)) { return true }
            try await Task.sleep(for: .milliseconds(250))
        }
        return false
    }

    private func publish(_ event: String, to address: URL) async throws {
        var request = URLRequest(url: address.appending(path: "fixture/event"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(event.utf8)
        let (_, response) = try await URLSession.shared.data(for: request)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 204)
    }

    @MainActor
    private func tap(_ element: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<6 where !element.isHittable { app.swipeUp() }
        XCTAssertTrue(element.waitForExistence(timeout: 12), element.debugDescription)
        element.tap()
    }
}
#endif
