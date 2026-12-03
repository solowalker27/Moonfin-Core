import Foundation
import XCTest
@testable import MoonfinNative

final class PlaybackResumeRewindTests: XCTestCase {
    func testMatchesFlutterIntervalsAndClampsOnTheOriginalClock() {
        XCTAssertEqual(PlaybackResumeRewind.allCases.map(\.rawValue), [0, 5, 10, 15, 30])
        XCTAssertEqual(PlaybackResumeRewind.disabled.startPosition(180_000_000), 180_000_000)
        XCTAssertEqual(PlaybackResumeRewind.five.startPosition(180_000_007), 130_000_007)
        XCTAssertEqual(PlaybackResumeRewind.ten.startPosition(100_000_000), 0)
        XCTAssertEqual(PlaybackResumeRewind.thirty.startPosition(100_000_000), 0)
        XCTAssertEqual(PlaybackResumeRewind.thirty.startPosition(0), 0)
        XCTAssertEqual(PlaybackResumeRewind.thirty.startPosition(.min), 0)
        XCTAssertEqual(PlaybackResumeRewind.thirty.startPosition(.max), Int64.max - 300_000_000)
    }

    func testSharedPlaybackKeepsItsAuthoritativeStartPosition() {
        XCTAssertEqual(PlaybackResumeRewind.thirty.startPosition(180_000_000, synchronized: true), 180_000_000)
        XCTAssertEqual(PlaybackResumeRewind.thirty.startPosition(-1, synchronized: true), 0)
    }

    func testAccountPreferencesRetainChoicesAndTolerateUnknownData() throws {
        let data = try JSONEncoder().encode(["first": 5, "future": 21, "second": 30])
        var preferences = PlaybackResumeRewindPreferences(data: data)
        XCTAssertEqual(preferences.interval(for: "first"), .five)
        XCTAssertEqual(preferences.interval(for: "future"), .disabled)
        XCTAssertEqual(preferences.interval(for: "second"), .thirty)
        XCTAssertEqual(preferences.interval(for: "new profile"), .disabled)
        XCTAssertEqual(PlaybackResumeRewindPreferences(data: Data([0xff])).interval(for: "first"), .disabled)
        preferences.set(.disabled, for: "first")
        preferences.set(.fifteen, for: "new profile")

        let restored = PlaybackResumeRewindPreferences(data: preferences.data)
        XCTAssertEqual(restored.interval(for: "first"), .disabled)
        XCTAssertEqual(restored.interval(for: "second"), .thirty)
        XCTAssertEqual(restored.interval(for: "new profile"), .fifteen)
    }
}
