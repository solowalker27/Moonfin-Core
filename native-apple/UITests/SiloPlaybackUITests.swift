import XCTest

#if os(iOS)
final class SiloPlaybackUITests: XCTestCase {
    @MainActor
    func testSignsInWithHouseholdPINAndPlaysFromTheLibrary() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let input = environment["MOONFIN_SILO_FIXTURE_URL"], let address = URL(string: input) else {
            throw XCTSkip("Run this opt-in test with the local Silo fixture server.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime"]
        app.launch()

        if app.buttons["setup.continue"].exists { tap(app.buttons["setup.continue"]) }
        tap(app.descendants(matching: .any)["login.silo"].firstMatch)
        type(address.absoluteString, into: app.textFields["silo.address"])
        type("viewer", into: app.textFields["silo.username"])
        type("fixture-password", into: app.secureTextFields["silo.password"])
        tap(app.buttons["silo.signIn"])
        tap(app.buttons["silo.profile.fixture-family"])
        type("1234", into: app.secureTextFields["silo.pin"])
        tap(app.buttons["silo.unlock"])
        tap(app.buttons["silo.library.1"])
        tap(app.buttons["silo.title.movie-fixture"])
        XCTAssertTrue(app.staticTexts["A short native playback fixture."].waitForExistence(timeout: 10))
        tap(app.buttons["silo.play"])
        XCTAssertTrue(app.otherElements["silo.playback"].firstMatch.waitForExistence(timeout: 10) ||
                      app.buttons["silo.playback.close"].waitForExistence(timeout: 5))

        let fixture = address.appendingPathComponent("fixture/playback")
        var readMedia = false
        for _ in 0..<30 {
            let (data, _) = try await URLSession.shared.data(from: fixture)
            let result = try JSONDecoder().decode(Receipt.self, from: data)
            if result.mediaRequests > 0 {
                readMedia = true
                break
            }
            try await Task.sleep(for: .milliseconds(300))
        }
        XCTAssertTrue(readMedia, "AVPlayer should read the signed media URL over HTTP.")
        try await Task.sleep(for: .seconds(2))
        tap(app.descendants(matching: .any)["silo.playback.quality"].firstMatch)
        tap(app.buttons["4 Mbps"])
        var switched = false
        for _ in 0..<30 {
            let (data, _) = try await URLSession.shared.data(from: fixture)
            let result = try JSONDecoder().decode(Receipt.self, from: data)
            if result.replannedMediaRequests > 0 {
                XCTAssertEqual(result.qualityCap, 4_000)
                XCTAssertGreaterThan(result.replanPosition ?? 0, 0)
                switched = true
                break
            }
            try await Task.sleep(for: .milliseconds(300))
        }
        XCTAssertTrue(switched, "The player should read the replacement stream after replanning.")
        tap(app.buttons["silo.playback.close"])

        for _ in 0..<30 {
            let (data, _) = try await URLSession.shared.data(from: fixture)
            let result = try JSONDecoder().decode(Receipt.self, from: data)
            if let position = result.position {
                XCTAssertGreaterThan(position, 0)
                return
            }
            try await Task.sleep(for: .milliseconds(300))
        }
        XCTFail("The server should receive a final playback sample.")
    }

    @MainActor
    func testDeviceCodeShowsApprovalPageAndOpensHouseholdProfiles() async throws {
        guard let input = ProcessInfo.processInfo.environment["MOONFIN_SILO_FIXTURE_URL"],
              let address = URL(string: input) else {
            throw XCTSkip("Run this opt-in test with the local Silo fixture server.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime"]
        app.launch()

        if app.buttons["setup.continue"].exists { tap(app.buttons["setup.continue"]) }
        tap(app.descendants(matching: .any)["login.silo"].firstMatch)
        type(address.absoluteString, into: app.textFields["silo.address"])
        tap(app.buttons["silo.deviceSignIn"])
        let code = app.staticTexts["silo.deviceCode"]
        XCTAssertTrue(code.waitForExistence(timeout: 10))
        XCTAssertEqual(code.label, "4821-7730")
        XCTAssertTrue(app.descendants(matching: .any)["silo.deviceCode.link"].firstMatch.exists)

        var approval = URLRequest(url: address.appendingPathComponent("fixture/approve-device"))
        approval.httpMethod = "POST"
        let (_, response) = try await URLSession.shared.data(for: approval)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 204)
        XCTAssertTrue(app.buttons["silo.profile.fixture-family"].waitForExistence(timeout: 15))
        XCTAssertFalse(code.exists)
    }

    private struct Receipt: Decodable {
        let mediaRequests: Int
        let replannedMediaRequests: Int
        let qualityCap: Int?
        let replanPosition: Double?
        let position: Double?
    }

    @MainActor
    private func tap(_ element: XCUIElement) {
        XCTAssertTrue(element.waitForExistence(timeout: 10))
        element.tap()
    }

    @MainActor
    private func type(_ value: String, into field: XCUIElement) {
        tap(field)
        field.typeText(value)
    }
}
#endif
