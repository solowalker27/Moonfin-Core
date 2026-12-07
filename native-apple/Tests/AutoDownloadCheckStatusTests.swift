#if os(iOS)
import Foundation
import XCTest
@testable import MoonfinNative

@MainActor
final class AutoDownloadCheckStatusTests: XCTestCase {
    // lib/data/services/auto_download_service.dart:452–475,554–563
    // and lib/data/database/offline_database.dart:53–67.
    func testPausedChecksKeepTheirLastResultAndResumeOnlyForTheOwningProfile() async throws {
        let (url, session) = try await fixture()
        let account = session.accountID
        let series = "follow-series"
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: folder) }
        var enabled = true
        let transport = Transport()
        let library = DownloadLibrary(folder: folder, background: transport, followDownloadsEnabled: { enabled })
        XCTAssertTrue(library.followNewEpisodes(seriesID: series, title: "Own", accountID: account, quality: .original))
        XCTAssertTrue(library.followNewEpisodes(seriesID: series, title: "Other", accountID: "other", quality: .mobile360p))
        XCTAssertNil(library.autoDownloadSubscription(seriesID: series, accountID: account)?.lastCheck)
        await library.refreshFollowedEpisodes(session: session) { true }
        let checked = try XCTUnwrap(library.autoDownloadSubscription(seriesID: series, accountID: account)?.lastCheck)
        XCTAssertEqual(checked.queuedCount, 0)
        XCTAssertNil(checked.error)
        XCTAssertNil(library.autoDownloadSubscription(seriesID: series, accountID: "other")?.lastCheck)
        let counter = try await checkCount(at: url)

        enabled = false
        try await publish(at: url)
        await library.refreshFollowedEpisodes(session: session, onlySeriesID: series) { true }
        let pausedCounter = try await checkCount(at: url)
        XCTAssertEqual(pausedCounter, counter)
        XCTAssertTrue(transport.items.isEmpty)
        XCTAssertEqual(library.autoDownloadSubscription(seriesID: series, accountID: account)?.lastCheck, checked)

        enabled = true
        await library.refreshFollowedEpisodes(session: session, onlySeriesID: series) { true }
        let resumedCounter = try await checkCount(at: url)
        XCTAssertEqual(resumedCounter, counter + 1)
        XCTAssertEqual(transport.items, ["follow-import", "follow-premiere"])
        let refreshed = try XCTUnwrap(library.autoDownloadSubscription(seriesID: series, accountID: account)?.lastCheck)
        XCTAssertGreaterThan(refreshed.checkedAt, checked.checkedAt)
        XCTAssertEqual(refreshed.queuedCount, 2)
        XCTAssertNil(refreshed.error)
        XCTAssertNil(library.autoDownloadSubscription(seriesID: series, accountID: "other")?.lastCheck)

        enabled = false
        let reopened = DownloadLibrary(folder: folder, background: Transport(), followDownloadsEnabled: { enabled })
        XCTAssertEqual(reopened.autoDownloadSubscription(seriesID: series, accountID: account)?.lastCheck, refreshed)
        await reopened.refreshFollowedEpisodes(session: session) { true }
        XCTAssertEqual(reopened.autoDownloadSubscription(seriesID: series, accountID: account)?.lastCheck, refreshed)
    }

    func testFailedCheckBelongsToTheExactSeriesAndSurvivesRelaunch() async throws {
        let (_, session) = try await fixture()
        let account = session.accountID
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: folder) }
        let library = DownloadLibrary(folder: folder)
        XCTAssertTrue(library.followNewEpisodes(seriesID: "missing-series", title: "Missing", accountID: account, quality: .original))
        XCTAssertTrue(library.followNewEpisodes(seriesID: "follow-series", title: "Other series", accountID: account, quality: .original))
        XCTAssertTrue(library.followNewEpisodes(seriesID: "missing-series", title: "Foreign", accountID: "other", quality: .original))
        await library.refreshFollowedEpisodes(session: session, onlySeriesID: "missing-series") { true }
        let failure = try XCTUnwrap(library.autoDownloadSubscription(seriesID: "missing-series", accountID: account)?.lastCheck)
        XCTAssertEqual(failure.queuedCount, 0)
        XCTAssertNotNil(failure.error)
        XCTAssertNil(library.autoDownloadSubscription(seriesID: "follow-series", accountID: account)?.lastCheck)
        XCTAssertNil(library.autoDownloadSubscription(seriesID: "missing-series", accountID: "other")?.lastCheck)
        let reopened = DownloadLibrary(folder: folder)
        XCTAssertEqual(reopened.autoDownloadSubscription(seriesID: "missing-series", accountID: account)?.lastCheck, failure)
    }

    func testOlderSubscriptionFilesDecodeWithoutAnInventedCheck() throws {
        let json = Data(#"{"accountID":"owner","seriesID":"series","title":"Series","quality":"original","createdAt":0}"#.utf8)
        let decoded = try JSONDecoder().decode(AutoDownloadSubscription.self, from: json)
        XCTAssertNil(decoded.lastCheck)
        XCTAssertEqual(decoded.quality, .original)
    }

    private func fixture() async throws -> (URL, ServerSession) {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_AUTO_DOWNLOAD_FIXTURE_URL"],
              let url = URL(string: address), url.host() == "127.0.0.1" else {
            throw XCTSkip("Run with the disposable Auto-download series fixture.")
        }
        let session = try await MediaServer.signIn(baseURL: url, kind: .jellyfin, username: "viewer",
                                                   password: "", deviceID: "auto-download-check-status")
        return (url, session)
    }

    private func checkCount(at url: URL) async throws -> Int {
        struct Status: Decodable { let checks: Int }
        let (data, _) = try await URLSession.shared.data(from: url.appending(path: "fixture/state"))
        return try JSONDecoder().decode(Status.self, from: data).checks
    }

    private func publish(at url: URL) async throws {
        var request = URLRequest(url: url.appending(path: "fixture/publish"))
        request.httpMethod = "POST"
        let (_, response) = try await URLSession.shared.data(for: request)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
    }

    private final class Transport: BackgroundDownloadTransport {
        private(set) var items: [String] = []

        func connect(receive: @escaping (BackgroundDownloadEvent) -> Void) {}
        func start(_ request: URLRequest, id: UUID) {
            if let item = request.url?.deletingLastPathComponent().lastPathComponent { items.append(item) }
        }
        func cancel(_ id: UUID) {}
    }
}
#endif
