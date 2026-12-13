#if os(iOS)
import Foundation
import XCTest

@MainActor
final class AchievementRecapUITests: XCTestCase {
    // test/data/services/achievements_service_test.dart checks that a new
    // recap is fetched for the chosen period. Exercise the native entry point
    // and let an old Week response arrive after the Year response.
    func testRecapLoadsMonthAndKeepsYearWhenWeekRespondsLate() async throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_ACHIEVEMENT_RECAP_FIXTURE_URL"],
              let root = URL(string: address), root.host() == "127.0.0.1" else {
            throw XCTSkip("Run with the disposable Achievement Recap fixture.")
        }
        continueAfterFailure = false

        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime", "-receiveMediaServerRemoteControl", "NO"]
        app.launch()
        for (field, value) in [(app.textFields["login.address"], address), (app.textFields["login.username"], "viewer")] {
            for _ in 0..<8 where !field.isHittable { app.swipeUp() }
            XCTAssertTrue(field.waitForExistence(timeout: 10), app.debugDescription)
            field.tap()
            field.typeText(value)
        }
        let signIn = app.buttons["login.signIn"].firstMatch
        for _ in 0..<8 where !signIn.isHittable { app.swipeUp() }
        signIn.tap()
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 20), app.debugDescription)

        let settings = app.tabBars.buttons["Settings"].firstMatch
        let fallback = app.buttons["gearshape"].firstMatch
        if settings.exists { settings.tap() } else { fallback.tap() }
        let achievement = app.buttons["settings.achievements"].firstMatch
        for _ in 0..<8 where !achievement.isHittable { app.swipeUp() }
        XCTAssertTrue(achievement.waitForExistence(timeout: 8), app.debugDescription)
        achievement.tap()
        let recap = app.buttons["achievements.recap"].firstMatch
        for _ in 0..<5 where !recap.isHittable { app.swipeUp() }
        XCTAssertTrue(recap.waitForExistence(timeout: 8), app.debugDescription)
        recap.tap()

        let month = app.staticTexts["Monthly Drama"].firstMatch
        XCTAssertTrue(month.waitForExistence(timeout: 10), app.debugDescription)
        assertTotal("movies", is: "4", in: app)
        assertTotal("episodes", is: "9", in: app)
        assertTotal("days", is: "6", in: app)
        assertTotal("badges", is: "2", in: app)
        for _ in 0..<5 where !app.staticTexts["Monthly Lead"].exists { app.swipeUp() }
        XCTAssertTrue(app.staticTexts["Monthly Director"].exists)
        XCTAssertTrue(app.staticTexts["Monthly Lead"].exists)

        let week = app.buttons["Week"].firstMatch
        let year = app.buttons["Year"].firstMatch
        for _ in 0..<6 where !week.isHittable { app.swipeDown() }
        week.tap()
        try await waitForRequests(root, ["month", "week"])
        XCTAssertFalse(month.exists)
        year.tap()
        let yearlyResult = app.staticTexts["Yearly Comedy"].firstMatch
        XCTAssertTrue(yearlyResult.waitForExistence(timeout: 12), app.debugDescription)
        try await releaseWeek(root)
        let receipt = try await waitForRequests(root, ["month", "week", "year"], released: true)
        XCTAssertEqual(receipt.reads.map(\.profile), ["viewer", "viewer", "viewer"])
        XCTAssertTrue(receipt.writes.isEmpty)
        XCTAssertTrue(yearlyResult.exists)
        XCTAssertFalse(app.staticTexts["Stale Week"].exists)
    }

    private func assertTotal(_ name: String, is value: String, in app: XCUIApplication) {
        let row = app.descendants(matching: .any)["achievements.recap.\(name)"].firstMatch
        XCTAssertTrue(row.exists, app.debugDescription)
        XCTAssertTrue(row.value as? String == value || row.label.contains(value) || row.staticTexts[value].exists,
                      app.debugDescription)
    }

    private struct Receipt: Decodable {
        struct Read: Decodable {
            let profile: String
            let period: String
        }

        let reads: [Read]
        let writes: [String]
        let weekFinished: Bool
    }

    @discardableResult
    private func waitForRequests(_ root: URL, _ periods: [String], released: Bool = false) async throws -> Receipt {
        let deadline = ContinuousClock.now + .seconds(9)
        repeat {
            let (data, _) = try await URLSession.shared.data(from: root.appending(path: "fixture/state"))
            let receipt = try JSONDecoder().decode(Receipt.self, from: data)
            if receipt.reads.map(\.period) == periods && (!released || receipt.weekFinished) { return receipt }
            try await Task.sleep(for: .milliseconds(100))
        } while ContinuousClock.now < deadline
        throw URLError(.timedOut)
    }

    private func releaseWeek(_ root: URL) async throws {
        let (_, response) = try await URLSession.shared.data(from: root.appending(path: "fixture/release-week"))
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
    }
}
#endif
