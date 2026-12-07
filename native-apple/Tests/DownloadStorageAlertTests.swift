#if os(iOS)
import Foundation
import UserNotifications
import XCTest
@testable import MoonfinNative

@MainActor
final class DownloadStorageAlertTests: XCTestCase {
    // lib/data/services/auto_download_service.dart:566–567,735–745 and
    // test/offline/auto_download_service_test.dart:276–322.
    func testNoticeIsDeduplicatedAcrossRelaunchAndRearmedOnlyByAFittingCheckForTheSameOwner() async {
        let recorder = Recorder()
        let defaults = makeDefaults()
        let first = makeAlerts(defaults, recorder)
        let owner = "jellyfin|https://example.test/private|viewer"
        let other = "jellyfin|https://example.test/private|other"

        await first.report(accountID: owner, blocked: 2) { true }
        await first.report(accountID: owner, blocked: 3) { true }
        XCTAssertEqual(recorder.requests.count, 1)
        let identifier = try? XCTUnwrap(recorder.requests.first?.identifier)
        XCTAssertNotNil(identifier)
        XCTAssertFalse(identifier?.contains("example.test") == true)
        XCTAssertTrue(identifier.map { DownloadStorageAlertRequest.matches($0, accountID: owner) } == true)
        XCTAssertFalse(identifier.map { DownloadStorageAlertRequest.matches($0, accountID: other) } == true)
        XCTAssertNotNil(recorder.requests.first?.content.title)
        XCTAssertEqual(recorder.requests.first?.content.userInfo.count, 0)

        let reopened = makeAlerts(defaults, recorder)
        await reopened.report(accountID: other, blocked: 0) { true }
        await reopened.report(accountID: owner, blocked: 0) { false }
        await reopened.report(accountID: owner, blocked: 4) { true }
        XCTAssertEqual(recorder.requests.count, 1)

        await reopened.report(accountID: owner, blocked: 0) { true }
        await reopened.report(accountID: owner, blocked: 1) { true }
        XCTAssertEqual(recorder.requests.count, 2)
        XCTAssertNotEqual(recorder.requests.first?.identifier, recorder.requests.last?.identifier)
        XCTAssertEqual(recorder.removed.first, identifier)
    }

    func testOnlyExistingSystemPermissionCanDeliverWithoutPromptingForAuthorization() async {
        let recorder = Recorder()
        let defaults = makeDefaults()
        var authorization = UNAuthorizationStatus.notDetermined
        let alerts = makeAlerts(defaults, recorder, authorization: { authorization })

        await alerts.report(accountID: "viewer", blocked: 3) { true }
        authorization = .denied
        await alerts.report(accountID: "viewer", blocked: 3) { true }
        XCTAssertTrue(recorder.requests.isEmpty)

        authorization = .authorized
        await alerts.report(accountID: "viewer", blocked: 3) { true }
        await alerts.report(accountID: "viewer", blocked: 4) { true }
        XCTAssertEqual(recorder.requests.count, 1)
        XCTAssertFalse(recorder.requests.first?.content.body.contains("GB") == true)
    }

    func testClosingAnOwnerWhileTheRequestIsBeingAddedRemovesOnlyThatRequest() async {
        let recorder = Recorder()
        let defaults = makeDefaults()
        let other = makeAlerts(defaults, recorder)
        await other.report(accountID: "other", blocked: 1) { true }
        let started = expectation(description: "Started adding")
        var release: CheckedContinuation<Void, Never>?
        let alerts = makeAlerts(defaults, recorder, post: { request in
            recorder.requests.append(request)
            await withCheckedContinuation {
                release = $0
                started.fulfill()
            }
        })
        var active = true
        let reporting = Task { await alerts.report(accountID: "viewer", blocked: 1) { active } }
        await fulfillment(of: [started], timeout: 3)
        active = false
        alerts.closeProfile("viewer")
        release?.resume()
        await reporting.value
        XCTAssertEqual(recorder.requests.count, 2)
        let ownedRequest = recorder.requests.last?.identifier
        XCTAssertTrue(ownedRequest.map { DownloadStorageAlertRequest.matches($0, accountID: "viewer") } == true)
        XCTAssertEqual(Set(recorder.removed), Set([ownedRequest].compactMap { $0 }))

        let reopened = makeAlerts(defaults, recorder)
        await reopened.report(accountID: "other", blocked: 1) { true }
        XCTAssertEqual(recorder.requests.count, 2)
        await reopened.report(accountID: "viewer", blocked: 1) { true }
        XCTAssertEqual(recorder.requests.count, 3)
    }

    func testSignedHostKeepsTheExistingNotificationCenterDelegate() {
        let center = UNUserNotificationCenter.current()
        XCTAssertTrue(center.delegate === SeerrSystemNotifications.shared)
        _ = DownloadStorageAlerts.shared
        XCTAssertTrue(center.delegate === SeerrSystemNotifications.shared)
    }

    func testOnlySuccessfulFullFollowChecksCanReportAndRearmWhileDenialLeavesTheHoldVisible() async throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_FOLLOWED_STORAGE_ALERT_FIXTURE_URL"],
              let url = URL(string: address), url.host() == "127.0.0.1" else {
            throw XCTSkip("Run with the disposable followed-episode storage fixture.")
        }
        let session = try await MediaServer.signIn(baseURL: url, kind: .jellyfin, username: "viewer",
                                                   password: "", deviceID: "storage-alert-unit")
        let account = session.accountID
        let series = "follow-series"
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: folder) }
        let recorder = Recorder()
        let transport = TransferRecorder()
        var enabled = true
        var authorization = UNAuthorizationStatus.denied
        var cap = 1
        let alerts = makeAlerts(makeDefaults(), recorder, authorization: { authorization })
        let library = DownloadLibrary(folder: folder, background: transport, storageLimit: { cap },
                                      followDownloadsEnabled: { enabled }, followStorageAlerts: alerts)
        XCTAssertTrue(library.followNewEpisodes(seriesID: series, title: "Own Series", accountID: account, quality: .original))
        try await publish(at: url)

        await library.refreshFollowedEpisodes(session: session) { true }
        XCTAssertTrue(library.autoDownloadError(seriesID: series, accountID: account)?.contains("2 episodes are waiting") == true)
        XCTAssertTrue(recorder.requests.isEmpty)
        authorization = .authorized

        await library.refreshFollowedEpisodes(session: session, onlySeriesID: series) { true }
        XCTAssertTrue(recorder.requests.isEmpty)
        await library.refreshFollowedEpisodes(session: session) { true }
        XCTAssertEqual(recorder.requests.count, 1)
        await library.refreshFollowedEpisodes(session: session) { true }
        XCTAssertEqual(recorder.requests.count, 1)

        XCTAssertTrue(library.followNewEpisodes(seriesID: "missing-series", title: "Temporarily unavailable",
                                                accountID: account, quality: .mobile360p))
        cap = 0
        await library.refreshFollowedEpisodes(session: session, mode: .background) { true }
        XCTAssertEqual(transport.starts, 2)
        XCTAssertTrue(recorder.removed.isEmpty)
        await library.refreshFollowedEpisodes(session: session) { true }
        XCTAssertTrue(recorder.removed.isEmpty)
        XCTAssertTrue(library.stopFollowingNewEpisodes(seriesID: "missing-series", accountID: account))

        enabled = false
        await library.refreshFollowedEpisodes(session: session) { true }
        XCTAssertTrue(recorder.removed.isEmpty)
        enabled = true
        await library.refreshFollowedEpisodes(session: session, onlySeriesID: series) { true }
        XCTAssertTrue(recorder.removed.isEmpty)

        await library.refreshFollowedEpisodes(session: session) { true }
        XCTAssertEqual(recorder.removed.count, 1)
        XCTAssertNil(library.autoDownloadError(seriesID: series, accountID: account))
        cap = 1
        try await publish(at: url)
        await library.refreshFollowedEpisodes(session: session) { true }
        XCTAssertEqual(recorder.requests.count, 2)
        XCTAssertEqual(transport.starts, 2)
    }

    private func publish(at url: URL) async throws {
        var request = URLRequest(url: url.appending(path: "fixture/publish"))
        request.httpMethod = "POST"
        let (_, response) = try await URLSession.shared.data(for: request)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
    }

    @MainActor private final class TransferRecorder: BackgroundDownloadTransport {
        private(set) var starts = 0
        func connect(receive: @escaping (BackgroundDownloadEvent) -> Void) {}
        func start(_ request: URLRequest, id: UUID) { starts += 1 }
        func cancel(_ id: UUID) {}
    }

    private func makeDefaults() -> UserDefaults {
        let domain = "moonfin.storage-alerts.tests.\(UUID())"
        let defaults = UserDefaults(suiteName: domain)!
        addTeardownBlock { defaults.removePersistentDomain(forName: domain) }
        return defaults
    }

    private func makeAlerts(_ defaults: UserDefaults, _ recorder: Recorder,
                            authorization: @escaping () async -> UNAuthorizationStatus = { .authorized },
                            post: ((UNNotificationRequest) async throws -> Void)? = nil) -> DownloadStorageAlerts {
        DownloadStorageAlerts(defaults: defaults, authorization: authorization,
                              post: post ?? { recorder.requests.append($0) },
                              remove: { recorder.removed.append(contentsOf: $0) })
    }

    @MainActor private final class Recorder {
        var requests: [UNNotificationRequest] = []
        var removed: [String] = []
    }
}
#endif
