import Foundation

enum SiloWatchTogetherError: LocalizedError {
    case unavailable
    case invalidInvitation

    var errorDescription: String? {
        switch self {
        case .unavailable: "This Silo profile can’t join Watch Together right now."
        case .invalidInvitation: "Enter a room code or an invitation from this Silo server."
        }
    }
}

struct SiloWatchTogetherRoom: Decodable, Sendable {
    enum Phase: String, Decodable, Sendable { case lobby, playing, ended }
    enum Playback: String, Decodable, Sendable { case idle, waiting, paused, playing }
    enum Role: String, Decodable, Sendable { case host, guest }

    struct Member: Decodable, Identifiable, Sendable {
        let id: String
        let name: String
        let isHost: Bool
        let isSelf: Bool
        let connected: Bool

        enum CodingKeys: String, CodingKey {
            case id = "profile_id", name = "display_name", isHost = "is_host", isSelf = "is_self"
            case connected
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            id = try container.identifier(forKey: .id)
            name = try container.decode(String.self, forKey: .name)
            isHost = try container.decode(Bool.self, forKey: .isHost)
            isSelf = try container.decode(Bool.self, forKey: .isSelf)
            connected = try container.decode(Bool.self, forKey: .connected)
        }
    }

    let id: UUID
    let code: String
    let phase: Phase
    let playback: Playback
    let role: Role
    let canEnd: Bool
    let generation: Int
    let invitePath: String?
    let members: [Member]?

    enum CodingKeys: String, CodingKey {
        case id = "room_id", playback = "playback_state", role = "self_role", canEnd = "self_can_manage_room"
        case invitePath = "invite_path"
        case code, phase, generation, members
    }

    var status: String {
        switch phase {
        case .lobby: return "Lobby"
        case .ended: return "Ended"
        case .playing:
            switch playback {
            case .idle: return "Room Started"
            case .waiting: return "Waiting for Members"
            case .paused: return "Paused"
            case .playing: return "Playing"
            }
        }
    }

    var mayEnd: Bool { role == .host && canEnd }
}

struct SiloWatchTogetherClient: Sendable {
    struct Access: Decodable, Sendable {
        let room: SiloWatchTogetherRoom
        fileprivate let proof: String

        enum CodingKeys: String, CodingKey { case room, proof = "room_access_token" }
    }

    private struct Capabilities: Decodable {
        let state: String
        let allowed: Bool
        let protocolName: String
        enum CodingKeys: String, CodingKey { case state, allowed, protocolName = "socket_protocol" }
    }

    private struct Ticket: Decodable {
        let ticket: String
        let expires: Int
        let protocolName: String
        enum CodingKeys: String, CodingKey { case ticket, expires = "expires_in", protocolName = "protocol" }
    }

    private static let socketProtocol = "silo.room.v2"
    private static let root = ["watch-together"]
    let silo: SiloClient
    let profile: SiloClient.ProfileIdentity

    func isCurrent() async -> Bool { await silo.activeProfile == profile }

    func isAvailable() async throws -> Bool {
        let result: Capabilities = try await silo.decoded(Self.root + ["capabilities"], fresh: true, forProfile: profile)
        return result.state == "available" && result.allowed && result.protocolName == Self.socketProtocol
    }

    func create(id: UUID) async throws -> Access {
        try await requireCapability()
        let request = ["room_id": id.uuidString.lowercased(), "selection_mode": "host_pick"]
        let access = try await acquire("rooms", payload: request, status: 201)
        guard access.room.id == id, access.room.role == .host else { throw SiloClientError.invalidResponse }
        return access
    }

    func join(_ input: String) async throws -> Access {
        let request = try invitationPayload(input)
        try await requireCapability()
        return try await acquire("join", payload: request, status: 200)
    }

    func renew(_ access: Access) async throws -> Access {
        let response = try await silo.watchTogetherRoomRequest(access.room.id, proof: access.proof, issueTicket: false,
                                                             forProfile: profile)
        let renewed = try decodeAccess(response)
        guard renewed.room.id == access.room.id, renewed.room.role == access.room.role else {
            throw SiloClientError.invalidResponse
        }
        return renewed
    }

    func end(_ room: SiloWatchTogetherRoom) async throws {
        guard room.mayEnd else { throw SiloClientError.http(403) }
        let id = room.id.uuidString.lowercased()
        _ = try await silo.send(Self.root + ["rooms", id], method: "DELETE", retryUnauthorized: false,
                                expectingStatus: 204, forProfile: profile)
    }

    func connect(_ access: Access) async throws -> SiloWatchTogetherSocket {
        let response = try await silo.watchTogetherRoomRequest(access.room.id, proof: access.proof, issueTicket: true,
                                                             forProfile: profile)
        guard let ticket = try? JSONDecoder().decode(Ticket.self, from: response),
              ticket.protocolName == Self.socketProtocol, (1...30).contains(ticket.expires),
              Self.isOpaqueToken(ticket.ticket, maximum: 4_096), await isCurrent(),
              var url = URLComponents(url: silo.baseURL, resolvingAgainstBaseURL: false),
              let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              url.host?.isEmpty == false, url.user == nil, url.password == nil else {
            throw SiloClientError.invalidResponse
        }

        url.scheme = scheme == "https" ? "wss" : "ws"
        url.fragment = nil
        url.query = nil
        let prefix = url.percentEncodedPath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        url.percentEncodedPath = (prefix.isEmpty ? "" : "/" + prefix)
            + "/api/v2/watch-together/rooms/\(access.room.id.uuidString.lowercased())/ws"
        try Task.checkCancellation()
        guard let destination = url.url else { throw SiloClientError.invalidResponse }
        return SiloWatchTogetherSocket(url: destination, protocols: [Self.socketProtocol, "silo.ticket.\(ticket.ticket)"])
    }

    func inviteURL(for room: SiloWatchTogetherRoom) -> URL? {
        guard room.role == .host, let path = room.invitePath,
              let address = URL(string: path, relativeTo: silo.baseURL)?.absoluteURL,
              validatedInvite(address) != nil else { return nil }
        return address
    }

    private func requireCapability() async throws {
        guard try await isAvailable() else { throw SiloWatchTogetherError.unavailable }
    }

    private func acquire(_ endpoint: String, payload: [String: String], status: Int) async throws -> Access {
        let body = try JSONEncoder().encode(payload)
        let result = try await silo.send(Self.root + [endpoint], method: "POST", body: body, retryUnauthorized: false,
                                         expectingStatus: status, forProfile: profile)
        return try decodeAccess(result)
    }

    private func decodeAccess(_ body: Data) throws -> Access {
        guard let access = try? JSONDecoder().decode(Access.self, from: body),
              access.room.phase != .ended, !access.room.code.isEmpty,
              Self.isOpaqueToken(access.proof, maximum: 8_192) else { throw SiloClientError.invalidResponse }
        return access
    }

    private func invitationPayload(_ input: String) throws -> [String: String] {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if let address = URL(string: text, relativeTo: silo.baseURL)?.absoluteURL,
           let token = validatedInvite(address) {
            return ["join_token": token]
        }
        if Self.isOpaqueToken(text, maximum: 4_096), text.utf8.count > 12 {
            return ["join_token": text]
        }
        guard (1...128).contains(text.utf8.count), text.utf8.allSatisfy(Self.isASCIIAlphanumeric) else {
            throw SiloWatchTogetherError.invalidInvitation
        }
        return ["code": text.uppercased()]
    }

    private func validatedInvite(_ address: URL) -> String? {
        let base = silo.baseURL
        let port: (URL) -> Int = { $0.port ?? ($0.scheme?.lowercased() == "https" ? 443 : 80) }
        guard address.scheme?.lowercased() == base.scheme?.lowercased(),
              address.host?.lowercased() == base.host?.lowercased(), port(address) == port(base),
              address.user == nil, address.password == nil, address.fragment == nil,
              address.path.hasSuffix("/rooms/join"),
              let components = URLComponents(url: address, resolvingAgainstBaseURL: false) else { return nil }
        let tokens = (components.queryItems ?? []).filter { $0.name == "token" }
        guard tokens.count == 1, let candidate = tokens.first?.value,
              Self.isOpaqueToken(candidate, maximum: 4_096) else { return nil }
        return candidate
    }

    private static func isASCIIAlphanumeric(_ byte: UInt8) -> Bool {
        (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte)
    }

    private static func isOpaqueToken(_ text: String, maximum: Int) -> Bool {
        (1...maximum).contains(text.utf8.count) && text.utf8.allSatisfy { byte in
            isASCIIAlphanumeric(byte) || [45, 46, 95, 126].contains(byte)
        }
    }
}

struct SiloWatchTogetherSocket: Sendable {
    struct Message: Decodable, Sendable {
        let type: String
        let room: SiloWatchTogetherRoom?
        let code: String?
    }

    private final class Redirects: NSObject, URLSessionTaskDelegate, Sendable {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    private let session: URLSession
    private let task: URLSessionWebSocketTask

    init(url: URL, protocols: [String]) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCredentialStorage = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        let session = URLSession(configuration: configuration, delegate: Redirects(), delegateQueue: nil)
        self.session = session
        task = session.webSocketTask(with: url, protocols: protocols)
        task.maximumMessageSize = 262_144
        task.resume()
    }

    func receive() async throws -> Message? {
        guard case .string(let text) = try await task.receive() else { return nil }
        return try? JSONDecoder().decode(Message.self, from: Data(text.utf8))
    }

    func close() {
        task.cancel(with: .normalClosure, reason: nil)
        session.finishTasksAndInvalidate()
    }
}
