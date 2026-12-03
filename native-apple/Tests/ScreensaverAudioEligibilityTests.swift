import XCTest
@testable import MoonfinNative

final class ScreensaverAudioEligibilityTests: XCTestCase {
    // Translates Flutter's playing-audio and local playback exclusions.
    func testAudioKeepsItsScreensaverOptInSeparateFromIdleBrowsing() {
        XCTAssertTrue(ScreensaverContext.browsing.isEligible(allowDuringAudio: false, kidsMode: false))
        XCTAssertFalse(ScreensaverContext.audio.isEligible(allowDuringAudio: false, kidsMode: false))
        XCTAssertTrue(ScreensaverContext.audio.isEligible(allowDuringAudio: true, kidsMode: false))
        XCTAssertFalse(ScreensaverContext.video.isEligible(allowDuringAudio: true, kidsMode: false))
    }

    func testKidsModeDisablesTheScreensaverAcrossLibraryAndAudio() {
        XCTAssertFalse(ScreensaverContext.browsing.isEligible(allowDuringAudio: true, kidsMode: true))
        XCTAssertFalse(ScreensaverContext.audio.isEligible(allowDuringAudio: true, kidsMode: true))
    }
}
