import Foundation
import XCTest
@testable import MoonfinNative

final class LiveTVTests: XCTestCase {
    // test/livetv/guide_episode_titles_test.dart
    func testGuideTitleKeepsDistinctEpisodeAndNumber() throws {
        let data = Data(#"{"Id":"game","Name":"College Football","EpisodeTitle":"South Alabama at Kentucky","ParentIndexNumber":1,"IndexNumber":5}"#.utf8)
        let program = try JSONDecoder().decode(LiveTVProgram.self, from: data)
        XCTAssertEqual(program.title, "College Football · South Alabama at Kentucky (S1:E5)")
    }

    func testGuideTitleDoesNotRepeatTheSeriesName() throws {
        let data = Data(#"{"Id":"game","Name":"College Football","EpisodeTitle":" College Football "}"#.utf8)
        let program = try JSONDecoder().decode(LiveTVProgram.self, from: data)
        XCTAssertEqual(program.title, "College Football")
    }

    // test/livetv/guide_past_program_test.dart and guide_window_test.dart
    func testProgrammeIsLiveOnTheStartButNotTheEndBoundary() throws {
        let data = Data(#"{"Id":"show","Name":"The Show","StartDate":"2026-09-08T19:26:00.0000000Z","EndDate":"2026-09-08T19:30:00Z"}"#.utf8)
        let program = try JSONDecoder().decode(LiveTVProgram.self, from: data)
        let start = try XCTUnwrap(program.start)
        let end = try XCTUnwrap(program.end)
        XCTAssertFalse(program.isAiring(at: start.addingTimeInterval(-1)))
        XCTAssertTrue(program.isAiring(at: start))
        XCTAssertTrue(program.isAiring(at: end.addingTimeInterval(-1)))
        XCTAssertFalse(program.isAiring(at: end))
    }
}
