#if os(iOS)
import Foundation
import XCTest
@testable import MoonfinNative

@MainActor
final class DownloadActivityTransportTests: XCTestCase {
    func testForegroundBytesAndCancellationReportOnceWithNoReportsForAnHTTPRefusal() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_DOWNLOAD_ACTIVITY_FIXTURE_URL"],
              let url = URL(string: address), url.host() == "127.0.0.1" else {
            throw XCTSkip("Run with the disposable download activity transport fixture.")
        }
        let owner = ServerSession(baseURL: url, serverName: "Fixture", kind: .jellyfin,
                                  userID: "viewer", userName: "Viewer", token: "synthetic-native-track-token",
                                  deviceID: "signed-transport-fixture")
        let server = MediaServer(session: owner)
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        var sent: [URLRequest] = []
        let activity = DownloadActivity(enabled: { true }, activeSession: { owner }, wait: { _ in
            try await Task.sleep(for: .milliseconds(300))
        }, send: { request in
            _ = try await MediaServer.sendRequest(request)
            sent.append(request)
        })
        let background = NoBackgroundTransfer()
        let library = DownloadLibrary(folder: folder, background: background, activity: activity)
        let account = owner.accountID

        func enqueue(_ item: String) throws -> String {
            let request = try server.downloadRequest(for: item, mediaSourceID: "source-" + item, quality: .mobile360p)
            let id = "\(account)|\(item)"
            library.download(itemID: item, title: item, accountID: account, request: request, runtimeTicks: 240_000_000,
                             mediaType: "Movie", mediaSourceID: "source-" + item, quality: .mobile360p,
                             useBackgroundTransfer: true)
            return id
        }

        let canceled = try enqueue("canceled")
        try await until {
            library.downloadProgress(for: canceled, accountID: account)?.receivedBytes == 32_768
                && sent.last?.url?.lastPathComponent == "Progress"
        }
        library.cancel(canceled, for: account)
        try await until { sent.last?.url?.lastPathComponent == "Stopped" }
        XCTAssertEqual(sent.map { $0.url?.lastPathComponent }, ["Playing", "Progress", "Stopped"])
        XCTAssertTrue(library.items(for: account).isEmpty)
        XCTAssertTrue(library.failed(for: account).isEmpty)
        XCTAssertTrue(background.started.isEmpty)

        let interrupted = try enqueue("interrupted")
        try await until { library.failed(for: account).contains { $0.id == interrupted }
            && sent.filter { $0.url?.lastPathComponent == "Stopped" }.count == 2 }
        let failureReport = sent.dropFirst(3)
        XCTAssertEqual(failureReport.first?.url?.lastPathComponent, "Playing")
        XCTAssertEqual(failureReport.last?.url?.lastPathComponent, "Stopped")
        XCTAssertEqual(failureReport.filter { $0.url?.lastPathComponent == "Stopped" }.count, 1)

        let refused = try enqueue("refused")
        try await until { library.failed(for: account).contains { $0.id == refused } }
        XCTAssertEqual(sent.count, 3 + failureReport.count)
        XCTAssertTrue(library.items(for: account).isEmpty)
        XCTAssertTrue(library.transferIDs(for: account).isEmpty)
        XCTAssertTrue(background.started.isEmpty)
    }

    func testTrackedDownloadPreservesSameOriginCredentialsAndRejectsCrossOriginRedirects() async throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_DOWNLOAD_ACTIVITY_FIXTURE_URL"],
              let url = URL(string: address), url.host() == "127.0.0.1" else {
            throw XCTSkip("Run with the disposable download activity transport fixture.")
        }
        let owner = ServerSession(baseURL: url, serverName: "Fixture", kind: .jellyfin,
                                  userID: "viewer", userName: "Viewer", token: "synthetic-native-track-token",
                                  deviceID: "signed-transport-fixture")
        let server = MediaServer(session: owner)
        let same = try server.request(path: ["fixture", "same-redirect"])
        let (retained, accepted) = try await MediaServer.download(same, progress: { _, _ in })
        defer { try? FileManager.default.removeItem(at: retained) }
        XCTAssertEqual((accepted as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertEqual(accepted.url?.lastPathComponent, "redirected-file")
        XCTAssertTrue((try Data(contentsOf: retained)).count > 32_768)

        let cross = try server.request(path: ["fixture", "cross-redirect"])
        let (rejectedFile, rejected) = try await MediaServer.download(cross, progress: { _, _ in })
        defer { try? FileManager.default.removeItem(at: rejectedFile) }
        XCTAssertEqual((rejected as? HTTPURLResponse)?.statusCode, 302)
        XCTAssertEqual(rejected.url?.lastPathComponent, "cross-redirect")
        let (state, _) = try await URLSession.shared.data(from: url.appending(path: "fixture/activity"))
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: state) as? [String: Any])
        XCTAssertEqual(payload["forbiddenRedirects"] as? Int, 0)
    }

    private func until(_ condition: () -> Bool) async throws {
        for _ in 0..<140 where !condition() { try await Task.sleep(for: .milliseconds(100)) }
        XCTAssertTrue(condition())
    }

    @MainActor
    private final class NoBackgroundTransfer: BackgroundDownloadTransport {
        var started: [UUID] = []
        func connect(receive consumer: @escaping (BackgroundDownloadEvent) -> Void) { consumer(.recovered([])) }
        func start(_ request: URLRequest, id: UUID) { started.append(id) }
        func cancel(_ id: UUID) {}
    }
}
#endif
