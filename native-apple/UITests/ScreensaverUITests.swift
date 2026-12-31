import XCTest

#if os(iOS)
final class ScreensaverUITests: XCTestCase {
    // test/ui/screensaver_settings_screen_test.dart
    func testPreviewDismissesBackToTheSameSettings() {
        continueAfterFailure = false
        let app = openSettings()
        let preview = app.buttons["screensaver.preview"]
        tap(preview, in: app)
        let saver = app.buttons["screensaver.dismiss"]
        XCTAssertTrue(saver.waitForExistence(timeout: 8), app.debugDescription)
        saver.tap()
        XCTAssertTrue(saver.waitForNonExistence(timeout: 8))
        XCTAssertTrue(app.navigationBars["Screensaver"].exists)
        XCTAssertTrue(preview.isHittable)
    }

    // Flutter shows Position for a stationary component and remembers it when switching modes.
    func testPositionIsOnlyAvailableForAStationaryComponent() {
        continueAfterFailure = false
        let app = openSettings()
        choose("Moonfin Logo", from: "Component", in: app)
        choose("Fast", from: "Movement", in: app)
        XCTAssertTrue(picker("Size", in: app).exists)
        XCTAssertFalse(picker("Position", in: app).exists)

        choose("Stationary", from: "Movement", in: app)
        choose("Top Left", from: "Position", in: app)
        choose("Moderate", from: "Movement", in: app)
        XCTAssertFalse(picker("Position", in: app).exists)
        choose("Stationary", from: "Movement", in: app)
        XCTAssertEqual(picker("Position", in: app).value as? String, "Top Left")

        choose("None", from: "Component", in: app)
        for label in ["Movement", "Position", "Size"] {
            XCTAssertFalse(picker(label, in: app).exists)
        }
    }

    // The Flutter Runner stays centered in stationary mode and is contained by the fullscreen preview.
    func testRunnerPreviewUsesTheStationaryAnchorAndDismissesWithASwipe() {
        continueAfterFailure = false
        let app = openSettings()
        choose("Runner", from: "Component", in: app)
        choose("Stationary", from: "Movement", in: app)
        choose("Center", from: "Position", in: app)

        let preview = app.buttons["screensaver.preview"]
        for _ in 0..<4 where !preview.isHittable { app.swipeDown() }
        tap(preview, in: app)
        let saver = app.buttons["screensaver.dismiss"]
        let runner = app.descendants(matching: .any)["screensaver.runner"].firstMatch
        XCTAssertTrue(runner.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(runner.label, "Runner")
        XCTAssertEqual(runner.frame.midX, saver.frame.midX, accuracy: 10)
        XCTAssertEqual(runner.frame.midY, saver.frame.midY, accuracy: 10)
        XCTAssertTrue(saver.frame.contains(runner.frame))

        saver.swipeRight()
        XCTAssertTrue(saver.waitForNonExistence(timeout: 8))
        XCTAssertTrue(preview.isHittable)

        choose("Fast", from: "Movement", in: app)
        for _ in 0..<4 where !preview.isHittable { app.swipeDown() }
        tap(preview, in: app)
        XCTAssertTrue(runner.waitForExistence(timeout: 8))
        XCTAssertTrue(saver.frame.contains(runner.frame))
        saver.tap()
        XCTAssertTrue(saver.waitForNonExistence(timeout: 8))
    }

    private func openSettings() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--demo"]
        app.launch()

        let settings = app.tabBars.buttons["Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 8), app.debugDescription)
        settings.tap()
        let link = app.descendants(matching: .any)["settings.screensaver"].firstMatch
        for _ in 0..<4 where !link.isHittable { app.swipeUp() }
        XCTAssertTrue(link.isHittable, app.debugDescription)
        link.tap()
        return app
    }

    private func choose(_ option: String, from label: String, in app: XCUIApplication) {
        tap(picker(label, in: app), in: app)
        let value = app.buttons[option].firstMatch
        XCTAssertTrue(value.waitForExistence(timeout: 8), app.debugDescription)
        value.tap()
    }

    private func picker(_ label: String, in app: XCUIApplication) -> XCUIElement {
        // System menus may combine the setting's label and its current value in one accessibility label.
        app.buttons.matching(NSPredicate(format: "label == %@ OR label BEGINSWITH %@", label, label + ",")).firstMatch
    }

    private func tap(_ control: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<4 where !control.isHittable { app.swipeUp() }
        XCTAssertTrue(control.isHittable, app.debugDescription)
        control.tap()
    }
}
#elseif os(tvOS)
final class ScreensaverUITests: XCTestCase {
    func testStationaryRunnerPreviewReturnsToSettingsWithTheSiriRemote() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--demo", "-screensaver.backdrop", "Black", "-screensaver.component", "Runner",
                               "-screensaver.movement", "Stationary", "-screensaver.position", "Center"]
        app.launch()

        openTVScreensaverSettings(in: app)
        let remote = XCUIRemote.shared
        let preview = element("screensaver.preview", in: app)
        XCTAssertTrue(preview.waitForExistence(timeout: 8), app.debugDescription)
        let previewRow = app.cells.containing(.button, identifier: "screensaver.preview").firstMatch
        for _ in 0..<4 {
            if hasFocus(preview, or: previewRow) { break }
            remote.press(.up)
        }
        XCTAssertTrue(hasFocus(preview, or: previewRow), app.debugDescription)
        remote.press(.select)

        let runner = element("screensaver.runner", in: app)
        let dismiss = element("screensaver.dismiss", in: app)
        XCTAssertTrue(runner.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(runner.frame.midX, dismiss.frame.midX, accuracy: 18)
        XCTAssertEqual(runner.frame.midY, dismiss.frame.midY, accuracy: 18)
        remote.press(.menu)
        XCTAssertTrue(dismiss.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(preview.waitForExistence(timeout: 8), app.debugDescription)
    }

    func testSelectsTVSleepAfterWithTheSiriRemoteAndRetainsTheSetting() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--demo"]
        app.launch()
        openTVScreensaverSettings(in: app)
        let picker = element("screensaver.sleepAfterIdle", in: app)
        let row = app.cells.containing(.any, identifier: "screensaver.sleepAfterIdle").firstMatch
        XCTAssertTrue(picker.waitForExistence(timeout: 8), app.debugDescription)
        let remote = XCUIRemote.shared
        for _ in 0..<10 where !hasFocus(picker, or: row) { remote.press(.down) }
        XCTAssertTrue(hasFocus(picker, or: row), app.debugDescription)
        remote.press(.select)
        let off = element("screensaver.sleepAfterIdle.0", in: app)
        let offRow = app.cells.containing(.button, identifier: "screensaver.sleepAfterIdle.0").firstMatch
        let fifteen = element("screensaver.sleepAfterIdle.15", in: app)
        let fifteenRow = app.cells.containing(.button, identifier: "screensaver.sleepAfterIdle.15").firstMatch
        XCTAssertTrue(fifteen.waitForExistence(timeout: 8), app.debugDescription)
        for _ in 0..<5 where !hasFocus(fifteen, or: fifteenRow) { remote.press(.down) }
        XCTAssertTrue(hasFocus(fifteen, or: fifteenRow), app.debugDescription)
        remote.press(.select)
        XCTAssertTrue(fifteen.isSelected || fifteenRow.isSelected, app.debugDescription)

        app.terminate()
        app.launch()
        openTVScreensaverSettings(in: app)
        for _ in 0..<10 where !hasFocus(picker, or: row) { remote.press(.down) }
        XCTAssertTrue(hasFocus(picker, or: row), app.debugDescription)
        remote.press(.select)
        XCTAssertTrue(fifteen.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(fifteen.isSelected || fifteenRow.isSelected, app.debugDescription)
        for _ in 0..<5 where !hasFocus(off, or: offRow) { remote.press(.up) }
        XCTAssertTrue(hasFocus(off, or: offRow), app.debugDescription)
        remote.press(.select)
        XCTAssertTrue(off.isSelected || offRow.isSelected, app.debugDescription)
    }

    // Flutter screensaver_settings_screen.dart presents the viewer's actual genres as a multi-select.
    @MainActor
    func testStockJellyfinSiriScreensaverGenreChoicesFilterExactPreviewArtwork() async throws {
        struct Stock: Decodable {
            struct Film: Decodable {
                let id: String
                let tag: String
            }
            let genres: [String: String]
            let excluded: Film
            let survivor: Film
            let legacy: Film
            let peer: Film
        }
        struct Receipt: Decodable {
            struct Genres: Decodable {
                let authorized: Bool
                let status: Int
                let stockNames: [String]
                let visibleNames: [String]
            }
            struct Artwork: Decodable {
                let item: String
                let tag: String?
                let authorized: Bool
                let status: Int
            }
            let genres: [Genres]
            let watchedArtwork: [Artwork]
            let writes: [String]
            let transport: [String]
        }

        let environment = ProcessInfo.processInfo.environment
        let prefix = "MOONFIN_TV_SCREENSAVER_GENRES_"
        guard let raw = environment[prefix + "URL"], let address = URL(string: raw), address.host() == "127.0.0.1",
              let key = environment[prefix + "KEY"], let fixture = environment[prefix + "STOCK"] else {
            throw XCTSkip("Run the stock Apple TV Jellyfin screensaver genre fixture.")
        }
        continueAfterFailure = false
        let stock = try JSONDecoder().decode(Stock.self, from: Data(fixture.utf8))
        func receipt(_ mode: String? = nil) async throws -> Receipt {
            var request = URLRequest(url: address.appending(path: mode.map { "fixture/" + $0 } ?? "fixture/state"))
            if mode != nil { request.httpMethod = "POST" }
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }
        func observe(_ message: String, until ready: (Receipt) -> Bool) async throws -> Receipt {
            let deadline = ContinuousClock.now + .seconds(12)
            var state = try await receipt()
            while !ready(state), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(100))
                state = try await receipt()
            }
            XCTAssertTrue(ready(state), message)
            return state
        }

        let app = XCUIApplication()
        app.launch()
        defer { app.terminate() }
        let remote = XCUIRemote.shared
        let screensaver = app.navigationBars["Screensaver"].firstMatch
        let artworkFilters = app.navigationBars["Artwork Filters"].firstMatch
        let picker = app.navigationBars["Excluded Genres"].firstMatch
        let preview = element("screensaver.preview", in: app)
        let artwork = element("screensaver.artworkFilters", in: app)
        let exclusions = element("screensaver.excludedGenres", in: app)
        let apply = element("screensaver.genre.apply", in: app)
        let unavailable = element("screensaver.genre.error", in: app)
        let dismissPreview = element("screensaver.dismiss", in: app)
        let excludedGenre = "Sharp, Dread"
        let allowedGenre = "Sharp"
        let legacyGenre = "Archive Noir"
        let peerGenre = "Private Glade"
        let excludedChoice = element("screensaver.genre." + (try XCTUnwrap(stock.genres[excludedGenre])), in: app)
        let allowedChoice = element("screensaver.genre." + (try XCTUnwrap(stock.genres[allowedGenre])), in: app)

        func row(_ item: XCUIElement) -> XCUIElement { app.cells.containing(.any, identifier: item.identifier).firstMatch }
        func focused(_ item: XCUIElement) -> Bool { hasFocus(item, or: row(item)) || hasFocus(item) }
        func focus(_ item: XCUIElement, _ direction: XCUIRemote.Button, moves: Int = 12) {
            for _ in 0..<moves where !focused(item) { remote.press(direction) }
            XCTAssertTrue(focused(item), app.debugDescription)
        }
        func waitUntilFocused(_ item: XCUIElement) async throws {
            let deadline = ContinuousClock.now + .seconds(8)
            while !focused(item), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(120)) }
            XCTAssertTrue(focused(item), app.debugDescription)
        }
        func openPicker() async throws {
            try await waitUntilFocused(exclusions)
            remote.press(.select)
            XCTAssertTrue(picker.waitForExistence(timeout: 8), app.debugDescription)
        }
        func verifyChoices() {
            XCTAssertTrue(excludedChoice.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertEqual(excludedChoice.label, excludedGenre)
            XCTAssertTrue(allowedChoice.exists, app.debugDescription)
            XCTAssertEqual(allowedChoice.label, allowedGenre)
            XCTAssertFalse(app.buttons[legacyGenre].firstMatch.exists || app.buttons[peerGenre].firstMatch.exists)
        }

        openTVScreensaverSettings(in: app, maximumSettingsRows: 34)
        XCTAssertTrue(screensaver.waitForExistence(timeout: 8), app.debugDescription)
        focus(artwork, .down)
        remote.press(.select)
        XCTAssertTrue(artworkFilters.waitForExistence(timeout: 8), app.debugDescription)
        focus(exclusions, .down)
        try await openPicker()
        verifyChoices()
        XCTAssertFalse(excludedChoice.isSelected)
        focus(excludedChoice, .down)
        remote.press(.select)
        XCTAssertTrue(excludedChoice.isSelected)
        remote.press(.menu)
        XCTAssertTrue(picker.waitForNonExistence(timeout: 8) && artworkFilters.exists, app.debugDescription)

        _ = try await receipt("deny")
        try await openPicker()
        XCTAssertTrue(unavailable.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(excludedChoice.exists)
        XCTAssertFalse(apply.exists)
        let refused = try await observe("The unavailable stock directory belongs to the exact signed-in viewer.") {
            $0.genres.contains { $0.authorized && $0.status == 403 }
        }
        XCTAssertTrue(refused.writes.isEmpty && refused.transport.isEmpty)
        remote.press(.menu)
        XCTAssertTrue(picker.waitForNonExistence(timeout: 8) && artworkFilters.exists, app.debugDescription)

        _ = try await receipt("partial")
        try await openPicker()
        verifyChoices()
        XCTAssertFalse(excludedChoice.isSelected, "The previous Menu must discard the uncommitted draft.")
        focus(excludedChoice, .down)
        remote.press(.select)
        XCTAssertTrue(excludedChoice.isSelected)
        focus(apply, .down)
        remote.press(.select)
        XCTAssertTrue(picker.waitForNonExistence(timeout: 8) && artworkFilters.exists, app.debugDescription)
        try await openPicker()
        verifyChoices()
        XCTAssertTrue(excludedChoice.isSelected)
        XCTAssertFalse(allowedChoice.isSelected)
        let listed = try await observe("The visible choices came from authorized stock Movie and Series genres.") {
            $0.genres.contains {
                $0.authorized && $0.status == 200 && Set($0.stockNames) == [excludedGenre, allowedGenre, legacyGenre]
                    && Set($0.visibleNames) == [excludedGenre, allowedGenre]
            }
        }
        XCTAssertTrue(listed.writes.isEmpty && listed.transport.isEmpty)
        remote.press(.menu)
        XCTAssertTrue(picker.waitForNonExistence(timeout: 8) && artworkFilters.exists, app.debugDescription)
        try await waitUntilFocused(exclusions)
        remote.press(.menu)
        XCTAssertTrue(artworkFilters.waitForNonExistence(timeout: 8) && screensaver.exists, app.debugDescription)

        focus(preview, .up)
        _ = try await receipt("watch-art")
        remote.press(.select)
        XCTAssertTrue(dismissPreview.waitForExistence(timeout: 8), app.debugDescription)
        _ = try await observe("Preview must display the actual tagged surviving Jellyfin stock artwork.") {
            $0.watchedArtwork.contains { $0.item == stock.survivor.id && $0.tag == stock.survivor.tag && $0.authorized && $0.status == 200 }
        }
        remote.press(.menu)
        XCTAssertTrue(dismissPreview.waitForNonExistence(timeout: 8) && screensaver.exists, app.debugDescription)
        let final = try await receipt()
        XCTAssertTrue(final.watchedArtwork.allSatisfy {
            $0.item == stock.survivor.id && $0.tag == stock.survivor.tag && $0.authorized && $0.status == 200
        })
        let excludedIDs = [stock.excluded.id, stock.legacy.id, stock.peer.id]
        XCTAssertFalse(final.watchedArtwork.contains { excludedIDs.contains($0.item) })
        XCTAssertTrue(final.writes.isEmpty && final.transport.isEmpty)
        print("Apple TV screensaver verified the exact comma-bearing exclusion and its eligible similar genre, pure Menu, authorized refusal, legacy preservation and real stock Preview artwork.")
    }

    private func openTVScreensaverSettings(in app: XCUIApplication, maximumSettingsRows: Int = 15) {
        let remote = XCUIRemote.shared
        let home = element("Home", in: app)
        let settings = element("Settings", in: app)
        XCTAssertTrue(home.waitForExistence(timeout: 8), app.debugDescription)
        for _ in 0..<5 where !hasFocus(home) && !hasFocus(settings) { remote.press(.up) }
        for _ in 0..<4 where !hasFocus(settings) { remote.press(.right) }
        XCTAssertTrue(hasFocus(settings), app.debugDescription)

        let settingsContent = element("settings.quickConnect", in: app)
        if !settingsContent.waitForExistence(timeout: 2) { remote.press(.select) }
        let screensaver = element("settings.screensaver", in: app)
        let screensaverRow = app.cells.containing(.button, identifier: "settings.screensaver").firstMatch
        for _ in 0..<maximumSettingsRows {
            if hasFocus(screensaver, or: screensaverRow) { break }
            remote.press(.down)
        }
        XCTAssertTrue(hasFocus(screensaver, or: screensaverRow), app.debugDescription)
        remote.press(.select)
    }

    private func element(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    private func hasFocus(_ element: XCUIElement) -> Bool {
        guard element.exists else { return false }
        let focusTarget = element.otherElements.firstMatch
        return element.hasFocus || (focusTarget.exists && focusTarget.hasFocus)
    }

    private func hasFocus(_ element: XCUIElement, or row: XCUIElement) -> Bool {
        (element.exists && element.hasFocus) || (row.exists && row.hasFocus)
    }
}
#endif
