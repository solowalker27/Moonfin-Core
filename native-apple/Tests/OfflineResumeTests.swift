#if os(iOS)
import Foundation
import XCTest
@testable import MoonfinNative

final class OfflineResumeTests: XCTestCase {
    private let older = Date(timeIntervalSince1970: 1_800_000_000)
    private var newer: Date { older.addingTimeInterval(60) }

    // Adapted from test/offline/offline_progress_sync_test.dart for read-only server reconciliation.
    func testUntouchedDownloadAdoptsNewerRemoteResumePoint() {
        let initial = OfflineResumeBookmark(ticks: 0, completed: false, updatedAt: nil)
        let remote = OfflineResumeBookmark(ticks: 140_000_000, completed: false, updatedAt: newer)
        XCTAssertEqual(OfflineResumePolicy.imported(remote: remote, local: initial), remote)
    }

    func testNewerLocalWatchBeatsAnOlderRemoteCompletionOrLaterPosition() {
        let local = OfflineResumeBookmark(ticks: 40_000_000, completed: false, updatedAt: newer)
        let completion = OfflineResumeBookmark(ticks: 0, completed: true, updatedAt: older)
        let laterPosition = OfflineResumeBookmark(ticks: 180_000_000, completed: false, updatedAt: older)
        XCTAssertNil(OfflineResumePolicy.imported(remote: completion, local: local))
        XCTAssertNil(OfflineResumePolicy.imported(remote: laterPosition, local: local))
    }

    func testNewerServerCompletionReplacesAnOlderPartialBookmark() {
        let local = OfflineResumeBookmark(ticks: 40_000_000, completed: false, updatedAt: older)
        let remote = OfflineResumeBookmark(ticks: 180_000_000, completed: true, updatedAt: newer)
        XCTAssertEqual(OfflineResumePolicy.imported(remote: remote, local: local),
                       OfflineResumeBookmark(ticks: 0, completed: true, updatedAt: newer))
    }

    func testNewerRemoteResumeCanBeEarlierOnTheMediaTimeline() {
        let local = OfflineResumeBookmark(ticks: 80_000_000, completed: false, updatedAt: older)
        let remote = OfflineResumeBookmark(ticks: 20_000_000, completed: false, updatedAt: newer)
        XCTAssertEqual(OfflineResumePolicy.imported(remote: remote, local: local), remote)
    }

    func testRemoteWithoutAClearOrderingSignalCannotReplaceLocalBookmark() {
        let legacy = OfflineResumeBookmark(ticks: 40_000_000, completed: false, updatedAt: nil)
        let local = OfflineResumeBookmark(ticks: 40_000_000, completed: false, updatedAt: older)
        let unversioned = OfflineResumeBookmark(ticks: 140_000_000, completed: false, updatedAt: nil)
        let equalTime = OfflineResumeBookmark(ticks: 80_000_000, completed: false, updatedAt: older)
        let newerVersion = OfflineResumeBookmark(ticks: 100_000_000, completed: false, updatedAt: newer)
        XCTAssertNil(OfflineResumePolicy.imported(remote: unversioned, local: local))
        XCTAssertNil(OfflineResumePolicy.imported(remote: equalTime, local: local))
        XCTAssertNil(OfflineResumePolicy.imported(remote: newerVersion, local: legacy))
    }

    func testEmptyServerStateIsNotAnImportedResumePoint() {
        let local = OfflineResumeBookmark(ticks: 40_000_000, completed: false, updatedAt: older)
        let remote = OfflineResumeBookmark(ticks: 0, completed: false, updatedAt: newer)
        XCTAssertNil(OfflineResumePolicy.imported(remote: remote, local: local))
    }

    func testServerResponseDecodesFractionalPlayedTimestamp() throws {
        let body = Data(#"{"UserData":{"PlaybackPositionTicks":120000000,"Played":false,"LastPlayedDate":"2027-01-04T05:06:07.1234567Z"}}"#.utf8)
        let response = try JSONDecoder().decode(OfflineResumeResponse.self, from: body)
        let bookmark = try XCTUnwrap(response.bookmark)
        XCTAssertEqual(bookmark.ticks, 120_000_000)
        XCTAssertFalse(bookmark.completed)
        XCTAssertNotNil(bookmark.updatedAt)
    }

    @MainActor
    func testFailedFetchRetainsLocalStateAndLaterFetchPersistsNewerCompletion() async throws {
        let folder = try folderWithDownloadedMedia()
        defer { try? FileManager.default.removeItem(at: folder) }
        let library = DownloadLibrary(folder: folder)
        await library.refreshOfflinePlaybackProgress(accountID: "account") { _ in
            throw URLError(.notConnectedToInternet)
        }
        XCTAssertEqual(library.items(for: "account").first?.resumeTicks, 40_000_000)

        await library.refreshOfflinePlaybackProgress(accountID: "account") { itemID in
            XCTAssertEqual(itemID, "episode")
            return OfflineResumeBookmark(ticks: 120_000_000, completed: true, updatedAt: self.newer)
        }
        let restored = try XCTUnwrap(DownloadLibrary(folder: folder).items(for: "account").first)
        XCTAssertEqual(restored.resumeTicks, 0)
        XCTAssertEqual(restored.bookmarkCompleted, true)
        XCTAssertEqual(restored.bookmarkUpdatedAt, newer)
    }

    @MainActor
    func testDoesNotChangeOfflineItemThatOpenedDuringFetch() async throws {
        let folder = try folderWithDownloadedMedia()
        defer { try? FileManager.default.removeItem(at: folder) }
        let library = DownloadLibrary(folder: folder)

        await library.refreshOfflinePlaybackProgress(accountID: "account") { itemID in
            library.setSmartDownloadPlayback(itemID: itemID, accountID: "account")
            return OfflineResumeBookmark(ticks: 100_000_000, completed: false, updatedAt: self.newer)
        }
        XCTAssertEqual(library.items(for: "account").first?.resumeTicks, 40_000_000)
    }

    private func folderWithDownloadedMedia() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("episode.mp4")
        try Data([0x01]).write(to: file)
        let item = DownloadedMedia(
            id: "account|episode", title: "Episode", fileName: file.lastPathComponent,
            accountID: "account", itemID: "episode", positionTicks: 40_000_000,
            bookmarkUpdatedAt: older
        )
        try JSONEncoder().encode([item]).write(to: folder.appendingPathComponent("index.json"))
        return folder
    }
}
#endif
