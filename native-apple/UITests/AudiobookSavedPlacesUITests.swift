import XCTest

#if os(iOS)
final class AudiobookSavedPlacesUITests: XCTestCase {
    @MainActor
    func testSavesOfflinePlacesAndSyncsLaterOnTheSameProfile() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_AUDIOBOOK_FIXTURE_URL"],
              let url = URL(string: address), url.host == "127.0.0.1" else { throw XCTSkip("Run with the saved-places audiobook fixture.") }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-alwaysAuthenticateSavedProfiles", "NO", "-resumePlayback", "NO"]
        app.launch()
        let addressField = app.textFields["login.address"]
        tap(addressField, in: app)
        addressField.typeText(address)
        if environment["MOONFIN_AUDIOBOOK_FIXTURE_PROVIDER"] == "emby" {
            tap(app.buttons["login.type"], in: app)
            tap(app.buttons["Emby"], in: app)
        }
        let user = app.textFields["login.username"]
        tap(user, in: app)
        user.typeText("viewer")
        tap(app.buttons["login.signIn"], in: app)
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 12), app.debugDescription)
        tap(app.buttons["catalog.item.fixture-audiobook"].firstMatch, in: app)
        tap(app.buttons["detail.play"], in: app)

        try await configure("places-offline", at: url)
        openSavedPlaces(in: app)
        tap(app.buttons["playback.audio.bookmark.add"], in: app)
        let savedBookmark = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "playback.audio.bookmark.jump.")).firstMatch
        XCTAssertTrue(savedBookmark.waitForExistence(timeout: 5), app.debugDescription)
        tap(app.buttons["playback.audio.note.add"], in: app)
        let editor = app.textViews["playback.audio.note.body"]
        tap(editor, in: app)
        editor.typeText("Thought saved offline")
        tap(app.buttons["playback.audio.note.save"], in: app)
        let savedNote = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "playback.audio.note.jump.")).firstMatch
        XCTAssertTrue(savedNote.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(savedNote.label.contains("Thought saved offline"))
        let offline = try await remotePlaces(at: url)
        XCTAssertTrue(offline.bookmarks.isEmpty)
        XCTAssertTrue(offline.notes.isEmpty)

        tap(app.buttons["playback.audio.places.done"], in: app)
        try await configure("places-online", at: url)
        openSavedPlaces(in: app)
        var synced = try await remotePlaces(at: url)
        for _ in 0..<40 where synced.bookmarks.count != 1 || synced.notes.count != 1 {
            try await Task.sleep(for: .milliseconds(150))
            synced = try await remotePlaces(at: url)
        }
        XCTAssertEqual(synced.bookmarks.count, 1)
        XCTAssertEqual(synced.notes.map(\.body), ["Thought saved offline"])
        tap(savedNote, in: app)
        XCTAssertTrue(app.buttons["playback.audio.controls"].waitForExistence(timeout: 8), app.debugDescription)
    }

    private struct Places: Decodable {
        struct Bookmark: Decodable { let positionMs: Int }
        struct Note: Decodable { let body: String }
        let bookmarks: [Bookmark]
        let notes: [Note]
    }

    private func configure(_ endpoint: String, at url: URL) async throws {
        let (_, response) = try await URLSession.shared.data(from: url.appending(path: "_fixture").appending(path: endpoint))
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
    }

    private func remotePlaces(at url: URL) async throws -> Places {
        let (data, _) = try await URLSession.shared.data(from: url.appending(path: "_fixture/places"))
        return try JSONDecoder().decode(Places.self, from: data)
    }

    @MainActor
    private func openSavedPlaces(in app: XCUIApplication) {
        tap(app.buttons["playback.audio.controls"], in: app)
        tap(app.buttons["playback.audio.savedPlaces"], in: app)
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
