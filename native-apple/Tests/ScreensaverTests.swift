import XCTest
#if os(tvOS)
import AVFoundation
import UIKit
#endif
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

    #if os(tvOS)
    // test/ui/screensaver/screensaver_sleep_test.dart
    func testTVHandoffReleasesAndRearmsTheSameScreenAtTheSelectedDelay() {
        XCTAssertEqual(TVSleepDelay.allCases.map(\.rawValue), [0, 15, 30, 60, 120])
        var handoff = TVIdleHandoff()
        handoff.configure(ownsScreen: true, isPlaying: false, delay: .thirty, at: 0)
        XCTAssertTrue(handoff.holdsScreen)
        XCTAssertEqual(handoff.deadline, 1_800)
        handoff.advance(to: 1_799)
        XCTAssertTrue(handoff.holdsScreen)
        handoff.advance(to: 1_800)
        XCTAssertFalse(handoff.holdsScreen)
        XCTAssertNil(handoff.deadline)

        handoff.activity(at: 1_900)
        XCTAssertTrue(handoff.holdsScreen)
        XCTAssertEqual(handoff.deadline, 3_700)
        handoff.activity(at: 3_000)
        handoff.advance(to: 3_700)
        XCTAssertTrue(handoff.holdsScreen)
        XCTAssertEqual(handoff.deadline, 4_800)

        handoff.advance(to: 4_800)
        handoff.configure(ownsScreen: false, isPlaying: false, delay: .thirty, at: 4_810)
        XCTAssertFalse(handoff.holdsScreen)
        XCTAssertNil(handoff.deadline)
        handoff.configure(ownsScreen: true, isPlaying: false, delay: .thirty, at: 4_900)
        XCTAssertTrue(handoff.holdsScreen)
        XCTAssertEqual(handoff.deadline, 6_700)
    }

    func testTVHandoffWaitsForPlaybackToPauseAndOffLeavesMoonfinInControl() {
        var handoff = TVIdleHandoff()
        handoff.configure(ownsScreen: true, isPlaying: true, delay: .fifteen, at: 0)
        XCTAssertTrue(handoff.holdsScreen)
        XCTAssertNil(handoff.deadline)
        handoff.advance(to: 20_000)
        XCTAssertTrue(handoff.holdsScreen)
        handoff.configure(ownsScreen: true, isPlaying: false, delay: .fifteen, at: 20_001)
        XCTAssertEqual(handoff.deadline, 20_901)

        handoff.configure(ownsScreen: true, isPlaying: false, delay: .off, at: 20_090)
        handoff.advance(to: 30_000)
        XCTAssertNil(handoff.deadline)
        XCTAssertTrue(handoff.holdsScreen)
        handoff.configure(ownsScreen: false, isPlaying: false, delay: .oneHour, at: 30_001)
        XCTAssertFalse(handoff.holdsScreen)
        XCTAssertNil(handoff.deadline)
    }

    func testTVSleepDelayDefaultsOffAndPersistsIndependentlyForLibraryProfiles() {
        let previous = Data(#"{"family":30,"unknown":4}"#.utf8)
        var settings = TVSleepPreferences(data: previous)
        XCTAssertEqual(settings.delay(for: "family"), .thirty)
        XCTAssertEqual(settings.delay(for: "viewer"), .off)
        XCTAssertEqual(settings.delay(for: "unknown"), .off)
        settings.setDelay(.fifteen, for: "viewer")
        settings.setDelay(.off, for: "family")
        let restored = TVSleepPreferences(data: settings.data)
        XCTAssertEqual(restored.delay(for: "family"), .off)
        XCTAssertEqual(restored.delay(for: "viewer"), .fifteen)
        XCTAssertEqual(TVSleepPreferences(data: Data([0xff])).delay(for: "viewer"), .off)
    }

    @MainActor
    func testTVScreenClaimsDoNotReleaseAnotherScreensaverAndRestoreTheSystemSetting() {
        let original = UIApplication.shared.isIdleTimerDisabled
        defer { UIApplication.shared.isIdleTimerDisabled = original }
        UIApplication.shared.isIdleTimerDisabled = false
        let timer = TVIdleTimerController()
        let browsing = UUID()
        let audio = UUID()
        timer.setScreenClaim(true, for: browsing)
        XCTAssertTrue(UIApplication.shared.isIdleTimerDisabled)
        timer.setScreenClaim(true, for: audio)
        timer.setScreenClaim(false, for: browsing)
        XCTAssertTrue(UIApplication.shared.isIdleTimerDisabled)
        timer.setScreenClaim(false, for: audio)
        XCTAssertFalse(UIApplication.shared.isIdleTimerDisabled)

        UIApplication.shared.isIdleTimerDisabled = true
        timer.setScreenClaim(true, for: browsing)
        timer.setScreenClaim(false, for: browsing)
        XCTAssertTrue(UIApplication.shared.isIdleTimerDisabled)
    }

    @MainActor
    func testTVPlayerReleasesDisplaySleepOnPauseAndRestoresItsPriorPolicy() {
        let player = AVPlayer()
        player.preventsDisplaySleepDuringVideoPlayback = true
        let idle = TVAVPlayerIdleControl(player: player)
        idle.update(status: .waitingToPlayAtSpecifiedRate)
        XCTAssertTrue(player.preventsDisplaySleepDuringVideoPlayback)
        idle.update(status: .paused)
        XCTAssertFalse(player.preventsDisplaySleepDuringVideoPlayback)
        idle.update(status: .playing)
        XCTAssertTrue(player.preventsDisplaySleepDuringVideoPlayback)
        idle.update(status: .paused)
        idle.restore()
        XCTAssertTrue(player.preventsDisplaySleepDuringVideoPlayback)

        player.preventsDisplaySleepDuringVideoPlayback = false
        let priorRelease = TVAVPlayerIdleControl(player: player)
        priorRelease.update(status: .playing)
        XCTAssertFalse(player.preventsDisplaySleepDuringVideoPlayback)
        priorRelease.restore()
        XCTAssertFalse(player.preventsDisplaySleepDuringVideoPlayback)
    }
    #endif

    func testBouncingComponentReflectsWithinTheUsableBounds() {
        XCTAssertEqual(ScreensaverMotion.reflectedPosition(0, extent: 100), 0)
        XCTAssertEqual(ScreensaverMotion.reflectedPosition(100, extent: 100), 100)
        XCTAssertEqual(ScreensaverMotion.reflectedPosition(125, extent: 100), 75)
        XCTAssertEqual(ScreensaverMotion.reflectedPosition(251, extent: 100), 51)
        XCTAssertEqual(ScreensaverMotion.reflectedPosition(100, extent: 0), 0)
    }

    func testRunnerStrideUsesMovementSpeedAndFreezesForReduceMotion() {
        XCTAssertEqual(ScreensaverComponent(rawValue: "Runner"), .runner)
        let halfStride = 0.31
        XCTAssertEqual(ScreensaverMovement.stationary.runnerStride(at: halfStride, reduceMotion: false), 0.5, accuracy: 0.001)
        XCTAssertEqual(ScreensaverMovement.slow.runnerStride(at: halfStride, reduceMotion: false), 0.225, accuracy: 0.001)
        XCTAssertEqual(ScreensaverMovement.fast.runnerStride(at: 0.93, reduceMotion: false), 0.5, accuracy: 0.001)
        XCTAssertEqual(ScreensaverMovement.ultra.runnerStride(at: halfStride, reduceMotion: false), 0.8, accuracy: 0.001)
        for movement in ScreensaverMovement.allCases {
            XCTAssertEqual(movement.runnerStride(at: halfStride, reduceMotion: true), 0)
        }
    }

    func testRunnerTurnsAtEachHorizontalEdge() {
        XCTAssertFalse(ScreensaverMotion.reflectedTravel(99, extent: 100).towardStart)
        XCTAssertTrue(ScreensaverMotion.reflectedTravel(100, extent: 100).towardStart)
        XCTAssertEqual(ScreensaverMotion.reflectedTravel(125, extent: 100).position, 75)
        XCTAssertTrue(ScreensaverMotion.reflectedTravel(199, extent: 100).towardStart)
        XCTAssertFalse(ScreensaverMotion.reflectedTravel(200, extent: 100).towardStart)
        XCTAssertFalse(ScreensaverMotion.reflectedTravel(50, extent: 0).towardStart)
    }
}
