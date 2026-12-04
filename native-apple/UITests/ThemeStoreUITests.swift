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
