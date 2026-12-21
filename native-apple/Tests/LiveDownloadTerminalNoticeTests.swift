#if os(iOS)
import CryptoKit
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

    // download_service.dart finalizes a recovered file before its terminal notification.
    func testStockRecoveredOriginalDefersItsNoticeUntilTheExactOwnerReturns() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_RECOVERED_DOWNLOAD_URL"],
              let url = URL(string: address), url.host() == "127.0.0.1" else {
            throw XCTSkip("Run the stock alternate edition fixture with --recover-notice.")
        }
        continueAfterFailure = false
        let owner = try await MediaServer.signIn(
            baseURL: url, kind: .jellyfin, username: try XCTUnwrap(environment["MOONFIN_RECOVERED_DOWNLOAD_USER"]),
            password: try XCTUnwrap(environment["MOONFIN_RECOVERED_DOWNLOAD_PASSWORD"]), deviceID: "offline-notice-owner"
        )
        let other = try await MediaServer.signIn(
            baseURL: url, kind: .jellyfin, username: try XCTUnwrap(environment["MOONFIN_RECOVERED_DOWNLOAD_OTHER"]),
            password: try XCTUnwrap(environment["MOONFIN_RECOVERED_DOWNLOAD_OTHER_PASSWORD"]), deviceID: "offline-notice-other"
        )
        XCTAssertEqual(owner.userID, environment["MOONFIN_RECOVERED_DOWNLOAD_OWNER"])
        XCTAssertEqual(other.userID, environment["MOONFIN_RECOVERED_DOWNLOAD_OTHER_ID"])
        XCTAssertNotEqual(owner.accountID, other.accountID)

        let title = try XCTUnwrap(environment["MOONFIN_RECOVERED_DOWNLOAD_TITLE"])
        let itemID = try XCTUnwrap(environment["MOONFIN_RECOVERED_DOWNLOAD_ITEM"])
        let sourceID = try XCTUnwrap(environment["MOONFIN_RECOVERED_DOWNLOAD_SOURCE"])
        let server = MediaServer(session: owner)
        let detail = try await server.item(itemID)
        XCTAssertEqual(detail.name, title)
        XCTAssertNotEqual(itemID, sourceID)
        XCTAssertTrue(detail.mediaSources?.contains { $0.id == sourceID } == true)
        let request = try server.downloadRequest(for: itemID, mediaSourceID: sourceID, downloadFileItemID: sourceID)

        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: folder) }
        let startingTransport = RecordingBackground()
        let enrollment = DownloadTerminalNotices(activeAccount: { owner.accountID }, authorization: { .authorized },
                                                  post: { _ in XCTFail("An uncompleted file cannot post a notice.") },
                                                  existing: { [] }, remove: { _ in })
        do {
            let opening = DownloadLibrary(folder: folder, background: startingTransport, terminalNotices: enrollment)
            opening.download(itemID: itemID, title: title, accountID: owner.accountID, request: request,
                             runtimeTicks: detail.runtimeTicks, mediaType: "Movie", mediaSourceID: sourceID,
                             downloadFileItemID: sourceID)
        }
        let attempt = try XCTUnwrap(startingTransport.started.first)
        XCTAssertEqual(startingTransport.started, [attempt])

        var activeAccount = other.accountID
        var inspectedWhileOtherWasActive = false
        var authorizationChecks = 0
        var held: CheckedContinuation<UNAuthorizationStatus, Never>?
        defer { held?.resume(returning: .denied) }
        var delivered: [UNNotificationRequest] = []
        let notices = DownloadTerminalNotices(activeAccount: {
            if activeAccount == other.accountID { inspectedWhileOtherWasActive = true }
            return activeAccount
        }, authorization: {
            authorizationChecks += 1
            if authorizationChecks == 1 { return await withCheckedContinuation { held = $0 } }
            return .authorized
        }, post: { notice in
            XCTAssertEqual(activeAccount, owner.accountID)
            delivered.append(notice)
        }, existing: { delivered.map(\.identifier) }, remove: { identifiers in
            delivered.removeAll { identifiers.contains($0.identifier) }
        })
        let session = BackgroundDownloadSession(identifier: "org.moonfin.native.recovered-notice-fixture.\(UUID())")
        session.start(request, id: attempt)
        let recovery = DownloadLibrary(folder: folder, background: session, terminalNotices: notices)
        let storageDeadline = ContinuousClock.now + .seconds(15)
        while !inspectedWhileOtherWasActive, ContinuousClock.now < storageDeadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertTrue(inspectedWhileOtherWasActive)
        XCTAssertEqual(authorizationChecks, 0)
        activeAccount = owner.accountID
        let firstDelivery = Task { await recovery.deliverRecoveredDownloadNotices(for: owner.accountID) }
        let authorizationDeadline = ContinuousClock.now + .seconds(5)
        while held == nil, ContinuousClock.now < authorizationDeadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        let permissionRead = try XCTUnwrap(held, "The real recovered background transfer must reach notification authorization.")
        let saved = try XCTUnwrap(recovery.items(for: owner.accountID).first)
        XCTAssertEqual(saved.itemID, itemID)
        XCTAssertEqual(saved.mediaSourceID, sourceID)
        let bytes = try Data(contentsOf: recovery.file(for: saved))
        let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        XCTAssertEqual(digest, environment["MOONFIN_RECOVERED_DOWNLOAD_SHA256"])
        XCTAssertTrue(recovery.items(for: other.accountID).isEmpty)

        activeAccount = other.accountID
        await notices.closeProfile(owner.accountID)
        held = nil
        permissionRead.resume(returning: .authorized)
        await firstDelivery.value
        await recovery.deliverRecoveredDownloadNotices(for: other.accountID)
        let reopened = DownloadLibrary(folder: folder, background: RecordingBackground(), terminalNotices: notices)
        await reopened.deliverRecoveredDownloadNotices(for: other.accountID)
        XCTAssertTrue(delivered.isEmpty)
        XCTAssertEqual(authorizationChecks, 1)
        let waiting = try XCTUnwrap(reopened.items(for: owner.accountID).first)
        XCTAssertEqual(waiting.recoveredTerminalNotice, true, "Switching profiles during authorization must preserve the exact saved notice.")

        activeAccount = owner.accountID
        await reopened.deliverRecoveredDownloadNotices(for: owner.accountID)
        XCTAssertEqual(delivered.count, 1)
        let actual = try XCTUnwrap(delivered.first)
        XCTAssertEqual(actual.content.body, "\(title) saved for offline")
        XCTAssertTrue(DownloadTerminalNoticeRequest.matches(actual.identifier, accountID: owner.accountID))
        XCTAssertFalse(DownloadTerminalNoticeRequest.matches(actual.identifier, accountID: other.accountID))
        XCTAssertTrue(actual.identifier.hasSuffix(attempt.uuidString))
        let finalLibrary = DownloadLibrary(folder: folder, background: RecordingBackground(), terminalNotices: notices)
        await finalLibrary.deliverRecoveredDownloadNotices(for: owner.accountID)
        XCTAssertEqual(delivered.count, 1)
        XCTAssertEqual(finalLibrary.items(for: owner.accountID).map(\.fileName), [saved.fileName])
        XCTAssertEqual(try Data(contentsOf: finalLibrary.file(for: saved)), bytes)
        XCTAssertEqual(authorizationChecks, 2)
    }

    private final class RecordingBackground: BackgroundDownloadTransport {
        var started: [UUID] = []
        func connect(receive: @escaping (BackgroundDownloadEvent) -> Void) { receive(.recovered([])) }
        func start(_ request: URLRequest, id: UUID) { started.append(id) }
        func cancel(_ id: UUID) {}
    }
}
#endif
