#if os(iOS)
import CryptoKit
import Foundation
import UserNotifications

enum DownloadStorageAlertRequest {
    private static let prefix = "org.moonfin.native.download-storage."

    static func scope(for accountID: String) -> String {
        SHA256.hash(data: Data(accountID.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    static func make(scope: String, blocked: Int) -> UNNotificationRequest {
        let content = UNMutableNotificationContent()
        content.title = String(localized: "Not enough storage for new episodes")
        if blocked == 1 {
            content.body = String(localized: "One episode is waiting for space. Free up storage or raise the download limit.")
        } else {
            content.body = String(localized: "\(blocked) episodes are waiting for space. Free up storage or raise the download limit.")
        }
        content.sound = .default
        return UNNotificationRequest(identifier: prefix + scope + "." + UUID().uuidString, content: content, trigger: nil)
    }

    static func matches(_ identifier: String, accountID: String) -> Bool {
        let scopePrefix = prefix + scope(for: accountID) + "."
        guard identifier.hasPrefix(scopePrefix) else { return false }
        return UUID(uuidString: String(identifier.dropFirst(scopePrefix.count))) != nil
    }
}

@MainActor
final class DownloadStorageAlerts {
    static let shared = DownloadStorageAlerts(
        defaults: .standard,
        authorization: { await UNUserNotificationCenter.current().notificationSettings().authorizationStatus },
        post: { try await UNUserNotificationCenter.current().add($0) },
        remove: { identifiers in
            let center = UNUserNotificationCenter.current()
            center.removePendingNotificationRequests(withIdentifiers: identifiers)
            center.removeDeliveredNotifications(withIdentifiers: identifiers)
        }
    )

    private static let receiptsKey = "followedDownloadStorageAlertReceipts"
    private let defaults: UserDefaults
    private let authorization: () async -> UNAuthorizationStatus
    private let post: (UNNotificationRequest) async throws -> Void
    private let remove: ([String]) -> Void
    private var pending: [String: String] = [:]

    init(defaults: UserDefaults, authorization: @escaping () async -> UNAuthorizationStatus,
         post: @escaping (UNNotificationRequest) async throws -> Void, remove: @escaping ([String]) -> Void) {
        self.defaults = defaults
        self.authorization = authorization
        self.post = post
        self.remove = remove
    }

    private var receipts: [String: String] {
        get { defaults.dictionary(forKey: Self.receiptsKey) as? [String: String] ?? [:] }
        set { defaults.set(newValue, forKey: Self.receiptsKey) }
    }

    static func allowsPosting(_ status: UNAuthorizationStatus) -> Bool {
        [.authorized, .provisional, .ephemeral].contains(status)
    }

    func report(accountID: String, blocked: Int, canContinue: () -> Bool) async {
        guard !accountID.isEmpty, blocked >= 0, !Task.isCancelled, canContinue() else { return }
        let scope = DownloadStorageAlertRequest.scope(for: accountID)
        if blocked == 0 {
            closeProfile(accountID)
            receipts[scope] = nil
            return
        }
        guard receipts[scope] == nil, pending[scope] == nil else { return }

        let request = DownloadStorageAlertRequest.make(scope: scope, blocked: blocked)
        pending[scope] = request.identifier
        defer { if pending[scope] == request.identifier { pending[scope] = nil } }
        let status = await authorization()
        guard Self.allowsPosting(status), pending[scope] == request.identifier, !Task.isCancelled, canContinue() else { return }
        do {
            try await post(request)
            guard pending[scope] == request.identifier, !Task.isCancelled, canContinue() else {
                remove([request.identifier])
                return
            }
            receipts[scope] = request.identifier
        } catch {
            // A later complete check can retry delivery.
        }
    }

    func closeProfile(_ accountID: String) {
        let scope = DownloadStorageAlertRequest.scope(for: accountID)
        let requests = [receipts[scope], pending.removeValue(forKey: scope)].compactMap { $0 }
        if !requests.isEmpty { remove(requests) }
    }
}
#endif
