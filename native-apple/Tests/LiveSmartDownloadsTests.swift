#if os(iOS)
import AVFoundation
import Foundation
import XCTest
@testable import MoonfinNative

final class LiveSmartDownloadsTests: XCTestCase {
    @MainActor
    func testRealJellyfinFillsSubscriptionAndReplacesACompletedDownload() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_LIVE_JELLYFIN_URL"],
              let seriesName = environment["MOONFIN_LIVE_SMART_SERIES"] else {
            throw XCTSkip("Set MOONFIN_LIVE_SMART_SERIES and the live Jellyfin credentials to run this test.")
        }
        let session = try await MediaServer.signIn(
            baseURL: try XCTUnwrap(URL(string: address)), kind: .jellyfin,
            username: try XCTUnwrap(environment["MOONFIN_LIVE_JELLYFIN_USER"]),
            password: try XCTUnwrap(environment["MOONFIN_LIVE_JELLYFIN_PASSWORD"]),
            deviceID: "smart-download-fixture-\(UUID())"
        )
        let server = MediaServer(session: session)
        let results = try await server.page(.search(seriesName))
        let series = try XCTUnwrap(results.items.first { $0.type == "Series" && $0.name == seriesName })
        let episodes = try await SmartDownloadClient(server: server).episodes(for: series.id)
        let first = try XCTUnwrap(episodes.first { $0.season == 1 && $0.number == 1 })
        let second = try XCTUnwrap(episodes.first { $0.season == 1 && $0.number == 2 })
        XCTAssertNotEqual(first.id, second.id)

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let library = DownloadLibrary(folder: folder)
        XCTAssertTrue(library.configureSmartDownloads(
            seriesID: series.id, title: series.name, accountID: session.accountID, keepReady: 1,
            removeWatched: true, clearSkipped: false
        ))
        await library.refreshSmartDownloads(session: session)

        let saved = try await waitForDownload(first.id, library: library, session: session, series: series)
        XCTAssertEqual(saved.automaticallyDownloaded, true)
        XCTAssertEqual(library.items(for: session.accountID).map(\.itemID), [first.id])
        let oldFile = library.file(for: saved)
        let playable = try await AVURLAsset(url: oldFile).load(.isPlayable)
        XCTAssertTrue(playable)

        library.setSmartDownloadPlayback(itemID: first.id, accountID: session.accountID)
        await library.refreshSmartDownloads(session: session, recentlyFinishedItemID: first.id)
        XCTAssertTrue(FileManager.default.fileExists(atPath: oldFile.path))

        library.setSmartDownloadPlayback(itemID: nil, accountID: session.accountID)
        await library.refreshSmartDownloads(session: session)
        _ = try await waitForDownload(second.id, library: library, session: session, series: series)
        XCTAssertEqual(library.items(for: session.accountID).map(\.itemID), [second.id])
        XCTAssertFalse(FileManager.default.fileExists(atPath: oldFile.path))
    }

    @MainActor
    private func waitForDownload(
        _ itemID: String, library: DownloadLibrary, session: ServerSession, series: MediaItem
    ) async throws -> DownloadedMedia {
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(20)
        while clock.now < deadline {
            if let file = library.items(for: session.accountID).first(where: { $0.itemID == itemID }) {
                return file
            }
            if let error = library.smartError(seriesID: series.id, accountID: session.accountID) {
                throw DownloadFailure(description: error)
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw DownloadFailure(description: "Moonfin did not complete the fixture episode download.")
    }

    private struct DownloadFailure: LocalizedError {
        let description: String
        var errorDescription: String? { description }
    }
}
#endif
