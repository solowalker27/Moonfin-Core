import Foundation
import XCTest
@testable import MoonfinNative

final class BookProgressTests: XCTestCase {
    private let old = Date(timeIntervalSince1970: 1_791_976_500)
    private let recent = Date(timeIntervalSince1970: 1_791_977_000)

    // lib/data/services/book_reader_service.dart uses pages for CBZ and a
    // one-second tick scale for the fractional progress of a whole EPUB.
    func testServerScalesRoundTripPagesAndEPUBFractions() {
        let comic = BookProgressScale(format: .comic, sectionCount: 8)
        XCTAssertEqual(comic.ticks(for: .init(index: 3, offset: 0)), 30_000)
        XCTAssertEqual(comic.location(for: 34_999), .init(index: 3, offset: 0))
        XCTAssertEqual(comic.location(for: Int64.max), .init(index: 7, offset: 0))
        let epub = BookProgressScale(format: .epub, sectionCount: 3)
        XCTAssertEqual(epub.ticks(for: .init(index: 0, offset: 0.75)), 2_500_000)
        XCTAssertEqual(epub.location(for: 2_500_000), .init(index: 0, offset: 0.75))
        XCTAssertEqual(epub.location(for: epub.ticks(for: .init(index: 1, offset: 0))), .init(index: 1, offset: 0))
        XCTAssertEqual(epub.location(for: 12_000_000), .init(index: 2, offset: 1))
        XCTAssertNil(epub.location(for: 0))
        XCTAssertEqual(epub.ticks(for: .init(index: 0, offset: -.infinity)), 0)
    }

    func testOnlyNewerRemoteProgressCanReplaceALocalPlace() {
        let bookmark = ReaderBookmark(section: "chapter.xhtml", scrollFraction: 0.383, savedAt: old,
                                      reportedTicks: 6_000_000)
        let older = OfflineResumeBookmark(ticks: 7_000_000, completed: false, updatedAt: old.addingTimeInterval(-1))
        let undated = OfflineResumeBookmark(ticks: 8_000_000, completed: false, updatedAt: nil)
        let selfReported = OfflineResumeBookmark(ticks: 6_000_000, completed: false, updatedAt: recent)
        let later = OfflineResumeBookmark(ticks: 4_000_000, completed: false, updatedAt: recent)
        XCTAssertNil(BookProgressPolicy.imported(older, replacing: bookmark))
        XCTAssertNil(BookProgressPolicy.imported(undated, replacing: bookmark))
        XCTAssertNil(BookProgressPolicy.imported(selfReported, replacing: bookmark))
        XCTAssertEqual(BookProgressPolicy.imported(later, replacing: bookmark), later)
        XCTAssertEqual(BookProgressPolicy.imported(undated, replacing: nil), undated)
    }

    func testLegacyExactPlaceSurvivesUndatedServerDataAndDecodesWithoutNewFields() throws {
        let oldData = Data(#"{"section":"chapter-2.xhtml","scrollFraction":0.478}"#.utf8)
        let decoded = try JSONDecoder().decode(ReaderBookmark.self, from: oldData)
        XCTAssertEqual(decoded.section, "chapter-2.xhtml")
        XCTAssertEqual(decoded.scrollFraction, 0.478)
        XCTAssertNil(decoded.savedAt)
        XCTAssertNil(decoded.reportedTicks)
        let undated = OfflineResumeBookmark(ticks: 4_000_000, completed: false, updatedAt: nil)
        XCTAssertNil(BookProgressPolicy.imported(undated, replacing: decoded))
    }

    func testBookProgressMutationsUseTheSameAuthenticatedRoutesAsFlutter() throws {
        for (kind, path) in [(ServerKind.jellyfin, "/reverse-proxy/UserItems/book/UserData"),
                             (.emby, "/reverse-proxy/Users/profile/Items/book/UserData")] {
            let api = BookProgressAPI(server: server(kind), itemID: "book")
            let request = try api.request(ticks: 40_000, readAt: old)
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.url?.path, path)
            XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
            XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.contains("Token=\"fixture-token\"") == true)
            let data = try XCTUnwrap(request.httpBody)
            let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            XCTAssertEqual(object["PlaybackPositionTicks"] as? Int64, 40_000)
            let timestamp = try XCTUnwrap(object["LastPlayedDate"] as? String)
            XCTAssertEqual(try Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(timestamp), old)
        }
        XCTAssertTrue(BookProgressAPI(server: server(.jellyfin), itemID: "book").supports(.epub))
        XCTAssertFalse(BookProgressAPI(server: server(.emby), itemID: "book").supports(.epub))
        XCTAssertTrue(BookProgressAPI(server: server(.emby), itemID: "book").supports(.comic))
        XCTAssertFalse(BookProgressAPI(server: server(.plex), itemID: "book").supports(.comic))
    }

    func testExactJellyfinReaderReadStateRoutesAndOwnedBookGuard() throws {
        let owner = server(.jellyfin)
        let book = try JSONDecoder().decode(MediaItem.self, from: Data(#"{"Id":"book","Name":"Comic","Type":"Book","MediaType":"Book"}"#.utf8))
        let audiobook = try JSONDecoder().decode(MediaItem.self, from: Data(#"{"Id":"book","Name":"Recording","Type":"Book","MediaType":"Audio"}"#.utf8))
        let invalid = try JSONDecoder().decode(MediaItem.self, from: Data(#"{"Id":"","Name":"Unknown","Type":"Book"}"#.utf8))
        let reader = try XCTUnwrap(JellyfinBookReadScope(session: owner.session, item: book))
        XCTAssertEqual(reader.key, ReaderBookmarkKey(accountID: owner.session.accountID, itemID: "book"))
        XCTAssertNil(JellyfinBookReadScope(session: owner.session, item: audiobook))
        XCTAssertNil(JellyfinBookReadScope(session: owner.session, item: invalid))
        XCTAssertNil(JellyfinBookReadScope(session: server(.emby).session, item: book))
        XCTAssertNil(JellyfinBookReadScope(session: server(.plex).session, item: book))

        let api = BookProgressAPI(server: owner, itemID: "book")
        for (played, method) in [(true, "POST"), (false, "DELETE")] {
            let request = try api.readStateRequest(played: played)
            XCTAssertEqual(request.url?.path, "/reverse-proxy/UserPlayedItems/book")
            XCTAssertEqual(request.httpMethod, method)
            XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.contains("Token=\"fixture-token\"") == true)
        }
        let position = try api.bookmarkOnlyRequest(ticks: 20_000)
        XCTAssertEqual(position.url?.path, "/reverse-proxy/UserItems/book/UserData")
        XCTAssertEqual(position.httpMethod, "POST")
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(position.httpBody)) as? [String: Int])
        XCTAssertEqual(payload, ["PlaybackPositionTicks": 20_000])
        XCTAssertThrowsError(try BookProgressAPI(server: server(.emby), itemID: "book").readStateRequest(played: true))
        XCTAssertThrowsError(try BookProgressAPI(server: owner, itemID: "").readStateRequest(played: false))
    }

    private func server(_ kind: ServerKind) -> MediaServer {
        MediaServer(session: ServerSession(baseURL: URL(string: "https://example.invalid/reverse-proxy")!,
            serverName: "Fixture", kind: kind, userID: "profile", userName: "Reader", token: "fixture-token",
            deviceID: "reader-test"))
    }
}
