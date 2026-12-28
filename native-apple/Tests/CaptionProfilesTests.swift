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

        var sizes = JellyfinTVCaptionSizes(data: Data())
        sizes.setSize(28, for: "viewer-a", isHDR: true, separatesHDR: profiles.separateHDR)
        profiles.separateHDR = true
        sizes.setSize(46, for: "viewer-a", isHDR: true, separatesHDR: profiles.separateHDR)
        sizes.setSize(23, for: "viewer-b", isHDR: false, separatesHDR: profiles.separateHDR)
        let restored = JellyfinTVCaptionSizes(data: sizes.data)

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
        var sizes = JellyfinTVCaptionSizes(data: Data())
        sizes.setSize(100, for: "viewer-a", isHDR: false, separatesHDR: profiles.separateHDR)
        sizes.setSize(4, for: "viewer-a", isHDR: true, separatesHDR: profiles.separateHDR)
        sizes.setSize(.infinity, for: "viewer-a", isHDR: true, separatesHDR: profiles.separateHDR)
        XCTAssertEqual(sizes.appearance(from: profiles, isHDR: false, accountID: "viewer-a").textSize, 48)
        XCTAssertEqual(sizes.appearance(from: profiles, isHDR: true, accountID: "viewer-a").textSize, 12)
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
