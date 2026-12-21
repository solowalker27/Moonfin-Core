import Foundation
import XCTest
@testable import MoonfinNative

final class PlaybackResumeRewindTests: XCTestCase {
    func testPausedDescriptionIsOffByDefaultAndScopedToTheCurrentProfile() {
        var preferences = PlaybackPauseDescriptionPreferences(data: Data([0xff]))
        XCTAssertFalse(preferences.showsDescription(for: "other profile"))
        preferences.set(true, for: "viewer")
        let restored = PlaybackPauseDescriptionPreferences(data: preferences.data)
        XCTAssertTrue(restored.showsDescription(for: "viewer"))
        XCTAssertFalse(restored.showsDescription(for: "other profile"))
        XCTAssertFalse(restored.showsDescription(for: nil))
        preferences.set(false, for: "viewer")
        XCTAssertFalse(PlaybackPauseDescriptionPreferences(data: preferences.data).showsDescription(for: "viewer"))
    }

    func testPausedDescriptionUsesTheAuthorizedItemsOwnOverviewThenTagline() throws {
        let source = Data(#"{"Name":"Exact Movie","Id":"exact","Type":"Movie","Overview":"  A source-clock story.  ","Taglines":["Different fallback."]}"#.utf8)
        let item = try JSONDecoder().decode(MediaItem.self, from: source)
        XCTAssertEqual(PlaybackPauseDescription(overview: item.overview, tagline: item.taglines?.first)?.text,
                       "A source-clock story.")
        XCTAssertEqual(PlaybackPauseDescription(overview: " ", tagline: item.taglines?.first)?.text, "Different fallback.")
        XCTAssertNil(PlaybackPauseDescription(overview: nil, tagline: " "))
    }

    func testMatchesFlutterIntervalsAndClampsOnTheOriginalClock() {
        XCTAssertEqual(PlaybackRewindInterval.allCases.map(\.rawValue), [0, 5, 10, 15, 30])
        XCTAssertEqual(PlaybackRewindInterval.disabled.startPosition(180_000_000), 180_000_000)
        XCTAssertEqual(PlaybackRewindInterval.five.startPosition(180_000_007), 130_000_007)
        XCTAssertEqual(PlaybackRewindInterval.ten.startPosition(100_000_000), 0)
        XCTAssertEqual(PlaybackRewindInterval.thirty.startPosition(100_000_000), 0)
        XCTAssertEqual(PlaybackRewindInterval.thirty.startPosition(0), 0)
        XCTAssertEqual(PlaybackRewindInterval.thirty.startPosition(.min), 0)
        XCTAssertEqual(PlaybackRewindInterval.thirty.startPosition(.max), Int64.max - 300_000_000)
    }

    func testSharedPlaybackKeepsItsAuthoritativeStartPosition() {
        XCTAssertEqual(PlaybackRewindInterval.thirty.startPosition(180_000_000, synchronized: true), 180_000_000)
        XCTAssertEqual(PlaybackRewindInterval.thirty.startPosition(-1, synchronized: true), 0)
    }

    func testAccountPreferencesRetainChoicesAndTolerateUnknownData() throws {
        let data = try JSONEncoder().encode(["first": 5, "future": 21, "second": 30])
        var preferences = PlaybackRewindPreferences(data: data)
        XCTAssertEqual(preferences.interval(for: "first"), .five)
        XCTAssertEqual(preferences.interval(for: "future"), .disabled)
        XCTAssertEqual(preferences.interval(for: "second"), .thirty)
        XCTAssertEqual(preferences.interval(for: "new profile"), .disabled)
        XCTAssertEqual(PlaybackRewindPreferences(data: Data([0xff])).interval(for: "first"), .disabled)
        preferences.set(.disabled, for: "first")
        preferences.set(.fifteen, for: "new profile")

        let restored = PlaybackRewindPreferences(data: preferences.data)
        XCTAssertEqual(restored.interval(for: "first"), .disabled)
        XCTAssertEqual(restored.interval(for: "second"), .thirty)
        XCTAssertEqual(restored.interval(for: "new profile"), .fifteen)
    }
}
