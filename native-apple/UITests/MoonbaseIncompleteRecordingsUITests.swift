import Foundation
import XCTest

#if os(iOS) || os(tvOS)
final class MoonbaseIncompleteRecordingsUITests: XCTestCase {
    #if os(iOS)
    @MainActor
    func testStockJellyfinWatchesTheExactRecordingWhileTheTunerKeepsWriting() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_ACTIVE_DVR_URL"],
              let url = URL(string: address), url.host() == "127.0.0.1",
              let password = environment["MOONFIN_ACTIVE_DVR_PASSWORD"],
              let viewerID = environment["MOONFIN_ACTIVE_DVR_USER_ID"],
              let itemID = environment["MOONFIN_ACTIVE_DVR_ITEM"],
              let timerID = environment["MOONFIN_ACTIVE_DVR_TIMER"],
              let sourceID = environment["MOONFIN_ACTIVE_DVR_SOURCE"],
              let authorization = environment["MOONFIN_ACTIVE_DVR_AUTHORIZATION"] else {
            throw XCTSkip("Run the disposable Jellyfin active recording integration.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime"]
        app.launch()
        let fields = [(app.textFields["login.address"], address), (app.textFields["login.username"], "dvr-viewer"),
                      (app.secureTextFields["login.password"], password)]
        for (field, value) in fields {
            reveal(field, in: app)
            tap(field)
            field.typeText(value)
        }
        let signIn = app.buttons["login.signIn"]
        reveal(signIn, in: app)
        tap(signIn)
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 15))
        let skipPasswordSave = app.buttons["Not Now"]
        if skipPasswordSave.waitForExistence(timeout: 3) { skipPasswordSave.tap() }
        let libraries = app.tabBars.buttons["Libraries"]
        let liveTV = app.navigationBars["Libraries"].buttons["Live TV"]
        for _ in 0..<3 where !liveTV.exists {
            tap(libraries)
            if liveTV.waitForExistence(timeout: 2) { break }
        }
        tap(liveTV)
        tap(app.buttons["Recordings"])
        let title = "Growing DVR Fixture"
        tap(app.buttons[title].firstMatch)
        let play = app.buttons["dvr.recording.play"]
        tap(play)

        let first = try await dvrPlaybackPosition(at: url, authorization: authorization, itemID: itemID,
                                                 sourceID: sourceID, viewerID: viewerID, after: 0)
        let next = try await dvrPlaybackPosition(at: url, authorization: authorization, itemID: itemID,
                                                sourceID: sourceID, viewerID: viewerID, after: first + 10_000_000)
        XCTAssertGreaterThan(next, first)
        XCTAssertTrue(try hasRecordingPixels(), "The signed player must display the genuine tuner picture.")
        let image = XCTAttachment(screenshot: app.screenshot())
        image.name = "Stock Jellyfin plays the growing recording"
        image.lifetime = .keepAlways
        add(image)

        tap(app.revealPlayerCloseControl())
        XCTAssertTrue(play.waitForExistence(timeout: 8))
        let timerURL = url.appending(path: "LiveTv/Timers").appending(component: timerID)
            .appending(queryItems: [URLQueryItem(name: "UserId", value: viewerID)])
        let timer = try await dvrObject(at: timerURL, authorization: authorization)
        XCTAssertEqual(timer["Id"] as? String, timerID)
        XCTAssertEqual(timer["Status"] as? String, "InProgress")
    }

    #else
    @MainActor
    func testAppleTVRemoteWatchesTheExactStockJellyfinActiveRecording() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_ACTIVE_DVR_URL"],
              let url = URL(string: address), url.host() == "127.0.0.1",
              let viewerID = environment["MOONFIN_ACTIVE_DVR_USER_ID"],
              let itemID = environment["MOONFIN_ACTIVE_DVR_ITEM"],
              let timerID = environment["MOONFIN_ACTIVE_DVR_TIMER"],
              let sourceID = environment["MOONFIN_ACTIVE_DVR_SOURCE"],
              let authorization = environment["MOONFIN_ACTIVE_DVR_AUTHORIZATION"] else {
            throw XCTSkip("Run the disposable Jellyfin active recording integration on Apple TV.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        let account = "jellyfin|\(url.absoluteString)|\(viewerID)"
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "useThisProfile",
                               "-preferredStartupAccount", account, "-alwaysAuthenticateSavedProfiles", "NO"]
        app.launch()
        defer { app.terminate() }

        func element(_ label: String) -> XCUIElement {
            app.descendants(matching: .any).matching(identifier: label).firstMatch
        }

        func focused(_ control: XCUIElement) -> Bool {
            guard control.exists else { return false }
            return control.hasFocus || control.descendants(matching: .any).allElementsBoundByIndex.contains(where: \.hasFocus)
                || app.cells.containing(control.elementType, identifier: control.identifier)
                    .allElementsBoundByIndex.contains(where: \.hasFocus)
        }

        func select(_ control: XCUIElement, moving directions: [XCUIRemote.Button],
                    file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertTrue(control.waitForExistence(timeout: 12), app.debugDescription, file: file, line: line)
            for direction in directions where !focused(control) { remote.press(direction) }
            XCTAssertTrue(focused(control), app.debugDescription, file: file, line: line)
            remote.press(.select)
        }

        let home = element("Home")
        let libraries = element("Libraries")
        XCTAssertTrue(libraries.waitForExistence(timeout: 12), app.debugDescription)
        for _ in 0..<5 where !focused(home) && !focused(libraries) { remote.press(.up) }
        if !focused(libraries) { remote.press(.right) }
        XCTAssertTrue(focused(libraries), app.debugDescription)
        let liveTV = app.navigationBars["Libraries"].buttons
            .matching(NSPredicate(format: "label IN %@", ["tv", "Live TV"])).firstMatch
        if !liveTV.waitForExistence(timeout: 2) { remote.press(.select) }
        select(liveTV, moving: [.down, .up, .left, .left, .left])
        select(app.cells["Recordings"].firstMatch, moving: [.down, .down, .up])
        select(app.cells["All Recordings"].firstMatch, moving: [.down, .up])
        let title = "Growing DVR Fixture"
        let row = app.buttons[title].firstMatch
        let rowCell = app.cells[title].firstMatch
        func rowHasFocus() -> Bool { focused(row) || focused(rowCell) }
        XCTAssertTrue(row.waitForExistence(timeout: 12), app.debugDescription)
        for direction in [XCUIRemote.Button.down, .up] where !rowHasFocus() { remote.press(direction) }
        XCTAssertTrue(rowHasFocus(), app.debugDescription)
        let shelfScreenshot = XCUIScreen.main.screenshot()
        let dimensions = try XCTUnwrap(shelfScreenshot.image.cgImage)
        let recordingShelf = XCTAttachment(screenshot: shelfScreenshot)
        recordingShelf.name = "Focused recording at \(dimensions.width) × \(dimensions.height)"
        recordingShelf.lifetime = .keepAlways
        add(recordingShelf)
        let titleLabel = row.staticTexts[title]
        let icon = row.images["record.circle"]
        XCTAssertTrue(titleLabel.exists)
        XCTAssertTrue(icon.exists)
        XCTAssertGreaterThan(titleLabel.frame.width, icon.frame.width,
                             "The focused title needs its own layout width beside the recording symbol.")
        XCTAssertGreaterThanOrEqual(titleLabel.frame.minX - icon.frame.maxX, 20,
                                    "The enlarged tvOS focus symbol needs clearance before the title.")
        remote.press(.select)
        let detail = app.navigationBars[title]
        XCTAssertTrue(detail.waitForExistence(timeout: 8), app.debugDescription)
        let play = element("dvr.recording.play")
        select(play, moving: [.up, .down, .down])

        let first = try await dvrPlaybackPosition(at: url, authorization: authorization, itemID: itemID,
                                                 sourceID: sourceID, viewerID: viewerID, after: 0)
        let next = try await dvrPlaybackPosition(at: url, authorization: authorization, itemID: itemID,
                                                sourceID: sourceID, viewerID: viewerID, after: first + 10_000_000)
        XCTAssertGreaterThan(next, first)
        XCTAssertTrue(try hasRecordingPixels(), "The signed Apple TV player must display the genuine tuner picture.")
        let image = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        image.name = "Siri Remote plays the exact growing DVR recording"
        image.lifetime = .keepAlways
        add(image)

        remote.press(.menu)
        XCTAssertTrue(play.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(focused(play), app.debugDescription)
        let timerURL = url.appending(path: "LiveTv/Timers").appending(component: timerID)
            .appending(queryItems: [URLQueryItem(name: "UserId", value: viewerID)])
        let timer = try await dvrObject(at: timerURL, authorization: authorization)
        XCTAssertEqual(timer["Id"] as? String, timerID)
        XCTAssertEqual(timer["Status"] as? String, "InProgress")
        XCTAssertTrue(detail.exists, app.debugDescription)
        remote.press(.menu)
        XCTAssertTrue(row.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(detail.exists, app.debugDescription)
        for _ in 0..<12 where !rowHasFocus() { try await Task.sleep(for: .milliseconds(100)) }
        XCTAssertTrue(rowHasFocus(), app.debugDescription)
    }
    #endif

    @MainActor
    private func dvrPlaybackPosition(at url: URL, authorization: String, itemID: String,
                                     sourceID: String, viewerID: String, after previous: Int64) async throws -> Int64 {
        var request = URLRequest(url: url.appending(path: "Sessions"))
        request.setValue(authorization, forHTTPHeaderField: "Authorization")
        let deadline = ContinuousClock.now + .seconds(28)
        repeat {
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            let sessions = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
            for session in sessions where session["Client"] as? String == "Moonfin" && session["UserId"] as? String == viewerID {
                guard let media = session["NowPlayingItem"] as? [String: Any],
                      let id = media["Id"] as? String,
                      id.replacingOccurrences(of: "-", with: "").lowercased() == itemID.lowercased(),
                      let state = session["PlayState"] as? [String: Any],
                      state["MediaSourceId"] as? String == sourceID,
                      state["PlayMethod"] as? String == "Transcode",
                      state["IsPaused"] as? Bool == false,
                      let ticks = state["PositionTicks"] as? Int64, ticks > previous else { continue }
                return ticks
            }
            try await Task.sleep(for: .milliseconds(250))
        } while ContinuousClock.now < deadline
        return try XCTUnwrap(nil, "Jellyfin did not report advancing playback on the exact active recording source.")
    }

    private func dvrObject(at url: URL, authorization: String) async throws -> [String: Any] {
        var request = URLRequest(url: url)
        request.setValue(authorization, forHTTPHeaderField: "Authorization")
        let (data, response) = try await URLSession.shared.data(for: request)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    @MainActor
    private func hasRecordingPixels() throws -> Bool {
        let screenshot = try XCTUnwrap(XCUIScreen.main.screenshot().image.cgImage)
        let width = 80
        let height = 160
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = pixels.withUnsafeMutableBytes { bytes -> Bool in
            guard let context = CGContext(data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else { return false }
            context.interpolationQuality = .none
            context.draw(screenshot, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return false }
        var colored = 0
        for y in 52..<109 {
            for x in 12..<68 {
                let offset = (y * width + x) * 4
                let red = Int(pixels[offset]), green = Int(pixels[offset + 1]), blue = Int(pixels[offset + 2])
                if max(red, green, blue) - min(red, green, blue) > 80 { colored += 1 }
            }
        }
        return colored > 250
    }

    #if os(iOS)
    @MainActor
    func testJellyfinBadgesAndKeepsOnlyTheSelectedRecording() async throws {
        try await exercise(provider: "Jellyfin", variable: "MOONFIN_JELLYFIN_INCOMPLETE_URL",
                           recordingID: "2aa52be63a4348379ae542c659ca0555", otherID: "d8257e14644b4c649c3f7cba40e2ef72")
    }

    @MainActor
    func testEmbyBadgesAndKeepsOnlyTheSelectedRecording() async throws {
        try await exercise(provider: "Emby", variable: "MOONFIN_EMBY_INCOMPLETE_URL", recordingID: "41", otherID: "42")
    }

    @MainActor
    private func exercise(provider: String, variable: String, recordingID: String, otherID: String) async throws {
        guard let address = ProcessInfo.processInfo.environment[variable],
              let url = URL(string: address), url.host() == "127.0.0.1" else {
            throw XCTSkip("Run with the authenticated Moonbase recording status fixture.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime"]
        app.launch()
        let addressField = app.textFields["login.address"]
        reveal(addressField, in: app)
        tap(addressField)
        addressField.typeText(address)
        if provider == "Emby" {
            let picker = app.buttons["login.type"]
            reveal(picker, in: app)
            tap(picker)
            tap(app.buttons["Emby"])
        }
        let username = app.textFields["login.username"]
        reveal(username, in: app)
        tap(username)
        username.typeText("viewer")
        let signIn = app.buttons["login.signIn"]
        reveal(signIn, in: app)
        tap(signIn)
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 15))

        tap(app.tabBars.buttons["Libraries"])
        tap(app.buttons["Live TV"])
        tap(app.buttons["Recordings"])
        let first = app.descendants(matching: .any)["dvr.incomplete.badge." + recordingID].firstMatch
        let second = app.descendants(matching: .any)["dvr.incomplete.badge." + otherID].firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertTrue(second.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "23 of 37 min")).firstMatch.exists)

        tap(app.buttons["dvr.incomplete.options." + recordingID])
        tap(app.buttons["Keep as Complete"])
        tap(app.buttons["Confirm"])
        XCTAssertTrue(first.waitForNonExistence(timeout: 12))
        XCTAssertTrue(second.exists)
        XCTAssertTrue(app.buttons["Partial Fixture Recording"].exists)
        XCTAssertTrue(app.buttons["Complete Fixture Recording"].exists)

        let (data, _) = try await URLSession.shared.data(from: url.appending(path: "fixture/state"))
        let state = try JSONDecoder().decode(FixtureState.self, from: data)
        XCTAssertEqual(state.dismissed, [recordingID])
        XCTAssertGreaterThanOrEqual(state.reads, 2)
    }

    private struct FixtureState: Decodable {
        let dismissed: [String]
        let reads: Int
    }

    @MainActor
    private func tap(_ element: XCUIElement) {
        XCTAssertTrue(element.waitForExistence(timeout: 12), element.debugDescription)
        element.tap()
    }

    @MainActor
    private func reveal(_ element: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<25 {
            if element.isHittable { return }
            app.swipeUp()
        }
    }
    #endif
}
#endif
