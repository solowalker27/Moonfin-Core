#if os(iOS)
import Foundation
import Observation
import UserNotifications

struct SeerrSystemNotificationScope: Hashable, Sendable {
    let accountID: String
    let seerrUserID: Int
    let companionURL: URL?
    let authorizationID: UUID?

    init(accountID: String, seerrUserID: Int, companionURL: URL? = nil, authorizationID: UUID? = nil) {
        self.accountID = accountID
        self.seerrUserID = seerrUserID
        self.companionURL = companionURL
        self.authorizationID = authorizationID
    }
}

extension SeerrNotificationAccess {
    var systemNotificationScope: SeerrSystemNotificationScope {
        SeerrSystemNotificationScope(accountID: client.server.session.accountID, seerrUserID: user.id,
                                     companionURL: client.companion?.baseURL, authorizationID: authorizationID)
    }
}

struct SeerrSystemNotificationPayload: Identifiable, Sendable {
    static let identifierPrefix = "org.moonfin.native.seerr."
    static let requestCategory = "seerr_request"

    let id: String
    let scope: SeerrSystemNotificationScope
    let route: SeerrNotificationRoute?
    let requestID: Int?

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
        if request.content.categoryIdentifier == Self.requestCategory {
            guard route != nil, route != .issues, let value = fields["requestID"] as? Int, value > 0 else { return nil }
            requestID = value
        } else {
            requestID = nil
        }
        let companionURL: URL?
        if let storedCompanion = fields["companionURL"] {
            guard let address = storedCompanion as? String, let companion = try? PlexMoonbaseEndpoint(address) else { return nil }
            companionURL = companion.baseURL
        } else {
            companionURL = nil
        }
        let authorizationID: UUID?
        if let value = fields["authorizationID"] {
            guard let raw = value as? String, let id = UUID(uuidString: raw) else { return nil }
            authorizationID = id
        } else {
            authorizationID = nil
        }
        id = identifier
        scope = SeerrSystemNotificationScope(accountID: accountID, seerrUserID: userID,
                                             companionURL: companionURL, authorizationID: authorizationID)
    }

    func route(authorizedFor activeScope: SeerrSystemNotificationScope) -> SeerrNotificationRoute? {
        scope == activeScope ? route : nil
    }

    func decision(_ identifier: String, authorizedFor activeScope: SeerrSystemNotificationScope) -> SeerrRequestAction? {
        guard scope == activeScope, requestID != nil else { return nil }
        switch identifier {
        case SeerrRequestAction.approve.rawValue: return .approve
        case SeerrRequestAction.decline.rawValue: return .decline
        default: return nil
        }
    }

    static func request(for event: SeerrNotificationEvent, scope: SeerrSystemNotificationScope,
                        allowRequestActions: Bool = false) -> UNNotificationRequest {
        let content = UNMutableNotificationContent()
        content.title = event.title
        content.body = event.body
        content.sound = .default
        content.userInfo = ["accountID": scope.accountID, "seerrUserID": scope.seerrUserID]
        if let companionURL = scope.companionURL { content.userInfo["companionURL"] = companionURL.absoluteString }
        if let authorizationID = scope.authorizationID { content.userInfo["authorizationID"] = authorizationID.uuidString }
        switch event.route {
        case .requests:
            content.userInfo["route"] = "/seerr/requests"
        case .issues:
            content.userInfo["route"] = SeerrNotificationRoute.issuesPath
        case .media(let kind, let id):
            content.userInfo["route"] = "/seerr/media/\(id)?mediaType=\(kind.rawValue)"
        case .item(let id):
            content.userInfo["route"] = "/item/\(id)"
        case nil:
            break
        }
        if allowRequestActions, let requestID = event.requestID {
            content.categoryIdentifier = requestCategory
            content.userInfo["requestID"] = requestID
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
    @ObservationIgnored private weak var accounts: Accounts?
    @ObservationIgnored private var actionAccess: SeerrNotificationAccess?
    @ObservationIgnored private var actionGeneration = UUID()
    @ObservationIgnored private var inFlightActions: Set<RequestKey> = []

    private struct RequestKey: Hashable {
        let scope: SeerrSystemNotificationScope
        let id: Int
    }

    func configure() {
        center.delegate = self
        let approve = UNNotificationAction(identifier: SeerrRequestAction.approve.rawValue,
                                           title: String(localized: "Approve"), options: [.authenticationRequired])
        let decline = UNNotificationAction(identifier: SeerrRequestAction.decline.rawValue,
                                           title: String(localized: "Decline"), options: [.authenticationRequired, .destructive])
        center.setNotificationCategories([
            UNNotificationCategory(identifier: SeerrSystemNotificationPayload.requestCategory,
                                   actions: [approve, decline], intentIdentifiers: [], options: [.hiddenPreviewsShowTitle]),
        ])
    }

    func bind(to accounts: Accounts) {
        self.accounts = accounts
    }

    func updateActionAccess(_ access: SeerrNotificationAccess?, for session: ServerSession) {
        guard accounts?.active == session else { return }
        if actionAccess?.systemNotificationScope != access?.systemNotificationScope
            || actionAccess?.client.server.session != access?.client.server.session {
            actionGeneration = UUID()
        }
        actionAccess = access
    }

    func clearActionAccess(for session: ServerSession?, companion: PlexMoonbaseEndpoint?) {
        guard let session, actionAccess?.client.server.session == session,
              actionAccess?.client.companion == companion else { return }
        actionGeneration = UUID()
        actionAccess = nil
    }

    func requestAuthorizationIfNeeded() async {
        guard !requestingAuthorization else { return }
        requestingAuthorization = true
        defer { requestingAuthorization = false }
        let settings = await center.notificationSettings()
        guard settings.authorizationStatus == .notDetermined, !Task.isCancelled else { return }
        _ = try? await center.requestAuthorization(options: [.alert, .badge, .sound])
    }

    func deliver(_ event: SeerrNotificationEvent, scope: SeerrSystemNotificationScope,
                 allowRequestActions: Bool = false) async {
        let status = await center.notificationSettings().authorizationStatus
        guard !Task.isCancelled, [.authorized, .provisional, .ephemeral].contains(status) else { return }
        let request = SeerrSystemNotificationPayload.request(for: event, scope: scope, allowRequestActions: allowRequestActions)
        try? await center.add(request)
    }

    func takePending() -> SeerrSystemNotificationPayload? {
        defer { pending = nil }
        return pending
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async
        -> UNNotificationPresentationOptions {
        if SeerrSystemNotificationPayload(request: notification.request) != nil { return [.banner, .list, .sound] }
        let identifier = notification.request.identifier
        return await canPresentDownloadNotice(identifier) ? [.banner, .list, .sound] : []
    }

    private func canPresentDownloadNotice(_ identifier: String) -> Bool {
        guard let accounts, !accounts.kidsMode.isEnabled, let owner = accounts.active?.accountID else { return false }
        return DownloadStorageAlertRequest.matches(identifier, accountID: owner)
            || DownloadTerminalNoticeRequest.matches(identifier, accountID: owner)
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping @Sendable () -> Void) {
        let identifier = response.actionIdentifier
        let payload = SeerrSystemNotificationPayload(request: response.notification.request)
        Task { @MainActor in
            // UIKit updates its scene restoration state when the system action completes.
            defer { completionHandler() }
            guard let payload else { return }
            if identifier == UNNotificationDefaultActionIdentifier {
                if payload.route != nil { pending = payload }
            } else {
                await performDecision(identifier, for: payload)
            }
        }
    }

    private func currentActionAccess(for scope: SeerrSystemNotificationScope) -> SeerrNotificationAccess? {
        guard let accounts, let access = actionAccess, access.systemNotificationScope == scope,
              !SeerrAccountState.shared.blocks(access.client.accountScope),
              SeerrAccountState.shared.authorizationID(for: access.client.accountScope) == scope.authorizationID,
              accounts.active == access.client.server.session, !accounts.kidsMode.isEnabled,
              access.user.canManageRequests else { return nil }
        let session = access.client.server.session
        if session.kind == .plex, accounts.plexFeatureMoonbaseEndpoint(for: session) != access.client.companion {
            return nil
        }
        return access
    }

    private func performDecision(_ identifier: String, for payload: SeerrSystemNotificationPayload) async {
        guard let access = currentActionAccess(for: payload.scope),
              let decision = payload.decision(identifier, authorizedFor: access.systemNotificationScope),
              let requestID = payload.requestID else { return }
        let key = RequestKey(scope: payload.scope, id: requestID)
        guard inFlightActions.insert(key).inserted else { return }
        defer { inFlightActions.remove(key) }

        let generation = actionGeneration
        func stillAuthorized() -> Bool {
            actionGeneration == generation && currentActionAccess(for: payload.scope) != nil
        }
        let client = access.seerr
        do {
            let status = try await client.send(.status, as: SeerrAccountStatus.self)
            guard status.enabled == true, status.authenticated == true,
                  status.seerrUserId == nil || status.seerrUserId == payload.scope.seerrUserID,
                  stillAuthorized() else { return }
            let user = try await client.send(.issueUser, as: SeerrIssueUser.self)
            guard user.id == payload.scope.seerrUserID, user.canManageRequests,
                  stillAuthorized() else { return }
            let request = try await client.send(.requestDetails(id: requestID), as: SeerrRequestEntry.self)
            guard request.id == requestID, request.actions(for: user).contains(decision),
                  stillAuthorized() else { return }
            _ = try await client.send(.requestAction(id: requestID, action: decision))
            center.removeDeliveredNotifications(withIdentifiers: [payload.id])
        } catch {
            guard stillAuthorized() else { return }
            await reportFailure(decision, scope: payload.scope)
        }
    }

    private func reportFailure(_ decision: SeerrRequestAction, scope: SeerrSystemNotificationScope) async {
        let title = decision == .approve ? String(localized: "Couldn’t approve request") : String(localized: "Couldn’t decline request")
        let fields = ["title": title, "body": String(localized: "Open Moonfin to check the request’s status."), "route": "/seerr/requests"]
        guard let event = SeerrNotificationEvent(fields) else { return }
        await deliver(event, scope: scope)
    }
}
#endif
