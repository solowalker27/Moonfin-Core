import XCTest

#if os(iOS)
final class AudiobookCSVExportUITests: XCTestCase {
    @MainActor
    func testOffersAllThreeNativeCSVExportsWithoutACompanion() throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_AUDIOBOOK_FIXTURE_URL"],
              let url = URL(string: address), url.host == "127.0.0.1" else { throw XCTSkip("Run with the audiobook fixture.") }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-alwaysAuthenticateSavedProfiles", "NO", "-resumePlayback", "NO"]
        app.launch()
        let addressField = app.textFields["login.address"]
        tap(addressField, in: app)
        addressField.typeText(address)
        let user = app.textFields["login.username"]
        tap(user, in: app)
        user.typeText("viewer")
        tap(app.buttons["login.signIn"], in: app)
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 12), app.debugDescription)
        tap(app.buttons["catalog.item.fixture-audiobook"].firstMatch, in: app)
        tap(app.buttons["detail.play"], in: app)
        tap(app.buttons["playback.audio.controls"], in: app)
        tap(app.buttons["playback.audio.savedPlaces"], in: app)

        tap(app.buttons["playback.audio.bookmark.add"], in: app)
        tap(app.buttons["playback.audio.note.add"], in: app)
        let editor = app.textViews["playback.audio.note.body"]
        tap(editor, in: app)
        editor.typeText("Thought, written offline")
        tap(app.buttons["playback.audio.note.save"], in: app)
        tap(app.buttons["playback.audio.export.menu"], in: app)
        XCTAssertTrue(app.buttons["playback.audio.export.bookmarks"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.buttons["playback.audio.export.notes"].exists, app.debugDescription)
        tap(app.buttons["playback.audio.export.all"], in: app)

        let exportedFile = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "The_Evening_Train_all_")).firstMatch
        XCTAssertTrue(exportedFile.waitForExistence(timeout: 12), app.debugDescription)
    }

    @MainActor
    private func tap(_ element: XCUIElement, in app: XCUIApplication) {
        if !element.isHittable {
            for _ in 0..<5 {
                if element.isHittable { break }
                app.swipeUp()
            }
            XCTAssertTrue(element.exists || element.waitForExistence(timeout: 12), app.debugDescription)
        }
        element.tap()
    }
}
#endif
