import XCTest
@testable import MoonfinNative

final class NativeMediaBarPreferencesTests: XCTestCase {
    // Flutter setup_wizard_gate_test.dart treats skipping as leaving the mode unanswered.
    func testExistingProfilesRetainTheFeaturedCardWithoutAStoredChoice() {
        let preferences = NativeMediaBarPreferences(data: Data("invalid".utf8))
        XCTAssertEqual(preferences.mode(for: "profile-a"), .moonfin)
        XCTAssertEqual(preferences.mode(for: "profile-b"), .moonfin)
    }

    func testSetupChoiceIsClaimedOnceAndDoesNotLeakAcrossProfiles() {
        var preferences = NativeMediaBarPreferences(data: Data())
        preferences.set(.banner, for: nil)
        preferences = NativeMediaBarPreferences(data: preferences.data)
        XCTAssertEqual(preferences.mode(for: "first-profile"), .moonfin)
        XCTAssertTrue(preferences.claimSetupChoice(for: "first-profile"))
        XCTAssertFalse(preferences.claimSetupChoice(for: "another-profile"))
        XCTAssertEqual(preferences.mode(for: "first-profile"), .banner)
        XCTAssertEqual(preferences.mode(for: "another-profile"), .moonfin)
    }

    func testExplicitChoiceSurvivesSetupAndIndependentProfileChanges() {
        var preferences = NativeMediaBarPreferences(data: Data())
        preferences.set(.off, for: "profile-a")
        preferences.set(.banner, for: nil)
        XCTAssertTrue(preferences.claimSetupChoice(for: "profile-a"))
        XCTAssertEqual(preferences.mode(for: "profile-a"), .off)
        XCTAssertEqual(preferences.mode(for: "profile-b"), .moonfin)
        preferences.set(.banner, for: "profile-b")
        let restored = NativeMediaBarPreferences(data: preferences.data)
        XCTAssertEqual(restored.mode(for: "profile-a"), .off)
        XCTAssertEqual(restored.mode(for: "profile-b"), .banner)
    }

    // Flutter banner_media_bar_test.dart places the compact bar above the normal rows.
    func testFullAndBannerAreDistinctAtPhoneTabletAndTVSizes() throws {
        for fullHeight in [258, 390, 475] as [CGFloat] {
            XCTAssertEqual(NativeMediaBarMode.moonfin.cardHeight(relativeTo: fullHeight), fullHeight)
            let bannerHeight = try XCTUnwrap(NativeMediaBarMode.banner.cardHeight(relativeTo: fullHeight))
            XCTAssertGreaterThan(bannerHeight, 44)
            XCTAssertLessThan(bannerHeight, fullHeight * 0.8)
            XCTAssertNil(NativeMediaBarMode.off.cardHeight(relativeTo: fullHeight))
        }
    }
}
