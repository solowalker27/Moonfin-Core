#if os(iOS)
import BackgroundTasks
import Foundation
import UIKit

@MainActor
protocol AutoDownloadRefreshTask: AnyObject {
    var expirationHandler: (() -> Void)? { get set }
    func setTaskCompleted(success: Bool)
}

@MainActor
protocol AutoDownloadRefreshScheduling {
    func register(_ identifier: String, handler: @escaping (any AutoDownloadRefreshTask) -> Void) -> Bool
    func submit(_ identifier: String, earliestBeginDate: Date) throws
    func cancel(_ identifier: String)
}

@MainActor
final class AutoDownloadBackgroundRefresh {
    static let taskIdentifier = "org.moonfin.native.autodownload.refresh"
    static let enabledKey = "autoDownloadBackgroundRefresh"
    private static let grantKey = "autoDownloadBackgroundAuthorizedAccount"
    private static let earliestInterval: TimeInterval = 4 * 60 * 60
    private static let runBudget: Duration = .seconds(22)

    static let shared = AutoDownloadBackgroundRefresh(
        scheduler: SystemAutoDownloadRefreshScheduler(), defaults: .standard,
        currentAccountID: { eligibleStartupAccount(in: .standard) },
        protectedDataAvailable: { UIApplication.shared.isProtectedDataAvailable },
        enabled: {
            let defaults = UserDefaults.standard
            guard defaults.bool(forKey: enabledKey), let owner = eligibleStartupAccount(in: defaults) else { return false }
            // Check protected data before initializing the download index on a cold wake.
            // The task's authorization check defers work until the device is available.
            guard UIApplication.shared.isProtectedDataAvailable else { return true }
            return DownloadLibrary.production.hasBackgroundAutomaticDownloadWork(
                for: owner, followEnabled: defaults.object(forKey: AutoDownloadPreferences.enabledKey) as? Bool ?? true,
                smartQuality: DownloadTransportPreferencesByAccount.current(for: owner, in: defaults).quality
            )
        },
        loadSession: { try await previouslyAuthorizedSession(for: $0) },
        networkAllowed: {
            guard let owner = eligibleStartupAccount(in: .standard) else { return false }
            return await DownloadLibrary.production.canCheckAutomaticEpisodesInBackground(for: owner)
        },
        perform: { session, canContinue in
            let library = DownloadLibrary.production
            await library.refreshGlobalSmartDownloads(session: session, mode: .background) {
                canContinue() && permitsLocalProfile(session)
            }
            await library.refreshFollowedEpisodes(session: session, mode: .background) {
                canContinue() && permitsLocalProfile(session)
            }
            return !Task.isCancelled
        }
    )

    private let scheduler: any AutoDownloadRefreshScheduling
    private let defaults: UserDefaults
    private let now: () -> Date
    private let currentAccountID: () -> String?
    private let protectedDataAvailable: () -> Bool
    private let enabled: () -> Bool
    private let loadSession: (String) async throws -> ServerSession?
    private let networkAllowed: () async -> Bool
    private let perform: (ServerSession, () -> Bool) async -> Bool
    private var registered = false
    private(set) var registrationAttempted = false
    private var retrySubmission = false
    private var run: Run?

    init(scheduler: any AutoDownloadRefreshScheduling, defaults: UserDefaults, now: @escaping () -> Date = { .now },
         currentAccountID: @escaping () -> String?, protectedDataAvailable: @escaping () -> Bool,
         enabled: @escaping () -> Bool, loadSession: @escaping (String) async throws -> ServerSession?,
         networkAllowed: @escaping () async -> Bool, perform: @escaping (ServerSession, () -> Bool) async -> Bool) {
        self.scheduler = scheduler
        self.defaults = defaults
        self.now = now
        self.currentAccountID = currentAccountID
        self.protectedDataAvailable = protectedDataAvailable
        self.enabled = enabled
        self.loadSession = loadSession
        self.networkAllowed = networkAllowed
        self.perform = perform
    }

    var authorizedAccountID: String? { defaults.string(forKey: Self.grantKey) }

    @discardableResult
    func register() -> Bool {
        if registrationAttempted { return registered }
        registrationAttempted = true
        registered = scheduler.register(Self.taskIdentifier) { [weak self] task in
            guard let self else {
                task.setTaskCompleted(success: false)
                return
            }
            self.launch(task)
        }
        return registered
    }

    func configure(authorizedAccountID: String?) {
        guard authorizedAccountID != self.authorizedAccountID else {
            if authorizedAccountID != nil, retrySubmission { scheduleNext() }
            return
        }
        if let run { finish(run, success: false) }
        defaults.set(authorizedAccountID, forKey: Self.grantKey)
        if authorizedAccountID == nil {
            retrySubmission = false
            scheduler.cancel(Self.taskIdentifier)
        } else {
            scheduleNext()
        }
    }

    func rescheduleWhenBackgrounded() {
        guard let id = authorizedAccountID, enabled(), currentAccountID() == id else { return }
        scheduleNext()
    }

    private func scheduleNext() {
        guard registered else { return }
        do {
            try scheduler.submit(Self.taskIdentifier, earliestBeginDate: now().addingTimeInterval(Self.earliestInterval))
            retrySubmission = false
        } catch {
            // Submission can be unavailable when system Background App Refresh is disabled.
            retrySubmission = true
        }
    }

    private func launch(_ task: any AutoDownloadRefreshTask) {
        guard let id = authorizedAccountID, enabled(), currentAccountID() == id else {
            task.setTaskCompleted(success: true)
            return
        }
        scheduleNext()
        guard run == nil else {
            task.setTaskCompleted(success: true)
            return
        }

        let run = Run(task: task)
        self.run = run
        task.expirationHandler = { [weak self, weak run] in
            if let run { self?.finish(run, success: false) }
        }
        run.timeout = Task { [weak self, weak run] in
            do { try await Task.sleep(for: Self.runBudget) } catch { return }
            if let run { self?.finish(run, success: false) }
        }
        run.work = Task { [weak self, weak run] in
            guard let self, let run else { return }
            let success = await self.check(accountID: id)
            self.finish(run, success: success)
        }
    }

    private func check(accountID: String) async -> Bool {
        let canContinue = {
            !Task.isCancelled && self.protectedDataAvailable() && self.enabled()
                && self.authorizedAccountID == accountID && self.currentAccountID() == accountID
        }
        guard canContinue(), await networkAllowed(), canContinue() else { return true }
        do {
            guard let session = try await loadSession(accountID), canContinue(), session.accountID == accountID else { return true }
            return await perform(session, canContinue)
        } catch {
            return false
        }
    }

    private func finish(_ run: Run, success: Bool) {
        guard self.run === run else { return }
        self.run = nil
        run.task.expirationHandler = nil
        run.timeout?.cancel()
        if !success { run.work?.cancel() }
        run.task.setTaskCompleted(success: success)
    }

    private final class Run {
        let task: any AutoDownloadRefreshTask
        var timeout: Task<Void, Never>?
        var work: Task<Void, Never>?

        init(task: any AutoDownloadRefreshTask) { self.task = task }
    }

    static func eligibleStartupAccount(in defaults: UserDefaults) -> String? {
        guard !defaults.bool(forKey: "alwaysAuthenticateSavedProfiles"),
              let active = defaults.string(forKey: "activeAccount") else { return nil }
        let behavior = defaults.string(forKey: "startupAccountBehavior").flatMap(AccountStartupBehavior.init(rawValue:)) ?? .lastUsed
        switch behavior {
        case .chooseEveryTime: return nil
        case .lastUsed: return active
        case .useThisProfile: return defaults.string(forKey: "preferredStartupAccount") == active ? active : nil
        }
    }

    static func permitsLocalProfile(_ session: ServerSession) -> Bool {
        guard session.kind == .jellyfin || session.kind == .emby,
              !session.token.isEmpty, !KidsMode().isEnabled else { return false }
        return (try? AccountPINKeychain().hasPIN(for: session)) == false
    }

    private static func previouslyAuthorizedSession(for accountID: String) async throws -> ServerSession? {
        let defaults = UserDefaults.standard
        guard UIApplication.shared.isProtectedDataAvailable, eligibleStartupAccount(in: defaults) == accountID,
              let session = try AccountKeychain().load().first(where: { $0.accountID == accountID }),
              permitsLocalProfile(session) else { return nil }
        let wifiOnly = DownloadTransportPreferencesByAccount.current(for: accountID, in: defaults).wifiOnly
        let pin = MoonbasePINClient(account: session, transport: { request in
            var request = request
            if wifiOnly { request.allowsCellularAccess = false }
            return try await MediaServer.response(for: request)
        })
        return try await pin.permitsBackgroundAccess() ? session : nil
    }
}

@MainActor
private struct SystemAutoDownloadRefreshScheduler: AutoDownloadRefreshScheduling {
    func register(_ identifier: String, handler: @escaping (any AutoDownloadRefreshTask) -> Void) -> Bool {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: .main) { task in
            MainActor.assumeIsolated {
                guard let refresh = task as? BGAppRefreshTask else {
                    task.setTaskCompleted(success: false)
                    return
                }
                handler(SystemAutoDownloadRefreshTask(task: refresh))
            }
        }
    }

    func submit(_ identifier: String, earliestBeginDate: Date) throws {
        let request = BGAppRefreshTaskRequest(identifier: identifier)
        request.earliestBeginDate = earliestBeginDate
        try BGTaskScheduler.shared.submit(request)
    }

    func cancel(_ identifier: String) {
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: identifier)
    }
}

@MainActor
private final class SystemAutoDownloadRefreshTask: AutoDownloadRefreshTask {
    private let task: BGAppRefreshTask

    var expirationHandler: (() -> Void)? {
        didSet {
            if let handler = expirationHandler {
                task.expirationHandler = { Task { @MainActor in handler() } }
            } else {
                task.expirationHandler = nil
            }
        }
    }

    init(task: BGAppRefreshTask) { self.task = task }

    func setTaskCompleted(success: Bool) { task.setTaskCompleted(success: success) }
}
#endif
