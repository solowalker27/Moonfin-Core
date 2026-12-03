#if os(iOS)
import Foundation
import XCTest
@testable import MoonfinNative

@MainActor
final class DownloadRetryTests: XCTestCase {
    // test/offline/download_retry_state_test.dart
    func testFailedManualDownloadSurvivesRelaunchAndRetriesWithoutAStoredRequest() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        var library = DownloadLibrary(folder: folder)
        let missing = URL(fileURLWithPath: "/private/tmp/missing-\(UUID().uuidString).mp4")
        library.download(itemID: "movie", title: "Film", accountID: "profile", request: URLRequest(url: missing),
                         runtimeTicks: nil, mediaType: "Movie", mediaSourceID: "version")
        try await waitForIdle(library)
        XCTAssertEqual(library.failed(for: "profile").count, 1)
        XCTAssertTrue(library.failed(for: "other").isEmpty)
        let failed = try XCTUnwrap(library.failed(for: "profile").first)
        XCTAssertEqual(failed.mediaSourceID, "version")

        let retryIndex = folder.appendingPathComponent("failed-downloads.json")
        let state = try String(contentsOf: retryIndex, encoding: .utf8)
        XCTAssertFalse(state.contains(missing.path))
        XCTAssertFalse(state.contains("Authorization"))
        library = DownloadLibrary(folder: folder)

        let local = folder.appendingPathComponent("fixture.mp4")
        try Data([1, 2, 3]).write(to: local)
        library.retry(failed.id, accountID: "other", session: nil, localSource: local)
        XCTAssertTrue(library.transfers.isEmpty)
        library.retry(failed.id, accountID: "profile", session: nil, localSource: local)
        try await waitForIdle(library)
        XCTAssertTrue(library.failed(for: "profile").isEmpty)
        XCTAssertEqual(library.items(for: "profile").map(\.title), ["Film"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("missing.mp4").path))
    }

    func testDownloadSourceBuildsAnAuthenticatedVersionedRequest() throws {
        let server = MediaServer(session: ServerSession(baseURL: URL(string: "https://example.test/prefix")!,
            serverName: "Home", kind: .jellyfin, userID: "user", userName: "User", token: "fresh-token", deviceID: "phone"))
        let request = try server.downloadRequest(for: "movie", mediaSourceID: "edition + 1")
        let url = try XCTUnwrap(request.url)
        XCTAssertEqual(url.path, "/prefix/Items/movie/Download")
        XCTAssertEqual(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first,
                       URLQueryItem(name: "MediaSourceId", value: "edition + 1"))
        XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.contains("fresh-token") == true)
    }

    private func waitForIdle(_ library: DownloadLibrary) async throws {
        for _ in 0..<100 {
            if library.transfers.isEmpty { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTFail("Transfer did not settle")
    }
}
#endif
