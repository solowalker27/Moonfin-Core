#if os(iOS)
import Foundation
import UserNotifications

struct DownloadTerminalNoticeItem {
    let id: String
    let title: String
    let episode: DownloadEpisodeMetadata?

    var seriesName: String? {
        guard let series = episode?.seriesName?.trimmingCharacters(in: .whitespacesAndNewlines), !series.isEmpty else { return nil }
        return series
    }

    var label: String {
        guard let seriesName, let season = episode?.season, let number = episode?.episode else { return title }
        return "\(seriesName) S\(season)E\(number)"
    }
}

enum DownloadTerminalNoticeRequest {
    private static let prefix = "org.moonfin.native.download-terminal."

    private static func scopePrefix(for accountID: String) -> String {
        prefix + DownloadStorageAlertRequest.scope(for: accountID) + "."
    }

    static func identifier(for accountID: String) -> String {
        scopePrefix(for: accountID) + UUID().uuidString
    }

    static func matches(_ identifier: String, accountID: String) -> Bool {
        ownerScope(of: identifier) == DownloadStorageAlertRequest.scope(for: accountID)
    }

    static func ownerScope(of identifier: String) -> String? {
        guard identifier.hasPrefix(prefix) else { return nil }
        let fields = identifier.dropFirst(prefix.count).split(separator: ".", omittingEmptySubsequences: false)
        guard fields.count == 2, fields[0].utf8.count == 64,
              fields[0].utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
              UUID(uuidString: String(fields[1])) != nil else { return nil }
        return String(fields[0])
    }

    static func completed(_ items: [DownloadTerminalNoticeItem], owner: String) -> UNNotificationRequest {
        let title: String
        let body: String
        if let first = items.first, items.count == 1 {
            title = String(localized: "Download complete")
            body = String(localized: "\(first.label) saved for offline")
        } else {
            title = String(localized: "Downloads complete")
            if let series = items.first?.seriesName, items.allSatisfy({ $0.seriesName == series }) {
                body = String(localized: "\(series): \(items.count) episodes")
            } else {
                body = String(localized: "\(items.count) items saved for offline")
            }
        }
        return make(title: title, body: body, owner: owner)
    }

    static func failed(_ item: DownloadTerminalNoticeItem, reason: String, owner: String) -> UNNotificationRequest {
        make(title: String(localized: "Download failed"), body: String(localized: "\(item.label): \(reason)"), owner: owner)
    }

    private static func make(title: String, body: String, owner: String) -> UNNotificationRequest {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.threadIdentifier = scopePrefix(for: owner)
        return UNNotificationRequest(identifier: identifier(for: owner), content: content, trigger: nil)
    }
}

@MainActor
final class DownloadTerminalNotices {
    enum Result {
        case stored, failed(String), canceled
    }

    static let shared = DownloadTerminalNotices(
        activeAccount: { nil },
        authorization: { await UNUserNotificationCenter.current().notificationSettings().authorizationStatus },
        post: { try await UNUserNotificationCenter.current().add($0) },
        existing: {
            let center = UNUserNotificationCenter.current()
            let pending = await center.pendingNotificationRequests()
            let delivered = await center.deliveredNotifications()
            return pending.map(\.identifier) + delivered.map(\.request.identifier)
        },
        remove: { identifiers in
            let center = UNUserNotificationCenter.current()
            center.removePendingNotificationRequests(withIdentifiers: identifiers)
            center.removeDeliveredNotifications(withIdentifiers: identifiers)
        }
    )

    private struct Batch {
        let owner: String
        let generation: UUID
        var remaining: [String: DownloadTerminalNoticeItem]
        var saved: [DownloadTerminalNoticeItem] = []
        var unsuccessful = false
    }

    private var activeAccount: () -> String?
    private let authorization: () async -> UNAuthorizationStatus
    private let post: (UNNotificationRequest) async throws -> Void
    private let existing: () async -> [String]
    private let remove: ([String]) -> Void
    private var generations: [String: UUID] = [:]
    private var batches: [UUID: Batch] = [:]
    private var submitting: [String: Set<String>] = [:]

    init(activeAccount: @escaping () -> String?, authorization: @escaping () async -> UNAuthorizationStatus,
         post: @escaping (UNNotificationRequest) async throws -> Void,
         existing: @escaping () async -> [String], remove: @escaping ([String]) -> Void) {
        self.activeAccount = activeAccount
        self.authorization = authorization
        self.post = post
        self.existing = existing
        self.remove = remove
    }

    func bind(to accounts: Accounts) {
        activeAccount = { [weak accounts] in
            guard let accounts, !accounts.isRestoring, !accounts.kidsMode.isEnabled else { return nil }
            return accounts.active?.accountID
        }
    }

    func begin(accountID: String, items: [DownloadTerminalNoticeItem]) -> UUID? {
        guard !accountID.isEmpty, activeAccount() == accountID else { return nil }
        let unique = Dictionary(items.filter { !$0.id.isEmpty }.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        guard !unique.isEmpty else { return nil }
        let generation = generations[accountID] ?? UUID()
        generations[accountID] = generation
        let id = UUID()
        batches[id] = Batch(owner: accountID, generation: generation, remaining: unique)
        return id
    }

    func finish(_ id: UUID, itemID: String, result: Result) async {
        guard var batch = batches[id], let item = batch.remaining.removeValue(forKey: itemID) else { return }
        let notice: UNNotificationRequest?
        switch result {
        case .stored:
            batch.saved.append(item)
            notice = batch.remaining.isEmpty && !batch.unsuccessful
                ? DownloadTerminalNoticeRequest.completed(batch.saved, owner: batch.owner) : nil
        case .failed(let reason):
            batch.unsuccessful = true
            notice = DownloadTerminalNoticeRequest.failed(item, reason: reason, owner: batch.owner)
        case .canceled:
            batch.unsuccessful = true
            notice = nil
        }
        batches[id] = batch.remaining.isEmpty ? nil : batch
        guard let notice, permits(batch.owner, generation: batch.generation) else { return }
        let status = await authorization()
        guard DownloadStorageAlerts.allowsPosting(status), permits(batch.owner, generation: batch.generation) else { return }
        submitting[batch.owner, default: []].insert(notice.identifier)
        defer {
            submitting[batch.owner]?.remove(notice.identifier)
            if submitting[batch.owner]?.isEmpty == true { submitting[batch.owner] = nil }
        }
        do {
            try await post(notice)
            if !permits(batch.owner, generation: batch.generation) { remove([notice.identifier]) }
        } catch {
            // A notice must never change the saved file or transfer result.
        }
    }

    func openProfile(_ accountID: String) async {
        guard activeAccount() == accountID else { return }
        let current = DownloadStorageAlertRequest.scope(for: accountID)
        let identifiers = await existing()
        guard activeAccount() == accountID else { return }
        let closed = Set(identifiers.filter { identifier in
            guard let scope = DownloadTerminalNoticeRequest.ownerScope(of: identifier) else { return false }
            return scope != current
        })
        if !closed.isEmpty { remove(Array(closed)) }
    }

    func closeProfile(_ accountID: String) async {
        let generation = UUID()
        generations[accountID] = generation
        batches = batches.filter { $0.value.owner != accountID }
        let pending = submitting.removeValue(forKey: accountID) ?? []
        if !pending.isEmpty { remove(Array(pending)) }
        let identifiers = await existing()
        guard generations[accountID] == generation, activeAccount() != accountID else { return }
        let remaining = Set(identifiers.filter { DownloadTerminalNoticeRequest.matches($0, accountID: accountID) })
        if !remaining.isEmpty { remove(Array(remaining)) }
    }

    private func permits(_ accountID: String, generation: UUID) -> Bool {
        !Task.isCancelled && activeAccount() == accountID && generations[accountID] == generation
    }
}
#endif
