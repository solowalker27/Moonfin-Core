#if os(iOS)
import CoreGraphics
import Foundation
import XCTest

final class OfflineDownloadEditionUITests: XCTestCase {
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
