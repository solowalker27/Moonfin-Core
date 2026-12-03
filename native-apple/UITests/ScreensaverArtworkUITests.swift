import XCTest

#if os(iOS)
final class ScreensaverArtworkUITests: XCTestCase {
    @MainActor
    func testPreviewFetchesOnlyTheSelectedLibraryArtwork() async throws {
        guard let input = ProcessInfo.processInfo.environment["MOONFIN_SCREENSAVER_ARTWORK_FIXTURE_URL"],
              let address = URL(string: input), address.host == "127.0.0.1" else {
            throw XCTSkip("Run with the local screensaver artwork fixture.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-screensaver.backdrop", "Library Art"]
        app.launch()
        for (field, value) in [(app.textFields["login.address"], input), (app.textFields["login.username"], "viewer")] {
            tap(field, in: app, scroll: true)
            field.typeText(value)
        }
        tap(app.buttons["login.signIn"], in: app, scroll: true)
        tap(app.tabBars.buttons["Settings"], in: app)
        tap(app.buttons["settings.screensaver"], in: app, scroll: true)
        tap(app.buttons["screensaver.artworkFilters"], in: app, scroll: true)
        let family = app.switches["screensaver.source.family-source"]
        XCTAssertTrue(family.waitForExistence(timeout: 10), app.debugDescription)
        let control = family.switches.firstMatch
        if control.exists { control.tap() }
        else { family.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap() }
        tap(app.navigationBars["Artwork Filters"].buttons.firstMatch, in: app)
        tap(app.buttons["screensaver.preview"], in: app, scroll: true)
        XCTAssertTrue(app.buttons["screensaver.dismiss"].waitForExistence(timeout: 10))

        for _ in 0..<24 {
            let (data, _) = try await URLSession.shared.data(from: address.appending(path: "fixture/receipt"))
            let receipt = try JSONDecoder().decode(Receipt.self, from: data)
            if receipt.images > 0 {
                XCTAssertEqual(receipt.parent, "family-source")
                return
            }
            try await Task.sleep(for: .milliseconds(250))
        }
        XCTFail("The preview did not request the selected library’s backdrop.")
    }

    private struct Receipt: Decodable {
        let parent: String?
        let images: Int
    }

    @MainActor
    private func tap(_ element: XCUIElement, in app: XCUIApplication, scroll: Bool = false) {
        if scroll { for _ in 0..<6 where !element.isHittable { app.swipeUp() } }
        XCTAssertTrue(element.waitForExistence(timeout: 12), app.debugDescription)
        element.tap()
    }
}
#endif
