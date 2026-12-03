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

    func testServerVideoRangeUsesTheCurrentResolvedStream() throws {
        let source = try JSONDecoder().decode(PlaybackInformation.Source.self, from: Data("""
        {"MediaStreams":[{"Type":"Video","Index":0,"VideoRange":"HDR","VideoRangeType":"HLG"}]}
        """.utf8))
        XCTAssertTrue(PlaybackInformation(method: "DirectPlay", source: source).usesHDRCaptionProfile)
        XCTAssertFalse(PlaybackInformation(method: "Transcode", source: source).usesHDRCaptionProfile)
        XCTAssertFalse(PlaybackInformation(method: "Offline").usesHDRCaptionProfile)
    }
}
