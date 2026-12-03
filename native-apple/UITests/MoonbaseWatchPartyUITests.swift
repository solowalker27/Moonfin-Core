import Foundation
import XCTest

#if os(iOS)
final class MoonbaseWatchPartyUITests: XCTestCase {
    @MainActor
    func testJoinsPINProtectedPartyReceivesNewMemberThroughLongPollAndLeaves() throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_WATCH_PARTY_FIXTURE_URL"],
              let url = URL(string: address), url.host == "127.0.0.1" else {
            throw XCTSkip("Run this opt-in test with the local Watch Party fixture.")
        }

        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-alwaysAuthenticateSavedProfiles", "NO"]
        app.launch()
        signIn(to: url, in: app)

        XCTAssertTrue(app.buttons["syncPlay.home"].exists)
        tap(app.buttons["watchParty.home"])
        let listed = app.buttons["watchParty.room.protected"]
        tap(listed)

        let pin = app.secureTextFields["watchParty.pin"]
        tap(pin)
        pin.typeText("1111")
        tap(app.buttons["watchParty.confirm"])
        XCTAssertTrue(app.staticTexts["That room PIN is incorrect."].waitForExistence(timeout: 8))
        XCTAssertFalse(app.staticTexts["Jordan"].exists)

        tap(pin)
        pin.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 4) + "4821")
        tap(app.buttons["watchParty.confirm"])
        XCTAssertTrue(app.staticTexts["Jordan"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Maya"].exists)
        XCTAssertTrue(app.staticTexts["Sam"].exists)
        tap(app.buttons["watchParty.leave"])
        XCTAssertTrue(listed.waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["Jordan"].exists)
    }

    @MainActor
    func testGuestAttachesResolvedSessionWaitsForReadyAndFollowsServerPlay() async throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_WATCH_PARTY_PLAYBACK_URL"],
              let url = URL(string: address), url.host == "127.0.0.1" else {
            throw XCTSkip("Run this opt-in test with the local Watch Party playback fixture.")
        }
        try await followParty(at: url, emby: false)
    }

    @MainActor
    func testEmbyGuestAttachesTheProviderIssuedSessionAndFollowsRoomTransport() async throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_EMBY_WATCH_PARTY_URL"],
              let url = URL(string: address), url.host == "127.0.0.1" else {
            throw XCTSkip("Run this opt-in test with the Emby Watch Party playback fixture.")
        }
        try await followParty(at: url, emby: true)
    }

    @MainActor
    private func followParty(at url: URL, emby: Bool) async throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-alwaysAuthenticateSavedProfiles", "NO"]
        app.launch()
        signIn(to: emby ? url.appendingPathComponent("emby") : url, in: app, emby: emby)
        tap(app.buttons["watchParty.home"])
        tap(app.buttons["watchParty.room.protected"])
        let pin = app.secureTextFields["watchParty.pin"]
        tap(pin)
        pin.typeText("4821")
        tap(app.buttons["watchParty.confirm"])

        XCTAssertTrue(app.staticTexts["The host controls playback."].waitForExistence(timeout: 20))
        XCTAssertFalse(app.buttons["watchParty.transport"].exists)
        let state = url.appendingPathComponent("fixture/state")
        var finished = false
        for _ in 0..<20 {
            let (data, _) = try await URLSession.shared.data(from: state)
            if let values = try JSONSerialization.jsonObject(with: data) as? [String: Any],
               values["playingReport"] as? Bool == true {
                XCTAssertEqual(values["attached"] as? Bool, true)
                XCTAssertEqual(values["ready"] as? Bool, true)
                XCTAssertGreaterThan(values["mediaRequests"] as? Int ?? 0, 0)
                if emby {
                    XCTAssertEqual(values["embyPrefix"] as? Bool, true)
                    XCTAssertEqual(values["streamUsesProviderSession"] as? Bool, true)
                }
                finished = true
                break
            }
            try await Task.sleep(for: .milliseconds(500))
        }
        XCTAssertTrue(finished, "The guest should report playback only after the server’s command.")
    }

    @MainActor
    func testVotingKeepsMyVoteWhenAnotherMembersPublicTallyArrives() async throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_WATCH_PARTY_VOTING_URL"],
              let url = URL(string: address), url.host == "127.0.0.1" else {
            throw XCTSkip("Run this opt-in test with the local Watch Party voting fixture.")
        }

        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-alwaysAuthenticateSavedProfiles", "NO"]
        app.launch()
        signIn(to: url, in: app)
        tap(app.buttons["watchParty.home"])
        tap(app.buttons["watchParty.room.protected"])
        let pin = app.secureTextFields["watchParty.pin"]
        tap(pin)
        pin.typeText("4821")
        tap(app.buttons["watchParty.confirm"])

        let vote = app.buttons["watchParty.suggestion.vote.film"]
        let tally = app.staticTexts["watchParty.suggestion.tally.film"]
        tap(vote)
        await fulfillment(of: [expectation(for: NSPredicate(format: "label == %@", "3 votes"), evaluatedWith: tally)],
                          timeout: 10)
        XCTAssertEqual(vote.label, "Remove Vote")
        tap(vote)
        await fulfillment(of: [expectation(for: NSPredicate(format: "label == %@", "2 votes"), evaluatedWith: tally)],
                          timeout: 10)
        XCTAssertEqual(vote.label, "Vote")
    }

    @MainActor
    func testChatShowsHistorySendsAMessageAndDisplaysAnIncomingReaction() throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_WATCH_PARTY_CONVERSATION_URL"],
              let url = URL(string: address), url.host == "127.0.0.1" else {
            throw XCTSkip("Run this opt-in test with the local Watch Party conversation fixture.")
        }

        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-alwaysAuthenticateSavedProfiles", "NO"]
        app.launch()
        signIn(to: url, in: app)
        // Settings keeps Watch Parties reachable when the Home toolbar overflows.
        tap(app.tabBars.buttons["Settings"])
        let watchParties = app.buttons["Watch Parties"].firstMatch
        scroll(to: watchParties, in: app)
        tap(watchParties)
        tap(app.buttons["watchParty.room.protected"])
        let pin = app.secureTextFields["watchParty.pin"]
        tap(pin)
        pin.typeText("4821")
        tap(app.buttons["watchParty.confirm"])
        tap(app.buttons["watchParty.conversation"])
        XCTAssertTrue(app.staticTexts["Everyone got snacks?"].waitForExistence(timeout: 10))

        let composer = app.textFields["watchParty.chat.input"]
        tap(composer)
        composer.typeText("I brought popcorn")
        tap(app.buttons["watchParty.chat.send"])
        XCTAssertTrue(app.staticTexts["I brought popcorn"].waitForExistence(timeout: 10))
        tap(app.buttons["watchParty.reaction.popcorn"])
        let incoming = app.descendants(matching: .any)["watchParty.latestReaction"]
        XCTAssertTrue(incoming.waitForExistence(timeout: 5))
        XCTAssertEqual(incoming.label, "Maya reacted")
    }

    @MainActor
    private func signIn(to url: URL, in app: XCUIApplication, emby: Bool = false) {
        let address = app.textFields["login.address"]
        let username = app.textFields["login.username"]
        let password = app.secureTextFields["login.password"]
        for (field, value) in [(address, url.absoluteString), (username, "viewer"), (password, "fixture-password")] {
            scroll(to: field, in: app)
            tap(field)
            field.typeText(value)
            if emby && field == address {
                let type = app.buttons["login.type"]
                scroll(to: type, in: app)
                tap(type)
                tap(app.buttons["Emby"])
            }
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
