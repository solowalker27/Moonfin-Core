import Foundation
import XCTest

#if os(iOS)
final class NativeMediaTrackUITests: XCTestCase {
    @MainActor
    func testChoosesTracksFromNativePlayerMenus() throws {
        let app = try openFixtureTitle()
        tap(app.buttons["detail.play"], in: app)

        let audio = app.buttons["playback.audioTracks"]
        XCTAssertTrue(audio.waitForExistence(timeout: 12))
        audio.tap()
        let japanese = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", "Japanese")).firstMatch
        XCTAssertTrue(japanese.waitForExistence(timeout: 6))
        japanese.tap()
        XCTAssertTrue(awaitSelection(on: audio, containing: "Japanese"))

        let subtitle = app.buttons["playback.externalSubtitles"]
        XCTAssertTrue(subtitle.waitForExistence(timeout: 8))
        subtitle.tap()
        let french = app.buttons["French"]
        XCTAssertTrue(french.waitForExistence(timeout: 6))
        french.tap()
        XCTAssertTrue(awaitSelection(on: subtitle, containing: "French"))
        subtitle.tap()
        app.buttons["Off"].tap()
        XCTAssertTrue(awaitSelection(on: subtitle, containing: "Off"))
        XCTAssertTrue(app.buttons["playback-close"].exists)
    }

    @MainActor
    func testPlaybackInfoDistinguishesTheJellyfinServerStreamFromOfferedCodecs() async throws {
        guard ProcessInfo.processInfo.environment["MOONFIN_PLAYBACK_INFO_FIXTURE"] == "1",
              let address = ProcessInfo.processInfo.environment["MOONFIN_NATIVE_TRACK_FIXTURE_URL"],
              let fixture = URL(string: address), fixture.host() == "127.0.0.1" else {
            throw XCTSkip("Run with the local Jellyfin playback information fixture enabled.")
        }
        let app = try openFixtureTitle()
        tap(app.buttons["detail.play"], in: app)
        let info = app.buttons["playback.information.open"]
        if !info.waitForExistence(timeout: 3) || !info.isHittable {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        }
        tap(info, in: app)
        XCTAssertTrue(app.navigationBars["Playback Info"].waitForExistence(timeout: 8))
        let rows = app.descendants(matching: .any)
        let method = rows["playback.information.method"].firstMatch
        XCTAssertTrue(method.waitForExistence(timeout: 8))
        XCTAssertEqual(method.value as? String, "Server Stream", "A Jellyfin HLS route does not prove that either track was encoded.")
        let offeredVideo = rows["playback.information.outputVideoCodec"].firstMatch
        let offeredAudio = rows["playback.information.outputAudioCodec"].firstMatch
        for _ in 0..<4 where !offeredAudio.exists { app.swipeUp() }
        XCTAssertEqual(offeredVideo.label, "Offered Video Codecs")
        XCTAssertEqual(offeredVideo.value as? String, "H.264, HEVC")
        XCTAssertEqual(offeredAudio.label, "Offered Audio Codecs")
        XCTAssertEqual(offeredAudio.value as? String, "Dolby Digital Plus, AAC")
        XCTAssertFalse(rows["playback.information.observedVideoCodec"].exists)
        XCTAssertFalse(rows["playback.information.observedAudioCodec"].exists)

        struct Receipt: Decodable {
            let manifestReads: Int
            let sessionReads: Int
        }
        let (data, response) = try await URLSession.shared.data(from: fixture.appendingPathComponent("fixture/playback-information"))
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        let receipt = try JSONDecoder().decode(Receipt.self, from: data)
        XCTAssertGreaterThan(receipt.manifestReads, 0)
        XCTAssertEqual(receipt.sessionReads, 0)
        app.buttons["Done"].tap()
        XCTAssertTrue(app.navigationBars["Playback Info"].waitForNonExistence(timeout: 8))
    }

    @MainActor
    func testPremiereShowsAuthenticatedVersionDetailsAndPlaysTheSelectedSource() throws {
        guard ProcessInfo.processInfo.environment["MOONFIN_PREMIERE_MEDIA_FIXTURE"] == "1" else {
            throw XCTSkip("Run with the local Premiere media fixture enabled.")
        }
        let app = try openFixtureTitle(style: "premiere")
        let critics = app.descendants(matching: .any)["detail.premiere.rating.critics"].firstMatch
        XCTAssertTrue(critics.waitForExistence(timeout: 10))
        XCTAssertEqual(critics.value as? String, "82%")

        let version = app.descendants(matching: .any)["detail.premiere.version"].firstMatch
        XCTAssertTrue(app.staticTexts["Standard English"].waitForExistence(timeout: 10))
        tap(version, in: app)
        tap(app.buttons["Alternate"], in: app)
        XCTAssertTrue(app.staticTexts["Alternate Japanese"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["Standard English"].exists)
        XCTAssertTrue(app.descendants(matching: .any)["detail.premiere.tracks"].firstMatch.exists)
        XCTAssertTrue(app.descendants(matching: .any)["detail.premiere.file"].firstMatch.exists)

        let play = app.buttons["detail.play"]
        for _ in 0..<6 where !play.isHittable { app.swipeDown() }
        tap(play, in: app)
        XCTAssertTrue(app.buttons["playback.audioTracks"].waitForExistence(timeout: 12))
        tap(app.buttons["playback-close"], in: app)
        XCTAssertTrue(app.staticTexts["Alternate Japanese"].exists)
    }

    @MainActor
    func testPremiereChoosesSourceSpecificTracksAndPlaysOffOrAnExplicitSubtitle() throws {
        guard ProcessInfo.processInfo.environment["MOONFIN_PREMIERE_TRACK_CHOICES_FIXTURE"] == "1" else {
            throw XCTSkip("Run with the local Premiere track-choices fixture enabled.")
        }
        let app = try openFixtureTitle(style: "premiere")
        let version = app.descendants(matching: .any)["detail.premiere.version"].firstMatch
        let audio = app.descendants(matching: .any)["detail.premiere.audio"].firstMatch
        let subtitles = app.descendants(matching: .any)["detail.premiere.subtitles"].firstMatch

        choose("Alternate", from: version, in: app)
        choose("Alternate Japanese", from: audio, in: app)
        choose("French Captions", from: subtitles, in: app)
        XCTAssertTrue(awaitSelection(on: audio, containing: "Alternate Japanese"))
        XCTAssertTrue(awaitSelection(on: subtitles, containing: "French Captions"))

        choose("Standard", from: version, in: app)
        XCTAssertTrue(awaitSelection(on: audio, containing: "Automatic"))
        XCTAssertTrue(awaitSelection(on: subtitles, containing: "Automatic"))
        choose("Alternate", from: version, in: app)
        XCTAssertTrue(awaitSelection(on: audio, containing: "Automatic"))
        XCTAssertTrue(awaitSelection(on: subtitles, containing: "Automatic"))

        choose("Alternate Japanese", from: audio, in: app)
        choose("Off", from: subtitles, in: app)
        XCTAssertTrue(awaitSelection(on: subtitles, containing: "Off"))
        playAndCloseFromPremiere(in: app)

        choose("Automatic", from: audio, in: app)
        choose("French Captions", from: subtitles, in: app)
        playAndCloseFromPremiere(in: app)
        XCTAssertTrue(awaitSelection(on: version, containing: "Alternate"))
        XCTAssertTrue(awaitSelection(on: subtitles, containing: "French Captions"))
    }

    @MainActor
    func testChapterStartsSelectedVersionAtTheOriginalEDLBoundary() async throws {
        guard ProcessInfo.processInfo.environment["MOONFIN_TITLE_CHAPTERS_FIXTURE"] == "1",
              let address = ProcessInfo.processInfo.environment["MOONFIN_NATIVE_TRACK_FIXTURE_URL"],
              let url = URL(string: address), url.host() == "127.0.0.1" else {
            throw XCTSkip("Run with the local title chapters fixture enabled.")
        }
        let app = try openFixtureTitle(style: "modern", resumeRewind: "5 seconds")
        let chapters = app.buttons["detail.tabs.chapters"]
        tap(chapters, in: app)
        XCTAssertTrue(app.buttons["Standard Opening"].waitForExistence(timeout: 8))
        XCTAssertEqual(app.buttons["detail.play"].label, "Resume")
        XCTAssertFalse(app.buttons["Inside the Edit"].exists)

        let version = app.descendants(matching: .any)["detail.version"].firstMatch
        choose("Alternate", from: version, in: app)
        XCTAssertFalse(app.buttons["Standard Opening"].exists)
        tap(app.buttons["Inside the Edit"], in: app)
        XCTAssertTrue(app.buttons["playback-close"].waitForExistence(timeout: 12))

        let result = try await chapterReport(from: url)
        let playing = try XCTUnwrap(result.startReports.first)
        XCTAssertEqual(playing.source, "33333333333333333333333333333333")
        XCTAssertEqual(result.edlSources, ["33333333333333333333333333333333"])
        let position = try XCTUnwrap(playing.position)
        XCTAssertTrue((239_000_000..<260_000_000).contains(position),
                      "Expected playback to start at the edited boundary at 24 seconds, received \(position) ticks.")
        tap(app.buttons["playback-close"], in: app)
    }

    private struct ChapterReport: Decodable {
        struct Start: Decodable {
            let source: String?
            let position: Int64?
        }

        let startReports: [Start]
        let edlSources: [String]
    }

    private func chapterReport(from url: URL) async throws -> ChapterReport {
        let deadline = ContinuousClock.now + .seconds(10)
        repeat {
            let (data, _) = try await URLSession.shared.data(from: url.appending(path: "fixture/title-chapters"))
            let report = try JSONDecoder().decode(ChapterReport.self, from: data)
            if !report.startReports.isEmpty { return report }
            try await Task.sleep(for: .milliseconds(100))
        } while ContinuousClock.now < deadline
        return try XCTUnwrap(nil as ChapterReport?, "The local fixture never received playback start.")
    }

    @MainActor
    private func choose(_ title: String, from picker: XCUIElement, in app: XCUIApplication) {
        tap(picker, in: app)
        let option = app.buttons[title].firstMatch
        XCTAssertTrue(option.waitForExistence(timeout: 8))
        option.tap()
    }

    @MainActor
    private func playAndCloseFromPremiere(in app: XCUIApplication) {
        let play = app.buttons["detail.play"]
        for _ in 0..<6 where !play.isHittable { app.swipeDown() }
        tap(play, in: app)
        XCTAssertTrue(app.buttons["playback.timeline.open"].waitForExistence(timeout: 12))
        tap(app.buttons["playback-close"], in: app)
    }

    @MainActor
    private func openFixtureTitle(style: String? = nil, resumeRewind: String? = nil) throws -> XCUIApplication {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_NATIVE_TRACK_FIXTURE_URL"],
              let url = URL(string: address), url.host() == "127.0.0.1" else {
            throw XCTSkip("Run with the local multitrack fixture.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime"]
        if resumeRewind != nil {
            app.launchArguments += ["-resumePlayback", "YES", "-applyEDL", "YES", "-maximumBitrate", "0"]
        }
        app.launch()
        for (field, value) in [(app.textFields["login.address"], address), (app.textFields["login.username"], "viewer")] {
            for _ in 0..<18 where !field.exists || !field.isHittable { app.swipeUp() }
            tap(field, in: app)
            field.typeText(value)
        }
        tap(app.buttons["login.signIn"], in: app)
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 10))
        if let style {
            tap(destination("Settings", in: app), in: app)
            tap(app.descendants(matching: .any)["settings.detailStyle"].firstMatch, in: app)
            tap(app.buttons["settings.detailStyle.style.\(style)"], in: app)
            if let resumeRewind {
                tap(app.navigationBars["Detail Style"].buttons.firstMatch, in: app)
                let rewind = app.descendants(matching: .any)["settings.playback.resumeRewind"].firstMatch
                choose(resumeRewind, from: rewind, in: app)
                XCTAssertTrue(awaitSelection(on: rewind, containing: resumeRewind))
            }
        }
        tap(destination("Search", in: app), in: app)
        let search = app.searchFields.firstMatch
        tap(search, in: app)
        search.typeText("Native Track Fixture")
        tap(app.buttons["catalog.item.11111111111111111111111111111111"], in: app)
        return app
    }

    @MainActor
    private func destination(_ title: String, in app: XCUIApplication) -> XCUIElement {
        let tab = app.tabBars.buttons[title].firstMatch
        if tab.exists { return tab }
        let button = app.buttons[title].firstMatch
        if !button.exists {
            let sidebar = app.buttons["Show Sidebar"].firstMatch
            if sidebar.isHittable { sidebar.tap() }
        }
        return button
    }

    @MainActor
    private func tap(_ element: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<5 where !element.isHittable { app.swipeUp() }
        XCTAssertTrue(element.waitForExistence(timeout: 10), element.debugDescription)
        element.tap()
    }

    @MainActor
    private func awaitSelection(on element: XCUIElement, containing value: String) -> Bool {
        let currentSelection = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label ENDSWITH[c] %@ OR value CONTAINS[c] %@", value, value),
            object: element
        )
        return XCTWaiter.wait(for: [currentSelection], timeout: 6) == .completed
    }
}
#endif
