import XCTest

#if os(iOS)
final class AudiobookNowPlayingUITests: XCTestCase {
    @MainActor
    func testUsesRealCoverAndAccessibleTransportOnTheActiveBook() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_AUDIOBOOK_FIXTURE_URL"],
              let url = URL(string: address), url.host == "127.0.0.1" else { throw XCTSkip("Run with the audiobook fixture.") }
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

        XCTAssertTrue(app.images["playback.audio.cover"].waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertEqual(app.staticTexts["playback.audio.title"].label, "The Evening Train")
        XCTAssertTrue(app.staticTexts["playback.audio.elapsed"].exists)
        XCTAssertTrue(app.staticTexts["playback.audio.remaining"].exists)
        let preview = XCTAttachment(screenshot: app.screenshot())
        preview.name = "Audiobook Now Playing"
        preview.lifetime = .keepAlways
        add(preview)
        let pause = app.buttons.matching(NSPredicate(format: "identifier == %@ AND label == %@",
            "playback.audio.transport.toggle", "Pause")).firstMatch
        XCTAssertTrue(pause.waitForExistence(timeout: 8), app.debugDescription)
        tap(pause, in: app)
        XCTAssertEqual(app.buttons["playback.audio.transport.toggle"].label, "Play")

        let seek = app.sliders["playback.audio.transport.position"]
        XCTAssertTrue(seek.waitForExistence(timeout: 8), app.debugDescription)
        seek.adjust(toNormalizedSliderPosition: 0.34)
        assertChapter("Night Journey", in: app)
        tap(app.buttons["playback.audio.transport.back"], in: app)
        assertChapter("Opening", in: app)
        XCTAssertEqual(app.buttons["playback.audio.transport.toggle"].label, "Play")
        tap(app.buttons["playback.audio.transport.forward"], in: app)
        assertChapter("Arrival", in: app)
        tap(app.buttons["playback.audio.controls"], in: app)
        XCTAssertTrue(app.buttons["playback.audio.savedPlaces"].waitForExistence(timeout: 8), app.debugDescription)
    }

    @MainActor
    private func assertChapter(_ title: String, in app: XCUIApplication) {
        let chapter = app.staticTexts.matching(NSPredicate(format: "identifier == %@ AND label == %@",
            "playback.audio.chapter.current", title)).firstMatch
        XCTAssertTrue(chapter.waitForExistence(timeout: 8), app.debugDescription)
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
