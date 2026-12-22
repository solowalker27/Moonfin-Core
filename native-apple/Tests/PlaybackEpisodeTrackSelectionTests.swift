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

    func testJellyfinSeriesPrimarySubtitleRestoresTheUniqueFullMatchAndRejectsAmbiguousChoices() throws {
        let scope = try XCTUnwrap(JellyfinSeriesPrimarySubtitleChoices.Scope(session: seriesSubtitleViewer(), seriesID: "exact"))
        let initial = try subtitleTracks([(5, "eng", "English", false)])
        var memory = JellyfinSeriesPrimarySubtitleChoices(data: Data())
        XCTAssertTrue(memory.remember(.track(5), for: scope, in: initial))

        let moved = try subtitleTracks([(5, "eng", "English (Forced)", true), (9, "en", "English", false)])
        let restored = JellyfinSeriesPrimarySubtitleChoices(data: memory.data)
        XCTAssertEqual(restored.restored(for: scope, in: moved), .track(9))
        let ambiguous = moved + (try subtitleTracks([(19, "eng", "English", false)]))
        XCTAssertNil(restored.restored(for: scope, in: ambiguous))
        XCTAssertFalse(memory.remember(.track(19), for: scope, in: ambiguous))
        let forcedOnly = try subtitleTracks([(5, "eng", "English (Forced)", true)])
        XCTAssertNil(restored.restored(for: scope, in: forcedOnly))
    }

    func testJellyfinSeriesPrimarySubtitleOffIsAccountScopedAndAutomaticDoesNotReplaceIt() throws {
        let viewer = try seriesSubtitleViewer()
        let scope = try XCTUnwrap(JellyfinSeriesPrimarySubtitleChoices.Scope(session: viewer, seriesID: "exact"))
        var memory = JellyfinSeriesPrimarySubtitleChoices(data: Data())
        XCTAssertTrue(memory.remember(.off, for: scope, in: []))
        XCTAssertFalse(memory.remember(.automatic, for: scope, in: []))
        let restored = JellyfinSeriesPrimarySubtitleChoices(data: memory.data)
        XCTAssertEqual(restored.restored(for: scope, in: []), .off)
        let guest = try seriesSubtitleViewer(viewer: "other")
        let differentServer = try seriesSubtitleViewer(server: "https://other.fixture.invalid")
        for (session, series) in [(viewer, "other"), (guest, "exact"), (differentServer, "exact")] {
            let decoy = try XCTUnwrap(JellyfinSeriesPrimarySubtitleChoices.Scope(session: session, seriesID: series))
            XCTAssertNil(restored.restored(for: decoy, in: []))
        }
    }

    private func seriesSubtitleViewer(viewer: String = "viewer", server: String = "https://fixture.invalid") throws -> ServerSession {
        .init(baseURL: try XCTUnwrap(URL(string: server)), serverName: "Fixture", kind: .jellyfin, userID: viewer,
              userName: viewer, token: "fixture-token", deviceID: "fixture-device")
    }

    private func subtitleTracks(_ entries: [(Int, String, String, Bool)]) throws -> [PlaybackInformation.Track] {
        let streams: [[String: Any]] = entries.map { index, language, title, forced in
            ["Type": "Subtitle", "Codec": "srt", "Index": index, "Language": language, "Title": title, "IsForced": forced]
        }
        return try JSONDecoder().decode(PlaybackInformation.MediaStreams.self, from: JSONSerialization.data(withJSONObject: streams)).tracks
    }

    private func identity(_ language: String?, _ title: String, forced: Bool = false) -> PlaybackEpisodeTrackIdentity? {
        PlaybackEpisodeTrackIdentity(language: language, title: title, isForced: forced)
    }
}
