import Foundation
import XCTest
@testable import MoonfinNative

final class PlaybackLyricsTests: XCTestCase {
    // lib/data/models/lyrics.dart and lib/ui/widgets/playback/lyrics_view.dart
    func testJellyfinTimedLinesSelectByMediaSecondsWithoutAnEarlyMatch() throws {
        let data = Data(#"{"Lyrics":[{"Start":10000000,"Text":"First"},{"Start":22000000,"Text":"Second"},{"Start":30000000,"Text":""}]}"#.utf8)
        let lyrics = try PlaybackLyrics.jellyfin(data)
        XCTAssertTrue(lyrics.isSynced)
        XCTAssertNil(lyrics.activeIndex(at: 0.9))
        XCTAssertEqual(lyrics.activeIndex(at: 1), 0)
        XCTAssertEqual(lyrics.activeIndex(at: 2.2), 1)
        XCTAssertEqual(lyrics.activeIndex(at: 3), 2)
    }

    func testUntimedWordsPreserveTheirOriginalOrderAndHaveNoSelection() throws {
        let raw = Data(#"{"Lyrics":[{"Text":"Second alphabetically"},{"Start":0,"Text":"First alphabetically"}]}"#.utf8)
        let lyrics = try PlaybackLyrics.jellyfin(raw)
        XCTAssertFalse(lyrics.isSynced)
        XCTAssertEqual(lyrics.lines.map(\.text), ["Second alphabetically", "First alphabetically"])
        XCTAssertNil(lyrics.activeIndex(at: 80))
    }

    // packages/server_plex/lib/src/api/plex_items_api.dart
    func testPlexJoinsWordSpansAndConvertsMilliseconds() throws {
        let data = Data(#"{"MediaContainer":{"Lyrics":[{"timed":true,"Line":[{"startOffset":1500,"Span":[{"text":"One "},{"text":"line"}]},{"startOffset":4300,"Span":[{"text":"Another"}]}]}]}}"#.utf8)
        let lyrics = try PlaybackLyrics.plex(data)
        XCTAssertEqual(lyrics.lines.first?.text, "One line")
        XCTAssertEqual(lyrics.lines.first?.start, 1.5)
        XCTAssertEqual(lyrics.activeIndex(at: 4.3), 1)
    }

    func testPlexLyricStreamRequestStaysOnConfiguredOriginAndUsesTheHeader() throws {
        let server = MediaServer(session: ServerSession(baseURL: URL(string: "https://media.example.test/prefix")!,
            serverName: "Plex", kind: .plex, userID: "user", userName: "User", token: "private", deviceID: "phone"))
        let client = PlaybackLyricsClient(server: server)
        let request = try client.plexStreamRequest("/library/streams/42")
        XCTAssertEqual(request.url?.path, "/prefix/library/streams/42")
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-Plex-Token"), "private")
        XCTAssertNil(request.url?.query)
        XCTAssertThrowsError(try client.plexStreamRequest("https://other.example.test/lyrics"))
    }
}
