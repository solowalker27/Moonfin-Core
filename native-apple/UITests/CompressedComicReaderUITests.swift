import XCTest

#if os(iOS)
final class CompressedComicReaderUITests: XCTestCase {
    @MainActor
    func testReadsAuthenticatedCBRAndCB7AndReopensTheDownloadedCB7WithoutServerBytes() async throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_COMICS_FIXTURE_URL"],
              let url = URL(string: address), url.host == "127.0.0.1" else { throw XCTSkip("Start the local comics fixture.") }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-alwaysAuthenticateSavedProfiles", "NO"]
        app.launch()
        let addressField = app.textFields["login.address"]
        tap(addressField, in: app)
        addressField.typeText(address)
        let username = app.textFields["login.username"]
        tap(username, in: app)
        username.typeText("viewer")
        tap(app.buttons["login.signIn"], in: app)
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 12), app.debugDescription)

        for id in ["fixture-cbr", "fixture-cb7"] {
            tap(app.buttons["catalog.item.\(id)"], in: app)
            tap(app.buttons["bookReader.open"], in: app)
            XCTAssertTrue(app.images["Page 1"].waitForExistence(timeout: 15), app.debugDescription)
            tap(app.buttons["bookReader.next"], in: app)
            XCTAssertTrue(app.images["Page 2"].waitForExistence(timeout: 10), app.debugDescription)
            tap(app.buttons["bookReader.done"], in: app)
            if id == "fixture-cbr" {
                app.navigationBars.buttons.firstMatch.tap()
            }
        }

        tap(app.buttons["detail.download"], in: app)
        tap(app.buttons["Downloads"].firstMatch, in: app)
        let item = app.buttons["downloads.item.fixture-cb7"].firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 20), app.debugDescription)
        let before = try await downloadCounts(at: url)
        XCTAssertEqual(before["fixture-cbr"], 1)
        XCTAssertEqual(before["fixture-cb7"], 2)

        let (_, offline) = try await URLSession.shared.data(from: url.appending(path: "_fixture/disable-book-downloads"))
        XCTAssertEqual((offline as? HTTPURLResponse)?.statusCode, 200)
        tap(item, in: app)
        XCTAssertTrue(app.images["Page 2"].waitForExistence(timeout: 15), app.debugDescription)
        let after = try await downloadCounts(at: url)
        XCTAssertEqual(after, before)
    }

    @MainActor
    private func tap(_ element: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<5 where !element.isHittable { app.swipeUp() }
        XCTAssertTrue(element.waitForExistence(timeout: 12), app.debugDescription)
        element.tap()
    }

    private func downloadCounts(at address: URL) async throws -> [String: Int] {
        let (data, _) = try await URLSession.shared.data(from: address.appending(path: "_fixture/book-requests"))
        return try JSONDecoder().decode([String: Int].self, from: data)
    }
}
#endif
