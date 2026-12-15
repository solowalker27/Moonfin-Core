import Foundation
import SwiftUI

enum AdministrationGuideRefreshError: Error {
    case unavailable
}

struct AdministrationGuideRefreshTask: Sendable {
    let task: AdministrationTask
    fileprivate let accountID: String

    var isRunning: Bool { task.state == "Running" }
    var isIdle: Bool { task.state == "Idle" }

    var progressFraction: Double? {
        guard isRunning, let progress = task.progress, progress.isFinite, (0...100).contains(progress) else { return nil }
        return progress / 100
    }

    func hasNewExecution(since previous: Self) -> Bool {
        guard task.id.utf8.elementsEqual(previous.task.id.utf8), accountID == previous.accountID,
              let end = task.lastEnded else { return false }
        return previous.task.lastEnded.map { end > $0 } ?? true
    }
}

enum AdministrationGuideRefreshStart: Sendable {
    case started(AdministrationGuideRefreshTask)
    case running(AdministrationGuideRefreshTask)
    case unconfirmed(AdministrationGuideRefreshTask)
}

extension ServerAdministrationClient {
    func guideRefreshTask(isCurrent: @escaping CurrentScope = { true }) async throws -> AdministrationGuideRefreshTask? {
        guard isEmby || providerKind == .jellyfin else { throw AdministrationConfigurationError.unsupported }
        struct Entry: Decodable {
            let task: AdministrationTask
            let isHidden: Bool?

            enum CodingKeys: String, CodingKey { case isHidden = "IsHidden" }

            init(from decoder: Decoder) throws {
                task = try AdministrationTask(from: decoder)
                let values = try decoder.container(keyedBy: CodingKeys.self)
                isHidden = try values.decodeIfPresent(Bool.self, forKey: .isHidden)
            }
        }
        let data = try await administrationRequest(path: ["ScheduledTasks"],
            query: [URLQueryItem(name: isEmby ? "IsHidden" : "isHidden", value: "false")],
            isCurrent: isCurrent, cacheControl: "no-store")
        let tasks = try JSONDecoder().decode(AdministrationRecords<Entry>.self, from: data).items
        let matching = tasks.filter { $0.isHidden != true && $0.task.key == "RefreshGuide" }
        guard matching.count == 1, let task = matching.first?.task,
              !task.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let sameID = tasks.filter {
            if isEmby { return $0.task.id.caseInsensitiveCompare(task.id) == .orderedSame }
            return $0.task.id == task.id
        }
        guard sameID.count == 1 else { return nil }
        return AdministrationGuideRefreshTask(task: task, accountID: currentAccountID)
    }

    func startGuideRefresh(_ expected: AdministrationGuideRefreshTask,
                                   isCurrent: @escaping CurrentScope = { true }) async throws
        -> AdministrationGuideRefreshStart {
        guard isEmby || providerKind == .jellyfin else { throw AdministrationConfigurationError.unsupported }
        guard expected.accountID == currentAccountID, !Task.isCancelled, await isCurrent() else { throw CancellationError() }
        guard let latest = try await guideRefreshTask(isCurrent: isCurrent) else {
            throw AdministrationGuideRefreshError.unavailable
        }
        guard latest.task.id.utf8.elementsEqual(expected.task.id.utf8) else { throw AdministrationConfigurationError.changed }
        if latest.isRunning { return .running(latest) }
        guard latest.isIdle else { throw AdministrationGuideRefreshError.unavailable }

        do {
            _ = try await administrationRequest(path: ["ScheduledTasks", "Running", latest.task.id],
                                                method: "POST", isCurrent: isCurrent, cacheControl: "no-store")
            return .started(latest)
        } catch {
            if error is CancellationError { throw error }
            if case MediaServerError.http(let status) = error, (400..<500).contains(status), status != 408 { throw error }
            return .unconfirmed(latest)
        }
    }
}

struct AdministrationGuideRefreshView: View {
    private struct PendingStart {
        let snapshot: AdministrationGuideRefreshTask
        let automaticReadLimit: Int
    }

    let client: ServerAdministrationClient
    let isCurrent: ServerAdministrationClient.CurrentScope

    @State private var snapshot: AdministrationGuideRefreshTask?
    @State private var pendingStart: PendingStart?
    @State private var starting: Task<Void, Never>?
    @State private var status: LocalizedStringResource?
    @State private var checking = true
    @State private var requiresCheck = false
    @State private var checkRevision = 0

    private var canStart: Bool {
        snapshot?.isIdle == true && pendingStart == nil && starting == nil && !checking && !requiresCheck && isCurrent()
    }

    private var shouldObserve: Bool {
        starting == nil && !requiresCheck && (snapshot?.isRunning == true || pendingStart != nil)
    }

    var body: some View {
        Section {
            Button("Refresh guide data", systemImage: "arrow.clockwise", action: start)
                .disabled(!canStart)
                .accessibilityIdentifier("admin.livetv.guide.refreshTask")
            if !isCurrent() {
                Text("Administrator Access Required").foregroundStyle(.secondary)
            } else if let snapshot, snapshot.isRunning {
                progress(snapshot)
            } else if checking || starting != nil {
                ProgressView()
            }
            if let status { Text(status).foregroundStyle(.secondary) }
            if isCurrent() && !checking && starting == nil && (requiresCheck || snapshot == nil) {
                Button("Check Guide Refresh Status") { checkRevision += 1 }
            }
        }
        .task(id: checkRevision) { await readStatus(manually: checkRevision > 0) }
        .task(id: shouldObserve) {
            if shouldObserve { await observe() }
        }
        .onDisappear { starting?.cancel() }
    }

    @ViewBuilder
    private func progress(_ snapshot: AdministrationGuideRefreshTask) -> some View {
        if let fraction = snapshot.progressFraction {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Refreshing guide data")
                    Spacer()
                    Text(fraction.formatted(.percent.precision(.fractionLength(0))))
                        .monospacedDigit()
                        .accessibilityIdentifier("admin.livetv.guide.refreshProgress")
                }
                ProgressView(value: fraction).accessibilityHidden(true)
            }
        } else {
            ProgressView("Refreshing guide data")
        }
    }

    private func readStatus(manually: Bool) async {
        guard isCurrent(), starting == nil else { return }
        checking = true
        defer { checking = false }
        do {
            let current = try await client.guideRefreshTask(isCurrent: isCurrent)
            guard !Task.isCancelled, isCurrent() else { return }
            if let pending = pendingStart {
                if let current, current.task.id.utf8.elementsEqual(pending.snapshot.task.id.utf8) {
                    if current.isRunning || current.hasNewExecution(since: pending.snapshot) {
                        pendingStart = nil
                        status = "Guide data refresh started"
                    } else if manually {
                        pendingStart = nil
                        status = nil
                    }
                } else {
                    pendingStart = nil
                    status = current == nil ? "Guide refresh task is not available on this server."
                                            : "Guide refresh task changed on the server"
                }
            } else if manually || status == nil {
                status = current == nil ? "Guide refresh task is not available on this server." : nil
            }
            snapshot = current
            requiresCheck = false
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, isCurrent() else { return }
            snapshot = nil
            requiresCheck = true
            status = administrationLiveTVAccessDenied(error) ? "Administrator Access Required" : "Could not load guide refresh status"
        }
    }

    private func observe() async {
        var pendingReads = 0
        while !Task.isCancelled, shouldObserve, isCurrent() {
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
            guard shouldObserve else { return }
            await readStatus(manually: false)
            if let pendingStart, !requiresCheck, !Task.isCancelled {
                pendingReads += 1
                if pendingReads == pendingStart.automaticReadLimit {
                    requiresCheck = true
                    status = "The server did not confirm the guide refresh. Check the current status."
                }
            }
        }
    }

    private func start() {
        guard canStart, let snapshot else { return }
        status = nil
        starting = Task {
            defer { starting = nil }
            do {
                let result = try await client.startGuideRefresh(snapshot, isCurrent: isCurrent)
                guard !Task.isCancelled, isCurrent() else { return }
                switch result {
                case .started(let baseline):
                    self.snapshot = baseline
                    pendingStart = PendingStart(snapshot: baseline, automaticReadLimit: 5)
                    status = "Guide data refresh started"
                case .running(let current):
                    self.snapshot = current
                case .unconfirmed(let baseline):
                    self.snapshot = baseline
                    pendingStart = PendingStart(snapshot: baseline, automaticReadLimit: client.isEmby ? 1 : 5)
                    status = "Checking whether the server started the guide refresh…"
                }
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, isCurrent() else { return }
                self.snapshot = nil
                requiresCheck = true
                if administrationLiveTVAccessDenied(error) { status = "Administrator Access Required" }
                else if case AdministrationConfigurationError.changed = error { status = "Guide refresh task changed on the server" }
                else if error is AdministrationGuideRefreshError { status = "Guide refresh task is not available on this server." }
                else { status = "Could not start the guide refresh" }
            }
        }
    }
}
