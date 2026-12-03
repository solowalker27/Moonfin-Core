import XCTest
@testable import MoonfinNative

// Translated from test/syncplay/sync_correction_policy_test.dart.
final class SyncPlayDriftTests: XCTestCase {
    func testAStalledOrPausedPlayerIsNeverCorrected() {
        var drift = SyncPlayDriftCorrection()
        drift.observe(now: 9, position: 4, playing: true)
        drift.observe(now: 10, position: 4, playing: true)
        XCTAssertEqual(drift.evaluate(now: 10, position: 4, expected: 10), .hold)
        drift.observe(now: 11, position: 4, playing: false)
        XCTAssertEqual(drift.evaluate(now: 11, position: 4, expected: 11), .hold)
        drift.observe(now: 12, position: 4, playing: true)
        XCTAssertEqual(drift.evaluate(now: 12, position: 4, expected: 12), .hold)
    }

    func testRateNudgeClosesTheEntireGapAndChangesDirection() {
        var behind = advancing(now: 10, position: 9.4)
        guard case let .rate(rate, duration) = behind.evaluate(now: 10, position: 9.4, expected: 10) else {
            return XCTFail("Expected to speed up a player behind the group.")
        }
        XCTAssertEqual(rate, 1.2, accuracy: 0.001)
        XCTAssertEqual((rate - 1) * duration, 0.6, accuracy: 0.001)
        behind.observe(now: 11, position: 10.6, playing: true)
        XCTAssertEqual(behind.evaluate(now: 11, position: 10.6, expected: 11), .hold)

        var ahead = advancing(now: 10, position: 10.6)
        guard case let .rate(slower, slowingDuration) = ahead.evaluate(now: 10, position: 10.6, expected: 10) else {
            return XCTFail("Expected to slow down a player ahead of the group.")
        }
        XCTAssertEqual(slower, 0.8, accuracy: 0.001)
        XCTAssertEqual((1 - slower) * slowingDuration, 0.6, accuracy: 0.001)
    }

    func testClockJitterWidensTheCorrectionThreshold() {
        var drift = advancing(now: 10, position: 9.65)
        XCTAssertEqual(drift.evaluate(now: 10, position: 9.65, expected: 10, clockJitter: 0.45), .hold)
    }

    func testPlayerWithoutRateAdjustmentWaitsWhenAhead() {
        var drift = advancing(now: 10, position: 11)
        XCTAssertEqual(drift.evaluate(now: 10, position: 11, expected: 10, allowsRate: false), .wait(1))
    }

    func testLargeLatenessSeeksAndDoesNotRepeatBeforeSettling() {
        var drift = advancing(now: 10, position: 6)
        guard case let .seek(target) = drift.evaluate(now: 10, position: 6, expected: 10) else {
            return XCTFail("Expected a large late position to seek.")
        }
        XCTAssertGreaterThanOrEqual(target, 10)
        drift.observe(now: 10.2, position: 6, playing: false)
        XCTAssertEqual(drift.evaluate(now: 10.2, position: 6, expected: 10.2), .hold)
        drift.observe(now: 10.4, position: 10.4, playing: true)
        drift.observe(now: 10.9, position: 10.9, playing: true)
        XCTAssertEqual(drift.evaluate(now: 10.9, position: 10.9, expected: 10.9), .hold)
    }

    func testIgnoredSeeksStandDownUntilTheNextSyncPoint() {
        var drift = advancing(now: 10, position: 6)
        guard case .seek = drift.evaluate(now: 10, position: 6, expected: 10, allowsRate: false) else {
            return XCTFail("Expected the first correction attempt.")
        }
        drift.observe(now: 12, position: 8, playing: true)
        drift.observe(now: 13, position: 9, playing: true)
        guard case .seek = drift.evaluate(now: 13, position: 9, expected: 13, allowsRate: false) else {
            return XCTFail("Expected a bounded second correction attempt.")
        }
        drift.observe(now: 16, position: 12, playing: true)
        drift.observe(now: 17, position: 13, playing: true)
        guard case .seek = drift.evaluate(now: 17, position: 13, expected: 17, allowsRate: false) else {
            return XCTFail("Expected the final permitted correction attempt.")
        }
        drift.observe(now: 20, position: 16, playing: true)
        drift.observe(now: 21, position: 17, playing: true)
        XCTAssertEqual(drift.evaluate(now: 21, position: 17, expected: 21, allowsRate: false), .hold)

        drift.resetForSyncPoint()
        drift.observe(now: 23, position: 19, playing: true)
        drift.observe(now: 24, position: 20, playing: true)
        guard case .seek = drift.evaluate(now: 24, position: 20, expected: 24) else {
            return XCTFail("Expected a fresh sync point to permit another correction.")
        }
    }

    private func advancing(now: TimeInterval, position: TimeInterval) -> SyncPlayDriftCorrection {
        var drift = SyncPlayDriftCorrection()
        drift.observe(now: now - 1, position: position - 1, playing: true)
        drift.observe(now: now, position: position, playing: true)
        return drift
    }
}
