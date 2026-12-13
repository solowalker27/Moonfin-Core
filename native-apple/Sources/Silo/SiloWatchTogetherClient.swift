import Foundation

enum SiloWatchTogetherError: LocalizedError {
    case unavailable
    case invalidInvitation
    case selectionChanged
    case readinessUnavailable
    case stopUnconfirmed
    case suggestionChanged
    case voteUnconfirmed
    case suggestionStageUnconfirmed
    case suggestionRemovalUnconfirmed
    case resumeChanged
    case resumeUnconfirmed

    var errorDescription: String? {
        switch self {
        case .unavailable: "This Silo profile can’t join Watch Together right now."
        case .invalidInvitation: "Enter a room code or an invitation from this Silo server."
        case .selectionChanged: "The room or selected edition changed. Review the lobby and try again."
        case .readinessUnavailable: "Silo couldn’t confirm your readiness. Check the lobby and try again."
        case .stopUnconfirmed: "Silo couldn’t confirm that playback returned to the lobby."
        case .suggestionChanged: String(localized: "Silo couldn’t confirm this movie suggestion.")
        case .voteUnconfirmed: String(localized: "Silo couldn’t confirm your vote.")
        case .suggestionStageUnconfirmed:
            String(localized: "The room is now in Host Picks. Silo couldn’t confirm the staged edition. Review the lobby before trying again.")
        case .suggestionRemovalUnconfirmed:
            String(localized: "Silo couldn’t confirm the removal. Refresh the suggestions before changing them again.")
        case .resumeChanged:
            String(localized: "The room or its shared resume position changed. Review the lobby and try again.")
        case .resumeUnconfirmed:
            String(localized: "Silo couldn’t confirm the shared resume position for this edition.")
        }
    }
}

struct SiloWatchTogetherRoom: Decodable, Sendable {
    enum Phase: String, Decodable, Sendable { case lobby, playing, ended }
    enum Playback: String, Decodable, Sendable { case idle, waiting, paused, playing }
    enum Role: String, Decodable, Sendable { case host, guest }
    enum SelectionMode: String, Decodable, Sendable { case hostPick = "host_pick", vote }
    enum GuestControlPolicy: String, Sendable { case hostOnly = "host_only", guestPlayPause = "guest_play_pause" }

    struct Selection: Hashable, Sendable {
        let contentID: String
        let fileID: String?

        func matches(contentID: String, fileID: String) -> Bool {
            self.contentID.utf8.elementsEqual(contentID.utf8) && self.fileID?.utf8.elementsEqual(fileID.utf8) == true
        }
    }

    struct Member: Decodable, Identifiable, Sendable {
        let id: String
        let name: String
        let isHost: Bool
        let isSelf: Bool
        let connected: Bool
        let isLobbyReady: Bool
        let isPlaybackReady: Bool

        enum CodingKeys: String, CodingKey {
            case id = "profile_id", name = "display_name", isHost = "is_host", isSelf = "is_self"
            case connected, isLobbyReady = "lobby_ready", isPlaybackReady = "is_ready"
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            id = try container.identifier(forKey: .id)
            name = try container.decode(String.self, forKey: .name)
            isHost = try container.decode(Bool.self, forKey: .isHost)
            isSelf = try container.decode(Bool.self, forKey: .isSelf)
            connected = try container.decode(Bool.self, forKey: .connected)
            isLobbyReady = try container.decodeIfPresent(Bool.self, forKey: .isLobbyReady) ?? false
            isPlaybackReady = try container.decodeIfPresent(Bool.self, forKey: .isPlaybackReady) ?? false
        }
    }

    private struct FileID: Decodable, Sendable {
        let value: String

        init(from decoder: Decoder) throws {
            let raw = try decoder.singleValueContainer()
            if let value = try? raw.decode(String.self), !value.isEmpty {
                self.value = value
            } else {
                value = String(try raw.decode(Int.self))
            }
        }
    }

    let id: UUID
    let code: String
    let phase: Phase
    let playback: Playback
    let role: Role
    let canEnd: Bool
    let canControlTransport: Bool?
    private let guestControlPolicyValue: String?
    let generation: Int
    let selectionMode: SelectionMode
    let selectionRevision: Int
    let attachedSessionID: String?
    let anchorPosition: Double?
    private let selectedContentID: String?
    private let selectedFileID: FileID?
    let invitePath: String?
    let members: [Member]?

    enum CodingKeys: String, CodingKey {
        case id = "room_id", playback = "playback_state", role = "self_role", canEnd = "self_can_manage_room"
        case canControlTransport = "self_can_control_transport", guestControlPolicyValue = "guest_control_policy"
        case invitePath = "invite_path", selectionMode = "selection_mode", selectionRevision = "selection_revision"
        case selectedContentID = "selected_content_id", selectedFileID = "selected_file_id"
        case attachedSessionID = "attached_session_id", anchorPosition = "anchor_position_seconds"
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
    var guestControlPolicy: GuestControlPolicy? { guestControlPolicyValue.flatMap(GuestControlPolicy.init(rawValue:)) }
    var mayStage: Bool { mayEnd && phase == .lobby && selectionMode == .hostPick }
    var mayStopPlayback: Bool { mayEnd && phase == .playing }
    var selection: Selection? {
        selectedContentID.map { Selection(contentID: $0, fileID: selectedFileID?.value) }
    }
}

struct SiloRoomSuggestion: Decodable, Identifiable, Sendable {
    let id: UUID
    let contentID: String
    let title: String
    let subtitle: String?
    let voteCount: Int
    let votedByMe: Bool
    let createdAt: Date

    enum CodingKeys: String, CodingKey {
        case id, contentID = "content_id", title, subtitle, voteCount = "vote_count", votedByMe = "voted_by_me"
        case createdAt = "created_at"
    }

    init(from decoder: Decoder) throws {
        let row = try decoder.container(keyedBy: CodingKeys.self)
        id = try row.decode(UUID.self, forKey: .id)
        contentID = try row.identifier(forKey: .contentID)
        title = try row.decode(String.self, forKey: .title)
        subtitle = try row.decodeIfPresent(String.self, forKey: .subtitle)
        voteCount = try row.decode(Int.self, forKey: .voteCount)
        votedByMe = try row.decode(Bool.self, forKey: .votedByMe)
        let instant = try row.decode(String.self, forKey: .createdAt)
        guard !title.isEmpty, voteCount >= 0, let date = SiloRoomClock.parse(instant) else {
            throw SiloClientError.invalidResponse
        }
        createdAt = date
    }

    static func ordered(_ lhs: Self, _ rhs: Self) -> Bool {
        if lhs.voteCount != rhs.voteCount { return lhs.voteCount > rhs.voteCount }
        if lhs.createdAt != rhs.createdAt { return lhs.createdAt < rhs.createdAt }
        return lhs.id.uuidString < rhs.id.uuidString
    }
}

struct SiloWatchTogetherClient: Sendable {
    struct Access: Decodable, Sendable {
        let room: SiloWatchTogetherRoom
        fileprivate let proof: String

        enum CodingKeys: String, CodingKey { case room, proof = "room_access_token" }
    }

    struct Features: Sendable {
        let stagedSelection: Bool
        let lobbyReady: Bool
        let stopPlayback: Bool
        let votingRooms: Bool
        let memberState: Bool
    }

    private struct Capabilities: Decodable {
        let state: String
        let allowed: Bool
        let protocolName: String
        let stagedSelection: Bool?
        let lobbyReady: Bool?
        let stopPlayback: Bool?
        let selectionModeSwitch: Bool?
        let memberState: Bool?
        let maxMemberStateIDs: Int?
        enum CodingKeys: String, CodingKey {
            case state, allowed, protocolName = "socket_protocol"
            case stagedSelection = "staged_selection", lobbyReady = "lobby_ready", stopPlayback = "stop_playback"
            case selectionModeSwitch = "selection_mode_switch"
            case memberState = "member_state", maxMemberStateIDs = "max_member_state_ids"
        }
    }

    struct ResumePoint: Equatable, Sendable {
        let seconds: Double
        let unseenCount: Int
    }

    private struct MemberHistory: Decodable {
        struct Item: Decodable {
            let id: String
            let members: [Member]

            enum CodingKeys: String, CodingKey { case id = "content_id", members }

            init(from decoder: Decoder) throws {
                let fields = try decoder.container(keyedBy: CodingKeys.self)
                id = try fields.identifier(forKey: .id)
                members = try fields.decode([Member].self, forKey: .members)
            }
        }

        struct Member: Decodable {
            let profileID: String
            let state: String
            let position: Double?
            let duration: Double?

            enum CodingKeys: String, CodingKey {
                case profileID = "profile_id", position = "position_seconds", duration = "duration_seconds", state
            }

            init(from decoder: Decoder) throws {
                let fields = try decoder.container(keyedBy: CodingKeys.self)
                profileID = try fields.identifier(forKey: .profileID)
                state = try fields.decode(String.self, forKey: .state)
                position = try fields.decodeIfPresent(Double.self, forKey: .position)
                duration = try fields.decodeIfPresent(Double.self, forKey: .duration)
            }
        }

        let items: [Item]
    }

    struct SuggestionDraft: Sendable {
        let id = UUID()
        let movie: SiloTitle
    }

    private struct SuggestionPage: Decodable {
        struct Cursor: Decodable {
            let hasMore: Bool
            let next: String?
            enum CodingKeys: String, CodingKey { case hasMore = "has_more", next = "next_cursor" }
        }
        let items: [SiloRoomSuggestion]
        let page: Cursor
    }

    private struct SuggestionReceipt: Decodable {
        let id: UUID
        enum CodingKeys: String, CodingKey { case id = "suggestion_id" }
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

    func features() async throws -> Features? {
        let result: Capabilities = try await silo.decoded(Self.root + ["capabilities"], fresh: true, forProfile: profile)
        guard result.state == "available", result.allowed, result.protocolName == Self.socketProtocol else { return nil }
        return Features(stagedSelection: result.stagedSelection == true, lobbyReady: result.lobbyReady == true,
                        stopPlayback: result.stopPlayback == true, votingRooms: result.selectionModeSwitch == true,
                        memberState: result.memberState == true && (result.maxMemberStateIDs ?? 0) > 0)
    }

    func create(id: UUID, mode: SiloWatchTogetherRoom.SelectionMode) async throws -> Access {
        guard let available = try await features(), mode == .hostPick || available.votingRooms else {
            throw SiloWatchTogetherError.unavailable
        }
        let request = ["room_id": id.uuidString.lowercased(), "selection_mode": mode.rawValue]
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
        let response = try await silo.watchTogetherRoomRequest(access.room.id, proof: access.proof, operation: .room,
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

    func stage(title: SiloTitle, fileID: String, in room: SiloWatchTogetherRoom,
               isCurrent: @escaping ServerAdministrationClient.CurrentScope) async throws -> Access {
        guard room.mayStage, [.movie, .episode].contains(title.kind), !fileID.isEmpty,
              await isCurrent(), try await features()?.stagedSelection == true else { throw SiloWatchTogetherError.selectionChanged }

        let canonical = try await silo.detail(id: title.id, fresh: true, forProfile: profile)
        guard canonical.id.utf8.elementsEqual(title.id.utf8), canonical.kind == title.kind else {
            throw SiloWatchTogetherError.selectionChanged
        }
        let versions = try await silo.playbackVersions(canonical, fresh: true, forProfile: profile)
        guard versions.filter({ $0.id.utf8.elementsEqual(fileID.utf8) }).count == 1,
              await isCurrent(), await self.isCurrent(), !Task.isCancelled else {
            throw SiloWatchTogetherError.selectionChanged
        }

        let body = try JSONEncoder().encode(["content_id": canonical.id, "file_id": fileID])
        let roomID = room.id.uuidString.lowercased()
        let reply = try await silo.send(Self.root + ["rooms", roomID, "staged-selection"], method: "PUT", body: body,
                                        retryUnauthorized: false, expectingStatus: 200, forProfile: profile)
        let accepted = try decodeAccess(reply)
        guard accepted.room.id == room.id, accepted.room.role == room.role,
              accepted.room.generation >= room.generation else { throw SiloClientError.invalidResponse }
        return accepted
    }

    func resumePoint(in room: SiloWatchTogetherRoom, access: Access, connectedIDs: Set<String>,
                     isCurrent: @escaping ServerAdministrationClient.CurrentScope) async throws -> ResumePoint? {
        guard room.mayStage, room.id == access.room.id, room.role == access.room.role,
              let selection = room.selection, selection.fileID?.isEmpty == false, !connectedIDs.isEmpty,
              await self.isCurrent(), await isCurrent(), !Task.isCancelled else { throw CancellationError() }
        let body = try JSONEncoder().encode(["content_ids": [selection.contentID]])
        let reply = try await silo.watchTogetherRoomRequest(room.id, proof: access.proof, operation: .memberState(body),
                                                             forProfile: profile)
        let result = try JSONDecoder().decode(MemberHistory.self, from: reply)
        let matching = result.items.filter { $0.id.utf8.elementsEqual(selection.contentID.utf8) }
        guard matching.count == 1, let item = matching.first else { return nil }
        let members = item.members.filter { member in
            connectedIDs.contains { $0.utf8.elementsEqual(member.profileID.utf8) }
        }
        guard Set(members.map(\.profileID)).count == members.count else { throw SiloClientError.invalidResponse }
        let positions = members.compactMap { member -> Double? in
            guard member.state == "in_progress", let position = member.position, position.isFinite, position >= 30, position < Double(Int64.max),
                  member.duration.map({ $0.isFinite && $0 > position }) ?? true else { return nil }
            return position.rounded(.down)
        }
        guard let position = positions.min() else { return nil }
        return ResumePoint(seconds: position, unseenCount: members.count(where: { $0.state == "unseen" }))
    }

    func start(_ room: SiloWatchTogetherRoom,
               isCurrent: @escaping ServerAdministrationClient.CurrentScope) async throws -> Access {
        guard room.mayStage, let selection = room.selection, let fileID = selection.fileID, await isCurrent(),
              try await silo.supportsWatchTogetherPlayback(forProfile: profile) else {
            throw SiloClientError.playbackUnavailable
        }
        let title = try await silo.detail(id: selection.contentID, fresh: true, forProfile: profile)
        guard title.id.utf8.elementsEqual(selection.contentID.utf8), [.movie, .episode].contains(title.kind),
              try await silo.playbackVersions(title, fresh: true, forProfile: profile)
                .filter({ $0.id.utf8.elementsEqual(fileID.utf8) }).count == 1 else {
            throw SiloWatchTogetherError.selectionChanged
        }
        guard await isCurrent(), await self.isCurrent(), !Task.isCancelled else { throw CancellationError() }
        let path = Self.root + ["rooms", room.id.uuidString.lowercased(), "playback", "start"]
        let reply = try await silo.send(path, method: "POST", retryUnauthorized: false, expectingStatus: 200, forProfile: profile)
        let result = try decodeAccess(reply)
        guard result.room.id == room.id, result.room.role == room.role, result.room.generation >= room.generation else {
            throw SiloClientError.invalidResponse
        }
        return result
    }

    func stop(_ room: SiloWatchTogetherRoom,
              isCurrent: @escaping ServerAdministrationClient.CurrentScope) async throws -> Access {
        guard room.mayStopPlayback, await isCurrent(), try await features()?.stopPlayback == true else {
            throw SiloWatchTogetherError.stopUnconfirmed
        }
        guard await isCurrent(), await self.isCurrent(), !Task.isCancelled else { throw CancellationError() }
        let path = Self.root + ["rooms", room.id.uuidString.lowercased(), "playback", "stop"]
        let reply = try await silo.send(path, method: "POST", retryUnauthorized: false, expectingStatus: 200, forProfile: profile)
        let result = try decodeAccess(reply)
        guard result.room.id == room.id, result.room.role == .host,
              result.room.generation >= room.generation, result.room.selectionRevision >= room.selectionRevision else {
            throw SiloClientError.invalidResponse
        }
        return result
    }

    func setGuestPolicy(_ policy: SiloWatchTogetherRoom.GuestControlPolicy, in room: SiloWatchTogetherRoom,
                        isCurrent: @escaping ServerAdministrationClient.CurrentScope) async throws -> Access {
        guard room.mayEnd, room.phase != .ended, room.guestControlPolicy != nil,
              await self.isCurrent(), await isCurrent(), !Task.isCancelled else { throw CancellationError() }
        let path = Self.root + ["rooms", room.id.uuidString.lowercased(), "policy"]
        let body = try JSONEncoder().encode(["guest_control_policy": policy.rawValue])
        let reply = try await silo.send(path, method: "PATCH", body: body, retryUnauthorized: false,
                                        expectingStatus: 200, forProfile: profile)
        let result = try decodeAccess(reply)
        guard result.room.id == room.id, result.room.role == .host, result.room.generation >= room.generation,
              result.room.guestControlPolicy != nil else { throw SiloClientError.invalidResponse }
        return result
    }

    func suggestionEditions(contentID: String) async throws -> (title: SiloTitle, editions: [SiloFileVersion]) {
        let title = try await silo.detail(id: contentID, fresh: true, forProfile: profile)
        guard title.id.utf8.elementsEqual(contentID.utf8), [.movie, .episode].contains(title.kind) else {
            throw SiloWatchTogetherError.suggestionChanged
        }
        let editions = try await silo.playbackVersions(title, fresh: true, forProfile: profile)
        guard !editions.isEmpty, Set(editions.map(\.id)).count == editions.count,
              await isCurrent(), !Task.isCancelled else { throw SiloWatchTogetherError.selectionChanged }
        return (title, editions)
    }

    func switchToHostPicks(in room: SiloWatchTogetherRoom,
                          isCurrent: @escaping ServerAdministrationClient.CurrentScope) async throws -> Access {
        guard room.mayEnd, room.phase == .lobby, room.selectionMode == .vote, await isCurrent(),
              let available = try await features(), available.votingRooms, available.stagedSelection,
              await self.isCurrent(), await isCurrent(), !Task.isCancelled else {
            throw SiloWatchTogetherError.selectionChanged
        }
        let body = try JSONEncoder().encode(["selection_mode": SiloWatchTogetherRoom.SelectionMode.hostPick.rawValue])
        let path = Self.root + ["rooms", room.id.uuidString.lowercased(), "selection-mode"]
        let reply = try await silo.send(path, method: "PATCH", body: body, retryUnauthorized: false,
                                        expectingStatus: 200, forProfile: profile)
        let receipt = try decodeAccess(reply)
        guard receipt.room.id == room.id, receipt.room.mayEnd, receipt.room.phase == .lobby,
              receipt.room.selectionMode == .hostPick, receipt.room.selection == nil,
              receipt.room.selectionRevision == room.selectionRevision,
              room.generation < Int.max, receipt.room.generation == room.generation + 1 else {
            throw SiloWatchTogetherError.selectionChanged
        }
        return receipt
    }

    func suggestions(in room: SiloWatchTogetherRoom, access: Access,
                     isCurrent: @escaping ServerAdministrationClient.CurrentScope) async throws -> [SiloRoomSuggestion] {
        guard room.id == access.room.id, room.role == access.room.role, room.selectionMode == .vote, room.phase == .lobby else {
            throw CancellationError()
        }
        var suggestions: [UUID: SiloRoomSuggestion] = [:]
        var cursors = Set<String>()
        var cursor: String?
        for _ in 0..<5 {
            guard await isCurrent(), !Task.isCancelled else { throw CancellationError() }
            let reply = try await silo.watchTogetherRoomRequest(room.id, proof: access.proof, operation: .suggestions(cursor: cursor),
                                                               forProfile: profile)
            let result = try JSONDecoder().decode(SuggestionPage.self, from: reply)
            for item in result.items { suggestions[item.id] = item }
            guard suggestions.count <= 200 else { throw SiloClientError.invalidResponse }
            if !result.page.hasMore { return suggestions.values.sorted(by: SiloRoomSuggestion.ordered) }
            guard let next = result.page.next, !next.isEmpty, cursors.insert(next).inserted else {
                throw SiloClientError.invalidResponse
            }
            cursor = next
        }
        throw SiloClientError.invalidResponse
    }

    func suggest(_ draft: SuggestionDraft, in room: SiloWatchTogetherRoom, access: Access,
                 isCurrent: @escaping ServerAdministrationClient.CurrentScope) async throws {
        guard room.id == access.room.id, room.role == access.room.role, room.mayEnd,
              room.selectionMode == .vote, room.phase == .lobby, draft.movie.kind == .movie,
              await isCurrent(), !Task.isCancelled else { throw CancellationError() }
        let movie = try await silo.detail(id: draft.movie.id, fresh: true, forProfile: profile)
        guard movie.id.utf8.elementsEqual(draft.movie.id.utf8), movie.kind == .movie,
              !movie.title.isEmpty, movie.title == draft.movie.title, movie.year == draft.movie.year else {
            throw SiloWatchTogetherError.suggestionChanged
        }
        guard await self.isCurrent(), await isCurrent(), !Task.isCancelled else { throw CancellationError() }
        var proposal = ["suggestion_id": draft.id.uuidString.lowercased(), "content_id": movie.id,
                        "content_type": "movie", "title": movie.title]
        if let year = movie.year { proposal["subtitle"] = String(year) }
        let body = try JSONEncoder().encode(proposal)
        let reply = try await silo.watchTogetherRoomRequest(room.id, proof: access.proof, operation: .createSuggestion(body),
                                                           forProfile: profile)
        guard try JSONDecoder().decode(SuggestionReceipt.self, from: reply).id == draft.id else {
            throw SiloWatchTogetherError.suggestionChanged
        }
    }

    func vote(on suggestionID: UUID, voted: Bool, in room: SiloWatchTogetherRoom, access: Access,
              isCurrent: @escaping ServerAdministrationClient.CurrentScope) async throws {
        guard room.id == access.room.id, room.role == access.room.role, room.selectionMode == .vote, room.phase == .lobby,
              await self.isCurrent(), await isCurrent(), !Task.isCancelled else { throw CancellationError() }
        _ = try await silo.watchTogetherRoomRequest(room.id, proof: access.proof,
                                                    operation: .suggestionVote(id: suggestionID, voted: voted), forProfile: profile)
    }

    func removeSuggestion(_ id: UUID, in room: SiloWatchTogetherRoom, access: Access,
                          isCurrent: @escaping ServerAdministrationClient.CurrentScope) async throws {
        guard room.id == access.room.id, room.role == access.room.role, room.mayEnd,
              room.selectionMode == .vote, room.phase == .lobby, await self.isCurrent(), await isCurrent(),
              !Task.isCancelled else { throw CancellationError() }
        _ = try await silo.watchTogetherRoomRequest(room.id, proof: access.proof, operation: .deleteSuggestion(id: id),
                                                    forProfile: profile)
    }

    func successor(to contentID: String) async throws -> (title: SiloTitle, fileID: String)? {
        guard let identity = SiloEpisodeIdentity(contentID), identity.season > 0 else { return nil }
        let current = try await silo.authorizedSeriesEpisode(contentID, seriesID: identity.seriesID, fresh: true, forProfile: profile)
        guard identity.matches(current), let next = try await silo.nextPlaybackEpisode(after: current, fresh: true,
              includesSpecials: false, forProfile: profile), let successor = SiloEpisodeIdentity(next.title.id),
              successor.matches(next.title), successor.seriesKey == identity.seriesKey, successor.season > 0,
              successor != identity else { return nil }
        let editions = try await silo.playbackVersions(next.title, fresh: true, forProfile: profile)
        guard let fileID = editions.first?.id,
              editions.filter({ $0.id.utf8.elementsEqual(fileID.utf8) }).count == 1 else { return nil }
        return (next.title, fileID)
    }

    func selectionLabel(_ selection: SiloWatchTogetherRoom.Selection) async throws -> String {
        let detail = try await silo.detail(id: selection.contentID, forProfile: profile)
        guard detail.id.utf8.elementsEqual(selection.contentID.utf8),
              [.movie, .episode].contains(detail.kind) else { throw SiloClientError.invalidItem }
        guard let fileID = selection.fileID else { return detail.title }
        let versions = try await silo.playbackVersions(detail, forProfile: profile)
        let matching = versions.enumerated().filter { $0.element.id.utf8.elementsEqual(fileID.utf8) }
        guard matching.count == 1, let version = matching.first else { throw SiloWatchTogetherError.selectionChanged }
        return "\(detail.title) · \(version.element.displayName ?? String(localized: "Version \(version.offset + 1)"))"
    }

    func connect(_ access: Access) async throws -> SiloWatchTogetherSocket {
        let response = try await silo.watchTogetherRoomRequest(access.room.id, proof: access.proof, operation: .socketTicket,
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
        guard try await features() != nil else { throw SiloWatchTogetherError.unavailable }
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
        let command: SiloRoomTransportCommand?
        let clientSent: String?
        let serverReceived: String?
        let serverSent: String?

        enum CodingKeys: String, CodingKey {
            case type, room, code, command
            case clientSent = "client_sent_at", serverReceived = "server_received_at", serverSent = "server_sent_at"
        }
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

    var closeCode: Int { task.closeCode.rawValue }

    func receive() async throws -> Message? {
        guard case .string(let text) = try await task.receive() else { return nil }
        return try? JSONDecoder().decode(Message.self, from: Data(text.utf8))
    }

    func setLobbyReady(_ ready: Bool) async throws {
        struct Readiness: Encodable {
            let type = "lobby_ready"
            let ready: Bool
        }
        let body = try JSONEncoder().encode(Readiness(ready: ready))
        try await task.send(.string(String(decoding: body, as: UTF8.self)))
    }

    func sendPlayback(_ frame: SiloRoomPlaybackFrame) async throws {
        let body = try JSONEncoder().encode(frame)
        try await task.send(.string(String(decoding: body, as: UTF8.self)))
    }

    func close() {
        task.cancel(with: .normalClosure, reason: nil)
        session.finishTasksAndInvalidate()
    }
}

struct SiloRoomTransportCommand: Decodable, Sendable {
    enum Action: String, Decodable, Sendable { case play, pause, seek }

    let id: String
    let sessionID: String?
    let selectionRevision: Int
    let action: Action
    let position: Double
    let executeAt: String
    let playbackState: SiloWatchTogetherRoom.Playback

    enum CodingKeys: String, CodingKey {
        case id = "command_id", sessionID = "session_id", selectionRevision = "selection_revision"
        case action, position = "position_seconds", executeAt = "execute_at", playbackState = "playback_state"
    }

    var date: Date? { SiloRoomClock.parse(executeAt) }
}

struct SiloRoomClock {
    private var sent: (wire: String, date: Date)?
    private(set) var offset: TimeInterval = 0

    mutating func request(at now: Date = Date()) -> String {
        let wire = now.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
        sent = (wire, now)
        return wire
    }

    mutating func receive(clientSent: String?, serverReceived: String?, serverSent: String?, at now: Date = Date()) {
        guard let sent, sent.wire == clientSent, let serverReceived = serverReceived.flatMap(Self.parse),
              let serverSent = serverSent.flatMap(Self.parse) else { return }
        let travel = now.timeIntervalSince(sent.date) - serverSent.timeIntervalSince(serverReceived)
        guard (0...3).contains(travel) else { return }
        offset = (serverReceived.timeIntervalSince(sent.date) + serverSent.timeIntervalSince(now)) / 2
        self.sent = nil
    }

    static func parse(_ value: String) -> Date? {
        (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(value))
            ?? (try? Date.ISO8601FormatStyle().parse(value))
    }
}

enum SiloRoomPlaybackFrame: Encodable, Sendable {
    case ping(String)
    case attach(String)
    case transport(SiloRoomTransportCommand.Action, position: Double, paused: Bool)
    case report(session: String, command: String, position: Double, paused: Bool, ready: Bool)

    private enum Keys: String, CodingKey {
        case type, action, clientSent = "client_sent_at", session = "session_id", command = "command_id"
        case position = "position_seconds", paused = "is_paused", ready = "is_ready"
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: Keys.self)
        switch self {
        case .ping(let timestamp):
            try values.encode("ping", forKey: .type)
            try values.encode(timestamp, forKey: .clientSent)
        case .attach(let session):
            try values.encode("attach_session", forKey: .type)
            try values.encode(session, forKey: .session)
        case .transport(let action, let position, let paused):
            try values.encode("transport_request", forKey: .type)
            try values.encode(action.rawValue, forKey: .action)
            try values.encode(position, forKey: .position)
            try values.encode(paused, forKey: .paused)
        case .report(let session, let command, let position, let paused, let ready):
            try values.encode("state_report", forKey: .type)
            try values.encode(session, forKey: .session)
            try values.encode(command, forKey: .command)
            try values.encode(position, forKey: .position)
            try values.encode(paused, forKey: .paused)
            if ready { try values.encode(true, forKey: .ready) }
        }
    }
}
