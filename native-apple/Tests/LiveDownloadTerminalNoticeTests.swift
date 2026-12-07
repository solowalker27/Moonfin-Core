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
}
#endif
