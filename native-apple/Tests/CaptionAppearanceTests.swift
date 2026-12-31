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

    func testIPhoneLivePrimaryAppearanceEditsOnlyTheResolvedViewerProfile() {
        let legacy = CaptionProfiles()
        var profiles = JellyfinIPhoneCaptionProfiles(data: Data())
        var ownerStandard = CaptionAppearance()
        ownerStandard.paletteForeground = .yellow
        var ownerHDR = CaptionAppearance()
        ownerHDR.paletteForeground = .cyan
        var peer = CaptionAppearance()
        peer.textSize = 26
        peer.verticalOffset = 0.08
        profiles.save(ownerStandard, for: "owner", isHDR: false)
        profiles.save(ownerHDR, for: "owner", isHDR: true)
        profiles.save(peer, for: "peer", isHDR: false)
        profiles.setSeparatesHDR(false, for: "owner")

        profiles.applyLiveEdit(.size(32), for: "owner", isHDR: true, legacy: legacy)
        profiles.applyLiveEdit(.verticalOffset(0.14), for: "owner", isHDR: true, legacy: legacy)
        ownerStandard.textSize = 32
        ownerStandard.verticalOffset = 0.14
        XCTAssertEqual(profiles.appearance(for: "owner", isHDR: false, legacy: legacy), ownerStandard)

        profiles.setSeparatesHDR(true, for: "owner")
        XCTAssertEqual(profiles.appearance(for: "owner", isHDR: true, legacy: legacy), ownerHDR)
        profiles.applyLiveEdit(.size(36), for: "owner", isHDR: true, legacy: legacy)
        profiles.applyLiveEdit(.verticalOffset(0.16), for: "owner", isHDR: true, legacy: legacy)
        ownerHDR.textSize = 36
        ownerHDR.verticalOffset = 0.16

        let saved = JellyfinIPhoneCaptionProfiles(data: profiles.data)
        XCTAssertEqual(saved.appearance(for: "owner", isHDR: true, legacy: legacy), ownerHDR)
        XCTAssertEqual(saved.appearance(for: "owner", isHDR: false, legacy: legacy), ownerStandard)
        XCTAssertEqual(saved.appearance(for: "peer", isHDR: false, legacy: legacy), peer)
    }

    func testJellyfinPhoneProfilesKeepLegacyChoicesAndApplyThePinnedHDRDefault() {
        let legacy = CaptionProfiles(
            standard: Data(#"{"textSize":26,"foreground":"cyan","emphasis":true,"backgroundOpacity":0.5}"#.utf8),
            alternate: Data(#"{"textSize":32,"foreground":"yellow","verticalOffset":0.12}"#.utf8),
            separateHDR: true
        )
        let fresh = JellyfinIPhoneCaptionProfiles(data: Data())
        XCTAssertTrue(fresh.separatesHDR(for: "viewer", legacy: legacy))
        var expectedStandard = legacy.standard
        expectedStandard.verticalOffset = 0.04
        XCTAssertEqual(fresh.appearance(for: "viewer", isHDR: false, legacy: legacy), expectedStandard)
        var expectedHDR = legacy.highDynamicRange
        expectedHDR.paletteBackground = .transparent
        XCTAssertEqual(fresh.appearance(for: "viewer", isHDR: true, legacy: legacy), expectedHDR)

        let missingHDR = CaptionProfiles(standard: legacy.standard.data, separateHDR: true)
        let newHDR = fresh.appearance(for: "viewer", isHDR: true, legacy: missingHDR)
        XCTAssertEqual(newHDR.paletteForeground, .gray)
        XCTAssertEqual(newHDR.textSize, 20)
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
        var defaults = CaptionAppearance()
        defaults.paletteBackground = .transparent
        defaults.verticalOffset = 0.04
        XCTAssertEqual(reloaded.appearance(for: "unseen", isHDR: false, legacy: legacy), defaults)
        reloaded.setSeparatesHDR(false, for: "viewer")
        XCTAssertEqual(reloaded.appearance(for: "viewer", isHDR: true, legacy: legacy), first)
        reloaded.setSeparatesHDR(true, for: "viewer")
        XCTAssertEqual(reloaded.appearance(for: "viewer", isHDR: true, legacy: legacy), hdr)
        XCTAssertFalse(CaptionProfiles.isHDR(range: "HDR10", isTranscoding: true))
    }

    // ios/RunnerTests/RunnerTests.swift exercises the shared stroke and shadow on actual Apple text.
    func testIPhoneTextEffectsKeepOutlineByOutputAndShadowByViewer() {
        let legacy = CaptionProfiles(standard: Data(#"{"foreground":"cyan","textSize":26}"#.utf8), separateHDR: true)
        let old = Data(#"{"viewer":{"standard":{"textSize":24},"hdr":{"textSize":28}}}"#.utf8)
        var profiles = JellyfinIPhoneCaptionProfiles(data: old)
        XCTAssertNil(profiles.textEffects(for: "viewer"))
        XCTAssertNil(profiles.appearance(for: "viewer", isHDR: false, legacy: legacy).paletteOutline)
        XCTAssertEqual(profiles.appearance(for: "viewer", isHDR: false, legacy: legacy).textSize, 24)

        var standard = profiles.appearance(for: "viewer", isHDR: false, legacy: legacy)
        var hdr = profiles.appearance(for: "viewer", isHDR: true, legacy: legacy)
        standard.paletteOutline = .green
        hdr.paletteOutline = .transparent
        profiles.save(standard, for: "viewer", isHDR: false)
        profiles.save(hdr, for: "viewer", isHDR: true)
        var effects = CaptionTextEffects()
        XCTAssertFalse(effects.castsShadow)
        XCTAssertEqual(effects.strokeWidth, .standard)
        effects.strokeWidth = .large
        effects.castsShadow = true
        effects.shadowIntensity = 100
        effects.shadowOffset = 8
        effects.shadowBlur = 0
        profiles.setTextEffects(effects, for: "viewer")

        var restored = JellyfinIPhoneCaptionProfiles(data: profiles.data)
        XCTAssertEqual(restored.appearance(for: "viewer", isHDR: false, legacy: legacy), standard)
        XCTAssertEqual(restored.appearance(for: "viewer", isHDR: true, legacy: legacy), hdr)
        XCTAssertEqual(restored.textEffects(for: "viewer"), effects)
        XCTAssertNil(restored.textEffects(for: "peer"))
        XCTAssertNil(restored.appearance(for: "peer", isHDR: true, legacy: legacy).paletteOutline)
        restored.setSeparatesHDR(false, for: "viewer")
        XCTAssertEqual(restored.appearance(for: "viewer", isHDR: true, legacy: legacy).paletteOutline, .green)
        XCTAssertEqual(restored.textEffects(for: "viewer"), effects)
        restored.setSeparatesHDR(true, for: "viewer")
        XCTAssertEqual(restored.appearance(for: "viewer", isHDR: true, legacy: legacy).paletteOutline, .transparent)
    }

    func testJellyfinPhoneBackgroundKeepsExplicitLegacyOpacityAndDefaultsUnsavedOutputToTransparent() {
        let legacy = CaptionProfiles(
            standard: Data(#"{"textSize":26,"backgroundOpacity":0.25}"#.utf8),
            alternate: Data(#"{"foreground":"cyan","backgroundOpacity":0.5}"#.utf8),
            separateHDR: true
        )
        let profiles = JellyfinIPhoneCaptionProfiles(data: Data())
        let standard = profiles.appearance(for: "one", isHDR: false, legacy: legacy)
        let hdr = profiles.appearance(for: "one", isHDR: true, legacy: legacy)
        XCTAssertNil(standard.paletteBackground)
        XCTAssertEqual(standard.renderedOpacity, 0.25)
        XCTAssertNil(hdr.paletteBackground)
        XCTAssertEqual(hdr.renderedOpacity, 0.5)
        XCTAssertEqual(standard.textSize, 26)
        XCTAssertEqual(hdr.foreground, .cyan)

        let standardOnly = CaptionProfiles(standard: legacy.standard.data, separateHDR: true)
        XCTAssertEqual(profiles.appearance(for: "one", isHDR: true, legacy: standardOnly).paletteBackground,
                       .transparent)
        XCTAssertEqual(profiles.appearance(for: "one", isHDR: false, legacy: CaptionProfiles()).paletteBackground,
                       .transparent)

        let existing = Data(#"{"one":{"standard":{"backgroundOpacity":0.78},"hdr":{"backgroundOpacity":1},"separatesHDR":true}}"#.utf8)
        let migrated = JellyfinIPhoneCaptionProfiles(data: existing)
        let existingStandard = migrated.appearance(for: "one", isHDR: false, legacy: CaptionProfiles())
        XCTAssertNil(existingStandard.paletteBackground)
        XCTAssertEqual(existingStandard.renderedOpacity, 0.78)
        XCTAssertEqual(migrated.appearance(for: "one", isHDR: true, legacy: CaptionProfiles()).renderedOpacity, 1)
    }

    func testJellyfinPhoneNamedBackgroundPersistsPerSlotWithoutChangingOtherStyleFields() {
        let legacy = CaptionProfiles()
        var profiles = JellyfinIPhoneCaptionProfiles(data: Data())
        var standard = CaptionAppearance()
        standard.paletteForeground = .yellow
        standard.paletteBackground = .red
        standard.emphasis = true
        profiles.save(standard, for: "one", isHDR: false)
        var hdr = CaptionAppearance()
        hdr.paletteBackground = .semiTransparentWhite
        profiles.save(hdr, for: "one", isHDR: true)
        profiles.setSeparatesHDR(true, for: "one")
        let loaded = JellyfinIPhoneCaptionProfiles(data: profiles.data)
        XCTAssertEqual(loaded.appearance(for: "one", isHDR: false, legacy: legacy), standard)
        XCTAssertEqual(loaded.appearance(for: "one", isHDR: true, legacy: legacy), hdr)
        XCTAssertEqual(loaded.appearance(for: "two", isHDR: false, legacy: legacy).paletteBackground, .transparent)

        var cleared = standard
        cleared.paletteBackground = .transparent
        profiles.save(cleared, for: "one", isHDR: false)
        let restored = JellyfinIPhoneCaptionProfiles(data: profiles.data)
        XCTAssertEqual(restored.appearance(for: "one", isHDR: false, legacy: legacy), cleared)
        XCTAssertEqual(restored.appearance(for: "one", isHDR: true, legacy: legacy), hdr)
    }

    func testJellyfinPhonePositionKeepsLegacyOffsetsAndDefaultsOnlyUnsavedSlots() {
        let legacy = CaptionProfiles(
            standard: Data(#"{"verticalOffset":0.05}"#.utf8),
            alternate: Data(#"{"verticalOffset":0}"#.utf8),
            separateHDR: true
        )
        var profiles = JellyfinIPhoneCaptionProfiles(data: Data())
        XCTAssertEqual(profiles.appearance(for: "viewer", isHDR: false, legacy: legacy).verticalOffset, 0.05)
        XCTAssertEqual(profiles.appearance(for: "viewer", isHDR: true, legacy: legacy).verticalOffset, 0)
        let withoutHDRPosition = CaptionProfiles(standard: legacy.standard.data, separateHDR: true)
        XCTAssertEqual(profiles.appearance(for: "viewer", isHDR: true, legacy: withoutHDRPosition).verticalOffset, 0.04)

        var standard = CaptionAppearance()
        standard.verticalOffset = 0
        profiles.save(standard, for: "viewer", isHDR: false)
        profiles.setSeparatesHDR(true, for: "viewer")
        var hdr = CaptionAppearance()
        hdr.verticalOffset = 0.24
        profiles.save(hdr, for: "viewer", isHDR: true)
        let restored = JellyfinIPhoneCaptionProfiles(data: profiles.data)
        XCTAssertEqual(restored.appearance(for: "viewer", isHDR: false, legacy: legacy).verticalOffset, 0)
        XCTAssertEqual(restored.appearance(for: "viewer", isHDR: true, legacy: legacy).verticalOffset, 0.24)
        XCTAssertEqual(restored.appearance(for: "peer", isHDR: false, legacy: CaptionProfiles()).verticalOffset, 0.04)
    }

    func testJellyfinPhoneSizeUsesPinnedStepsAndKeepsOffGridProfileValues() {
        let choices = JellyfinIPhoneCaptionProfiles.textSizeChoices(including: 23.5)
        XCTAssertEqual(choices.filter { $0 != 23.5 }, stride(from: 12, through: 48, by: 2).map { Double($0) })
        XCTAssertTrue(choices.contains(23.5))
        XCTAssertEqual(JellyfinIPhoneCaptionProfiles.textSizeChoices(including: 20).count, 19)

        let legacy = CaptionProfiles(standard: Data(#"{"textSize":23.5}"#.utf8),
                                     alternate: Data(#"{"textSize":17}"#.utf8), separateHDR: true)
        var profiles = JellyfinIPhoneCaptionProfiles(data: Data())
        XCTAssertEqual(profiles.appearance(for: "viewer", isHDR: false, legacy: legacy).textSize, 23.5)
        XCTAssertEqual(profiles.appearance(for: "viewer", isHDR: true, legacy: legacy).textSize, 17)
        let noLegacyHDRSize = CaptionProfiles(standard: legacy.standard.data, separateHDR: true)
        XCTAssertEqual(profiles.appearance(for: "viewer", isHDR: true, legacy: noLegacyHDRSize).textSize, 20)

        var standard = CaptionAppearance()
        standard.textSize = 26
        profiles.save(standard, for: "viewer", isHDR: false)
        var hdr = CaptionAppearance()
        hdr.textSize = 22
        profiles.save(hdr, for: "viewer", isHDR: true)
        profiles.setSeparatesHDR(true, for: "viewer")
        let restored = JellyfinIPhoneCaptionProfiles(data: profiles.data)
        XCTAssertEqual(restored.appearance(for: "viewer", isHDR: false, legacy: legacy).textSize, 26)
        XCTAssertEqual(restored.appearance(for: "viewer", isHDR: true, legacy: legacy).textSize, 22)
        XCTAssertEqual(restored.appearance(for: "peer", isHDR: false, legacy: CaptionProfiles()).textSize, 20)
    }

    func testJellyfinPhoneTextScaleUsesViewportHeightAndThePinnedReference() {
        XCTAssertEqual(JellyfinIPhoneCaptionProfiles.playbackTextScale(viewportHeight: 1080) * 24, 55, accuracy: 0.001)
        XCTAssertEqual(JellyfinIPhoneCaptionProfiles.playbackTextScale(viewportHeight: 540) * 24, 27.5, accuracy: 0.001)
        XCTAssertEqual(JellyfinIPhoneCaptionProfiles.playbackTextScale(viewportHeight: 0), 1)
    }
}
