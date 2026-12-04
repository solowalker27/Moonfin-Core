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
    private func openFixtureTitle(style: String? = nil) throws -> XCUIApplication {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_NATIVE_TRACK_FIXTURE_URL"],
              let url = URL(string: address), url.host() == "127.0.0.1" else {
            throw XCTSkip("Run with the local multitrack fixture.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime"]
        app.launch()
        for (field, value) in [(app.textFields["login.address"], address), (app.textFields["login.username"], "viewer")] {
            for _ in 0..<12 where !field.isHittable { app.swipeUp() }
            tap(field, in: app)
            field.typeText(value)
        }
        tap(app.buttons["login.signIn"], in: app)
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 10))
        if let style {
            tap(destination("Settings", in: app), in: app)
            tap(app.descendants(matching: .any)["settings.detailStyle"].firstMatch, in: app)
            tap(app.buttons["settings.detailStyle.style.\(style)"], in: app)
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
