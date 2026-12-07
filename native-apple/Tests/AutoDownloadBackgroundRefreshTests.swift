#if os(iOS)
import Foundation
import XCTest
@testable import MoonfinNative

@MainActor
final class AutoDownloadBackgroundRefreshTests: XCTestCase {
    // ios/Runner/BackgroundRefreshScheduler.swift and
    // lib/platform/auto_download_background_binding.dart.
    func testRegistersOnceSchedulesEarliestFourHoursAndCancelsTheStoredGrantOnDisable() throws {
        let scheduler = Scheduler()
        let defaults = makeDefaults()
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let refresh = makeRefresh(scheduler: scheduler, defaults: defaults, now: { now })
        XCTAssertTrue(refresh.register())
        XCTAssertTrue(refresh.register())
        let identifier = AutoDownloadBackgroundRefresh.taskIdentifier
        XCTAssertEqual(scheduler.registered, [identifier])
        XCTAssertTrue(scheduler.scheduled.isEmpty)

        refresh.configure(authorizedAccountID: "viewer")
        refresh.configure(authorizedAccountID: "viewer")
        XCTAssertEqual(scheduler.scheduled.count, 1)
        XCTAssertEqual(scheduler.scheduled[0].identifier, identifier)
        XCTAssertEqual(scheduler.scheduled[0].date, now.addingTimeInterval(4 * 3600))
        XCTAssertEqual(refresh.authorizedAccountID, "viewer")

        refresh.configure(authorizedAccountID: nil)
        refresh.configure(authorizedAccountID: nil)
        XCTAssertEqual(scheduler.cancelled, [identifier])
        XCTAssertNil(refresh.authorizedAccountID)
        let reopened = makeRefresh(scheduler: Scheduler(), defaults: defaults)
        XCTAssertNil(reopened.authorizedAccountID)
    }

    func testBackgroundingRestoresPendingWorkOnlyForTheStillAuthorizedProfile() {
        let defaults = makeDefaults()
        let first = makeRefresh(scheduler: Scheduler(), defaults: defaults)
        XCTAssertTrue(first.register())
        first.configure(authorizedAccountID: "viewer")

        let scheduler = Scheduler()
        var active = "viewer"
        var enabled = true
        let reopened = makeRefresh(scheduler: scheduler, defaults: defaults,
                                   currentAccount: { active }, enabled: { enabled })
        XCTAssertTrue(reopened.register())
        XCTAssertTrue(scheduler.scheduled.isEmpty)
        reopened.rescheduleWhenBackgrounded()
        XCTAssertEqual(scheduler.scheduled.count, 1)

        active = "other"
        reopened.rescheduleWhenBackgrounded()
        active = "viewer"
        enabled = false
        reopened.rescheduleWhenBackgrounded()
        XCTAssertEqual(scheduler.scheduled.count, 1)
        reopened.configure(authorizedAccountID: nil)
        XCTAssertEqual(scheduler.cancelled, [AutoDownloadBackgroundRefresh.taskIdentifier])
    }

    func testMissingProtectedDataDisabledConfigurationAndChangedProfileNeverReadCredentials() async {
        let scheduler = Scheduler()
        var protectedData = false
        var active = "viewer"
        var enabled = true
        var credentialReads: [String] = []
        let refresh = makeRefresh(scheduler: scheduler, defaults: makeDefaults(),
                                  currentAccount: { active }, protectedData: { protectedData },
                                  enabled: { enabled },
                                  loadSession: { id in credentialReads.append(id); return self.session(named: id) })
        XCTAssertTrue(refresh.register())
        refresh.configure(authorizedAccountID: "viewer")
        await scheduler.launchAndWait()
        protectedData = true
        active = "other"
        await scheduler.launchAndWait()
        active = "viewer"
        enabled = false
        await scheduler.launchAndWait()
        XCTAssertTrue(credentialReads.isEmpty)
    }

    func testUnlockedOwnerWithAllowedNetworkRunsAndResubmitsBeforeWork() async {
        let scheduler = Scheduler()
        var allowed = false
        var unlocked = false
        let owner = session(named: "viewer")
        var verified: [String] = []
        var work: [String] = []
        let refresh = makeRefresh(scheduler: scheduler, defaults: makeDefaults(),
                                  currentAccount: { owner.accountID }, loadSession: { candidate in
            verified.append(candidate)
            return unlocked ? owner : nil
        }, networkAllowed: { allowed }, perform: { session, _ in
            XCTAssertEqual(scheduler.scheduled.count, 5)
            work.append(session.accountID)
            return true
        })
        XCTAssertTrue(refresh.register())
        refresh.configure(authorizedAccountID: owner.accountID)
        await scheduler.launchAndWait()
        XCTAssertTrue(work.isEmpty)
        XCTAssertTrue(verified.isEmpty)
        unlocked = true
        await scheduler.launchAndWait()
        XCTAssertTrue(work.isEmpty)
        allowed = true
        unlocked = false
        await scheduler.launchAndWait()
        XCTAssertTrue(work.isEmpty)
        unlocked = true
        await scheduler.launchAndWait()
        XCTAssertEqual(verified, [owner.accountID, owner.accountID])
        XCTAssertEqual(work, [owner.accountID])
    }

    func testExpiryCompletesOnceCancelsTheWorkAndIgnoresItsLateResult() async {
        let scheduler = Scheduler()
        let started = expectation(description: "Refresh started")
        let returned = expectation(description: "Refresh cancellation observed")
        var finish: CheckedContinuation<Void, Never>?
        let owner = session(named: "viewer")
        let refresh = makeRefresh(scheduler: scheduler, defaults: makeDefaults(),
                                  currentAccount: { owner.accountID }, loadSession: { _ in owner }, perform: { _, _ in
            await withCheckedContinuation { continuation in
                finish = continuation
                started.fulfill()
            }
            XCTAssertTrue(Task.isCancelled)
            returned.fulfill()
            return true
        })
        XCTAssertTrue(refresh.register())
        refresh.configure(authorizedAccountID: owner.accountID)
        let task = scheduler.launch()
        await fulfillment(of: [started], timeout: 3)
        let expire = task.expirationHandler
        expire?()
        expire?()
        finish?.resume()
        await fulfillment(of: [returned], timeout: 3)
        await Task.yield()
        XCTAssertEqual(task.completions, [false])
    }

    func testStartupOnlyAuthorizesExactlyTheLastOpenedEligibleProfile() {
        let defaults = makeDefaults()
        let account = session(named: "viewer").accountID
        defaults.set(account, forKey: "activeAccount")
        XCTAssertEqual(AutoDownloadBackgroundRefresh.eligibleStartupAccount(in: defaults), account)

        defaults.set(true, forKey: "alwaysAuthenticateSavedProfiles")
        XCTAssertNil(AutoDownloadBackgroundRefresh.eligibleStartupAccount(in: defaults))
        defaults.set(false, forKey: "alwaysAuthenticateSavedProfiles")
        defaults.set(AccountStartupBehavior.chooseEveryTime.rawValue, forKey: "startupAccountBehavior")
        XCTAssertNil(AutoDownloadBackgroundRefresh.eligibleStartupAccount(in: defaults))

        defaults.set(AccountStartupBehavior.useThisProfile.rawValue, forKey: "startupAccountBehavior")
        defaults.set("other", forKey: "preferredStartupAccount")
        XCTAssertNil(AutoDownloadBackgroundRefresh.eligibleStartupAccount(in: defaults))
        defaults.set(account, forKey: "preferredStartupAccount")
        XCTAssertEqual(AutoDownloadBackgroundRefresh.eligibleStartupAccount(in: defaults), account)
        defaults.removeObject(forKey: "activeAccount")
        XCTAssertNil(AutoDownloadBackgroundRefresh.eligibleStartupAccount(in: defaults))
    }

    func testRemotePINAllowsExplicitlyDisabledOrStockEndpointAndRejectsTheRest() async throws {
        let owner = session(named: "viewer")
        let cases: [(Int, String, Bool)] = [
            (200, #"{"enabled":false}"#, true), (404, "", true), (200, #"{"enabled":true}"#, false),
            (200, "{}", false), (401, "", false), (403, "", false), (503, "", false)
        ]
        for (status, body, expected) in cases {
            let client = MoonbasePINClient(account: owner, transport: { request in
                XCTAssertEqual(request.url?.path, "/Moonfin/Pin")
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), owner.authorization)
                return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: status,
                                                        httpVersion: nil, headerFields: nil)!)
            })
            let actual = try await client.permitsBackgroundAccess()
            XCTAssertEqual(actual, expected, "Background PIN policy for HTTP \(status)")
        }
    }

    func testSignedHostDeclaresAndRegistersTheAppRefreshIdentifier() throws {
        let bundle = Bundle(for: DownloadLibrary.self)
        let identifiers = try XCTUnwrap(bundle.object(forInfoDictionaryKey: "BGTaskSchedulerPermittedIdentifiers") as? [String])
        let modes = try XCTUnwrap(bundle.object(forInfoDictionaryKey: "UIBackgroundModes") as? [String])
        XCTAssertTrue(identifiers.contains(AutoDownloadBackgroundRefresh.taskIdentifier))
        XCTAssertTrue(modes.contains("fetch"))
        XCTAssertTrue(modes.contains("audio"))
        XCTAssertTrue(AutoDownloadBackgroundRefresh.shared.registrationAttempted)
    }

    private func session(named user: String) -> ServerSession {
        ServerSession(baseURL: URL(string: "https://example.test")!, serverName: "Fixture", kind: .jellyfin,
                      userID: user, userName: user, token: "stub", deviceID: "phone")
    }

    private func makeDefaults() -> UserDefaults {
        let key = "moonfin.auto-refresh.tests.\(UUID())"
        let defaults = UserDefaults(suiteName: key)!
        addTeardownBlock { defaults.removePersistentDomain(forName: key) }
        return defaults
    }

    private func makeRefresh(
        scheduler: Scheduler, defaults: UserDefaults, now: @escaping () -> Date = { .now },
        currentAccount: @escaping () -> String? = { "viewer" }, protectedData: @escaping () -> Bool = { true },
        enabled: @escaping () -> Bool = { true },
        loadSession: @escaping (String) async throws -> ServerSession? = { _ in nil },
        networkAllowed: @escaping () async -> Bool = { true },
        perform: @escaping (ServerSession, () -> Bool) async -> Bool = { _, _ in true }
    ) -> AutoDownloadBackgroundRefresh {
        AutoDownloadBackgroundRefresh(scheduler: scheduler, defaults: defaults, now: now,
                                      currentAccountID: currentAccount, protectedDataAvailable: protectedData,
                                      enabled: enabled, loadSession: loadSession, networkAllowed: networkAllowed, perform: perform)
    }

    private final class TaskStub: AutoDownloadRefreshTask {
        var expirationHandler: (() -> Void)?
        private(set) var completions: [Bool] = []

        func setTaskCompleted(success: Bool) { completions.append(success) }
    }

    private final class Scheduler: AutoDownloadRefreshScheduling {
        private var handler: ((any AutoDownloadRefreshTask) -> Void)?
        private(set) var registered: [String] = []
        private(set) var scheduled: [(identifier: String, date: Date)] = []
        private(set) var cancelled: [String] = []

        func register(_ identifier: String, handler: @escaping (any AutoDownloadRefreshTask) -> Void) -> Bool {
            registered.append(identifier)
            self.handler = handler
            return true
        }

        func submit(_ identifier: String, earliestBeginDate: Date) throws { scheduled.append((identifier, earliestBeginDate)) }
        func cancel(_ identifier: String) { cancelled.append(identifier) }

        func launch() -> TaskStub {
            let task = TaskStub()
            handler?(task)
            return task
        }

        func launchAndWait() async {
            let task = launch()
            for _ in 0..<60 where task.completions.isEmpty {
                try? await Task.sleep(for: .milliseconds(20))
            }
            XCTAssertEqual(task.completions.count, 1)
        }
    }
}
#endif
