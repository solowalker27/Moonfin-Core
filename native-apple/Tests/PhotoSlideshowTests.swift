import Foundation
import XCTest
@testable import MoonfinNative

final class PhotoSlideshowTests: XCTestCase {
    private let start = Date(timeIntervalSinceReferenceDate: 10_000)

    // test/ui/screens/playback/photo_slideshow_scheduler_test.dart
    func testEachPhotoGetsItsFullVisibleIntervalAfterItLoads() {
        var show = PhotoSlideshowState(count: 3, interval: 5)
        show.play(at: start)
        XCTAssertFalse(show.advanceIfDue(at: start.addingTimeInterval(8)))
        show.ready(generation: show.generation, at: start.addingTimeInterval(8))
        XCTAssertFalse(show.advanceIfDue(at: start.addingTimeInterval(12.9)))
        XCTAssertTrue(show.advanceIfDue(at: start.addingTimeInterval(13)))
        XCTAssertEqual(show.index, 1)
        XCTAssertFalse(show.advanceIfDue(at: start.addingTimeInterval(20)))
        show.ready(generation: show.generation, at: start.addingTimeInterval(20))
        XCTAssertTrue(show.advanceIfDue(at: start.addingTimeInterval(25)))
        XCTAssertEqual(show.index, 2)
    }

    func testManualSkipInvalidatesStalePhotoCompletionAndTimer() {
        var show = PhotoSlideshowState(count: 3, interval: 5)
        show.play(at: start)
        let previous = show.generation
        show.ready(generation: previous, at: start)
        show.select(1)
        show.ready(generation: previous, at: start.addingTimeInterval(3))
        XCTAssertFalse(show.advanceIfDue(at: start.addingTimeInterval(8)))
        show.ready(generation: show.generation, at: start.addingTimeInterval(8))
        XCTAssertTrue(show.advanceIfDue(at: start.addingTimeInterval(13)))
    }

    func testAFailedLoadHasTheSameIntervalAndStopCancelsTheTimer() {
        var show = PhotoSlideshowState(count: 2, interval: 5)
        show.play(at: start)
        show.ready(generation: show.generation, at: start)
        show.pause()
        XCTAssertFalse(show.isPlaying)
        XCTAssertFalse(show.advanceIfDue(at: start.addingTimeInterval(7)))
        show.play(at: start.addingTimeInterval(7))
        XCTAssertTrue(show.advanceIfDue(at: start.addingTimeInterval(12)))
        show.ready(generation: show.generation, at: start.addingTimeInterval(13))
        XCTAssertFalse(show.advanceIfDue(at: start.addingTimeInterval(18)))
        XCTAssertFalse(show.isPlaying)
        XCTAssertEqual(show.index, 1)
    }
}
