import XCTest
@testable import MoonfinNative

final class ScreensaverTests: XCTestCase {
    // test/ui/screensaver_settings_screen_test.dart
    func testTimeoutAndDefaultAppearanceMatchFlutterSettings() {
        XCTAssertEqual(ScreensaverDelay.allCases.map(\.rawValue), [1, 2, 3, 5, 10, 15, 30])
        XCTAssertEqual(ScreensaverConfiguration().delay, .five)
        XCTAssertEqual(ScreensaverConfiguration().backdrop, .library)
        XCTAssertEqual(ScreensaverConfiguration().component, .logo)
        XCTAssertEqual(ScreensaverConfiguration().movement, .moderate)
        XCTAssertEqual(ScreensaverConfiguration().size, .medium)
        XCTAssertEqual(ScreensaverConfiguration().dimming, 30)
    }

    func testInteractionRestartsTheIdleDelayAndDismissalConsumesTheAction() {
        var state = ScreensaverIdleState()
        state.configure(enabled: true, eligible: true, delay: 60, at: 0)
        XCTAssertEqual(state.deadline, 60)
        state.activity(at: 40)
        XCTAssertEqual(state.deadline, 100)
        state.advance(to: 99)
        XCTAssertFalse(state.isShowing)
        state.advance(to: 100)
        XCTAssertTrue(state.isShowing)
        state.activity(at: 102)
        XCTAssertTrue(state.isShowing)
        XCTAssertTrue(state.dismiss(at: 104))
        XCTAssertFalse(state.isShowing)
        XCTAssertEqual(state.deadline, 164)
        XCTAssertFalse(state.dismiss(at: 105))
        XCTAssertEqual(state.deadline, 164)
    }

    // test/ui/screensaver/screensaver_controller_test.dart
    func testLeavingTheForegroundOrPresentingPlaybackDismissesAndUnarmsTheScreensaver() {
        var state = ScreensaverIdleState()
        state.configure(enabled: true, eligible: true, delay: 60, at: 0)
        state.advance(to: 61)
        XCTAssertTrue(state.isShowing)

        state.configure(enabled: true, eligible: false, delay: 60, at: 62)
        XCTAssertNil(state.deadline)
        XCTAssertFalse(state.isShowing)
        state.advance(to: 199)
        XCTAssertFalse(state.isShowing)
        XCTAssertFalse(state.preview())

        state.configure(enabled: true, eligible: true, delay: 60, at: 200)
        XCTAssertEqual(state.deadline, 260)
    }

    func testManualPreviewDoesNotEnableTheAutomaticScreensaver() {
        var state = ScreensaverIdleState()
        state.configure(enabled: false, eligible: true, delay: 60, at: 0)
        XCTAssertNil(state.deadline)
        XCTAssertTrue(state.preview())
        XCTAssertTrue(state.isShowing)
        XCTAssertTrue(state.dismiss(at: 1))
        XCTAssertFalse(state.isShowing)
        XCTAssertNil(state.deadline)
    }

    func testSettingsChangesReplaceTheDeadlineAndDisablingClearsTheSaver() {
        var state = ScreensaverIdleState()
        state.configure(enabled: true, eligible: true, delay: 300, at: 0)
        state.configure(enabled: true, eligible: true, delay: 60, at: 20)
        XCTAssertEqual(state.deadline, 80)
        state.advance(to: 81)
        state.configure(enabled: false, eligible: true, delay: 60, at: 82)
        XCTAssertFalse(state.isShowing)
        XCTAssertNil(state.deadline)
    }

    func testBouncingComponentReflectsWithinTheUsableBounds() {
        XCTAssertEqual(ScreensaverMotion.reflectedPosition(0, extent: 100), 0)
        XCTAssertEqual(ScreensaverMotion.reflectedPosition(100, extent: 100), 100)
        XCTAssertEqual(ScreensaverMotion.reflectedPosition(125, extent: 100), 75)
        XCTAssertEqual(ScreensaverMotion.reflectedPosition(251, extent: 100), 51)
        XCTAssertEqual(ScreensaverMotion.reflectedPosition(100, extent: 0), 0)
    }
}
