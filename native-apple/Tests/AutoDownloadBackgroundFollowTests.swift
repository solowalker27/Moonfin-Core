#if os(iOS)
import Foundation
import XCTest
@testable import MoonfinNative

@MainActor
final class AutoDownloadBackgroundFollowTests: XCTestCase {
    // lib/data/services/auto_download_service.dart:599–601. Background checks
    // must only fetch subscriptions that can transfer without the running app.
    func testBackgroundChecksOnlyOriginalAndHandsOffNoMoreThanTheAvailableSlot() async throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_AUTO_DOWNLOAD_FIXTURE_URL"],
              let url = URL(string: address), url.host() == "127.0.0.1" else {
            throw XCTSkip("Run with the disposable Auto-download series fixture.")
        }
        let session = try await MediaServer.signIn(baseURL: url, kind: .jellyfin, username: "viewer",
                                                   password: "", deviceID: "auto-download-background")
        let account = session.accountID
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: folder) }
        let transport = Transport()
        let library = DownloadLibrary(folder: folder, background: transport, maximumConcurrent: { 1 })

        XCTAssertTrue(library.followNewEpisodes(seriesID: "follow-series", title: "Original", accountID: account, quality: .original))
        XCTAssertTrue(library.followNewEpisodes(seriesID: "missing-series", title: "Mobile", accountID: account, quality: .mobile360p))
        XCTAssertTrue(library.followNewEpisodes(seriesID: "missing-series", title: "Foreign", accountID: "other", quality: .original))
        let countBefore = try await checkCount(at: url)

        var request = URLRequest(url: url.appending(path: "fixture/publish"))
        request.httpMethod = "POST"
        let (_, response) = try await URLSession.shared.data(for: request)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)

        await library.refreshFollowedEpisodes(session: session, mode: .background) { true }
        let countAfter = try await checkCount(at: url)
        XCTAssertEqual(countAfter, countBefore + 1)
        XCTAssertEqual(transport.requests.count, 1)
        XCTAssertEqual(transport.requests.first?.url?.path, "/Items/follow-import/Download")
        XCTAssertEqual(library.transferIDs(for: account).count, 1)
        XCTAssertFalse(library.isQueued("\(account)|follow-premiere", accountID: account))
        XCTAssertEqual(library.autoDownloadSubscription(seriesID: "follow-series", accountID: account)?.lastCheck?.queuedCount, 1)
        XCTAssertNil(library.autoDownloadSubscription(seriesID: "missing-series", accountID: account)?.lastCheck)
        XCTAssertNil(library.autoDownloadSubscription(seriesID: "missing-series", accountID: "other")?.lastCheck)

        await library.refreshFollowedEpisodes(session: session, mode: .background) { true }
        let fullCount = try await checkCount(at: url)
        XCTAssertEqual(fullCount, countAfter)
        XCTAssertEqual(transport.requests.count, 1)
    }

    private func checkCount(at url: URL) async throws -> Int {
        struct Status: Decodable { let checks: Int }
        let (data, _) = try await URLSession.shared.data(from: url.appending(path: "fixture/state"))
        return try JSONDecoder().decode(Status.self, from: data).checks
    }

    private final class Transport: BackgroundDownloadTransport {
        private(set) var requests: [URLRequest] = []

        func connect(receive: @escaping (BackgroundDownloadEvent) -> Void) {}
        func start(_ request: URLRequest, id: UUID) { requests.append(request) }
        func cancel(_ id: UUID) {}
    }
}
#endif
