#if os(iOS)
import Foundation
import Observation
import UserNotifications

struct SeerrSystemNotificationScope: Equatable, Sendable {
    let accountID: String
    let seerrUserID: Int
}

extension SeerrNotificationAccess {
    var systemNotificationScope: SeerrSystemNotificationScope {
        SeerrSystemNotificationScope(accountID: client.server.session.accountID, seerrUserID: user.id)
    }
}

struct SeerrSystemNotificationPayload: Identifiable, Sendable {
    static let identifierPrefix = "org.moonfin.native.seerr."

    let id: String
    let scope: SeerrSystemNotificationScope
    let route: SeerrNotificationRoute?

    init?(request: UNNotificationRequest) {
        let identifier = request.identifier
        let fields = request.content.userInfo
        guard identifier.hasPrefix(Self.identifierPrefix), request.trigger == nil,
              let accountID = fields["accountID"] as? String, !accountID.isEmpty,
              let userID = fields["seerrUserID"] as? Int, userID > 0 else { return nil }
        if let storedRoute = fields["route"] {
            guard let path = storedRoute as? String, let route = SeerrNotificationRoute(path) else { return nil }
            self.route = route
        } else {
            route = nil
        }
        id = identifier
        scope = SeerrSystemNotificationScope(accountID: accountID, seerrUserID: userID)
    }

    func route(authorizedFor activeScope: SeerrSystemNotificationScope) -> SeerrNotificationRoute? {
        scope == activeScope ? route : nil
    }

    static func request(for event: SeerrNotificationEvent, scope: SeerrSystemNotificationScope) -> UNNotificationRequest {
        let content = UNMutableNotificationContent()
        content.title = event.title
        content.body = event.body
        content.sound = .default
        content.userInfo = ["accountID": scope.accountID, "seerrUserID": scope.seerrUserID]
        switch event.route {
        case .requests:
            content.userInfo["route"] = "/seerr/requests"
        case .media(let kind, let id):
            content.userInfo["route"] = "/seerr/media/\(id)?mediaType=\(kind.rawValue)"
        case nil:
            break
        }
        return UNNotificationRequest(identifier: identifierPrefix + event.id.uuidString, content: content, trigger: nil)
    }
}

@MainActor
@Observable
final class SeerrSystemNotifications: NSObject, UNUserNotificationCenterDelegate {
    static let shared = SeerrSystemNotifications()

    private(set) var pending: SeerrSystemNotificationPayload?
    private let center = UNUserNotificationCenter.current()
    private var requestingAuthorization = false

    func configure() {
        center.delegate = self
    }

    func requestAuthorizationIfNeeded() async {
        guard !requestingAuthorization else { return }
        requestingAuthorization = true
        defer { requestingAuthorization = false }
        let settings = await center.notificationSettings()
        guard settings.authorizationStatus == .notDetermined, !Task.isCancelled else { return }
        _ = try? await center.requestAuthorization(options: [.alert, .badge, .sound])
    }

    func deliver(_ event: SeerrNotificationEvent, scope: SeerrSystemNotificationScope) async {
        let status = await center.notificationSettings().authorizationStatus
        guard !Task.isCancelled, [.authorized, .provisional, .ephemeral].contains(status) else { return }
        try? await center.add(SeerrSystemNotificationPayload.request(for: event, scope: scope))
    }

    func takePending() -> SeerrSystemNotificationPayload? {
        defer { pending = nil }
        return pending
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async
        -> UNNotificationPresentationOptions {
        guard SeerrSystemNotificationPayload(request: notification.request) != nil else { return [] }
        return [.banner, .list, .sound]
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping @Sendable () -> Void) {
        let payload = response.actionIdentifier == UNNotificationDefaultActionIdentifier
            ? SeerrSystemNotificationPayload(request: response.notification.request)
            : nil
        Task { @MainActor in
            if let payload, payload.route != nil { pending = payload }
            // UIKit updates its scene restoration state when the system action completes.
            completionHandler()
        }
    }
}
#endif
