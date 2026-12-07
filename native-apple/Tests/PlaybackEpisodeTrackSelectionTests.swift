import Foundation
import XCTest
@testable import MoonfinNative

final class PlaybackEpisodeTrackSelectionTests: XCTestCase {
    func testLanguageAliasesAndExactTitlesMatchNewIndicesWithoutTreatingForcedAsFull() throws {
        let fullFrench = try XCTUnwrap(identity("fre", "Full French"))
        let forcedFrench = try XCTUnwrap(identity("fr-CA", "French Forced", forced: true))
        let candidates = [
            (id: 12, track: try XCTUnwrap(identity("br", "Full French"))),
            (id: 21, track: try XCTUnwrap(identity("fra", "French Forced", forced: true))),
            (id: 30, track: try XCTUnwrap(identity("fr-FR", "Commentary"))),
            (id: 32, track: try XCTUnwrap(identity("fr-FR", "  FULL FRENCH ")))
        ]
        XCTAssertEqual(fullFrench.match(in: candidates), 32)
        XCTAssertEqual(forcedFrench.match(in: candidates), 21)
        XCTAssertNil(fullFrench.match(in: [candidates[0], candidates[1]]))
        XCTAssertTrue(PlaybackEpisodeTrackIdentity.namesForcedSubtitles("French Forced"))
        XCTAssertFalse(PlaybackEpisodeTrackIdentity.namesForcedSubtitles("French Non-Forced"))
    }

    func testUniqueLanguageFallbackAndAmbiguousMatchesKeepTheNewEpisodeDefault() throws {
        let old = try XCTUnwrap(identity("jpn", "Japanese original"))
        let first = (id: 7, track: try XCTUnwrap(identity("ja-JP", "Japanese")))
        let second = (id: 8, track: try XCTUnwrap(identity("ja", "Alternate Japanese")))
        XCTAssertEqual(old.match(in: [first]), 7)
        XCTAssertNil(old.match(in: [first, second]))

        let named = try XCTUnwrap(identity("ja", "Japanese"))
        XCTAssertEqual(named.match(in: [first, second]), 7)
        XCTAssertNil(named.match(in: [first, (id: 9, track: first.track), second]))
        XCTAssertNil(identity("und", "Japanese"))
        XCTAssertNil(identity("mul", "Japanese"))
        XCTAssertNil(identity(nil, "Japanese"))
    }

    func testAutomaticAndExplicitSubtitlesOffAreDifferentIntent() {
        let automatic = PlaybackEpisodeTrackSelection()
        let off = PlaybackEpisodeTrackSelection(subtitle: .off)
        XCTAssertTrue(automatic.isEmpty)
        XCTAssertFalse(off.isEmpty)
        XCTAssertNil(automatic.subtitle)
        XCTAssertEqual(off.subtitle, .off)
    }

    private func identity(_ language: String?, _ title: String, forced: Bool = false) -> PlaybackEpisodeTrackIdentity? {
        PlaybackEpisodeTrackIdentity(language: language, title: title, isForced: forced)
    }
}
