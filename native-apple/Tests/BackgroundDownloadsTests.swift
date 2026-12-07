#if os(iOS)
import Foundation
import XCTest
@testable import MoonfinNative

@MainActor
final class BackgroundDownloadsTests: XCTestCase {
    // Flutter's BackgroundDownloadCoordinator replays terminal events, keeps
    // transient progress separate, and reconciles queued records with native tasks.
    func testRestoresOnlyUnfinishedTransfersAndAcceptsReplayedCompletionOnce() throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let transport = Transport()
        let library = DownloadLibrary(folder: folder, background: transport)
        let url = URL(string: "https://example.test/Items/movie/Download?private=1")!
        var request = URLRequest(url: url)
        request.setValue("MediaBrowser Token=\"secret\"", forHTTPHeaderField: "Authorization")
        library.download(itemID: "movie", title: "Film", accountID: "profile", request: request,
                         runtimeTicks: 30, mediaType: "Movie", mediaSourceID: "edition")
        library.download(itemID: "movie", title: "Film", accountID: "profile", request: request,
                         runtimeTicks: 30, mediaType: "Movie", mediaSourceID: "edition")
        XCTAssertEqual(transport.started.count, 1)
        let id = try XCTUnwrap(transport.started.keys.first)
        XCTAssertEqual(transport.started[id], request)
        let pending = folder.appendingPathComponent("pending-downloads.json")
        let state = try String(contentsOf: pending, encoding: .utf8)
        XCTAssertTrue(state.contains("edition"))
        for credential in ["secret", "private=1", "Authorization", "example.test"] {
            XCTAssertFalse(state.contains(credential))
        }

        let restoredTransport = Transport()
        let restored = DownloadLibrary(folder: folder, background: restoredTransport)
        XCTAssertEqual(restored.transferIDs(for: "profile"), ["profile|movie"])
        XCTAssertTrue(restored.transferIDs(for: "other").isEmpty)
        restoredTransport.emit(.recovered([id]))
        restoredTransport.emit(.progress(id, received: 4, expected: 8))
        XCTAssertEqual(restored.downloadProgress(for: "profile|movie", accountID: "profile")?.fraction, 0.5)

        let file = folder.appendingPathComponent("incoming")
        try Data([1, 2, 3]).write(to: file)
        restoredTransport.emit(.completed(id, file, suggestedName: "Film.mp4"))
        restoredTransport.emit(.completed(id, file, suggestedName: "Film.mp4"))
        XCTAssertTrue(restored.transfers.isEmpty)
        XCTAssertNil(restored.downloadProgress(for: "profile|movie", accountID: "profile"))
        XCTAssertEqual(restored.items(for: "profile").map(\.title), ["Film"])
        let saved = try XCTUnwrap(restored.items(for: "profile").first)
        XCTAssertEqual(restored.file(for: saved).pathExtension, "mp4")
        XCTAssertEqual(try Data(contentsOf: restored.file(for: saved)), Data([1, 2, 3]))

        let reopened = DownloadLibrary(folder: folder, background: Transport())
        XCTAssertTrue(reopened.transfers.isEmpty)
        XCTAssertEqual(reopened.items(for: "profile").count, 1)
    }

    func testLostNativeTransferCanRetryAndLateCancellationCannotTouchTheRetry() throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let transport = Transport()
        let library = DownloadLibrary(folder: folder, background: transport)
        let session = ServerSession(baseURL: URL(string: "https://example.test")!, serverName: "Home",
                                    kind: .jellyfin, userID: "user", userName: "User", token: "fresh", deviceID: "phone")
        let accountID = session.accountID
        let request = try MediaServer(session: session).downloadRequest(for: "movie", mediaSourceID: "edition")
        library.download(itemID: "movie", title: "Film", accountID: accountID, request: request,
                         runtimeTicks: nil, mediaType: "Movie", mediaSourceID: "edition")
        let first = try XCTUnwrap(transport.started.keys.first)

        let nextTransport = Transport()
        let restored = DownloadLibrary(folder: folder, background: nextTransport)
        nextTransport.emit(.recovered([]))
        let failure = try XCTUnwrap(restored.failed(for: accountID).first)
        XCTAssertEqual(failure.mediaSourceID, "edition")
        restored.retry(failure.id, accountID: accountID, session: session)
        let second = try XCTUnwrap(nextTransport.started.keys.first)
        XCTAssertNotEqual(first, second)
        XCTAssertTrue(nextTransport.started[second]?.value(forHTTPHeaderField: "Authorization")?.contains("fresh") == true)

        restored.cancel(failure.id)
        XCTAssertEqual(nextTransport.cancelled, [second])
        XCTAssertTrue(restored.transfers.isEmpty)
        restored.retry(failure.id, accountID: accountID, session: session)
        XCTAssertEqual(nextTransport.started.count, 1)
        restored.download(itemID: "movie", title: "Film", accountID: accountID, request: request,
                          runtimeTicks: nil, mediaType: "Movie", mediaSourceID: "edition")
        let third = try XCTUnwrap(nextTransport.started.keys.first { $0 != second })
        nextTransport.emit(.failed(first, URLError(.cancelled)))
        nextTransport.emit(.failed(second, URLError(.cancelled)))
        XCTAssertEqual(restored.transferIDs(for: accountID), [failure.id])
        XCTAssertTrue(restored.failed(for: accountID).isEmpty)

        let file = folder.appendingPathComponent("incoming")
        try Data([1]).write(to: file)
        nextTransport.emit(.completed(third, file, suggestedName: "Film.mp4"))
        XCTAssertEqual(restored.items(for: accountID).count, 1)
    }

    func testManualPromotionSurvivesRestartAndProgressStaysIndeterminateWithoutAFileLength() throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let request = URLRequest(url: URL(string: "https://example.test/episode")!)
        let transport = Transport()
        let library = DownloadLibrary(folder: folder, background: transport)
        library.download(itemID: "episode", title: "Pilot", accountID: "profile", request: request,
                         runtimeTicks: 30, mediaType: "Episode", seriesID: "series", automatic: true)
        library.download(itemID: "episode", title: "Pilot", accountID: "profile", request: request,
                         runtimeTicks: 30, mediaType: "Episode", seriesID: "series")
        let id = try XCTUnwrap(transport.started.keys.first)
        let restoredTransport = Transport()
        let restored = DownloadLibrary(folder: folder, background: restoredTransport)
        restoredTransport.emit(.recovered([id]))
        restoredTransport.emit(.progress(id, received: 1, expected: -1))
        let progress = try XCTUnwrap(restored.downloadProgress(for: "profile|episode", accountID: "profile"))
        XCTAssertEqual(progress.receivedBytes, 1)
        XCTAssertNil(progress.fraction)
        let file = folder.appendingPathComponent("incoming")
        try Data([1]).write(to: file)
        restoredTransport.emit(.completed(id, file, suggestedName: "Pilot.mp4"))
        XCTAssertEqual(restored.items(for: "profile").first?.automaticallyDownloaded, false)
    }

    private func makeFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private final class Transport: BackgroundDownloadTransport {
        private var receive: ((BackgroundDownloadEvent) -> Void)?
        private(set) var started: [UUID: URLRequest] = [:]
        private(set) var cancelled: [UUID] = []

        func connect(receive: @escaping (BackgroundDownloadEvent) -> Void) { self.receive = receive }
        func start(_ request: URLRequest, id: UUID) { started[id] = request }
        func cancel(_ id: UUID) { cancelled.append(id) }
        func emit(_ event: BackgroundDownloadEvent) { receive?(event) }
    }
}
#endif
