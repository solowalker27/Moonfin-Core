import XCTest

#if os(iOS)
final class PlaybackInformationUITests: XCTestCase {
    @MainActor
    func testHardwareKeyboardOpensPlaybackInformationAndReturnsToTheTitle() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--demo", "-resumePlayback", "NO"]
        app.launch()
        openKeyboardFixtureMovie(in: app)
        let play = app.buttons["detail.play"]
        XCTAssertTrue(play.waitForExistence(timeout: 8))
        play.tap()
        XCTAssertTrue(app.buttons["playback.information.open"].waitForExistence(timeout: 8))

        app.typeKey("i", modifierFlags: [])
        let info = app.navigationBars["Playback Info"]
        XCTAssertTrue(info.waitForExistence(timeout: 8))
        app.buttons["Done"].tap()
        XCTAssertTrue(info.waitForNonExistence(timeout: 8))

        app.typeKey("h", modifierFlags: [])
        XCTAssertTrue(play.waitForExistence(timeout: 8))
    }

    func testLocalPlaybackShowsNativeStreamInformation() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--demo"]
        app.launch()
        let featured = app.buttons["The Silent Coast"].firstMatch
        XCTAssertTrue(featured.waitForExistence(timeout: 10), app.debugDescription)
        featured.tap()
        let play = app.buttons["detail.play"]
        XCTAssertTrue(play.waitForExistence(timeout: 8))
        play.tap()

        let info = app.buttons["playback.information.open"]
        XCTAssertTrue(info.waitForExistence(timeout: 8))
        info.tap()
        XCTAssertTrue(app.navigationBars["Playback Info"].waitForExistence(timeout: 8))
        let rows = app.descendants(matching: .any)
        let method = rows["playback.information.method"].firstMatch
        let codec = rows["playback.information.videoCodec"].firstMatch
        let resolution = rows["playback.information.videoResolution"].firstMatch
        XCTAssertTrue(method.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(method.value as? String, "Direct Play")
        XCTAssertTrue(codec.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(codec.value as? String, "H.264")
        XCTAssertEqual(resolution.value as? String, "960 × 540")
        app.buttons["Done"].tap()
        XCTAssertTrue(app.playerCloseControl.exists)
    }
}
#endif

#if os(tvOS)
final class PlaybackInformationUITests: XCTestCase {
    private struct Event: Decodable {
        let event: String
        let item: String
        let source: String?
        let session: String?
        let ticks: Int64?
        let paused: Bool?
        let method: String?
        let status: Int
        let authorized: Bool
        let videoStreamCopy: String?
    }

    @MainActor
    func testStockJellyfinRemotePlayPauseReturnsFromPlayerSheet() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_BROWSE_SEARCH_URL"].flatMap(URL.init(string:)), address.host == "127.0.0.1",
              let key = environment["MOONFIN_BROWSE_SEARCH_KEY"],
              let item = environment["MOONFIN_TV_PLAYBACK_INFO_ITEM"],
              let source = environment["MOONFIN_TV_PLAYBACK_INFO_SOURCE"],
              let cut = environment["MOONFIN_TV_PLAYBACK_INFO_CUT"], !cut.isEmpty,
              let scenario = environment["MOONFIN_TV_PLAYER_SHEET"],
              ["subtitles-paused", "subtitles-moving", "timeline-paused", "timeline-moving"].contains(scenario) else {
            throw XCTSkip("Run with the disposable stock Jellyfin Apple TV player-sheet fixture.")
        }
        continueAfterFailure = false
        let beginsPaused = scenario.hasSuffix("-paused")
        let expectsFirstPressLoss = environment["MOONFIN_TV_PLAYER_SHEET_EXPECT_FIRST_PRESS_LOSS"] == "1"
        let sheetTitle = scenario.hasPrefix("subtitles-") ? "External Subtitles" : "Playback Timeline"
        struct Receipt: Decodable { let events: [Event] }
        func events() async throws -> [Event] {
            var request = URLRequest(url: address.appending(path: "fixture/state"))
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data).events
        }
        func waitForReports(after count: Int, matching predicate: (Event) -> Bool) async throws -> [Event] {
            let deadline = ContinuousClock.now + .seconds(15)
            var ledger = try await events()
            while !ledger.dropFirst(count).contains(where: predicate), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(150))
                ledger = try await events()
            }
            return ledger
        }
        func waitForEvent(after count: Int = 0, message: String,
                          matching predicate: (Event) -> Bool) async throws -> (Event, [Event]) {
            let reports = try await waitForReports(after: count, matching: predicate)
            return (try XCTUnwrap(reports.dropFirst(count).first(where: predicate), message), reports)
        }

        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        func element(_ id: String) -> XCUIElement {
            app.descendants(matching: .any).matching(identifier: id).firstMatch
        }
        func focused(_ control: XCUIElement) -> Bool {
            control.exists && (control.hasFocus || control.otherElements.firstMatch.exists && control.otherElements.firstMatch.hasFocus)
        }
        func select(_ control: XCUIElement, moving directions: [XCUIRemote.Button]) {
            XCTAssertTrue(control.waitForExistence(timeout: 8), app.debugDescription)
            for direction in directions where !focused(control) { remote.press(direction) }
            XCTAssertTrue(focused(control), app.debugDescription)
            remote.press(.select)
        }
        let options = app.cells["Playback Options"].firstMatch
        let speed = app.cells["Playback Speed"].firstMatch
        let controls = [options, speed, app.cells["Playback Timeline"].firstMatch,
                        app.cells["Playback Info"].firstMatch, app.cells["Quality"].firstMatch,
                        app.cells["AVAudibleSettings"].firstMatch, app.cells["AVLegibleSettings"].firstMatch]
        func focusTransport(_ control: XCUIElement) {
            for direction in [XCUIRemote.Button.up, .up, .down, .up] where !controls.contains(where: focused) {
                remote.press(direction)
            }
            XCTAssertTrue(control.waitForExistence(timeout: 8), app.debugDescription)
            for _ in 0..<8 where !focused(control) {
                guard let current = controls.first(where: focused) else { break }
                remote.press(current.frame.midX < control.frame.midX ? .right : .left)
            }
            XCTAssertTrue(focused(control), app.debugDescription)
        }

        app.launchArguments = ["-resumePlayback", "YES", "-applyEDL", "YES", "-maximumBitrate", "0"]
        app.launch()
        defer { app.terminate() }
        let featured = element("catalog.featured")
        XCTAssertTrue(featured.waitForExistence(timeout: 12), app.debugDescription)
        let card = featured.label.contains("Playback Diagnostics Fixture") && !featured.label.contains("Unplayed")
            ? featured : element("catalog.item.\(item)")
        select(card, moving: Array(repeating: .down, count: 7))
        let version = app.buttons["detail.version"].firstMatch
        select(version, moving: Array(repeating: .down, count: 7))
        let selectedCut = app.buttons[cut].firstMatch
        select(selectedCut, moving: Array(repeating: .down, count: 6))
        XCTAssertTrue(selectedCut.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(version.value as? String, cut)
        select(app.buttons["detail.play"].firstMatch, moving: [.up, .left, .left, .up, .left, .down])

        let close = app.playerCloseControl
        XCTAssertTrue(close.waitForExistence(timeout: 16), app.debugDescription)
        let (start, initial) = try await waitForEvent(message: "Stock Jellyfin must start the selected edition.") { $0.event == "start" }
        let session = try XCTUnwrap(start.session)
        let initialTicks = try XCTUnwrap(start.ticks)
        XCTAssertEqual(start.source, source)
        XCTAssertEqual(start.method, "DirectPlay")
        XCTAssertEqual(start.status, 204)
        XCTAssertEqual(Double(initialTicks) / 10_000_000, 4, accuracy: 0.7)
        XCTAssertTrue(initial.contains { $0.event == "edl" && $0.source == source && $0.status == 200 })
        func progress(_ report: Event, paused: Bool) -> Bool {
            report.event == "progress" && report.session == session && report.source == source && report.paused == paused
        }

        let (moving, movingLedger) = try await waitForEvent(message: "The original AVKit source must advance before this test.") {
            progress($0, paused: false) && ($0.ticks ?? 0) > initialTicks + 10_000_000
        }
        let originalPosition: Event
        if beginsPaused {
            remote.press(.playPause)
            let (paused, _) = try await waitForEvent(after: movingLedger.count, message: "The original source must actually be paused.") {
                progress($0, paused: true)
            }
            originalPosition = paused
        } else {
            originalPosition = moving
        }
        let originalTicks = try XCTUnwrap(originalPosition.ticks)
        let testsSubtitles = scenario.hasPrefix("subtitles-")
        if testsSubtitles {
            app.openTVExternalSubtitles(with: remote)
        } else {
            focusTransport(options)
            remote.press(.select)
            let actions = app.cells.matching(NSPredicate(format: "label BEGINSWITH %@", sheetTitle))
            XCTAssertTrue(actions.firstMatch.waitForExistence(timeout: 8), app.debugDescription)
            func actionFocused() -> Bool { actions.allElementsBoundByIndex.contains(where: focused) }
            let menuDirections = Array(repeating: XCUIRemote.Button.up, count: 4) + Array(repeating: .down, count: 4)
            for direction in menuDirections where !actionFocused() { remote.press(direction) }
            XCTAssertTrue(actionFocused(), app.debugDescription)
            remote.press(.select)
        }
        let sheetContent = element(testsSubtitles ? "playback.captions.primary" : "playback.timeline.elapsed")
        XCTAssertTrue(sheetContent.waitForExistence(timeout: 8), app.debugDescription)
        let inSheet = try await events()
        XCTAssertEqual(inSheet.last(where: { $0.event == "progress" })?.paused, beginsPaused)
        if beginsPaused {
            XCTAssertEqual(inSheet.last(where: { $0.event == "progress" })?.ticks, originalTicks)
        }
        XCTAssertEqual(inSheet.filter { $0.event == "start" }.count, 1)
        XCTAssertFalse(inSheet.contains { $0.event == "stop" })
        remote.press(.menu)
        XCTAssertTrue(sheetContent.waitForNonExistence(timeout: 6), "One Back should dismiss only \(sheetTitle).")
        XCTAssertTrue(close.exists, app.debugDescription)

        var ledger = try await events()
        XCTAssertEqual(ledger.last(where: { $0.event == "progress" })?.paused, beginsPaused,
                       "Dismissing the sheet by itself must preserve the underlying play state.")
        var previousPause = beginsPaused ? originalTicks : nil
        for (index, paused) in [!beginsPaused, beginsPaused, !beginsPaused, beginsPaused].enumerated() {
            remote.press(.playPause)
            let action = paused ? "pause" : "resume"
            let message = index == 0 ? "The first Play/Pause must \(action) immediately after Back from \(sheetTitle)."
                : "Play/Pause press \(index + 1) must still \(action) the same source."
            let reports = try await waitForReports(after: ledger.count) { progress($0, paused: paused) }
            let transition = reports.dropFirst(ledger.count).first { progress($0, paused: paused) }
            if expectsFirstPressLoss && index == 0 {
                XCTAssertNil(transition, "The first press now works. Run without --expect-tv-player-sheet-first-press-loss.")
                XCTAssertEqual(reports.last(where: { $0.event == "progress" })?.paused, beginsPaused)
                if !beginsPaused {
                    XCTAssertGreaterThan(reports.last(where: { $0.event == "progress" })?.ticks ?? 0, originalTicks)
                }
                break
            }
            let changed = try XCTUnwrap(transition, message)
            let ticks = try XCTUnwrap(changed.ticks)
            XCTAssertEqual(changed.method, "DirectPlay")
            XCTAssertGreaterThanOrEqual(ticks, originalTicks - 1_000_000)
            if let previousPause, !paused {
                XCTAssertEqual(Double(ticks) / 10_000_000, Double(previousPause) / 10_000_000, accuracy: 1.0)
            }
            ledger = reports
            previousPause = paused ? ticks : nil
            if !paused && index < 3 {
                (_, ledger) = try await waitForEvent(after: ledger.count, message: "The resumed source must advance before the next Pause.") {
                    progress($0, paused: false) && ($0.ticks ?? 0) > ticks + 3_000_000
                }
            }
        }

        focusTransport(speed)
        remote.press(.select)
        let choices = app.cells.matching(NSPredicate(format: "label BEGINSWITH %@", "1×")).firstMatch
        XCTAssertTrue(choices.waitForExistence(timeout: 6), app.debugDescription)
        remote.press(.menu)
        XCTAssertTrue(choices.waitForNonExistence(timeout: 6), app.debugDescription)
        XCTAssertTrue(close.exists, "Back from the native speed menu should keep playback open.")
        remote.press(.menu)
        XCTAssertTrue(close.waitForNonExistence(timeout: 8), app.debugDescription)
        let (stop, ended) = try await waitForEvent(message: "Back should stop the original Jellyfin session once.") { $0.event == "stop" }
        XCTAssertEqual(stop.session, session)
        XCTAssertEqual(stop.source, source)
        XCTAssertEqual(stop.status, 204)
        XCTAssertEqual(ended.filter { $0.event == "negotiate" }.count, 1)
        XCTAssertEqual(ended.filter { $0.event == "edl" }.count, 1)
        XCTAssertEqual(ended.filter { $0.event == "start" }.count, 1)
        XCTAssertEqual(ended.filter { $0.event == "stop" }.count, 1)
        XCTAssertTrue(ended.contains { $0.event == "stream" && $0.authorized && [200, 206].contains($0.status) })
        func normalized(_ value: String) -> String { value.replacingOccurrences(of: "-", with: "").lowercased() }
        XCTAssertTrue(ended.allSatisfy { $0.authorized && normalized($0.item) == normalized(item)
            && ($0.source == nil || $0.source.map(normalized) == normalized(source)) })
    }

    // The pinned tvOS OSD opens the selected source's stream information over the same player.
    @MainActor
    func testStockJellyfinPlaybackInformationKeepsThePausedSource() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let value = environment["MOONFIN_BROWSE_SEARCH_URL"],
              let address = URL(string: value), address.host == "127.0.0.1",
              let key = environment["MOONFIN_BROWSE_SEARCH_KEY"],
              let item = environment["MOONFIN_TV_PLAYBACK_INFO_ITEM"],
              let source = environment["MOONFIN_TV_PLAYBACK_INFO_SOURCE"],
              let mode = environment["MOONFIN_TV_PLAYBACK_INFO_MODE"] else {
            throw XCTSkip("Run with the disposable stock Jellyfin Apple TV playback diagnostics fixture.")
        }
        continueAfterFailure = false
        struct Receipt: Decodable { let events: [Event] }
        func events() async throws -> [Event] {
            var request = URLRequest(url: address.appending(path: "fixture/state"))
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data).events
        }
        func waitForEvent(_ predicate: (Event) -> Bool) async throws -> Event {
            let deadline = ContinuousClock.now + .seconds(24)
            var last = try await events()
            while !last.contains(where: predicate), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(150))
                last = try await events()
            }
            return try XCTUnwrap(last.last(where: predicate), "\(last)")
        }

        let app = XCUIApplication()
        let remote = XCUIRemote.shared
        func focused(_ element: XCUIElement) -> Bool {
            element.exists && (element.hasFocus || element.otherElements.firstMatch.exists && element.otherElements.firstMatch.hasFocus)
        }
        func move(to element: XCUIElement, with directions: [XCUIRemote.Button]) {
            for direction in directions where !focused(element) { remote.press(direction) }
        }
        func element(_ id: String) -> XCUIElement {
            app.descendants(matching: .any).matching(identifier: id).firstMatch
        }
        app.launchArguments = ["-resumePlayback", "YES", "-applyEDL", "YES"]
        app.launch()
        defer { app.terminate() }
        let featured = element("catalog.featured")
        XCTAssertTrue(featured.waitForExistence(timeout: 12), app.debugDescription)
        let card = featured.label.contains("Playback Diagnostics Fixture") && !featured.label.contains("Unplayed")
            ? featured : element("catalog.item.\(item)")
        move(to: card, with: Array(repeating: .down, count: 7))
        XCTAssertTrue(focused(card), app.debugDescription)
        remote.press(.select)
        let play = app.buttons["detail.play"].firstMatch
        XCTAssertTrue(play.waitForExistence(timeout: 8), app.debugDescription)
        if let cut = environment["MOONFIN_TV_PLAYBACK_INFO_CUT"], !cut.isEmpty {
            let version = app.buttons["detail.version"].firstMatch
            XCTAssertTrue(version.waitForExistence(timeout: 8), app.debugDescription)
            move(to: version, with: Array(repeating: .down, count: 7))
            XCTAssertTrue(focused(version), app.debugDescription)
            remote.press(.select)
            let selectedCut = app.buttons[cut].firstMatch
            XCTAssertTrue(selectedCut.waitForExistence(timeout: 8), app.debugDescription)
            move(to: selectedCut, with: Array(repeating: .down, count: 6))
            XCTAssertTrue(focused(selectedCut), app.debugDescription)
            remote.press(.select)
            XCTAssertTrue(selectedCut.waitForNonExistence(timeout: 8), app.debugDescription)
            XCTAssertEqual(version.value as? String, cut)
            move(to: play, with: [.up, .left, .left, .up, .left])
        } else {
            move(to: play, with: [.down, .left, .left, .down])
        }
        XCTAssertTrue(focused(play), app.debugDescription)
        remote.press(.select)

        let close = app.playerCloseControl
        XCTAssertTrue(close.waitForExistence(timeout: 16), app.debugDescription)
        let start = try await waitForEvent { $0.event == "start" }
        let sessionID = try XCTUnwrap(start.session)
        XCTAssertEqual(start.item, item)
        XCTAssertEqual(start.source, source)
        XCTAssertEqual(start.status, 204)
        XCTAssertEqual(start.method, mode == "direct" ? "DirectPlay" : "Transcode")
        XCTAssertEqual(Double(try XCTUnwrap(start.ticks)) / 10_000_000, 4, accuracy: 0.7)

        remote.press(.playPause)
        let pause = try await waitForEvent { $0.event == "progress" && $0.session == sessionID && $0.paused == true }
        let pauseTicks = try XCTUnwrap(pause.ticks)
        XCTAssertGreaterThanOrEqual(pauseTicks, 40_000_000)
        let before = try await events()
        XCTAssertTrue(before.contains { $0.event == "edl" && $0.item == item && $0.source == source && $0.status == 200 })

        let nativeOptions = app.cells["Playback Options"].firstMatch
        let speed = app.cells["Playback Speed"].firstMatch
        let nativeInfo = app.cells["Playback Info"].firstMatch
        let overlayInfo = app.buttons["playback.information.open"].firstMatch
        if !speed.exists { remote.press(.up) }
        XCTAssertTrue(speed.waitForExistence(timeout: 6), app.debugDescription)
        let transport = [nativeOptions, nativeInfo, app.cells["Playback Timeline"].firstMatch, speed,
                         app.cells["AVAudibleSettings"].firstMatch, app.cells["AVLegibleSettings"].firstMatch]
        let navigated = nativeOptions.exists ? nativeOptions : nativeInfo
        if navigated.exists {
            if !transport.contains(where: focused) { remote.press(.up) }
            if !transport.contains(where: focused) { remote.press(.down) }
            for _ in 0..<6 where !focused(navigated) {
                guard let current = transport.first(where: focused) else { break }
                remote.press(current.frame.midX < navigated.frame.midX ? .right : .left)
            }
        }
        if focused(nativeOptions) {
            remote.press(.select)
            let submenuItem = app.cells.containing(.staticText, identifier: "Playback Info").firstMatch
            if submenuItem.waitForExistence(timeout: 2) {
                move(to: submenuItem, with: Array(repeating: .down, count: 6))
                XCTAssertTrue(focused(submenuItem), app.debugDescription)
                remote.press(.select)
            } else {
                remote.press(.menu)
                move(to: overlayInfo, with: [.up, .up, .up, .left, .right, .down, .up])
                XCTAssertTrue(focused(overlayInfo),
                              "Siri Remote cannot reach Playback Info in the AVKit transport or SwiftUI overlay. \(app.debugDescription)")
                remote.press(.select)
            }
        } else if focused(nativeInfo) {
            remote.press(.select)
        } else {
            move(to: overlayInfo, with: [.up, .up, .up, .left, .right, .down, .up])
            XCTAssertTrue(focused(overlayInfo), "Siri Remote cannot reach Playback Info. \(app.debugDescription)")
            remote.press(.select)
        }

        let method = element("playback.information.method")
        XCTAssertTrue(method.waitForExistence(timeout: 8), app.debugDescription)
        let encodingWasRequested = before.contains { $0.event == "hls" && $0.videoStreamCopy?.lowercased() == "false" }
        let expectedMethod = mode == "direct" ? "Direct Play" : encodingWasRequested ? "Transcoding Requested" : "Server Stream"
        XCTAssertEqual(method.value as? String, expectedMethod)
        let sourceContainer = try XCTUnwrap(element("playback.information.container").value as? String)
        // Jellyfin's PlaybackInfo can name the MP4 fixture by its QuickTime-compatible container family.
        XCTAssertTrue((mode == "direct" ? ["MP4", "MOV"] : ["MKV", "MATROSKA"]).contains(sourceContainer))
        let sourceCodec = element("playback.information.videoCodec")
        for _ in 0..<10 where !sourceCodec.exists { remote.press(.down) }
        XCTAssertTrue(sourceCodec.exists, app.debugDescription)
        XCTAssertEqual(sourceCodec.value as? String, mode == "encode" ? "MPEG4" : "H.264")
        XCTAssertEqual(element("playback.information.videoResolution").value as? String, "640 × 360")
        let sourceAudio = app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] %@", "AAC")).firstMatch
        for _ in 0..<10 where !sourceAudio.exists { remote.press(.down) }
        XCTAssertTrue(sourceAudio.exists, app.debugDescription)
        if mode == "encode" {
            let offeredCodec = element("playback.information.outputVideoCodec")
            for _ in 0..<10 where !offeredCodec.exists { remote.press(.down) }
            XCTAssertTrue(offeredCodec.exists, app.debugDescription)
            XCTAssertTrue((offeredCodec.value as? String)?.contains("H.264") == true)
        }
        if encodingWasRequested {
            let process = element("playback.information.requestedVideoProcessing")
            for _ in 0..<10 where !process.exists { remote.press(.down) }
            XCTAssertTrue(process.exists, app.debugDescription)
            XCTAssertEqual(process.value as? String, "Encoding requested")
        }
        // HLS offers do not identify a single observed rendition. Direct playback reports the source tracks.
        XCTAssertFalse(element("playback.information.observedVideoCodec").exists)

        remote.press(.menu)
        XCTAssertTrue(method.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(close.exists, "One Back from Playback Info must return to the same player.")
        let returned = try await events()
        let stableEvents = ["negotiate", "edl", "start", "stop"]
        XCTAssertEqual(returned.filter { stableEvents.contains($0.event) }.count,
                       before.filter { stableEvents.contains($0.event) }.count)
        for report in returned.dropFirst(before.count) where report.event == "progress" {
            XCTAssertEqual(report.session, sessionID)
            XCTAssertEqual(report.source, source)
            XCTAssertEqual(report.paused, true)
            XCTAssertEqual(Double(try XCTUnwrap(report.ticks)) / 10_000_000, Double(pauseTicks) / 10_000_000, accuracy: 0.25)
        }
        remote.press(.menu)
        if close.exists && speed.exists { remote.press(.menu) }
        if close.exists { remote.press(.menu) }
        XCTAssertTrue(close.waitForNonExistence(timeout: 8), app.debugDescription)
        let stop = try await waitForEvent { $0.event == "stop" }
        XCTAssertEqual(stop.session, sessionID)
        XCTAssertEqual(stop.source, source)
        XCTAssertEqual(stop.status, 204)
        XCTAssertEqual(Double(try XCTUnwrap(stop.ticks)) / 10_000_000, Double(pauseTicks) / 10_000_000, accuracy: 0.25)
        let final = try await events()
        XCTAssertEqual(final.filter { $0.event == "start" }.count, 1)
        XCTAssertEqual(final.filter { $0.event == "stop" }.count, 1)
        func normalizedID(_ value: String) -> String { value.replacingOccurrences(of: "-", with: "").lowercased() }
        XCTAssertTrue(final.allSatisfy {
            normalizedID($0.item) == normalizedID(item)
                && ($0.source == nil || $0.source.map(normalizedID) == normalizedID(source)) && $0.authorized
        }, "\(final)")
        XCTAssertTrue(final.contains { $0.event == (mode == "direct" ? "stream" : "hls") })
    }
}
#endif
