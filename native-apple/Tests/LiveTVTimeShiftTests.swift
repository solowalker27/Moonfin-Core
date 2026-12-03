import AVFoundation
import XCTest
@testable import MoonfinNative

final class LiveTVTimeShiftTests: XCTestCase {
    // Translates Flutter's live-window eligibility, 10-second live slack, and clamped controls.
    func testOnlyTheLatestContiguousMinuteIsOfferedForRewind() throws {
        let contiguous = try XCTUnwrap(LiveTVSeekWindow(ranges: [range(140, 20), range(80, 60), range(.nan, 20)]))
        XCTAssertEqual(contiguous.start, 80)
        XCTAssertEqual(contiguous.edge, 160)
        XCTAssertNil(LiveTVSeekWindow(ranges: [range(0, 300), range(700, 59.9)]))
        XCTAssertNil(LiveTVSeekWindow(ranges: [range(7, 0), range(40, -2), range(60, .infinity)]))
        XCTAssertNil(LiveTVSeekWindow(ranges: []))
    }

    func testTimeShiftTargetsUseTheMediaClockAndCurrentWindowBounds() throws {
        let window = try XCTUnwrap(LiveTVSeekWindow(ranges: [range(1_000, 80)]))
        XCTAssertEqual(window.behindLive(at: 1_059), 21)
        XCTAssertEqual(window.behindLive(at: 1_090), 0)
        XCTAssertTrue(window.isAtLive(at: 1_070))
        XCTAssertFalse(window.isAtLive(at: 1_069.9))
        XCTAssertEqual(window.position(atFraction: 0.25), 1_020)
        XCTAssertEqual(window.fraction(at: 1_040), 0.5)
        XCTAssertEqual(window.target(for: .skip(-30), from: 1_010), 1_000)
        XCTAssertEqual(window.target(for: .position(70), from: 1_010), 1_000)
        XCTAssertNil(window.target(for: .position(.infinity), from: 1_010))
        let edge = try XCTUnwrap(window.target(for: .live, from: 1_020))
        XCTAssertLessThan(edge, window.edge, "The last playable timestamp precedes the range's exclusive end.")
        XCTAssertTrue(window.isAtLive(at: edge))
        XCTAssertEqual(window.target(for: .skip(30), from: 1_075), edge)
    }

    func testAnAdvanceClampsAnOldScrubPositionIntoTheNewWindow() throws {
        let earlier = try XCTUnwrap(LiveTVSeekWindow(ranges: [range(100, 80)]))
        let later = try XCTUnwrap(LiveTVSeekWindow(ranges: [range(110, 80)]))
        let selected = earlier.position(atFraction: 0.05)
        XCTAssertEqual(later.target(for: .position(selected), from: 175), 110)
    }

    private func range(_ start: Double, _ duration: Double) -> CMTimeRange {
        CMTimeRange(start: CMTime(seconds: start, preferredTimescale: 1_000),
                    duration: CMTime(seconds: duration, preferredTimescale: 1_000))
    }
}
