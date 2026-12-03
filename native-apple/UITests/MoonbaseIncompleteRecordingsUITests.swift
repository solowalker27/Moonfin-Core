import Foundation
import XCTest

#if os(iOS)
final class MoonbaseIncompleteRecordingsUITests: XCTestCase {
    @MainActor
    func testJellyfinBadgesAndKeepsOnlyTheSelectedRecording() async throws {
        try await exercise(provider: "Jellyfin", variable: "MOONFIN_JELLYFIN_INCOMPLETE_URL",
                           recordingID: "2aa52be63a4348379ae542c659ca0555", otherID: "d8257e14644b4c649c3f7cba40e2ef72")
    }

    @MainActor
    func testEmbyBadgesAndKeepsOnlyTheSelectedRecording() async throws {
        try await exercise(provider: "Emby", variable: "MOONFIN_EMBY_INCOMPLETE_URL", recordingID: "41", otherID: "42")
    }

    @MainActor
    private func exercise(provider: String, variable: String, recordingID: String, otherID: String) async throws {
        guard let address = ProcessInfo.processInfo.environment[variable],
              let url = URL(string: address), url.host() == "127.0.0.1" else {
            throw XCTSkip("Run with the authenticated Moonbase recording status fixture.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime"]
        app.launch()
        let addressField = app.textFields["login.address"]
        reveal(addressField, in: app)
        tap(addressField)
        addressField.typeText(address)
        if provider == "Emby" {
            let picker = app.buttons["login.type"]
            reveal(picker, in: app)
            tap(picker)
            tap(app.buttons["Emby"])
        }
        let username = app.textFields["login.username"]
        reveal(username, in: app)
        tap(username)
        username.typeText("viewer")
        let signIn = app.buttons["login.signIn"]
        reveal(signIn, in: app)
        tap(signIn)
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 15))

        tap(app.tabBars.buttons["Libraries"])
        tap(app.buttons["Live TV"])
        tap(app.buttons["Recordings"])
        let first = app.descendants(matching: .any)["dvr.incomplete.badge." + recordingID].firstMatch
        let second = app.descendants(matching: .any)["dvr.incomplete.badge." + otherID].firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertTrue(second.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "23 of 37 min")).firstMatch.exists)

        tap(app.buttons["dvr.incomplete.options." + recordingID])
        tap(app.buttons["Keep as Complete"])
        tap(app.buttons["Confirm"])
        XCTAssertTrue(first.waitForNonExistence(timeout: 12))
        XCTAssertTrue(second.exists)
        XCTAssertTrue(app.buttons["Partial Fixture Recording"].exists)
        XCTAssertTrue(app.buttons["Complete Fixture Recording"].exists)

        let (data, _) = try await URLSession.shared.data(from: url.appending(path: "fixture/state"))
        let state = try JSONDecoder().decode(FixtureState.self, from: data)
        XCTAssertEqual(state.dismissed, [recordingID])
        XCTAssertGreaterThanOrEqual(state.reads, 2)
    }

    private struct FixtureState: Decodable {
        let dismissed: [String]
        let reads: Int
    }

    @MainActor
    private func tap(_ element: XCUIElement) {
        XCTAssertTrue(element.waitForExistence(timeout: 12), element.debugDescription)
        element.tap()
    }

    @MainActor
    private func reveal(_ element: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<25 {
            if element.isHittable { return }
            app.swipeUp()
        }
    }
}
#endif
