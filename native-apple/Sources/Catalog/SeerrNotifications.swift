import Foundation

struct SeerrNotificationPreferences: Codable, Equatable, Sendable {
    var notifyOnNewRequests: Bool
    var notifyOnLibraryAdded: Bool
    var notifyOnIssues: Bool
    var notifyOnNewMedia: Bool

    init(notifyOnNewRequests: Bool = true, notifyOnLibraryAdded: Bool = true,
         notifyOnIssues: Bool = true, notifyOnNewMedia: Bool = false) {
        self.notifyOnNewRequests = notifyOnNewRequests
        self.notifyOnLibraryAdded = notifyOnLibraryAdded
        self.notifyOnIssues = notifyOnIssues
        self.notifyOnNewMedia = notifyOnNewMedia
    }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: SeerrNotificationField.self)
        self.init(notifyOnNewRequests: fields.flag("notifyOnNewRequests") ?? true,
                  notifyOnLibraryAdded: fields.flag("notifyOnLibraryAdded") ?? true,
                  notifyOnIssues: fields.flag("notifyOnIssues") ?? true,
                  notifyOnNewMedia: fields.flag("notifyOnNewMedia") ?? false)
    }
}

struct SeerrNotificationCapability: Decodable, Sendable {
    let isAvailable: Bool

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: SeerrNotificationField.self)
        isAvailable = fields.flag("installed") != false && fields.flag("settingsSyncEnabled") != false
            && fields.flag("seerrEnabled") == true
    }
}

private struct SeerrNotificationField: CodingKey {
    let stringValue: String
    var intValue: Int? { nil }

    init(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { nil }
}

private extension KeyedDecodingContainer where Key == SeerrNotificationField {
    func flag(_ name: String) -> Bool? {
        let alternate = name.prefix(1).uppercased() + name.dropFirst()
        return (try? decode(Bool.self, forKey: Key(stringValue: name)))
            ?? (try? decode(Bool.self, forKey: Key(stringValue: alternate)))
    }
}

struct SeerrNotificationAccess: Sendable {
    let client: SeerrNotificationClient
    let user: SeerrIssueUser

    var seerr: SeerrClient { SeerrClient(server: client.server, companion: client.companion) }

    var preferenceStorageScope: String {
        let profile = "\(client.server.session.accountID)#seerr:\(user.id)"
        guard let companion = client.companion else { return profile }
        return "\(profile)#moonbase:\(companion.baseURL.absoluteString)"
    }
}

struct SeerrNotificationClient: Sendable {
    let server: MediaServer
    var companion: PlexMoonbaseEndpoint? = nil

    private var connection: MoonbaseFeatureConnection { MoonbaseFeatureConnection(server: server, companion: companion) }

    private var canRequest: Bool {
        !server.session.token.isEmpty && (server.session.kind != .plex || companion != nil)
    }

    func access() async -> SeerrNotificationAccess? {
        guard canRequest, let ping = try? connection.request(path: ["Moonfin", "Ping"]),
              let data = try? await connection.send(ping), !Task.isCancelled,
              let capability = try? JSONDecoder().decode(SeerrNotificationCapability.self, from: data),
              capability.isAvailable else { return nil }
        let seerr = SeerrClient(server: server, companion: companion)
        guard let status = try? await seerr.establishAccount(), !Task.isCancelled,
              status.enabled == true, status.authenticated == true,
              let user = try? await seerr.send(.issueUser, as: SeerrIssueUser.self), !Task.isCancelled,
              user.id > 0, status.seerrUserId == nil || status.seerrUserId == user.id else { return nil }
        return SeerrNotificationAccess(client: self, user: user)
    }

    func preferencesRequest(saving preferences: SeerrNotificationPreferences? = nil) throws -> URLRequest {
        guard canRequest else { throw MediaServerError.http(403) }
        let body = try preferences.map { try JSONEncoder().encode($0) }
        return try connection.request(path: ["Moonfin", "Notifications", "Prefs"],
                                  method: body == nil ? "GET" : "POST", body: body)
    }

    func preferences() async throws -> SeerrNotificationPreferences {
        let data = try await connection.send(preferencesRequest())
        try Task.checkCancellation()
        return try JSONDecoder().decode(SeerrNotificationPreferences.self, from: data)
    }

    func save(_ preferences: SeerrNotificationPreferences) async throws {
        try Task.checkCancellation()
        _ = try await connection.send(preferencesRequest(saving: preferences))
        try Task.checkCancellation()
    }
}

enum SeerrNotificationRoute: Equatable, Sendable {
    case requests
    case media(kind: SeerrKind, id: Int)

    init?(_ raw: String) {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.hasPrefix("/"), !value.hasPrefix("//"),
              let url = URLComponents(string: value), url.host == nil, url.scheme == nil,
              url.fragment == nil else { return nil }
        if url.percentEncodedPath == "/seerr/requests", url.query == nil {
            self = .requests
            return
        }
        let parts = url.percentEncodedPath.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 4, parts[1] == "seerr", parts[2] == "media",
              parts[3].utf8.allSatisfy({ (48...57).contains($0) }), let id = Int(parts[3]), id > 0 else { return nil }
        let kinds = (url.queryItems ?? []).filter { $0.name == "mediaType" }
        guard kinds.count <= 1, let kind = SeerrKind(rawValue: kinds.first?.value ?? "movie") else { return nil }
        self = .media(kind: kind, id: id)
    }
}

struct SeerrNotificationEvent: Equatable, Sendable, Identifiable {
    let id = UUID()
    let title: String
    let body: String
    let route: SeerrNotificationRoute?
    let requestID: Int?

    init?(_ payload: [String: Any]) {
        func text(_ key: String) -> String {
            let alternate = key.prefix(1).uppercased() + key.dropFirst()
            return ((payload[key] ?? payload[alternate]) as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        title = text("title")
        body = text("body")
        guard !title.isEmpty || !body.isEmpty else { return nil }
        route = SeerrNotificationRoute(text("route"))
        let request = text("requestId")
        if text("kind") == "request", route != nil, request.utf8.allSatisfy({ (48...57).contains($0) }),
           let value = Int(request), value > 0 {
            requestID = value
        } else {
            requestID = nil
        }
    }
}
