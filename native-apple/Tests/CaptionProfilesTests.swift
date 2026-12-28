import Foundation
import XCTest
@testable import MoonfinNative

final class CaptionProfilesTests: XCTestCase {
    // Translates Flutter's separate SDR and HDR subtitle preferences and output detection.
    func testHDRIsUsedOnlyWhenEnabledForAReportedHDRPlayMethod() {
        var preferences = CaptionProfiles()
        preferences.standard.textSize = 20
        preferences.highDynamicRange.textSize = 44
        let hdr = CaptionProfiles.isHDR(range: " DOVI ", isTranscoding: false)
        XCTAssertTrue(hdr)
        XCTAssertEqual(preferences.appearance(isHDR: hdr).textSize, 20)
        preferences.separateHDR = true
        XCTAssertEqual(preferences.appearance(isHDR: hdr).textSize, 44)
        for range in [nil, "", "SDR"] {
            XCTAssertFalse(CaptionProfiles.isHDR(range: range, isTranscoding: false))
        }
        XCTAssertFalse(CaptionProfiles.isHDR(range: "HDR10", isTranscoding: true))
        XCTAssertEqual(preferences.appearance(isHDR: false).textSize, 20)
    }

    func testProfileStoragePreservesLegacyStandardAppearanceAndIndependentHDRValues() {
        var legacy = CaptionAppearance()
        legacy.textSize = 32
        legacy.verticalOffset = 0.5
        var profiles = CaptionProfiles(standard: legacy.data, alternate: Data(), separateHDR: false)
        XCTAssertEqual(profiles.standard.renderedOffset, 0.36)
        XCTAssertEqual(profiles.standard.verticalOffset, 0.5)
        XCTAssertEqual(profiles.highDynamicRange.textSize, legacy.textSize)
        profiles.highDynamicRange.foreground = .cyan
        profiles.highDynamicRange.verticalOffset = 0.2

        let reopened = CaptionProfiles(standard: profiles.standard.data,
                                       alternate: profiles.highDynamicRange.data, separateHDR: true)
        XCTAssertEqual(reopened.appearance(isHDR: true).foreground, .cyan)
        XCTAssertEqual(reopened.appearance(isHDR: true).verticalOffset, 0.2)
        XCTAssertEqual(reopened.appearance(isHDR: false).foreground, .white)
        XCTAssertEqual(reopened.appearance(isHDR: false).verticalOffset, 0.5)
    }

    func testAppleTVJellyfinSizesOverrideOnlyTheActiveViewerAndSelectedOutputProfile() {
        var profiles = CaptionProfiles()
        profiles.standard.textSize = 26
        profiles.standard.foreground = .yellow
        profiles.highDynamicRange.textSize = 44
        profiles.highDynamicRange.foreground = .cyan

        var sizes = JellyfinTVCaptionPreferences(data: Data())
        sizes.setSize(28, for: "viewer-a", isHDR: true, separatesHDR: profiles.separateHDR)
        profiles.separateHDR = true
        sizes.setSize(46, for: "viewer-a", isHDR: true, separatesHDR: profiles.separateHDR)
        sizes.setSize(23, for: "viewer-b", isHDR: false, separatesHDR: profiles.separateHDR)
        let restored = JellyfinTVCaptionPreferences(data: sizes.data)

        let standard = restored.appearance(from: profiles, isHDR: false, accountID: "viewer-a")
        XCTAssertEqual(standard.textSize, 28)
        XCTAssertEqual(standard.foreground, .yellow)
        let hdr = restored.appearance(from: profiles, isHDR: true, accountID: "viewer-a")
        XCTAssertEqual(hdr.textSize, 46)
        XCTAssertEqual(hdr.foreground, .cyan)
        let transcode = CaptionProfiles.isHDR(range: "HDR10", isTranscoding: true)
        XCTAssertEqual(restored.appearance(from: profiles, isHDR: transcode, accountID: "viewer-a").textSize, 28)
        XCTAssertEqual(restored.appearance(from: profiles, isHDR: false, accountID: "viewer-b").textSize, 23)
        XCTAssertEqual(restored.appearance(from: profiles, isHDR: true, accountID: "viewer-b").textSize, 44)
        XCTAssertEqual(restored.appearance(from: profiles, isHDR: false, accountID: "viewer-c").textSize, 26)
        XCTAssertEqual(restored.appearance(from: profiles, isHDR: false, accountID: nil).textSize, 26)
    }

    func testAppleTVJellyfinSizeRetainsOtherProfileAndAcceptsOnlyBoundedFiniteEdits() {
        let profiles = CaptionProfiles(separateHDR: true)
        var sizes = JellyfinTVCaptionPreferences(data: Data())
        sizes.setSize(100, for: "viewer-a", isHDR: false, separatesHDR: profiles.separateHDR)
        sizes.setSize(4, for: "viewer-a", isHDR: true, separatesHDR: profiles.separateHDR)
        sizes.setSize(.infinity, for: "viewer-a", isHDR: true, separatesHDR: profiles.separateHDR)
        XCTAssertEqual(sizes.appearance(from: profiles, isHDR: false, accountID: "viewer-a").textSize, 48)
        XCTAssertEqual(sizes.appearance(from: profiles, isHDR: true, accountID: "viewer-a").textSize, 12)
    }

    func testAppleTVJellyfinPrimaryPositionUsesItsSavedProfileWithLegacyAndFreshDefaults() {
        let standard = Data(#"{"textSize":23,"verticalOffset":0.05}"#.utf8)
        let hdr = Data(#"{"foreground":"cyan","verticalOffset":0.50}"#.utf8)
        let profiles = CaptionProfiles(standard: standard, alternate: hdr, separateHDR: true)
        var preferences = JellyfinTVCaptionPreferences(data: Data(#"{"viewer-a":{"standard":24,"hdr":30}}"#.utf8))
        let fresh = CaptionProfiles()
        XCTAssertEqual(preferences.appearance(from: fresh, isHDR: false, accountID: "new").verticalOffset, 0.04)
        XCTAssertEqual(preferences.appearance(from: fresh, isHDR: false, accountID: nil).verticalOffset, 0.00)
        XCTAssertEqual(preferences.appearance(from: profiles, isHDR: false, accountID: "viewer-a").textSize, 24)
        XCTAssertEqual(preferences.appearance(from: profiles, isHDR: true, accountID: "viewer-a").textSize, 30)
        XCTAssertEqual(preferences.appearance(from: profiles, isHDR: false, accountID: "viewer-a").verticalOffset, 0.05)
        XCTAssertEqual(preferences.appearance(from: profiles, isHDR: true, accountID: "viewer-a").verticalOffset, 0.50)
        XCTAssertEqual(preferences.appearance(from: profiles, isHDR: true, accountID: "viewer-a").renderedOffset, 0.36)
        let explicitZero = CaptionProfiles(standard: Data(#"{"verticalOffset":0}"#.utf8))
        XCTAssertEqual(preferences.appearance(from: explicitZero, isHDR: false, accountID: "new").verticalOffset, 0)

        preferences.setOffset(0.18, for: "viewer-a", isHDR: false, separatesHDR: true)
        preferences.setOffset(0.32, for: "viewer-a", isHDR: true, separatesHDR: true)
        preferences.setOffset(0.10, for: "viewer-b", isHDR: true, separatesHDR: false)
        preferences.setOffset(.infinity, for: "viewer-b", isHDR: false, separatesHDR: false)
        let restored = JellyfinTVCaptionPreferences(data: preferences.data)
        XCTAssertEqual(restored.appearance(from: profiles, isHDR: false, accountID: "viewer-a").verticalOffset, 0.18)
        XCTAssertEqual(restored.appearance(from: profiles, isHDR: true, accountID: "viewer-a").verticalOffset, 0.32)
        XCTAssertEqual(restored.appearance(from: profiles, isHDR: true, accountID: "viewer-a").foreground, .cyan)
        XCTAssertEqual(restored.appearance(from: profiles, isHDR: true, accountID: "viewer-a").textSize, 30)
        let transcoded = CaptionProfiles.isHDR(range: "HDR10", isTranscoding: true)
        XCTAssertEqual(restored.appearance(from: profiles, isHDR: transcoded, accountID: "viewer-a").verticalOffset, 0.18)
        XCTAssertEqual(restored.appearance(from: profiles, isHDR: false, accountID: "viewer-b").verticalOffset, 0.10)
        XCTAssertEqual(restored.appearance(from: profiles, isHDR: true, accountID: "viewer-b").verticalOffset, 0.50)
    }

    func testAppleTVJellyfinPrimaryPositionNormalizesLegacyOffsetsOnlyOnDeliberateEdits() {
        XCTAssertEqual(JellyfinTVCaptionPreferences.steppedOffset(from: 0.05, raising: true), 0.06)
        XCTAssertEqual(JellyfinTVCaptionPreferences.steppedOffset(from: 0.05, raising: false), 0.04)
        XCTAssertEqual(JellyfinTVCaptionPreferences.steppedOffset(from: 0.50, raising: false), 0.36)
        XCTAssertEqual(JellyfinTVCaptionPreferences.steppedOffset(from: 0.50, raising: true), 0.36)
        XCTAssertEqual(JellyfinTVCaptionPreferences.steppedOffset(from: -0.02, raising: true), 0)
        XCTAssertEqual(JellyfinTVCaptionPreferences.steppedOffset(from: 0.04, raising: true), 0.06)
        XCTAssertEqual(JellyfinTVCaptionPreferences.steppedOffset(from: 0.12, raising: false), 0.10)
        XCTAssertEqual(JellyfinTVCaptionPreferences.steppedOffset(from: 0.36, raising: true), 0.36)
        XCTAssertEqual(JellyfinTVCaptionPreferences.steppedOffset(from: 0, raising: false), 0)
    }

    func testAppleTVJellyfinPrimaryPaletteUsesPinnedDefaultsAndNativeLegacyFallback() {
        let fresh = CaptionProfiles(separateHDR: true)
        let preferences = JellyfinTVCaptionPreferences(data: Data())
        let standard = preferences.appearance(from: fresh, isHDR: false, accountID: "viewer")
        let hdr = preferences.appearance(from: fresh, isHDR: true, accountID: "viewer")
        XCTAssertEqual(standard.paletteForeground, .white)
        XCTAssertEqual(hdr.paletteForeground, .gray)
        XCTAssertEqual(standard.paletteBackground, .transparent)
        XCTAssertEqual(hdr.paletteBackground, .transparent)
        XCTAssertNil(preferences.appearance(from: fresh, isHDR: false, accountID: nil).paletteBackground)

        let legacy = Data(#"{"foreground":"cyan","backgroundOpacity":0.78,"textSize":26,"verticalOffset":0.12}"#.utf8)
        let legacyHDR = Data(#"{"foreground":"yellow","backgroundOpacity":0.5}"#.utf8)
        let profiles = CaptionProfiles(standard: legacy, alternate: legacyHDR, separateHDR: true)
        let old = preferences.appearance(from: profiles, isHDR: false, accountID: "viewer")
        let oldHDR = preferences.appearance(from: profiles, isHDR: true, accountID: "viewer")
        XCTAssertEqual(old.paletteForeground, .cyan)
        XCTAssertNil(old.paletteBackground)
        XCTAssertEqual(old.renderedOpacity, 0.78)
        XCTAssertEqual(old.textSize, 26)
        XCTAssertEqual(old.verticalOffset, 0.12)
        XCTAssertEqual(oldHDR.paletteForeground, .yellow)
        XCTAssertNil(oldHDR.paletteBackground)
        XCTAssertEqual(oldHDR.renderedOpacity, 0.5)

        let partial = CaptionProfiles(standard: Data(#"{"foreground":"unknown","backgroundOpacity":1,"verticalOffset":0.20}"#.utf8))
        let recovered = preferences.appearance(from: partial, isHDR: false, accountID: "viewer")
        XCTAssertEqual(recovered.paletteForeground, .white)
        XCTAssertEqual(recovered.paletteBackground, .black)
        XCTAssertEqual(recovered.verticalOffset, 0.20)
    }

    func testAppleTVJellyfinPrimaryPalettesPreserveViewerOutputAndIndependentSecondaryFill() {
        let profiles = CaptionProfiles(separateHDR: true)
        var preferences = JellyfinTVCaptionPreferences(data: Data(#"{"first":{"standard":26,"standardOffset":0.12}}"#.utf8))
        preferences.setForeground(.yellow, for: "first", isHDR: false, separatesHDR: true)
        preferences.setBackground(.red, for: "first", isHDR: false, separatesHDR: true)
        preferences.setForeground(.transparent, for: "first", isHDR: false, separatesHDR: true)
        preferences.setForeground(.navy, for: "first", isHDR: true, separatesHDR: true)
        preferences.setBackground(.semiTransparentWhite, for: "first", isHDR: true, separatesHDR: true)
        preferences.setBackground(.magenta, for: "peer", isHDR: true, separatesHDR: false)
        let restored = JellyfinTVCaptionPreferences(data: preferences.data)
        let standard = restored.appearance(from: profiles, isHDR: false, accountID: "first")
        let hdr = restored.appearance(from: profiles, isHDR: true, accountID: "first")
        XCTAssertEqual(standard.paletteForeground, .yellow)
        XCTAssertEqual(standard.paletteBackground, .red)
        XCTAssertEqual(standard.textSize, 26)
        XCTAssertEqual(standard.verticalOffset, 0.12)
        XCTAssertEqual(hdr.paletteForeground, .navy)
        XCTAssertEqual(hdr.paletteBackground, .semiTransparentWhite)
        let transcoding = CaptionProfiles.isHDR(range: "HDR10", isTranscoding: true)
        XCTAssertEqual(restored.appearance(from: profiles, isHDR: transcoding, accountID: "first").paletteBackground, .red)
        XCTAssertEqual(restored.appearance(from: profiles, isHDR: false, accountID: "peer").paletteBackground, .magenta)
        XCTAssertEqual(restored.appearance(from: profiles, isHDR: true, accountID: "peer").paletteBackground, .transparent)
        XCTAssertEqual(restored.appearance(from: profiles, isHDR: false, accountID: "other").paletteForeground, .white)

        var secondary = SecondarySubtitleAppearance()
        secondary.foreground = .cyan
        let ownFill = secondary.style(basedOn: standard)
        XCTAssertEqual(ownFill.foreground, .cyan)
        XCTAssertNil(ownFill.paletteForeground)
        XCTAssertEqual(ownFill.paletteBackground, .red)
        XCTAssertEqual(CaptionPaletteColor.allCases.count, 15)
        XCTAssertEqual(CaptionPaletteColor.gray.argb, 0xFF808080)
        XCTAssertEqual(CaptionPaletteColor.semiTransparentWhite.argb, 0x80FFFFFF)
    }

    func testServerVideoRangeUsesTheCurrentResolvedStream() throws {
        let source = try JSONDecoder().decode(PlaybackInformation.Source.self, from: Data("""
        {"MediaStreams":[{"Type":"Video","Index":0,"VideoRange":"HDR","VideoRangeType":"HLG"}]}
        """.utf8))
        XCTAssertTrue(PlaybackInformation(method: "DirectPlay", source: source).usesHDRCaptionProfile)
        XCTAssertFalse(PlaybackInformation(method: "Transcode", source: source).usesHDRCaptionProfile)
        XCTAssertFalse(PlaybackInformation(method: "Offline").usesHDRCaptionProfile)
    }
}
