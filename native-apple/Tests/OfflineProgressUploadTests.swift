#if os(iOS)
import Foundation
import XCTest
@testable import MoonfinNative

@MainActor
final class OfflineProgressUploadTests: XCTestCase {
    // test/offline/offline_progress_sync_test.dart
    func testLocalProgressRetriesWithItsOwnAccountAndVersionAfterRelaunch() async throws {
        let folder = try fixture()
        defer { try? FileManager.default.removeItem(at: folder) }
        let library = DownloadLibrary(folder: folder)
        let item = try XCTUnwrap(library.items(for: "account").first)
        library.savePosition(400_000_000, for: item)

        let restored = DownloadLibrary(folder: folder)
        let remote = OfflineResumeBookmark(ticks: 100_000_000, completed: false, updatedAt: .now)
        await restored.reconcileOfflinePlayback(accountID: "other", includeSynced: false, fetch: { _ in
            XCTFail("Looked up an item for another account")
            return remote
        }, push: { _ in XCTFail("Sent an item for another account") })
        await restored.reconcileOfflinePlayback(accountID: "account", includeSynced: false, fetch: { _ in remote }, push: { _ in
            throw URLError(.notConnectedToInternet)
        })
        XCTAssertEqual(restored.items(for: "account").first?.bookmarkPendingSync, true)
        XCTAssertEqual(restored.items(for: "account").first?.resumeTicks, 400_000_000)
        var updates: [OfflineProgressUpdate] = []
        await restored.reconcileOfflinePlayback(accountID: "account", includeSynced: false, fetch: { _ in remote }, push: {
            updates.append($0)
        })
        XCTAssertEqual(updates, [OfflineProgressUpdate(itemID: "episode", mediaSourceID: "edition",
                                                      runtimeTicks: 1_000_000_000, ticks: 400_000_000, completed: false)])
        XCTAssertEqual(restored.items(for: "account").first?.bookmarkPendingSync, false)
    }

    func testFurthestProgressWinsAndEitherCompletionOutranksPartialProgress() async throws {
        let folder = try fixture()
        defer { try? FileManager.default.removeItem(at: folder) }
        let library = DownloadLibrary(folder: folder)
        let item = try XCTUnwrap(library.items(for: "account").first)
        library.savePosition(300_000_000, for: item)
        let dated = Date(timeIntervalSince1970: 1)
        await library.reconcileOfflinePlayback(accountID: "account", includeSynced: false, fetch: { _ in
            OfflineResumeBookmark(ticks: 500_000_000, completed: false, updatedAt: dated)
        }, push: { _ in XCTFail("Ahead server progress must be kept") })
        XCTAssertEqual(library.items(for: "account").first?.resumeTicks, 500_000_000)

        library.savePosition(700_000_000, for: item)
        await library.reconcileOfflinePlayback(accountID: "account", includeSynced: false, fetch: { _ in
            OfflineResumeBookmark(ticks: 0, completed: true, updatedAt: dated)
        }, push: { _ in XCTFail("Server completion must be kept") })
        XCTAssertEqual(library.items(for: "account").first?.bookmarkCompleted, true)
        XCTAssertEqual(library.items(for: "account").first?.resumeTicks, 0)

        library.savePosition(200_000_000, for: item)
        library.finishOfflinePlayback(for: item)
        var updates: [OfflineProgressUpdate] = []
        await library.reconcileOfflinePlayback(accountID: "account", includeSynced: false, fetch: { _ in
            OfflineResumeBookmark(ticks: 900_000_000, completed: false, updatedAt: dated)
        }, push: { updates.append($0) })
        XCTAssertEqual(updates.map(\.completed), [true])
        XCTAssertEqual(library.items(for: "account").first?.bookmarkPendingSync, false)
        XCTAssertEqual(library.items(for: "account").first?.resumeTicks, 0)
    }

    func testACompletedRequestDoesNotAcknowledgeAChangedLocalBookmark() async throws {
        let folder = try fixture()
        defer { try? FileManager.default.removeItem(at: folder) }
        let library = DownloadLibrary(folder: folder)
        let item = try XCTUnwrap(library.items(for: "account").first)
        library.savePosition(300_000_000, for: item)
        await library.reconcileOfflinePlayback(accountID: "account", includeSynced: false, fetch: { _ in nil }, push: { _ in
            library.savePosition(350_000_000, for: item)
        })
        XCTAssertEqual(library.items(for: "account").first?.resumeTicks, 350_000_000)
        XCTAssertEqual(library.items(for: "account").first?.bookmarkPendingSync, true)
    }

    func testWireUsesStoppedAndPlayedRoutesWithFreshAuthorization() throws {
        let session = ServerSession(baseURL: URL(string: "https://example.test/jellyfin")!, serverName: "Home",
                                    kind: .jellyfin, userID: "user", userName: "User", token: "current", deviceID: "phone")
        let client = OfflineResumeReader(server: MediaServer(session: session))
        let partial = OfflineProgressUpdate(itemID: "episode", mediaSourceID: "edition",
                                            runtimeTicks: 500, ticks: 150, completed: false)
        let stopped = try client.uploadRequest(partial)
        XCTAssertEqual(stopped.url?.path, "/jellyfin/Sessions/Playing/Stopped")
        XCTAssertEqual(stopped.httpMethod, "POST")
        XCTAssertTrue(stopped.value(forHTTPHeaderField: "Authorization")?.contains("current") == true)
        let data = try XCTUnwrap(stopped.httpBody)
        let body = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(body["PositionTicks"] as? Int, 150)
        XCTAssertEqual(body["RunTimeTicks"] as? Int, 500)
        XCTAssertEqual(body["MediaSourceId"] as? String, "edition")

        let completed = OfflineProgressUpdate(itemID: "episode", mediaSourceID: nil,
                                              runtimeTicks: nil, ticks: 0, completed: true)
        let played = try client.uploadRequest(completed)
        XCTAssertEqual(played.url?.path, "/jellyfin/Users/user/PlayedItems/episode")
        XCTAssertEqual(played.httpMethod, "POST")
    }

    private func fixture() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let name = "episode.mp4"
        try Data([1]).write(to: folder.appendingPathComponent(name))
        var item = DownloadedMedia(id: "account|episode", title: "Episode", fileName: name, accountID: "account",
                                   itemID: "episode", runtimeTicks: 1_000_000_000, mediaType: "Episode")
        item.mediaSourceID = "edition"
        try JSONEncoder().encode([item]).write(to: folder.appendingPathComponent("index.json"))
        return folder
    }
}
#endif
