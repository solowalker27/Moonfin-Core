import Foundation
import XCTest

#if os(iOS)
final class MoonbaseWatchPartyHostUITests: XCTestCase {
    @MainActor
    func testHostStagesStartsAndPausesTheSharedPlayer() async throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_WATCH_PARTY_HOST_URL"],
              let url = URL(string: address), url.host == "127.0.0.1" else {
            throw XCTSkip("Run this opt-in test with the local host playback fixture.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-alwaysAuthenticateSavedProfiles", "NO"]
        app.launch()
        signIn(to: url, in: app)
        tap(app.buttons["watchParty.home"])
        scroll(to: app.buttons["watchParty.start"], in: app)
        tap(app.buttons["watchParty.start"])
        tap(app.buttons["watchParty.confirm"])
        let search = app.textFields["watchParty.titleSearch"]
        tap(search)
        search.typeText("Lighthouse")
        let title = app.buttons["The Lighthouse"]
        XCTAssertTrue(title.waitForExistence(timeout: 10))
        scroll(to: title, in: app)
        tap(title)
        let start = app.buttons["watchParty.startPlayback"]
        XCTAssertTrue(start.waitForExistence(timeout: 10))
        scroll(to: start, in: app)
        tap(start)

        let transport = app.buttons["watchParty.transport"]
        XCTAssertTrue(transport.waitForExistence(timeout: 20))
        let stateURL = url.appendingPathComponent("fixture/state")
        try await waitForState("playingReport", at: stateURL)
        await waitForLabel("Pause", on: transport)
        tap(transport)
        try await waitForState("pauseReport", at: stateURL)
        await waitForLabel("Play", on: transport)
    }

    @MainActor
    private func waitForLabel(_ label: String, on element: XCUIElement) async {
        let predicate = NSPredicate(format: "label == %@", label)
        await fulfillment(of: [expectation(for: predicate, evaluatedWith: element)], timeout: 5)
    }

    private func waitForState(_ key: String, at url: URL) async throws {
        for _ in 0..<25 {
            let (data, _) = try await URLSession.shared.data(from: url)
            if let values = try JSONSerialization.jsonObject(with: data) as? [String: Any],
               values[key] as? Bool == true { return }
            try await Task.sleep(for: .milliseconds(400))
        }
        XCTFail("The provider did not confirm the expected playback state.")
    }

    @MainActor
    private func signIn(to url: URL, in app: XCUIApplication) {
        let address = app.textFields["login.address"]
        let username = app.textFields["login.username"]
        let password = app.secureTextFields["login.password"]
        for (field, value) in [(address, url.absoluteString), (username, "viewer"), (password, "fixture-password")] {
            scroll(to: field, in: app)
            tap(field)
            field.typeText(value)
        }
        let signIn = app.buttons["login.signIn"]
        scroll(to: signIn, in: app)
        tap(signIn)
        XCTAssertTrue(address.waitForNonExistence(timeout: 12))
        let postponePasswordSave = app.sheets["Save Password?"].buttons["Not Now"]
        if postponePasswordSave.waitForExistence(timeout: 3) { postponePasswordSave.tap() }
        XCTAssertTrue(app.tabBars.buttons["Home"].waitForExistence(timeout: 12))
    }

    @MainActor
    private func scroll(to element: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<5 where !element.isHittable { app.swipeUp() }
    }

    @MainActor
    private func tap(_ element: XCUIElement) {
        XCTAssertTrue(element.waitForExistence(timeout: 10), "Expected \(element)")
        element.tap()
    }
}
#endif
