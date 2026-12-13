#if os(iOS)
import Foundation
import UserNotifications
import XCTest
@testable import MoonfinNative

@MainActor
final class LiveDownloadTerminalNoticeTests: XCTestCase {
    func testNotificationCenterContainsTheActualSavedAndFailedDownloadsOnly() async throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_TERMINAL_NOTICE_FIXTURE_URL"],
              let url = URL(string: address), url.host() == "127.0.0.1" else {
            throw XCTSkip("Run after the signed consent and native download UI on its task-owned simulator.")
        }
        let owner = ServerSession(baseURL: url, serverName: "Terminal Notice Fixture", kind: .jellyfin,
                                  userID: "viewer", userName: "Viewer", token: "synthetic", deviceID: "fixture")
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        XCTAssertEqual(settings.authorizationStatus, .authorized)
        var own: [UNNotificationRequest] = []
        for _ in 0..<40 {
            own = await center.deliveredNotifications().map(\.request).filter {
                DownloadTerminalNoticeRequest.matches($0.identifier, accountID: owner.accountID)
            }
            if own.count >= 2 { break }
            try await Task.sleep(for: .milliseconds(200))
        }
        XCTAssertEqual(Set(own.map(\.content.title)), ["Download complete", "Download failed"])
        XCTAssertEqual(own.count, 2)
        XCTAssertEqual(own.first { $0.content.title == "Download complete" }?.content.body, "Notice Saved saved for offline")
        XCTAssertTrue(own.first { $0.content.title == "Download failed" }?.content.body.hasPrefix("Notice Failed: ") == true)
        XCTAssertFalse(own.contains { $0.content.body.contains("Notice Canceled") })
        XCTAssertTrue(own.allSatisfy { $0.content.userInfo.isEmpty && !$0.identifier.contains(address) })
    }

    func testRecoveredTransferAcceptsARealBackgroundURLSessionCompletion() async throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_TERMINAL_NOTICE_FIXTURE_URL"],
              let url = URL(string: address), url.host() == "127.0.0.1" else {
            throw XCTSkip("Start the terminal download notice fixture on loopback.")
        }
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: folder) }
        let owner = ServerSession(baseURL: url, serverName: "Terminal Notice Fixture", kind: .jellyfin,
                                  userID: "viewer", userName: "Viewer", token: "synthetic-native-track-token", deviceID: "fixture")
        let itemID = "notice-saved"
        let request = try MediaServer(session: owner).downloadRequest(for: itemID)
        let startingTransport = RecordingBackground()
        var received: [UNNotificationRequest] = []
        let notices = DownloadTerminalNotices(activeAccount: { owner.accountID }, authorization: { .authorized },
            post: { notice in
                let data = try Data(contentsOf: folder.appending(path: "index.json"))
                let items = try JSONDecoder().decode([DownloadedMedia].self, from: data)
                XCTAssertEqual(items.map(\.itemID), [itemID])
                XCTAssertNotNil(items.first?.localFileSize(in: folder))
                received.append(notice)
            }, existing: { [] }, remove: { _ in })
        do {
            let opening = DownloadLibrary(folder: folder, background: startingTransport, terminalNotices: notices)
            opening.download(itemID: itemID, title: "Notice Saved", accountID: owner.accountID, request: request,
                             runtimeTicks: nil, mediaType: "Movie")
        }
        let attempt = try XCTUnwrap(startingTransport.started.first)
        let session = BackgroundDownloadSession(identifier: "org.moonfin.native.notice-fixture.\(UUID())")
        session.start(request, id: attempt)
        let reopened = DownloadLibrary(folder: folder, background: session, terminalNotices: notices)
        for _ in 0..<100 {
            if !received.isEmpty { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        let item = try XCTUnwrap(reopened.items(for: owner.accountID).first,
                                "Recorded failures: \(reopened.failed(for: owner.accountID).map(\.reason))")
        XCTAssertEqual(item.itemID, itemID)
        let notice = try XCTUnwrap(received.first)
        XCTAssertEqual(notice.content.body, "Notice Saved saved for offline")
        XCTAssertTrue(DownloadTerminalNoticeRequest.matches(notice.identifier, accountID: owner.accountID))
        await reopened.deliverRecoveredDownloadNotices(for: owner.accountID)
        XCTAssertEqual(received.count, 1)
    }

    private final class RecordingBackground: BackgroundDownloadTransport {
        var started: [UUID] = []
        func connect(receive: @escaping (BackgroundDownloadEvent) -> Void) { receive(.recovered([])) }
        func start(_ request: URLRequest, id: UUID) { started.append(id) }
        func cancel(_ id: UUID) {}
    }
}
#endif
