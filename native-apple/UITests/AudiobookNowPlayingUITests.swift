import XCTest

#if os(iOS)
final class AudiobookNowPlayingUITests: XCTestCase {
    @MainActor
    func testChapteredTrackFromAnExplicitMusicLibraryKeepsTheMusicTransport() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_CHAPTERED_MUSIC_URL"], let url = URL(string: address),
              url.host == "127.0.0.1" else { throw XCTSkip("Run with the chaptered Music fixture.") }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-alwaysAuthenticateSavedProfiles", "NO", "-resumePlayback", "NO",
                               "-audiobookDefaultSpeed", "2.0"]
        app.launch()
        let addressField = app.textFields["login.address"]
        tap(addressField, in: app)
        if !app.keyboards.firstMatch.waitForExistence(timeout: 3) { tap(addressField, in: app) }
        addressField.typeText(address)
        if environment["MOONFIN_CHAPTERED_MUSIC_PROVIDER"] == "emby" {
            tap(app.buttons["login.type"], in: app)
            tap(app.buttons["Emby"], in: app)
        }
        let username = app.textFields["login.username"]
        tap(username, in: app)
        username.typeText("viewer")
        tap(app.buttons["login.signIn"], in: app)
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 12), app.debugDescription)
        tap(app.buttons["catalog.item.fixture-audiobook"].firstMatch, in: app)
        tap(app.buttons["detail.play"], in: app)

        var ancestorRequests = 0
        for _ in 0..<60 {
            let (data, response) = try await URLSession.shared.data(from: url.appending(path: "_fixture/requests"))
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            ancestorRequests = try JSONDecoder().decode([String: Int].self, from: data)["ancestors"] ?? 0
            if ancestorRequests > 0 { break }
            try await Task.sleep(for: .milliseconds(250))
        }
        XCTAssertEqual(ancestorRequests, 1, "The playback session must consult its authenticated library.")
        XCTAssertTrue(app.staticTexts["playback.audio.chapter.current"].waitForExistence(timeout: 30), app.debugDescription)
        XCTAssertEqual(app.staticTexts["playback.audio.title"].label, "The Music Fixture")
        let trailing = app.staticTexts["playback.music.trailingTime"]
        XCTAssertTrue(trailing.exists, app.debugDescription)
        XCTAssertEqual(trailing.label, "2:30")
        XCTAssertFalse(app.buttons["playback.audio.controls"].exists)
        XCTAssertFalse(app.staticTexts["playback.audio.remaining"].exists)
        let speed = app.buttons["playback.music.speed"]
        XCTAssertTrue(speed.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(speed.value as? String, "1×", "The saved 2× audiobook speed must stay scoped to audiobooks.")
        XCTAssertTrue(app.buttons["playback.audio.chapter.next"].exists)
    }

    @MainActor
    func testMusicTimeDisplayChangesTheTrailingLabelOnTheActualPlayer() throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_MUSIC_TIME_FIXTURE_URL"],
              let url = URL(string: address), url.host == "127.0.0.1" else {
            throw XCTSkip("Run with the loopback music time fixture.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-alwaysAuthenticateSavedProfiles", "NO", "-resumePlayback", "NO"]
        app.launch()
        for (field, value) in [(app.textFields["login.address"], address), (app.textFields["login.username"], "viewer")] {
            tap(field, in: app)
            field.typeText(value)
        }
        tap(app.buttons["login.signIn"], in: app)
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 12), app.debugDescription)

        func playMusic() {
            let play = app.buttons["detail.play"]
            if !play.exists { tap(app.buttons["catalog.item.fixture-audiobook"].firstMatch, in: app) }
            tap(play, in: app)
            XCTAssertTrue(app.staticTexts["playback.audio.title"].waitForExistence(timeout: 10), app.debugDescription)
            XCTAssertEqual(app.staticTexts["playback.audio.title"].label, "The Music Fixture")
            XCTAssertTrue(app.sliders["playback.audio.transport.position"].waitForExistence(timeout: 8))
            XCTAssertFalse(app.buttons["playback.audio.controls"].exists)
        }

        let trailing = app.staticTexts["playback.music.trailingTime"]
        playMusic()
        XCTAssertTrue(trailing.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(trailing.label, "2:30")
        tap(app.buttons["playback-close"], in: app)

        func tab(_ title: String, symbol: String) -> XCUIElement {
            let bottomTab = app.tabBars.buttons[title].firstMatch
            if bottomTab.exists { return bottomTab }
            return app.buttons.matching(NSPredicate(format: "identifier == %@ AND label == %@", symbol, title)).firstMatch
        }

        func select(_ value: String) {
            tap(tab("Settings", symbol: "gearshape"), in: app)
            let search = app.searchFields.firstMatch
            tap(search, in: app)
            search.typeText("music playback time")
            tap(app.buttons["settings.search.result.music-playback-time"].firstMatch, in: app)
            XCTAssertTrue(app.navigationBars["Playback"].waitForExistence(timeout: 8), app.debugDescription)
            tap(app.descendants(matching: .any)["settings.playback.musicTime"].firstMatch, in: app)
            tap(app.buttons[value].firstMatch, in: app)
            tap(app.navigationBars["Playback"].buttons.firstMatch, in: app)
            tap(tab("Home", symbol: "house"), in: app)
        }

        select("Time remaining")
        playMusic()
        XCTAssertTrue(trailing.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(trailing.label.hasPrefix("-"), trailing.label)
        tap(app.buttons["playback-close"], in: app)

        select("Ends at")
        playMusic()
        XCTAssertTrue(trailing.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(trailing.label.hasPrefix("Ends at "), trailing.label)
        let originalEnd = trailing.label
        let speed = app.buttons["playback.music.speed"]
        tap(speed, in: app)
        tap(app.buttons["2×"].firstMatch, in: app)
        let newEnd = app.staticTexts.matching(NSPredicate(format: "identifier == %@ AND label != %@",
            "playback.music.trailingTime", originalEnd)).firstMatch
        XCTAssertTrue(newEnd.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(newEnd.label.hasPrefix("Ends at "), newEnd.label)
        XCTAssertEqual(speed.value as? String, "2×")
        let preview = XCTAttachment(screenshot: app.screenshot())
        preview.name = "Music playback estimated finish"
        preview.lifetime = .keepAlways
        add(preview)
    }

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
