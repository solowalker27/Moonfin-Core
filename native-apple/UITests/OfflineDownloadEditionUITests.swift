#if os(iOS)
import CoreGraphics
import Foundation
import XCTest

final class OfflineDownloadEditionUITests: XCTestCase {
    // test/playback/local_first_stream_from_server_test.dart covers the local default and one-shot server route.
    @MainActor
    func testStockMovieDetailsUsesTheMatchingOriginalAndCanPlayFromServerOnce() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_EDITION_URL"], let url = URL(string: address), url.host() == "127.0.0.1",
              let key = environment["MOONFIN_EDITION_LOCAL_KEY"] else {
            throw XCTSkip("Run with the disposable stock Movie Details fixture.")
        }
        continueAfterFailure = false
        let item = try XCTUnwrap(environment["MOONFIN_EDITION_ITEM"])
        let title = try XCTUnwrap(environment["MOONFIN_EDITION_TITLE"])
        let alternate = try XCTUnwrap(environment["MOONFIN_EDITION_SELECTION"])
        let alternateSource = try XCTUnwrap(environment["MOONFIN_EDITION_SOURCE"])
        let primary = try XCTUnwrap(environment["MOONFIN_EDITION_PRIMARY"])
        let primarySource = try XCTUnwrap(environment["MOONFIN_EDITION_PRIMARY_SOURCE"])
        let captionID = try XCTUnwrap(environment["MOONFIN_EDITION_LOCAL_TEXT"])
        let captionTitle = try XCTUnwrap(environment["MOONFIN_EDITION_LOCAL_TEXT_TITLE"])
        XCTAssertNotEqual(alternateSource, primarySource)

        struct Receipt: Decodable {
            struct Event: Decodable {
                let kind: String
                let item: String
                let source: String
                let session: String?
                let method: String?
                let status: Int?
                let ticks: Int64?
            }
            let transport: [Event]
            let localFileExists: Bool
            let bookmark: Int64?
        }
        func receipt(route: String = "fixture/local-first", method: String = "GET",
                     until accepts: ([Receipt.Event]) -> Bool = { _ in true }) async throws -> Receipt {
            var request = URLRequest(url: url.appending(path: route))
            request.httpMethod = method
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let deadline = ContinuousClock.now + .seconds(12)
            repeat {
                let (data, response) = try await URLSession.shared.data(for: request)
                XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
                let state = try JSONDecoder().decode(Receipt.self, from: data)
                if accepts(state.transport) { return state }
                try await Task.sleep(for: .milliseconds(150))
            } while ContinuousClock.now < deadline
            return try XCTUnwrap(nil as Receipt?, "The exact stock playback receipt did not arrive.")
        }

        let app = try openEditionViewer(address: address, environment: environment)
        defer { app.terminate() }
        let seeded = try await receipt()
        XCTAssertTrue(seeded.localFileExists)
        XCTAssertEqual(seeded.bookmark, 30_000_000)
        XCTAssertTrue(seeded.transport.isEmpty)

        selectTab("Search", in: app)
        let search = app.searchFields.firstMatch
        tap(search, in: app)
        search.typeText(title)
        func openMovieDetails() {
            tap(app.buttons["catalog.item.\(item)"].firstMatch, in: app)
            let fullDetails = app.buttons["detail.quickLook.fullDetails"].firstMatch
            if fullDetails.waitForExistence(timeout: 2) { tap(fullDetails, in: app) }
        }
        openMovieDetails()
        let play = app.buttons["detail.play"].firstMatch
        let versions = app.buttons["detail.version"].firstMatch
        func chooseEdition(_ name: String) {
            for _ in 0..<5 where !versions.isHittable { app.swipeUp() }
            tap(versions, in: app)
            tap(app.buttons[name].firstMatch, in: app)
            XCTAssertTrue(versions.label.contains(name) || (versions.value as? String)?.contains(name) == true)
            for _ in 0..<5 where !play.isHittable { app.swipeDown() }
        }
        func closePlayer() {
            tap(app.revealPlayerCloseControl(), in: app)
            XCTAssertTrue(play.waitForExistence(timeout: 8), app.debugDescription)
        }
        func showPlayerControl(_ control: XCUIElement) {
            if !control.isHittable { app.coordinate(withNormalizedOffset: CGVector(dx: 0.27, dy: 0.60)).tap() }
            tap(control, in: app)
        }

        chooseEdition(alternate)
        XCTAssertTrue(play.label.contains("Resume"), play.label)
        tap(play, in: app)
        let nativeTransport = app.buttons["Play/Pause"].firstMatch
        if !nativeTransport.waitForExistence(timeout: 2) {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.27, dy: 0.60)).tap()
        }
        XCTAssertTrue(nativeTransport.waitForExistence(timeout: 5), app.debugDescription)
        let frame = nativeTransport.frame
        let viewport = app.frame
        XCTAssertTrue(!frame.isEmpty && viewport.contains(CGPoint(x: frame.midX, y: frame.midY)))
        app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: frame.midX - viewport.minX, dy: frame.midY - viewport.minY)).tap()
        let timeline = app.buttons["playback.timeline.open"].firstMatch
        showPlayerControl(timeline)
        let elapsed = app.staticTexts["playback.timeline.elapsed"].firstMatch
        XCTAssertTrue(elapsed.waitForExistence(timeout: 5), app.debugDescription)
        let seconds = elapsed.label.split(separator: ":").compactMap { Int($0) }.reduce(0) { $0 * 60 + $1 }
        XCTAssertTrue((3...7).contains(seconds), "Local Details Resume should use the saved source clock: \(elapsed.label)")
        tap(app.buttons["Done"].firstMatch, in: app)
        showPlayerControl(app.buttons["playback.externalSubtitles"].firstMatch)
        let localCaption = app.buttons["playback.captions.primary.external.\(captionID)"].firstMatch
        tap(localCaption.exists ? localCaption : app.buttons[captionTitle].firstMatch, in: app)
        let displayedCue = app.staticTexts["playback.subtitleText"].firstMatch
        XCTAssertTrue(displayedCue.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(displayedCue.label, "Z Alternate caption")
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "The selected Original resumes in Movie Details with its saved alternate caption"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        closePlayer()
        let closedLocal = try await receipt()
        XCTAssertEqual(closedLocal.transport.map(\.kind), ["edl"])
        XCTAssertEqual(closedLocal.transport.first?.item, item)
        XCTAssertEqual(closedLocal.transport.first?.source, alternateSource)
        XCTAssertEqual(closedLocal.transport.first?.status, 404)
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(closedLocal.bookmark), 30_000_000)

        func verifyOnline(after prior: Int, source: String, editLookups: Int = 1, minimumStart: Int64? = nil) async throws -> Int {
            let opened = try await receipt { events in
                events.dropFirst(prior).contains { $0.kind == "start" && $0.source == source }
                    && events.dropFirst(prior).contains { $0.kind == "media" && $0.source == source && $0.status == 206 }
            }
            let active = opened.transport.dropFirst(prior)
            let start = try XCTUnwrap(active.first { $0.kind == "start" })
            let session = try XCTUnwrap(start.session)
            XCTAssertEqual(start.item, item)
            XCTAssertEqual(start.source, source)
            XCTAssertEqual(start.method, "DirectPlay")
            XCTAssertEqual(start.status, 204)
            if let minimumStart { XCTAssertGreaterThanOrEqual(try XCTUnwrap(start.ticks), minimumStart) }
            closePlayer()
            let closed = try await receipt { $0.contains { event in event.kind == "stop" && event.session == session } }
            let phase = closed.transport.dropFirst(prior)
            let transitions = phase.filter { ["negotiate", "start", "stop"].contains($0.kind) }
            XCTAssertEqual(transitions.map(\.kind), ["negotiate", "start", "stop"])
            XCTAssertEqual(transitions.map(\.item), [item, item, item])
            XCTAssertEqual(transitions.map(\.source), [source, source, source])
            XCTAssertEqual(transitions.last?.session, session)
            XCTAssertEqual(transitions.last?.status, 204)
            XCTAssertTrue(phase.filter { $0.kind == "media" }.allSatisfy { $0.source == source })
            let edits = phase.filter { $0.kind == "edl" }
            XCTAssertEqual(edits.count, editLookups)
            XCTAssertTrue(edits.allSatisfy {
                $0.item == item && $0.source == source && (minimumStart == nil ? $0.status == 404 : $0.status == 200 || $0.status == 304)
            }, "The exact selected EDL states were \(edits.map(\.status)).")
            if editLookups > 1 {
                XCTAssertEqual(phase.first?.kind, "edl")
                XCTAssertEqual(phase.first?.status, 200)
            } else {
                XCTAssertEqual(phase.first?.kind, "negotiate")
            }
            return closed.transport.count
        }

        play.press(forDuration: 0.8)
        let bypass = app.buttons["detail.playFromServer"].firstMatch
        tap(bypass.exists ? bypass : app.buttons["Play from Server"].firstMatch, in: app)
        let closedBypass = try await verifyOnline(after: closedLocal.transport.count, source: alternateSource)

        tap(play, in: app)
        XCTAssertTrue(app.buttons["playback.information.open"].waitForExistence(timeout: 7), app.debugDescription)
        closePlayer()
        let returnedLocal = try await receipt()
        let returnedEvents = returnedLocal.transport.dropFirst(closedBypass)
        XCTAssertEqual(returnedEvents.map(\.kind), ["edl"], "The explicit server action applies to one play only.")
        XCTAssertEqual(returnedEvents.first?.source, alternateSource)
        XCTAssertEqual(returnedEvents.first?.status, 404)

        func setEDLHold(_ action: String) async throws {
            var request = URLRequest(url: url.appending(path: "fixture/local-first/" + action))
            request.httpMethod = "POST"
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (_, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 204)
        }
        try await setEDLHold("hold")
        tap(play, in: app)
        _ = try await receipt { $0.dropFirst(returnedLocal.transport.count).contains { $0.kind == "edl-held" } }
        tap(app.navigationBars.buttons["BackButton"].firstMatch, in: app)
        try await setEDLHold("release")
        _ = try await receipt { $0.dropFirst(returnedLocal.transport.count).contains { $0.kind == "edl" && $0.status == 404 } }
        XCTAssertFalse(app.buttons["playback.information.open"].waitForExistence(timeout: 2))
        let cancelled = try await receipt()
        XCTAssertEqual(cancelled.transport.dropFirst(returnedLocal.transport.count).map(\.kind), ["edl-held", "edl"])
        XCTAssertEqual(cancelled.bookmark, returnedLocal.bookmark)

        openMovieDetails()
        chooseEdition(primary)
        tap(play, in: app)
        let closedPrimary = try await verifyOnline(after: cancelled.transport.count, source: primarySource)

        chooseEdition(alternate)
        let authored = try await receipt(route: "fixture/local-first/edit", method: "POST")
        XCTAssertTrue(authored.localFileExists)
        tap(play, in: app)
        let closedEdited = try await verifyOnline(after: closedPrimary, source: alternateSource, editLookups: 2, minimumStart: 70_000_000)

        let removed = try await receipt(method: "POST")
        XCTAssertFalse(removed.localFileExists)
        tap(play, in: app)
        _ = try await verifyOnline(after: closedEdited, source: alternateSource, minimumStart: 70_000_000)
    }

    @MainActor
    func testSelectingAlternateOriginalDownloadsAndOpensItOffline() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_EDITION_URL"],
              let url = URL(string: address), url.host() == "127.0.0.1" else {
            throw XCTSkip("Run with the disposable alternate-edition fixture.")
        }
        let title = try XCTUnwrap(environment["MOONFIN_EDITION_TITLE"])
        let item = try XCTUnwrap(environment["MOONFIN_EDITION_ITEM"])
        let version = try XCTUnwrap(environment["MOONFIN_EDITION_SELECTION"])
        continueAfterFailure = false
        let app = try openEditionViewer(address: address, environment: environment)
        selectTab("Search", in: app)
        let search = app.searchFields.firstMatch
        tap(search, in: app)
        search.typeText(title)
        tap(app.buttons["catalog.item.\(item)"].firstMatch, in: app)

        let versions = app.buttons["detail.version"].firstMatch
        for _ in 0..<5 where !versions.isHittable { app.swipeUp() }
        tap(versions, in: app)
        tap(app.buttons[version].firstMatch, in: app)
        XCTAssertTrue(versions.label.contains(version) || (versions.value as? String)?.contains(version) == true)

        let download = app.buttons["detail.download"].firstMatch
        for _ in 0..<6 where !download.isHittable { app.swipeDown() }
        tap(download, in: app)
        tap(app.buttons["Original"].firstMatch, in: app)
        let closeQuickLook = app.buttons["detail.quickLook.close"].firstMatch
        tap(closeQuickLook.exists ? closeQuickLook : app.navigationBars.buttons["BackButton"].firstMatch, in: app)
        let closeSearch = app.navigationBars.buttons["Close"].firstMatch
        if closeSearch.isHittable { closeSearch.tap() }
        selectTab("Downloads", in: app)
        let saved = app.buttons["downloads.item.\(item)"].firstMatch
        XCTAssertTrue(saved.waitForExistence(timeout: 30), app.debugDescription)
        tap(saved, in: app)
        XCTAssertTrue(app.buttons["playback.information.open"].waitForExistence(timeout: 10), app.debugDescription)
        let close = app.revealPlayerCloseControl()
        if !close.waitForExistence(timeout: 2) { _ = app.revealPlayerCloseControl() }
        tap(close, in: app)
    }

    // test/offline/download_subtitle_repair_test.dart verifies the exact selected-source PGS sidecar request.
    @MainActor
    func testStockAlternatePGSRepairsAndRendersOfflineAtTheSavedClock() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_EDITION_URL"], let url = URL(string: address), url.host() == "127.0.0.1",
              let key = environment["MOONFIN_EDITION_PGS_GATE"] else {
            throw XCTSkip("Run the disposable signed stock offline PGS fixture.")
        }
        continueAfterFailure = false
        let itemID = try XCTUnwrap(environment["MOONFIN_EDITION_ITEM"])
        let bitmapID = try XCTUnwrap(environment["MOONFIN_EDITION_PGS_TRACK"])
        let app = try openEditionViewer(address: address, environment: environment)
        selectTab("Downloads", in: app)
        let saved = app.buttons["downloads.item.\(itemID)"].firstMatch
        XCTAssertTrue(saved.waitForExistence(timeout: 10))

        struct Receipt: Decodable {
            let offline: Bool
            let episodeReads: Int
            let videoReads: Int
        }
        func receipt(_ route: String, method: String = "GET") async throws -> Receipt {
            var request = URLRequest(url: url.appending(path: "fixture/" + route))
            request.httpMethod = method
            request.setValue(key, forHTTPHeaderField: "X-Moonfin-Fixture-Key")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try JSONDecoder().decode(Receipt.self, from: data)
        }
        let stoppedProvider = try await receipt("details-offline", method: "POST")
        XCTAssertTrue(stoppedProvider.offline)
        tap(saved, in: app)

        let picture = app.coordinate(withNormalizedOffset: CGVector(dx: 0.27, dy: 0.60))
        func tapControl(_ control: XCUIElement) {
            if !control.waitForExistence(timeout: 2) || !control.isHittable { picture.tap() }
            XCTAssertTrue(control.isHittable, app.debugDescription)
            control.tap()
        }
        let pause = app.buttons["Pause"].firstMatch
        tapControl(pause)
        let timeline = app.buttons["playback.timeline.open"]
        func pausedElapsed() -> Int {
            tapControl(timeline)
            let label = app.staticTexts["playback.timeline.elapsed"]
            XCTAssertTrue(label.waitForExistence(timeout: 5))
            let parts = label.label.split(separator: ":").compactMap { Int($0) }
            XCTAssertFalse(parts.isEmpty)
            tap(app.buttons["Done"].firstMatch, in: app)
            return parts.reduce(0) { $0 * 60 + $1 }
        }
        let original = pausedElapsed()
        XCTAssertTrue((2...8).contains(original), "The local MP4 should resume near its saved three seconds.")
        let menu = app.buttons["playback.externalSubtitles"]
        tapControl(menu)
        tap(app.buttons["Kept alternate French"].firstMatch, in: app)
        let existingText = app.staticTexts["playback.subtitleText"]
        XCTAssertTrue(existingText.waitForExistence(timeout: 6))
        XCTAssertEqual(existingText.label, "Z Alternate caption")

        tapControl(menu)
        let exactBitmap = app.buttons["playback.captions.primary.external.\(bitmapID)"].firstMatch
        let bitmap = exactBitmap.exists ? exactBitmap
            : app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", "PGS")).firstMatch
        XCTAssertTrue(bitmap.waitForExistence(timeout: 6), "The repaired exact alternate PGS track must be selectable offline.")
        tap(bitmap, in: app)
        let image = app.images["playback.subtitleBitmap"].firstMatch
        XCTAssertTrue(image.waitForExistence(timeout: 8))
        XCTAssertFalse(existingText.exists)
        let drawn = try await waitsForBitmap(drawn: true)
        XCTAssertTrue(drawn, "The genuine palette and RLE glyph pixels should be visible in the offline MP4.")
        XCTAssertEqual(pausedElapsed(), original)

        if environment["MOONFIN_EDITION_PGS_LARGE"] == "1" {
            func jump(to fraction: CGFloat) {
                tapControl(timeline)
                let slider = app.sliders["Playback Position"].firstMatch
                XCTAssertTrue(slider.waitForExistence(timeout: 5))
                slider.adjust(toNormalizedSliderPosition: fraction)
                tap(app.buttons["Jump to Position"].firstMatch, in: app)
                XCTAssertTrue(app.navigationBars["Playback Timeline"].waitForNonExistence(timeout: 6))
            }
            jump(to: 0.8)
            XCTAssertTrue(image.waitForNonExistence(timeout: 5), "A paused jump past the authored clear removes the 4K bitmap.")
            let afterClear = pausedElapsed()
            XCTAssertTrue((13...17).contains(afterClear))
            jump(to: CGFloat(original) / 18)
            XCTAssertTrue(image.waitForExistence(timeout: 6), "A paused jump back must restore the same authored bitmap.")
            let redrawn = try await waitsForBitmap(drawn: true)
            XCTAssertTrue(redrawn)
            XCTAssertEqual(pausedElapsed(), original, accuracy: 1)
        }

        tapControl(menu)
        tap(app.buttons["Off"].firstMatch, in: app)
        XCTAssertTrue(image.waitForNonExistence(timeout: 5))
        let cleared = try await waitsForBitmap(drawn: false)
        XCTAssertTrue(cleared, "Off must clear the bitmap on the same paused frame.")
        XCTAssertEqual(pausedElapsed(), original, accuracy: environment["MOONFIN_EDITION_PGS_LARGE"] == "1" ? 1 : 0)
        let local = try await receipt("details-receipt")
        XCTAssertTrue(local.offline)
        XCTAssertEqual(local.episodeReads, 0)
        XCTAssertEqual(local.videoReads, 0)
        print("Offline PGS playback used zero item, media or caption requests at the same paused source clock.")
        tapControl(app.playerCloseControl)
        XCTAssertTrue(saved.waitForExistence(timeout: 8))
    }

    @MainActor
    private func waitsForBitmap(drawn: Bool) async throws -> Bool {
        let width = 160, height = 320
        for _ in 0..<20 {
            let image = try XCTUnwrap(XCUIScreen.main.screenshot().image.cgImage)
            var pixels = [UInt8](repeating: 0, count: width * height * 4)
            let rendered = pixels.withUnsafeMutableBytes { bytes -> Bool in
                let info = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
                guard let context = CGContext(data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                              bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: info) else { return false }
                context.interpolationQuality = .none
                context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
                return true
            }
            XCTAssertTrue(rendered)
            var green = 0, yellow = 0
            for y in 108..<212 {
                for x in 27..<133 {
                    let index = (y * width + x) * 4
                    let r = Int(pixels[index]), g = Int(pixels[index + 1]), b = Int(pixels[index + 2])
                    if g > r + 45, g > b + 15 { green += 1 }
                    if r > 115, g > 115, min(r, g) > b + 55, abs(r - g) < 45 { yellow += 1 }
                }
            }
            if green > 400, drawn ? yellow > 35 : yellow < 8 { return true }
            try await Task.sleep(for: .milliseconds(250))
        }
        return false
    }

    @MainActor
    private func openEditionViewer(address: String, environment: [String: String]) throws -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-finishedWelcome", "YES", "-startupAccountBehavior", "chooseEveryTime",
                               "-downloadWiFiOnly", "NO", "-downloadStorageLimitMB", "0", "-resumePlayback", "YES"]
        app.launch()
        let user = try XCTUnwrap(environment["MOONFIN_EDITION_USER"])
        let password = environment["MOONFIN_EDITION_PASSWORD"] ?? ""
        for (field, value) in [(app.textFields["login.address"], address), (app.textFields["login.username"], user),
                               (app.secureTextFields["login.password"], password)] where !value.isEmpty {
            for _ in 0..<28 where !field.isHittable { app.swipeUp(velocity: .fast) }
            tap(field, in: app)
            field.typeText(value)
        }
        tap(app.buttons["login.signIn"], in: app)
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 15), app.debugDescription)
        let passwordSave = app.sheets["Save Password?"]
        let postponePasswordSave = passwordSave.buttons["Not Now"]
        if postponePasswordSave.waitForExistence(timeout: 3) {
            postponePasswordSave.tap()
            if !passwordSave.waitForNonExistence(timeout: 2), postponePasswordSave.isHittable {
                postponePasswordSave.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            }
            XCTAssertTrue(passwordSave.waitForNonExistence(timeout: 5), app.debugDescription)
        }
        return app
    }

    @MainActor
    private func selectTab(_ name: String, in app: XCUIApplication) {
        let nativeTab = app.tabBars.buttons[name].firstMatch
        let tab = nativeTab.exists ? nativeTab : app.buttons[name].firstMatch
        for _ in 0..<4 where !tab.isHittable { app.swipeDown() }
        tap(tab, in: app)
    }

    @MainActor
    private func tap(_ element: XCUIElement, in app: XCUIApplication) {
        XCTAssertTrue(element.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(element.isHittable, app.debugDescription)
        element.tap()
    }
}
#endif
