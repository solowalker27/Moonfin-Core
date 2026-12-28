import Foundation
import XCTest
@testable import MoonfinNative

final class CaptionAppearanceTests: XCTestCase {
    // test/playback/subtitle_style_test.dart
    func testStoredOffsetsAreClampedForRenderingAndPreservedWhenReading() throws {
        let legacy = CaptionAppearance(data: Data(#"{"verticalOffset":0.50,"textSize":120,"backgroundOpacity":2}"#.utf8))
        XCTAssertEqual(legacy.verticalOffset, 0.50)
        XCTAssertEqual(legacy.renderedOffset, 0.36)
        XCTAssertEqual(legacy.renderedTextSize, 48)
        XCTAssertEqual(legacy.renderedOpacity, 1)
        let saved = CaptionAppearance(data: legacy.data)
        XCTAssertEqual(saved.verticalOffset, 0.50)
    }

    func testPartialPreferencesUseReadableDefaultsAndResetRestoresThem() {
        let saved = CaptionAppearance(data: Data(#"{"foreground":"yellow","emphasis":true}"#.utf8))
        XCTAssertEqual(saved.foreground, .yellow)
        XCTAssertTrue(saved.emphasis)
        XCTAssertEqual(saved.renderedOpacity, CaptionAppearance().renderedOpacity)
        XCTAssertEqual(CaptionAppearance(data: Data("invalid".utf8)), CaptionAppearance())
    }

    func testJellyfinPhoneProfilesKeepLegacyChoicesAndApplyThePinnedHDRDefault() {
        let legacy = CaptionProfiles(
            standard: Data(#"{"textSize":26,"foreground":"cyan","emphasis":true,"backgroundOpacity":0.5}"#.utf8),
            alternate: Data(#"{"textSize":32,"foreground":"yellow","verticalOffset":0.12}"#.utf8),
            separateHDR: true
        )
        let fresh = JellyfinIPhoneCaptionProfiles(data: Data())
        XCTAssertTrue(fresh.separatesHDR(for: "viewer", legacy: legacy))
        XCTAssertEqual(fresh.appearance(for: "viewer", isHDR: false, legacy: legacy), legacy.standard)
        XCTAssertEqual(fresh.appearance(for: "viewer", isHDR: true, legacy: legacy), legacy.highDynamicRange)

        let missingHDR = CaptionProfiles(standard: legacy.standard.data, separateHDR: true)
        let newHDR = fresh.appearance(for: "viewer", isHDR: true, legacy: missingHDR)
        XCTAssertEqual(newHDR.paletteForeground, .gray)
        XCTAssertEqual(newHDR.textSize, 26)
        XCTAssertTrue(newHDR.emphasis)
    }

    func testJellyfinPhoneProfilesPersistSeparatelyByViewerAndOutput() {
        let legacy = CaptionProfiles()
        var store = JellyfinIPhoneCaptionProfiles(data: Data())
        var first = CaptionAppearance()
        first.paletteForeground = .yellow
        first.emphasis = true
        store.save(first, for: "viewer", isHDR: false)
        store.setSeparatesHDR(true, for: "viewer")
        var hdr = CaptionAppearance()
        hdr.paletteForeground = .green
        store.save(hdr, for: "viewer", isHDR: true)
        var second = CaptionAppearance()
        second.paletteForeground = .cyan
        store.save(second, for: "peer", isHDR: false)

        var reloaded = JellyfinIPhoneCaptionProfiles(data: store.data)
        XCTAssertEqual(reloaded.appearance(for: "viewer", isHDR: false, legacy: legacy), first)
        XCTAssertEqual(reloaded.appearance(for: "viewer", isHDR: true, legacy: legacy), hdr)
        XCTAssertFalse(reloaded.separatesHDR(for: "peer", legacy: legacy))
        XCTAssertEqual(reloaded.appearance(for: "peer", isHDR: true, legacy: legacy), second)
        XCTAssertEqual(reloaded.appearance(for: "unseen", isHDR: false, legacy: legacy), CaptionAppearance())
        reloaded.setSeparatesHDR(false, for: "viewer")
        XCTAssertEqual(reloaded.appearance(for: "viewer", isHDR: true, legacy: legacy), first)
        reloaded.setSeparatesHDR(true, for: "viewer")
        XCTAssertEqual(reloaded.appearance(for: "viewer", isHDR: true, legacy: legacy), hdr)
        XCTAssertFalse(CaptionProfiles.isHDR(range: "HDR10", isTranscoding: true))
    }
}
