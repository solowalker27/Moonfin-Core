import Foundation
import XCTest

#if os(iOS)
final class NativeMediaTrackUITests: XCTestCase {
    @MainActor
    func testChoosesTracksFromNativePlayerMenus() throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_NATIVE_TRACK_FIXTURE_URL"],
              let url = URL(string: address), url.host() == "127.0.0.1" else {
            throw XCTSkip("Run with the local multitrack fixture.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime"]
        app.launch()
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

        let audio = app.buttons["playback.audioTracks"]
        XCTAssertTrue(audio.waitForExistence(timeout: 12))
        audio.tap()
        let japanese = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", "Japanese")).firstMatch
        XCTAssertTrue(japanese.waitForExistence(timeout: 6))
        japanese.tap()
        XCTAssertTrue(awaitValue(of: audio, containing: "Japanese"))

        let subtitle = app.buttons["playback.externalSubtitles"]
        XCTAssertTrue(subtitle.waitForExistence(timeout: 8))
        subtitle.tap()
        let french = app.buttons["French"]
        XCTAssertTrue(french.waitForExistence(timeout: 6))
        french.tap()
        XCTAssertTrue(awaitValue(of: subtitle, containing: "French"))
        subtitle.tap()
        app.buttons["Off"].tap()
        XCTAssertTrue(awaitValue(of: subtitle, containing: "Off"))
        XCTAssertTrue(app.buttons["playback-close"].exists)
    }

    @MainActor
    private func tap(_ element: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<5 where !element.isHittable { app.swipeUp() }
        XCTAssertTrue(element.waitForExistence(timeout: 10), element.debugDescription)
        element.tap()
    }

    @MainActor
    private func awaitValue(of element: XCUIElement, containing value: String) -> Bool {
        let currentValue = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value CONTAINS[c] %@", value), object: element)
        return XCTWaiter.wait(for: [currentValue], timeout: 6) == .completed
    }
}
#endif
