#if os(iOS)
import UIKit
import XCTest

final class ThemeStoreUITests: XCTestCase {
    func testLiveCommunityThemeCanBeSavedAppliedRestoredAndRemoved() throws {
        guard ProcessInfo.processInfo.environment["MOONFIN_LIVE_THEME_STORE"] == "1" else {
            throw XCTSkip("Run with the opt-in live Theme Store catalog.")
        }
        let app = XCUIApplication()
        app.launchArguments = ["--demo"]
        app.launch()

        openStore(app)
        var saved = app.buttons["themeStore.saved.dracula"]
        if saved.exists { remove(saved, in: app) }

        let dracula = app.buttons["themeStore.catalog.dracula"]
        XCTAssertTrue(dracula.waitForExistence(timeout: 18))
        if !dracula.isHittable { app.swipeUp() }
        dracula.tap()
        let install = app.buttons["Save and Apply"]
        XCTAssertTrue(install.waitForExistence(timeout: 18))
        install.tap()
        XCTAssertTrue(app.staticTexts["Active Theme"].waitForExistence(timeout: 8))

        app.terminate()
        app.launch()
        openStore(app)
        XCTAssertTrue(app.descendants(matching: .any)["themeStore.selected"].firstMatch.waitForExistence(timeout: 10))
        saved = app.buttons["themeStore.saved.dracula"]
        remove(saved, in: app)
        XCTAssertFalse(app.buttons["themeStore.saved.dracula"].exists)
    }

    func testSavedTypefacePreviewsAppliesAndSurvivesRelaunch() throws {
        guard ProcessInfo.processInfo.environment["MOONFIN_THEME_TYPE_FIXTURE"] == "1" else {
            throw XCTSkip("Run with the simulator’s saved community typography fixture.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--demo", "-homeRowsStyle", "v1",
                               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL"]
        app.launch()
        let systemHeading = try liveHeading(in: app)

        openStore(app)
        let saved = app.buttons["themeStore.saved.type_sample"]
        XCTAssertTrue(saved.waitForExistence(timeout: 10))
        saved.tap()
        let sample = app.staticTexts["themeStore.typography.title"]
        XCTAssertTrue(sample.waitForExistence(timeout: 8))
        XCTAssertTrue(sample.isHittable)
        let apply = app.buttons["Apply Theme"]
        if !apply.isHittable { app.swipeUp() }
        XCTAssertTrue(apply.isHittable)
        apply.tap()
        XCTAssertTrue(app.staticTexts["Active Theme"].waitForExistence(timeout: 8))
        app.tabBars.buttons["Home"].tap()
        let themedHeading = try liveHeading(in: app)
        XCTAssertGreaterThan(themedHeading, systemHeading * 1.15)

        app.terminate()
        app.launch()
        XCTAssertEqual(try liveHeading(in: app), themedHeading, accuracy: 2)
    }

    private func liveHeading(in app: XCUIApplication) throws -> CGFloat {
        let heading = app.staticTexts["catalog.shelf.heading.builtin:latest"]
        for _ in 0..<6 where !heading.isHittable { app.swipeUp() }
        XCTAssertTrue(heading.waitForExistence(timeout: 10))
        XCTAssertGreaterThan(heading.frame.width, 0)
        return heading.frame.width
    }

    func testSavedThemeGlowIsPaintedInPreviewAndLiveHomeHeading() throws {
        guard ProcessInfo.processInfo.environment["MOONFIN_THEME_GLOW_FIXTURE"] == "1" else {
            throw XCTSkip("Run with the simulator’s saved community text glow fixture.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--demo", "-homeRowsStyle", "v1"]
        app.launch()
        _ = try liveHeading(in: app)
        let heading = app.staticTexts["catalog.shelf.heading.builtin:latest"]
        let baseline = try cyanPixels(in: heading.screenshot())

        openStore(app)
        let saved = app.buttons["themeStore.saved.glow_sample"]
        XCTAssertTrue(saved.waitForExistence(timeout: 10))
        saved.tap()
        let sample = app.staticTexts["themeStore.typography.title"]
        XCTAssertTrue(sample.waitForExistence(timeout: 8))
        XCTAssertGreaterThan(try cyanPixels(in: sample.screenshot()), 24)

        let apply = app.buttons["Apply Theme"]
        if !apply.isHittable { app.swipeUp() }
        XCTAssertTrue(apply.isHittable)
        apply.tap()
        XCTAssertTrue(app.staticTexts["Active Theme"].waitForExistence(timeout: 8))
        app.tabBars.buttons["Home"].tap()
        _ = try liveHeading(in: app)
        XCTAssertGreaterThan(try cyanPixels(in: heading.screenshot()), baseline + 24)
    }

    func testSavedThemeFramesPreviewAndHomeCardWithoutBlockingTitleNavigation() throws {
        guard ProcessInfo.processInfo.environment["MOONFIN_THEME_CARD_FIXTURE"] == "1" else {
            throw XCTSkip("Run with the simulator’s saved community card frame fixture.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--demo", "-homeRowsStyle", "v1"]
        app.launch()
        let card = app.buttons["catalog.item.silent-coast"].firstMatch
        for _ in 0..<5 where !card.isHittable { app.swipeUp() }
        XCTAssertTrue(card.isHittable)
        let baseline = try magentaPixels(in: card.screenshot())

        openStore(app)
        let saved = app.buttons["themeStore.saved.frame_sample"]
        XCTAssertTrue(saved.waitForExistence(timeout: 10))
        saved.tap()
        let sample = app.descendants(matching: .any)["themeStore.card.preview"].firstMatch
        XCTAssertTrue(sample.waitForExistence(timeout: 8))
        XCTAssertGreaterThan(try magentaPixels(in: sample.screenshot()), 64)

        let apply = app.buttons["Apply Theme"]
        if !apply.isHittable { app.swipeUp() }
        XCTAssertTrue(apply.isHittable)
        apply.tap()
        XCTAssertTrue(app.staticTexts["Active Theme"].waitForExistence(timeout: 8))
        app.tabBars.buttons["Home"].tap()
        for _ in 0..<5 where !card.isHittable { app.swipeUp() }
        XCTAssertTrue(card.isHittable)
        XCTAssertGreaterThan(try magentaPixels(in: card.screenshot()), baseline + 64)
        card.tap()
        XCTAssertTrue(app.navigationBars["Details"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["The Silent Coast"].firstMatch.waitForExistence(timeout: 8))
    }

    func testSavedGlassThemePaintsAStaticBloomBehindLiveHome() throws {
        guard ProcessInfo.processInfo.environment["MOONFIN_THEME_GLASS_FIXTURE"] == "1" else {
            throw XCTSkip("Run with the simulator’s saved community Glass fixture.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--demo", "-homeRowsStyle", "v1",
                               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL"]
        app.launch()
        let featured = app.buttons["catalog.featured"]
        XCTAssertTrue(featured.waitForExistence(timeout: 10))
        let baseline = try blueVariation(in: app.screenshot(), row: 0.15, inset: 0.025)

        openStore(app)
        let saved = app.buttons["themeStore.saved.glass_sample"]
        XCTAssertTrue(saved.waitForExistence(timeout: 10))
        saved.tap()
        let preview = app.descendants(matching: .any)["themeStore.glass.preview"].firstMatch
        XCTAssertTrue(preview.waitForExistence(timeout: 8))
        XCTAssertGreaterThan(try blueVariation(in: preview.screenshot(), row: 0.16, inset: 0.12), 9)

        let apply = app.buttons["Apply Theme"]
        if !apply.isHittable { app.swipeUp() }
        XCTAssertTrue(apply.isHittable)
        apply.tap()
        XCTAssertTrue(app.staticTexts["Active Theme"].waitForExistence(timeout: 8))
        app.tabBars.buttons["Home"].tap()
        XCTAssertTrue(featured.waitForExistence(timeout: 8))
        XCTAssertGreaterThan(try blueVariation(in: app.screenshot(), row: 0.15, inset: 0.025), baseline + 12)
        featured.tap()
        XCTAssertTrue(app.navigationBars["Details"].waitForExistence(timeout: 8))
    }

    func testSavedPixelThemeDrawsHardFramesInPreviewAndTappableHomeArtwork() throws {
        guard ProcessInfo.processInfo.environment["MOONFIN_THEME_PIXEL_FIXTURE"] == "1" else {
            throw XCTSkip("Run with the simulator’s saved community Pixel fixture.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--demo", "-homeRowsStyle", "v1"]
        app.launch()
        openStore(app)
        let saved = app.buttons["themeStore.saved.pixel_sample"]
        XCTAssertTrue(saved.waitForExistence(timeout: 10))
        saved.tap()
        let preview = app.descendants(matching: .any)["themeStore.card.preview"].firstMatch
        XCTAssertTrue(preview.waitForExistence(timeout: 8))
        try checkPixelFrame(in: preview)

        let apply = app.buttons["Apply Theme"]
        if !apply.isHittable { app.swipeUp() }
        XCTAssertTrue(apply.isHittable)
        apply.tap()
        XCTAssertTrue(app.staticTexts["Active Theme"].waitForExistence(timeout: 8))
        app.tabBars.buttons["Home"].tap()
        let card = app.buttons["catalog.item.silent-coast"].firstMatch
        for _ in 0..<5 where !card.isHittable { app.swipeUp() }
        XCTAssertTrue(card.isHittable)
        if card.frame.maxY > app.frame.maxY * 0.86 {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.77))
                .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.52)))
        }
        XCTAssertTrue(card.isHittable)
        try checkPixelFrame(in: card)
        card.tap()
        XCTAssertTrue(app.navigationBars["Details"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["The Silent Coast"].firstMatch.waitForExistence(timeout: 8))
    }

    private func checkPixelFrame(in element: XCUIElement) throws {
        let image = try XCTUnwrap(element.screenshot().image.cgImage)
        let scale = CGFloat(image.width) / element.frame.width
        let y = Int(Double(image.height) * 0.31)
        let stripe = try [4.35, 4.65, 5.0, 5.35, 5.65].map { distance in
            try pixel(in: image, x: image.width - Int(distance * scale), y: y)
        }
        XCTAssertTrue(stripe.contains { $0.red > 190 && $0.green < 65 && $0.blue > 190 },
                      "\(element.identifier) inset stroke \(stripe)")
        let shadow = try pixel(in: image, x: image.width - Int(2 * scale), y: y)
        XCTAssertLessThan(max(shadow.red, shadow.green, shadow.blue), 110)
        XCTAssertLessThan(abs(shadow.red - shadow.blue), 20)
    }

    private func blueVariation(in screenshot: XCUIScreenshot, row: Double, inset: Double) throws -> Int {
        let image = try XCTUnwrap(screenshot.image.cgImage)
        let y = Int(Double(image.height) * row)
        let left = try pixel(in: image, x: Int(Double(image.width) * inset), y: y)
        let right = try pixel(in: image, x: Int(Double(image.width) * (1 - inset)), y: y)
        return (right.blue - right.red) - (left.blue - left.red)
    }

    private func pixel(in image: CGImage, x: Int, y: Int) throws -> (red: Int, green: Int, blue: Int) {
        let sample = try XCTUnwrap(image.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)))
        var rgba = [UInt8](repeating: 0, count: 4)
        let drew = rgba.withUnsafeMutableBytes { bytes in
            guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
                  let context = CGContext(data: bytes.baseAddress, width: 1, height: 1,
                                          bitsPerComponent: 8, bytesPerRow: 4, space: colorSpace,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(sample, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            return true
        }
        XCTAssertTrue(drew)
        return (Int(rgba[0]), Int(rgba[1]), Int(rgba[2]))
    }

    private func cyanPixels(in screenshot: XCUIScreenshot) throws -> Int {
        try matchingPixels(in: screenshot) { red, green, blue in red < 100 && green > 130 && blue > 130 }
    }

    private func magentaPixels(in screenshot: XCUIScreenshot) throws -> Int {
        try matchingPixels(in: screenshot) { red, green, blue in red > 190 && green < 65 && blue > 190 }
    }

    private func matchingPixels(in screenshot: XCUIScreenshot, _ matches: (UInt8, UInt8, UInt8) -> Bool) throws -> Int {
        let image = try XCTUnwrap(screenshot.image.cgImage)
        let width = image.width
        let height = image.height
        var rgba = [UInt8](repeating: 0, count: width * height * 4)
        let rendered = rgba.withUnsafeMutableBytes { bytes in
            guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
                  let context = CGContext(data: bytes.baseAddress, width: width, height: height,
                                          bitsPerComponent: 8, bytesPerRow: width * 4, space: colorSpace,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        XCTAssertTrue(rendered)
        return stride(from: 0, to: rgba.count, by: 4).filter {
            matches(rgba[$0], rgba[$0 + 1], rgba[$0 + 2])
        }.count
    }

    private func openStore(_ app: XCUIApplication) {
        let settings = app.tabBars.buttons["Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 10))
        settings.tap()
        let store = app.buttons["settings.themeStore"]
        if !store.isHittable { app.swipeUp() }
        XCTAssertTrue(store.waitForExistence(timeout: 10))
        store.tap()
    }

    private func remove(_ saved: XCUIElement, in app: XCUIApplication) {
        XCTAssertTrue(saved.waitForExistence(timeout: 8))
        saved.tap()
        let button = app.buttons["Remove Theme"]
        XCTAssertTrue(button.waitForExistence(timeout: 8))
        button.tap()
        let confirmation = app.sheets.buttons["Remove Theme"].firstMatch
        XCTAssertTrue(confirmation.waitForExistence(timeout: 8))
        confirmation.tap()
        XCTAssertTrue(app.navigationBars["Theme Store"].waitForExistence(timeout: 8))
    }
}
#endif
