import XCTest

#if os(iOS)
final class AudiobookChapterUITests: XCTestCase {
    @MainActor
    func testStreamsAndUsesSavedAudiobookChaptersAfterTheServerGoesOffline() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_AUDIOBOOK_FIXTURE_URL"], let url = URL(string: address),
              url.host == "127.0.0.1" else { throw XCTSkip("Run with the loopback audiobook fixture.") }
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
        assertChapter("Opening", in: app)
        tap(app.buttons["playback.audio.chapter.next"], in: app)
        assertChapter("Night Journey", in: app)
        let previous = app.buttons["playback.audio.chapter.previous"]
        tap(previous, in: app)
        // If the runner crossed the restart threshold, the first tap restarts this chapter.
        if !chapter("Opening", in: app).waitForExistence(timeout: 1) { previous.tap() }
        assertChapter("Opening", in: app)
        tap(app.buttons["playback.timeline.open"], in: app)
        let conclusion = app.buttons["playback.timeline.chapter.2"]
        XCTAssertTrue(conclusion.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertTrue(conclusion.label.contains("Arrival"))
        tap(conclusion, in: app)
        assertChapter("Arrival", in: app)
        tap(app.buttons["playback-close"], in: app)

        tap(app.buttons["detail.download"], in: app)
        tap(app.buttons["Downloads"].firstMatch, in: app)
        let stored = app.buttons["downloads.item.fixture-audiobook"].firstMatch
        XCTAssertTrue(stored.waitForExistence(timeout: 20), app.debugDescription)
        let before = try await counts(at: url)
        XCTAssertGreaterThanOrEqual(before["chapterDetails", default: 0], 2)
        XCTAssertGreaterThanOrEqual(before["coverArtwork", default: 0], 2)
        XCTAssertEqual(before["downloads"], 1)
        let (_, response) = try await URLSession.shared.data(from: url.appending(path: "_fixture/offline"))
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)

        tap(stored, in: app)
        XCTAssertTrue(app.images["playback.audio.cover"].waitForExistence(timeout: 12), app.debugDescription)
        assertChapter("Opening", in: app)
        tap(app.buttons["playback.audio.chapter.next"], in: app)
        assertChapter("Night Journey", in: app)
        let after = try await counts(at: url)
        XCTAssertEqual(after, before)
        tap(app.buttons["playback-close"], in: app)
    }

    @MainActor
    private func assertChapter(_ title: String, in app: XCUIApplication) {
        let match = chapter(title, in: app)
        XCTAssertTrue(match.exists || match.waitForExistence(timeout: 15), app.debugDescription)
    }

    @MainActor
    private func chapter(_ title: String, in app: XCUIApplication) -> XCUIElement {
        app.staticTexts.matching(NSPredicate(format: "identifier == %@ AND label == %@",
            "playback.audio.chapter.current", title)).firstMatch
    }

    @MainActor
    private func tap(_ element: XCUIElement, in app: XCUIApplication) {
        if !element.isHittable {
            for _ in 0..<4 {
                if element.isHittable { break }
                app.swipeUp()
            }
            XCTAssertTrue(element.exists || element.waitForExistence(timeout: 12), app.debugDescription)
        }
        element.tap()
    }

    private func counts(at address: URL) async throws -> [String: Int] {
        let (data, _) = try await URLSession.shared.data(from: address.appending(path: "_fixture/requests"))
        return try JSONDecoder().decode([String: Int].self, from: data)
    }
}
#endif
