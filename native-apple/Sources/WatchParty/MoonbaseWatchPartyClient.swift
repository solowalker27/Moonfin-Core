import Foundation

struct MoonbaseWatchPartyError: LocalizedError, Sendable {
    let code: String
    var status: Int? = nil

    var needsPIN: Bool { code == "pin_required" || code == "wrong_pin" }

    var errorDescription: String? {
        switch code {
        case "pin_required": "Enter the room PIN to join."
        case "wrong_pin": "That room PIN is incorrect."
        case "full": "This watch party is full."
        case "not_found", "closed": "This watch party is no longer available."
        case "disabled", "unavailable": "Watch Parties aren’t available on this server."
        case "invalid_code": "Enter a six-character room code or paste a watch party invitation."
        case "invalid_pin": "Enter a room PIN of four to eight digits."
        case "forbidden", "unauthorized": "The server denied access to this watch party."
        default: "Couldn’t connect to the watch party."
        }
    }
}

struct MoonbaseWatchPartyConfiguration: Decodable, Sendable {
    let enabled: Bool
}

struct MoonbaseWatchPartySummary: Decodable, Identifiable, Sendable {
    let id: String
    let hostName: String?
    let memberCount: Int?
    let phase: String?
    let title: String?
    let hasPIN: Bool?
    let isMember: Bool?
    private let timestamp: String?

    enum CodingKeys: String, CodingKey {
        case id = "room_id", hostName = "host_name", memberCount = "member_count", phase
        case title = "content_title", hasPIN = "has_pin", isMember = "is_member", timestamp = "created_at"
    }

    var createdAt: Date {
        guard let timestamp else { return .distantPast }
        return (try? Date.ISO8601FormatStyle(includingFractionalSeconds: timestamp.contains(".")).parse(timestamp)) ?? .distantPast
    }
}

struct MoonbaseWatchPartyRoom: Decodable, Equatable, Sendable {
    struct Member: Decodable, Equatable, Identifiable, Sendable {
        let id: String
        let name: String
        let isHost: Bool?
        let isSelf: Bool?
        let connected: Bool?

        enum CodingKeys: String, CodingKey {
            case id = "profile_id", name = "display_name", isHost = "is_host", isSelf = "is_self", connected
        }
    }

    let id: String
    let code: String?
    let phase: String?
    let playbackState: String?
    let selectedContentID: String?
    let selectedFileID: String?
    let attachedSessionID: String?
    let selectionRevision: Int?
    let selectionMode: String?
    let canControlTransport: Bool?
    let anchorPosition: Double?
    let anchorDate: String?
    let generation: Int?
    let role: String?
    let invitePath: String?
    let inviteAddress: String?
    let hasPIN: Bool?
    let selfMemberID: String?
    let chatEnabled: Bool?
    let reactionsEnabled: Bool?
    let members: [Member]

    enum CodingKeys: String, CodingKey {
        case id = "room_id", code, phase, playbackState = "playback_state", selectedContentID = "selected_content_id", generation
        case selectedFileID = "selected_file_id", attachedSessionID = "attached_session_id", selectionRevision = "selection_revision"
        case selectionMode = "selection_mode"
        case canControlTransport = "self_can_control_transport", anchorPosition = "anchor_position_seconds", anchorDate = "anchor_at"
        case role = "self_role", invitePath = "invite_path", inviteAddress = "invite_url", hasPIN = "has_pin", members
        case selfMemberID = "self_member_id", chatEnabled = "chat_enabled", reactionsEnabled = "reactions_enabled"
    }

    var isHost: Bool { role == "host" }
    var isVoting: Bool { selectionMode == "vote" }

    var selection: MoonbaseWatchPartySelection? {
        guard phase == "playing", let contentID = selectedContentID, !contentID.isEmpty else { return nil }
        return MoonbaseWatchPartySelection(roomID: id, revision: selectionRevision ?? 0, contentID: contentID,
                                           fileID: selectedFileID, position: max(0, anchorPosition ?? 0))
    }

    func canRequestTransport(sessionID: String, ready: Bool) -> Bool {
        phase == "playing" && attachedSessionID == sessionID && canControlTransport == true && ready
    }

    func canReportReady(sessionID: String, playerReady: Bool, aligned: Bool) -> Bool {
        phase == "playing" && playbackState == "waiting" && attachedSessionID == sessionID && playerReady && aligned
    }
}

struct MoonbaseWatchPartyAccess: Sendable {
    let room: MoonbaseWatchPartyRoom
    fileprivate let accountID: String
    fileprivate let endpoint: URL
    fileprivate let token: String
}

struct MoonbaseWatchPartyEvents: Decodable, Sendable {
    struct Event: Decodable, Sendable {
        let type: String
        let room: MoonbaseWatchPartyRoom?
        let command: MoonbaseWatchPartyCommand?
        let clientSentAt: String?
        let serverReceivedAt: String?
        let serverSentAt: String?
        let suggestions: [MoonbaseWatchPartySuggestion]?
        let chatEntry: MoonbaseWatchPartyChatEntry?
        let chatHistory: [MoonbaseWatchPartyChatEntry]?
        let reaction: MoonbaseWatchPartyReactionKind?
        let notice: MoonbaseWatchPartyChatEntry.Notice?
        let memberID: String?
        let displayName: String?
        let contentTitle: String?

        enum CodingKeys: String, CodingKey {
            case type, room, command, suggestions, clientSentAt = "client_sent_at"
            case serverReceivedAt = "server_received_at", serverSentAt = "server_sent_at"
            case chatEntry = "message", chatHistory = "messages", reaction, notice = "kind"
            case memberID = "member_id", displayName = "display_name", contentTitle = "content_title"
        }

        init(from decoder: any Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            type = try values.decode(String.self, forKey: .type)
            room = try values.decodeIfPresent(MoonbaseWatchPartyRoom.self, forKey: .room)
            command = try values.decodeIfPresent(MoonbaseWatchPartyCommand.self, forKey: .command)
            clientSentAt = try values.decodeIfPresent(String.self, forKey: .clientSentAt)
            serverReceivedAt = try values.decodeIfPresent(String.self, forKey: .serverReceivedAt)
            serverSentAt = try values.decodeIfPresent(String.self, forKey: .serverSentAt)
            suggestions = try values.decodeIfPresent([MoonbaseWatchPartySuggestion].self, forKey: .suggestions)
            chatEntry = type == "chat" ? try? values.decode(MoonbaseWatchPartyChatEntry.self, forKey: .chatEntry) : nil
            chatHistory = type == "chat_history" ? try? values.decode([MoonbaseWatchPartyChatEntry].self, forKey: .chatHistory) : nil
            reaction = try? values.decode(MoonbaseWatchPartyReactionKind.self, forKey: .reaction)
            notice = (try? values.decode(String.self, forKey: .notice)).flatMap(MoonbaseWatchPartyChatEntry.Notice.init)
            memberID = try? values.decode(String.self, forKey: .memberID)
            displayName = try? values.decode(String.self, forKey: .displayName)
            contentTitle = try? values.decode(String.self, forKey: .contentTitle)
        }
    }

    let cursor: Int
    let messages: [Event]
}

struct MoonbaseWatchPartyRoomState: Sendable {
    enum Termination: Equatable { case closed, removed }
    private(set) var room: MoonbaseWatchPartyRoom
    private(set) var cursor = 0
    private(set) var termination: Termination?
    private(set) var command: MoonbaseWatchPartyCommand?
    private(set) var conversation = MoonbaseWatchPartyConversation()

    init(access: MoonbaseWatchPartyAccess) { room = access.room }

    mutating func apply(_ page: MoonbaseWatchPartyEvents) {
        guard (page.cursor > cursor || cursor == 0 && page.cursor == 0), termination == nil else { return }
        cursor = page.cursor
        apply(page.messages)
    }

    mutating func apply(_ snapshot: MoonbaseWatchPartyRoom) {
        guard termination == nil, snapshot.id == room.id,
              (snapshot.generation ?? 0) >= (room.generation ?? 0) else { return }
        if room.selectionRevision != snapshot.selectionRevision { command = nil }
        room = snapshot
        if snapshot.phase == "ended" { termination = .closed }
    }

    mutating func apply(_ events: [MoonbaseWatchPartyEvents.Event]) {
        guard termination == nil else { return }
        for event in events {
            switch event.type {
            case "snapshot":
                if let snapshot = event.room { apply(snapshot) }
            case "transport_command":
                if let next = event.command, next.revision == room.selectionRevision ?? 0 {
                    command = next
                }
            case "room_closed":
                termination = .closed
            case "removed":
                termination = .removed
            default:
                conversation.apply(event, in: room)
            }
            if termination != nil { break }
        }
    }
}

struct MoonbaseWatchPartyClient: Sendable {
    enum Join: Sendable { case room(String), code(String) }
    typealias Transport = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)

    private let server: MediaServer
    private let companion: PlexMoonbaseEndpoint?
    private let transport: Transport

    var accountID: String { server.session.accountID }
    var supportsPlayback: Bool {
        switch server.session.kind {
        case .jellyfin, .emby: true
        case .plex: (try? destination()) != nil
        }
    }

    func searchPlayableTitles(_ term: String) async throws -> [MediaItem] {
        try await server.page(.search(term)).items.filter { Self.isSharedVideo($0) }
    }

    static func isSharedVideo(_ item: MediaItem) -> Bool {
        ["Movie", "Episode", "Video", "MusicVideo"].contains(item.type) && item.mediaType != "Audio"
    }

    init(server: MediaServer, companion: PlexMoonbaseEndpoint? = nil, transport: Transport? = nil) {
        self.server = server
        self.companion = companion
        if let transport {
            self.transport = transport
        } else if server.session.kind == .plex {
            self.transport = PlexMoonbaseCompanion.defaultTransport
        } else {
            self.transport = { try await MediaServer.response(for: $0) }
        }
    }

    func configuration() async throws -> MoonbaseWatchPartyConfiguration? {
        do {
            return try JSONDecoder().decode(MoonbaseWatchPartyConfiguration.self, from: await send(["Config"]))
        } catch let error as MoonbaseWatchPartyError where error.status == 404 || error.code == "unavailable" {
            return nil
        }
    }

    func rooms() async throws -> [MoonbaseWatchPartySummary] {
        struct Payload: Decodable { let rooms: [MoonbaseWatchPartySummary] }
        let data = try await send(["Rooms"])
        let rooms = try JSONDecoder().decode(Payload.self, from: data).rooms
        var seen = Set<String>()
        return rooms.filter { !$0.id.isEmpty && seen.insert($0.id).inserted }
            .sorted { ($0.createdAt, $0.id) > ($1.createdAt, $1.id) }
    }

    func create(id: String = UUID().uuidString.lowercased(), pin: String? = nil) async throws -> MoonbaseWatchPartyAccess {
        var payload = ["room_id": id]
        payload["pin"] = try Self.pinValue(pin)
        return try await grant(["Rooms"], body: JSONEncoder().encode(payload))
    }

    func join(_ intent: Join, pin: String? = nil) async throws -> MoonbaseWatchPartyAccess {
        var payload: [String: String]
        switch intent {
        case .room(let id):
            guard !id.isEmpty else { throw MoonbaseWatchPartyError(code: "not_found") }
            payload = ["room_id": id]
        case .code(let input):
            payload = ["code": try Self.code(from: input)]
        }
        payload["pin"] = try Self.pinValue(pin)
        let access = try await grant(["Join"], body: JSONEncoder().encode(payload))
        if case .room(let id) = intent, access.room.id != id {
            try? await leave(access)
            throw MoonbaseWatchPartyError(code: "not_found")
        }
        return access
    }

    func leave(_ access: MoonbaseWatchPartyAccess) async throws {
        _ = try await send(["Rooms", access.room.id, "Leave"], method: "POST", access: access)
    }

    func close(_ access: MoonbaseWatchPartyAccess) async throws {
        _ = try await send(["Rooms", access.room.id, "Close"], method: "POST", access: access)
    }

    func events(_ access: MoonbaseWatchPartyAccess, cursor: Int, wait: Int = 25) async throws -> MoonbaseWatchPartyEvents {
        let query = [
            URLQueryItem(name: "cursor", value: String(max(0, cursor))),
            URLQueryItem(name: "wait", value: String(min(max(wait, 0), 25))),
        ]
        let data = try await send(["Rooms", access.room.id, "Events"], query: query, access: access, timeout: 35)
        return try JSONDecoder().decode(MoonbaseWatchPartyEvents.self, from: data)
    }

    func post(_ messages: [MoonbaseWatchPartyMessage], access: MoonbaseWatchPartyAccess) async throws
        -> [MoonbaseWatchPartyEvents.Event] {
        struct Request: Encodable { let messages: [MoonbaseWatchPartyMessage] }
        struct Reply: Decodable { let messages: [MoonbaseWatchPartyEvents.Event]? }
        let body = try JSONEncoder().encode(Request(messages: messages))
        let data = try await send(["Rooms", access.room.id, "Messages"], method: "POST", body: body, access: access)
        return try JSONDecoder().decode(Reply.self, from: data).messages ?? []
    }

    func setVoting(_ voting: Bool, access: MoonbaseWatchPartyAccess) async throws -> MoonbaseWatchPartyRoom {
        try await updateRoom(["Rooms", access.room.id, "Voting"], access: access,
                             body: JSONEncoder().encode(["voting": voting]))
    }

    func suggestions(_ access: MoonbaseWatchPartyAccess) async throws -> [MoonbaseWatchPartySuggestion] {
        struct Reply: Decodable { let suggestions: [MoonbaseWatchPartySuggestion]? }
        let data = try await send(["Rooms", access.room.id, "Suggestions"], access: access)
        return MoonbaseWatchPartySuggestion.ordered(try JSONDecoder().decode(Reply.self, from: data).suggestions ?? [])
    }

    func suggest(_ contentID: String, access: MoonbaseWatchPartyAccess) async throws {
        let body = try JSONEncoder().encode(["content_id": contentID])
        _ = try await send(["Rooms", access.room.id, "Suggestions"], method: "POST", body: body, access: access)
    }

    func vote(for suggestionID: String, voted: Bool, access: MoonbaseWatchPartyAccess) async throws {
        let body = try JSONEncoder().encode(["voted": voted])
        _ = try await send(["Rooms", access.room.id, "Suggestions", suggestionID, "Vote"], method: "POST", body: body, access: access)
    }

    func removeSuggestion(_ suggestionID: String, access: MoonbaseWatchPartyAccess) async throws {
        _ = try await send(["Rooms", access.room.id, "Suggestions", suggestionID], method: "DELETE", access: access)
    }

    func stage(_ access: MoonbaseWatchPartyAccess, contentID: String) async throws -> MoonbaseWatchPartyRoom {
        try await updateRoom(["Rooms", access.room.id, "Stage"], access: access,
                             body: JSONEncoder().encode(["content_id": contentID]))
    }

    func start(_ access: MoonbaseWatchPartyAccess) async throws -> MoonbaseWatchPartyRoom {
        try await updateRoom(["Rooms", access.room.id, "Start"], access: access,
                             body: JSONEncoder().encode(["position_seconds": 0]))
    }

    func stop(_ access: MoonbaseWatchPartyAccess) async throws -> MoonbaseWatchPartyRoom {
        try await updateRoom(["Rooms", access.room.id, "Stop"], access: access)
    }

    private func updateRoom(_ path: [String], access: MoonbaseWatchPartyAccess, body: Data? = nil) async throws -> MoonbaseWatchPartyRoom {
        struct Reply: Decodable { let room: MoonbaseWatchPartyRoom }
        let data = try await send(path, method: "POST", body: body, access: access)
        let room = try JSONDecoder().decode(Reply.self, from: data).room
        guard room.id == access.room.id else { throw MediaServerError.invalidResponse }
        return room
    }

    func inviteURL(for room: MoonbaseWatchPartyRoom) -> URL? {
        if let address = room.inviteAddress.flatMap(ServerMessage.webURL) { return address }
        guard let path = room.invitePath, let base = try? destination().session.baseURL,
              path.hasPrefix("/"), !path.hasPrefix("//"), !path.contains("\\"),
              let root = URL(string: base.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + "/"),
              let address = URL(string: String(path.dropFirst()), relativeTo: root)?.absoluteURL,
              address.host == root.host else { return nil }
        return ServerMessage.webURL(address.absoluteString)
    }

    static func code(from input: String) throws -> String {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        var candidate = text
        if let url = URLComponents(string: text), url.scheme != nil {
            if let code = url.queryItems?.first(where: { $0.name == "code" })?.value, !code.isEmpty {
                candidate = code
            } else {
                let segments = url.path.split(separator: "/")
                guard let party = segments.firstIndex(where: { $0.lowercased() == "party" }), party + 1 < segments.count else {
                    throw MoonbaseWatchPartyError(code: "invalid_code")
                }
                candidate = String(segments[party + 1])
            }
        }
        let code = candidate.filter { !$0.isWhitespace && $0 != "-" }.uppercased()
        guard code.utf8.count == 6, code.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) }) else {
            throw MoonbaseWatchPartyError(code: "invalid_code")
        }
        return code
    }

    static func displayCode(_ code: String) -> String {
        code.count == 6 ? "\(code.prefix(3)) \(code.suffix(3))" : code
    }

    private static func pinValue(_ input: String?) throws -> String? {
        guard let pin = input?.trimmingCharacters(in: .whitespacesAndNewlines), !pin.isEmpty else { return nil }
        guard (4...8).contains(pin.utf8.count), pin.utf8.allSatisfy({ (48...57).contains($0) }) else {
            throw MoonbaseWatchPartyError(code: "invalid_pin")
        }
        return pin
    }

    private func grant(_ path: [String], body: Data) async throws -> MoonbaseWatchPartyAccess {
        struct Result: Decodable { let room: MoonbaseWatchPartyRoom; let token: String }
        let data = try await send(path, method: "POST", body: body)
        let result = try JSONDecoder().decode(Result.self, from: data)
        guard !result.room.id.isEmpty, !result.token.isEmpty else { throw MediaServerError.invalidResponse }
        return MoonbaseWatchPartyAccess(room: result.room, accountID: accountID,
                                        endpoint: try destination().session.baseURL, token: result.token)
    }

    private func destination() throws -> MediaServer {
        let account = server.session
        guard !account.token.isEmpty else { throw MoonbaseWatchPartyError(code: "unavailable") }
        guard account.kind == .plex else { return server }
        guard let companion, let plexHome = account.plexHome, !plexHome.cloudToken.isEmpty,
              account.token != plexHome.cloudToken else {
            throw MoonbaseWatchPartyError(code: "unavailable")
        }
        return MediaServer(session: ServerSession(baseURL: companion.baseURL, serverName: account.serverName,
            kind: account.kind, userID: account.userID, userName: account.userName, token: account.token, deviceID: account.deviceID))
    }

    private func send(_ path: [String], method: String = "GET", query: [URLQueryItem] = [],
                      body: Data? = nil, access: MoonbaseWatchPartyAccess? = nil, timeout: TimeInterval = 25) async throws -> Data {
        let destination = try destination()
        if let access, access.accountID != accountID || access.endpoint != destination.session.baseURL {
            throw MoonbaseWatchPartyError(code: "forbidden")
        }
        guard path.allSatisfy({ !$0.isEmpty && !$0.contains("/") }) else { throw MediaServerError.invalidURL }
        var request = try destination.request(path: ["Moonfin", "WatchParty"] + path, query: query, method: method, body: body)
        request.timeoutInterval = timeout
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue(access?.token, forHTTPHeaderField: "X-Moonfin-Room-Token")
        let (data, response) = try await transport(request)
        try Task.checkCancellation()
        if server.session.kind == .plex, response.url != request.url { throw MoonbaseWatchPartyError(code: "unavailable") }
        guard (200..<300).contains(response.statusCode) else {
            struct Failure: Decodable { let code: String? }
            let decoded = try? JSONDecoder().decode(Failure.self, from: data)
            let fallback = switch response.statusCode {
            case 401: "unauthorized"
            case 403: "forbidden"
            case 404: "not_found"
            default: "failed"
            }
            throw MoonbaseWatchPartyError(code: decoded?.code ?? fallback, status: response.statusCode)
        }
        return data
    }
}
