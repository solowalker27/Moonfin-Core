import Foundation
import XCTest

#if os(iOS)
final class StreamingQualityUITests: XCTestCase {
    @MainActor
    func testSignedInEmbyUserCanChooseAQualityAndReturnToAutomatic() async throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_EMBY_QUALITY_FIXTURE_URL"],
              let url = URL(string: address), url.host() == "127.0.0.1" else {
            throw XCTSkip("Run with the authenticated Emby HLS fixture.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime", "-maximumBitrate", "0"]
        app.launch()
        tap(app.buttons["login.type"], in: app)
        tap(app.buttons["Emby"], in: app)
        for (field, value) in [(app.textFields["login.address"], address), (app.textFields["login.username"], "viewer")] {
            tap(field, in: app)
            field.typeText(value)
        }
        tap(app.buttons["login.signIn"], in: app)
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 10))
        tap(app.tabBars.buttons["Search"], in: app)
        let search = app.searchFields.firstMatch
        tap(search, in: app)
        search.typeText("Native Track Fixture")
        tap(app.buttons["catalog.item.11111111111111111111111111111111"], in: app)
        tap(app.buttons["detail.play"], in: app)

        let quality = app.buttons["playback.streamingQuality"]
        XCTAssertTrue(quality.waitForExistence(timeout: 12))
        quality.tap()
        let limited = app.buttons["2 Mbps"]
        XCTAssertTrue(limited.waitForExistence(timeout: 6))
        limited.tap()
        XCTAssertTrue(awaitValue(of: quality, containing: "2 Mbps"))
        quality.tap()
        app.buttons["Automatic"].tap()
        XCTAssertTrue(awaitValue(of: quality, containing: "Automatic"))
        XCTAssertTrue(app.buttons["playback-close"].exists)

        let (data, _) = try await URLSession.shared.data(from: url.appending(path: "fixture/quality-state"))
        let fixture = try JSONDecoder().decode(FixtureState.self, from: data)
        XCTAssertEqual(fixture.bitrates, [nil, 2_000_000, nil])
        XCTAssertGreaterThan(fixture.manifestReads, 0)
    }

    private struct FixtureState: Decodable {
        let bitrates: [Int?]
        let manifestReads: Int
    }

    @MainActor
    private func tap(_ element: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<5 where !element.isHittable { app.swipeUp() }
        XCTAssertTrue(element.waitForExistence(timeout: 10), element.debugDescription)
        element.tap()
    }

    @MainActor
    private func awaitValue(of element: XCUIElement, containing value: String) -> Bool {
        let selected = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value CONTAINS[c] %@", value), object: element)
        return XCTWaiter.wait(for: [selected], timeout: 12) == .completed
    }
}
#endif
