import Foundation

struct AchievementConfiguration: Decodable, Sendable {
    private let leaderboardEnabled: Bool?
    private let forcePrivacyMode: Bool?
    private let questsEnabled: Bool?
    private let friendsEnabled: Bool?
    private let friendsDisabledForMe: Bool?
    private let friendsSimpleMode: Bool?

    enum CodingKeys: String, CodingKey {
        case leaderboardEnabled = "LeaderboardEnabled", forcePrivacyMode = "ForcePrivacyMode"
        case questsEnabled = "QuestsEnabled"
        case friendsEnabled = "FriendsEnabled", friendsDisabledForMe = "FriendsDisabledForMe"
        case friendsSimpleMode = "FriendsSimpleMode"
    }

    var showsLeaderboard: Bool { leaderboardEnabled != false && forcePrivacyMode != true }
    var showsQuests: Bool { questsEnabled != false }
    var showsServerStats: Bool { forcePrivacyMode != true }
    var showsPublicProfiles: Bool { forcePrivacyMode != true }
    var showsFriends: Bool { friendsEnabled != false && friendsDisabledForMe != true }
    var friendsAreSimple: Bool { friendsSimpleMode == true }
}

struct AchievementFriendsShortcuts {
    static let storageKey = "achievementFriendsShortcuts"
    private var accountIDs: Set<String>

    init(data: Data) {
        accountIDs = (try? JSONDecoder().decode(Set<String>.self, from: data)) ?? []
    }

    var data: Data { (try? JSONEncoder().encode(accountIDs)) ?? Data() }

    func showsShortcut(for accountID: String) -> Bool { accountIDs.contains(accountID) }

    mutating func set(_ shown: Bool, for accountID: String) {
        if shown { accountIDs.insert(accountID) } else { accountIDs.remove(accountID) }
    }
}

struct AchievementFriendRequest: Decodable, Equatable, Identifiable, Sendable {
    let userID: String
    let name: String
    var id: String { Self.key(for: userID) }

    enum CodingKeys: String, CodingKey {
        case userID = "UserId", userName = "UserName", lowerUserID = "userId", lowerUserName = "userName"
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        userID = try values.decodeIfPresent(String.self, forKey: .userID) ?? values.decode(String.self, forKey: .lowerUserID)
        name = try (values.decodeIfPresent(String.self, forKey: .userName) ?? values.decode(String.self, forKey: .lowerUserName))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.isValid(userID), !name.isEmpty else {
            throw DecodingError.dataCorruptedError(forKey: .userID, in: values, debugDescription: "Invalid friend identity.")
        }
    }

    static func key(for userID: String) -> String {
        userID.replacingOccurrences(of: "-", with: "").lowercased()
    }

    static func isValid(_ userID: String) -> Bool {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_")
        return !key(for: userID).isEmpty && userID.unicodeScalars.allSatisfy(allowed.contains)
    }
}

enum AchievementFriendRemoval: Sendable {
    case decline(AchievementFriendRequest), cancel(AchievementFriendRequest), remove(AchievementFriendRequest)

    var person: AchievementFriendRequest {
        switch self {
        case .decline(let person), .cancel(let person), .remove(let person): person
        }
    }
}

struct AchievementFriend: Decodable, Identifiable, Sendable {
    struct Media: Decodable, Sendable {
        let id: String?
        let name: String
        let series: String?

        enum CodingKeys: String, CodingKey { case id = "Id", name = "Name", series = "SeriesName" }

        var title: String? {
            let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { return nil }
            if let series = series?.trimmingCharacters(in: .whitespacesAndNewlines), !series.isEmpty {
                return "\(series) · \(name)"
            }
            return name
        }
    }

    let person: AchievementFriendRequest
    let online: Bool
    let nowPlaying: Media?
    let lastWatched: Media?
    let lastSeen: Date?
    var id: String { person.id }

    enum CodingKeys: String, CodingKey {
        case online = "Online", nowPlaying = "NowPlaying", lastWatched = "LastWatched", lastSeen = "LastSeen"
    }

    init(from decoder: Decoder) throws {
        person = try AchievementFriendRequest(from: decoder)
        let values = try decoder.container(keyedBy: CodingKeys.self)
        online = (try? values.decode(Bool.self, forKey: .online)) ?? false
        nowPlaying = online ? try? values.decode(Media.self, forKey: .nowPlaying) : nil
        lastWatched = online ? nil : try? values.decode(Media.self, forKey: .lastWatched)
        if let timestamp = try? values.decode(String.self, forKey: .lastSeen) {
            lastSeen = try? Date.ISO8601FormatStyle(includingFractionalSeconds: timestamp.contains(".")).parse(timestamp)
        } else {
            lastSeen = nil
        }
    }
}

struct AchievementFriendsList: Decodable, Sendable {
    var friends: [AchievementFriend]
    var incoming: [AchievementFriendRequest]
    var outgoing: [AchievementFriendRequest]
    var simpleMode: Bool
    private var ambiguousUserIDs: Set<String> = []
    private let hasCompleteRelationships: Bool
    var relatedUserIDs: Set<String> {
        Set(friends.map(\.id)).union(incoming.map(\.id)).union(outgoing.map(\.id))
    }

    enum CodingKeys: String, CodingKey {
        case friends = "Friends", incoming = "Incoming", outgoing = "Outgoing", simpleMode = "SimpleMode"
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let friendRows = try values.decode([AchievementDecodedRow<AchievementFriend>].self, forKey: .friends)
        let incomingRows = try? values.decode([AchievementDecodedRow<AchievementFriendRequest>].self, forKey: .incoming)
        let outgoingRows = try? values.decode([AchievementDecodedRow<AchievementFriendRequest>].self, forKey: .outgoing)
        friends = friendRows.compactMap(\.value)
        incoming = incomingRows?.compactMap(\.value) ?? []
        outgoing = outgoingRows?.compactMap(\.value) ?? []
        simpleMode = (try? values.decode(Bool.self, forKey: .simpleMode)) ?? false
        hasCompleteRelationships = friendRows.count == friends.count
            && incomingRows?.count == incoming.count && outgoingRows?.count == outgoing.count
        let accepted = Set(friends.map(\.id))
        let received = Set(incoming.map(\.id))
        let sent = Set(outgoing.map(\.id))
        ambiguousUserIDs = accepted.intersection(received.union(sent)).union(received.intersection(sent))
    }

    var groupCandidates: [AchievementFriendRequest] {
        guard hasCompleteRelationships else { return [] }
        return friends.map(\.person).filter { !ambiguousUserIDs.contains($0.id) }
    }

    func confirms(_ removal: AchievementFriendRemoval) -> Bool {
        guard hasCompleteRelationships, !simpleMode, !ambiguousUserIDs.contains(removal.person.id) else { return false }
        switch removal {
        case .decline(let person): return incoming.contains(person)
        case .cancel(let person): return outgoing.contains(person)
        case .remove(let person): return friends.contains { $0.person == person }
        }
    }

    func confirmsRemoval(of person: AchievementFriendRequest) -> Bool {
        hasCompleteRelationships && !simpleMode && !relatedUserIDs.contains(person.id)
    }

    mutating func scope(to userID: String, simpleMode: Bool = false) {
        let viewer = AchievementFriendRequest.key(for: userID)
        var acceptedIDs = Set([viewer])
        friends = friends.filter { acceptedIDs.insert($0.id).inserted }
        self.simpleMode = self.simpleMode || simpleMode
        var incomingIDs = acceptedIDs
        var outgoingIDs = acceptedIDs
        incoming = self.simpleMode ? [] : incoming.filter { incomingIDs.insert($0.id).inserted }
        outgoing = self.simpleMode ? [] : outgoing.filter { outgoingIDs.insert($0.id).inserted }
    }
}

struct AchievementPublicFriendProfile: Decodable, Sendable {
    let userID: String
    let customTitle: String?
    let unlocked: Int?
    let total: Int?
    let completion: Double?
    let score: Int?
    let bestWatchStreak: Int?
    let equipped: [AchievementBadge]

    enum CodingKeys: String, CodingKey {
        case userID = "UserId", customTitle = "CustomTitle", unlocked = "Unlocked", total = "Total"
        case completion = "Percentage", score = "Score", bestWatchStreak = "BestWatchStreak", equipped = "Equipped"
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        userID = try values.decode(String.self, forKey: .userID)
        guard AchievementDirectoryPerson.isValid(userID) else {
            throw DecodingError.dataCorruptedError(forKey: .userID, in: values, debugDescription: "Invalid public profile identity.")
        }
        let title = (try? values.decode(String.self, forKey: .customTitle))?.trimmingCharacters(in: .whitespacesAndNewlines)
        customTitle = title?.isEmpty == false ? title : nil
        func count(_ key: CodingKeys) -> Int? {
            guard let value = try? values.decode(Int.self, forKey: key), value >= 0 else { return nil }
            return value
        }
        unlocked = count(.unlocked)
        total = count(.total)
        score = count(.score)
        bestWatchStreak = count(.bestWatchStreak)
        if let percent = try? values.decode(Double.self, forKey: .completion), (0...100).contains(percent) {
            completion = percent / 100
        } else {
            completion = nil
        }
        let previews = (try? values.decode([AchievementDecodedRow<AchievementBadge>].self, forKey: .equipped)) ?? []
        equipped = previews.compactMap(\.value).filter { !$0.title.isEmpty && !$0.isSecret }
    }

    func matches(_ target: String) -> Bool {
        AchievementFriendRequest.key(for: userID) == AchievementFriendRequest.key(for: target)
    }
}

struct AchievementMessageThreadList: Decodable, Sendable {
    let threads: [AchievementMessageThread]
    let isComplete: Bool
    let canLocateDirects: Bool

    private enum CodingKeys: String, CodingKey { case threads = "Threads" }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let entries = try values.decode([AchievementDecodedRow<AchievementMessageThread>].self, forKey: .threads)
        var seen = Set<String>()
        threads = entries.compactMap(\.value).filter { seen.insert($0.id).inserted }
        isComplete = threads.count == entries.count
        canLocateDirects = isComplete && threads.allSatisfy { $0.kind != .dm || $0.directPartnerID != nil }
    }
}

struct AchievementMessageThread: Decodable, Identifiable, Sendable {
    enum Kind: String, Decodable, Sendable { case dm, group }

    let id: String
    let kind: Kind
    let title: String?
    let participantIDs: [String]
    let knowsParticipants: Bool
    let directPartnerID: String?
    let lastMessage: String
    let lastFromMe: Bool
    let lastAt: Date?
    let unreadCount: Int
    let hasAttachment: Bool
    let hasItem: Bool

    private struct Participant: Decodable { let userId: String }
    private enum CodingKeys: String, CodingKey {
        case id = "conversationId", kind = "type", title, participants, otherUserId
        case lastMessage, lastFromMe, lastAt, unreadCount, hasAttachment, hasItem
    }

    init(clearedHistoryOf thread: Self) {
        id = thread.id
        kind = thread.kind
        title = thread.title
        participantIDs = thread.participantIDs
        knowsParticipants = thread.knowsParticipants
        directPartnerID = thread.directPartnerID
        lastMessage = ""
        lastFromMe = false
        lastAt = nil
        unreadCount = 0
        hasAttachment = false
        hasItem = false
    }

    init(emptyDirectID: String, partner: String) {
        id = emptyDirectID
        kind = .dm
        title = nil
        participantIDs = [partner]
        knowsParticipants = true
        directPartnerID = partner
        lastMessage = ""
        lastFromMe = false
        lastAt = nil
        unreadCount = 0
        hasAttachment = false
        hasItem = false
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let rawID = try values.decode(String.self, forKey: .id)
        guard AchievementDirectoryPerson.isValid(rawID) else {
            throw DecodingError.dataCorruptedError(forKey: .id, in: values, debugDescription: "Invalid conversation ID.")
        }
        id = rawID
        kind = try values.decode(Kind.self, forKey: .kind)
        let groupTitle = (try? values.decode(String.self, forKey: .title))?.trimmingCharacters(in: .whitespacesAndNewlines)
        title = groupTitle?.isEmpty == false ? groupTitle : nil
        let entries = try? values.decode([AchievementDecodedRow<Participant>].self, forKey: .participants)
        let valid = entries?.compactMap(\.value).map(\.userId).filter(AchievementDirectoryPerson.isValid) ?? []
        var seen = Set<String>()
        participantIDs = valid.map(AchievementFriendRequest.key(for:)).filter { seen.insert($0).inserted }
        knowsParticipants = entries?.count == valid.count
        let partner = (try? values.decode(String.self, forKey: .otherUserId)).map(AchievementFriendRequest.key(for:))
        directPartnerID = kind == .dm && knowsParticipants && participantIDs.count == 1 && participantIDs.first == partner ? partner : nil
        lastMessage = (try? values.decode(String.self, forKey: .lastMessage)) ?? ""
        lastFromMe = (try? values.decode(Bool.self, forKey: .lastFromMe)) ?? false
        if let timestamp = try? values.decode(String.self, forKey: .lastAt) {
            lastAt = try? Date.ISO8601FormatStyle(includingFractionalSeconds: timestamp.contains(".")).parse(timestamp)
        } else {
            lastAt = nil
        }
        unreadCount = max((try? values.decode(Int.self, forKey: .unreadCount)) ?? 0, 0)
        hasAttachment = (try? values.decode(Bool.self, forKey: .hasAttachment)) ?? false
        hasItem = (try? values.decode(Bool.self, forKey: .hasItem)) ?? false
    }
}

enum AchievementGroupLeaveConsequence: Equatable, Sendable {
    case ordinary, ownerRemainsRecorded, losesAdminRole, dissolves
}

struct AchievementMessageConversation: Decodable, Sendable {
    let id: String
    let type: AchievementMessageThread.Kind
    let title: String?
    let participantIds: [String]
    let createdByUserId: String?
    let adminIds: [String]?

    func leaveConsequence(for userID: String) -> AchievementGroupLeaveConsequence? {
        let viewer = AchievementFriendRequest.key(for: userID)
        let participants = Set(participantIds.map(AchievementFriendRequest.key(for:)))
        guard type == .group, participants.contains(viewer) else { return nil }
        if participants.count <= 2 { return .dissolves }
        if createdByUserId.map(AchievementFriendRequest.key(for:)) == viewer { return .ownerRemainsRecorded }
        if adminIds?.contains(where: { AchievementFriendRequest.key(for: $0) == viewer }) == true { return .losesAdminRole }
        return .ordinary
    }

    func canRemoveMember(_ target: String, by viewer: String) -> Bool {
        guard type == .group, let owner = createdByUserId.map(AchievementFriendRequest.key(for:)) else { return false }
        let viewer = AchievementFriendRequest.key(for: viewer)
        let target = AchievementFriendRequest.key(for: target)
        let participants = Set(participantIds.map(AchievementFriendRequest.key(for:)))
        let admins = Set((adminIds ?? []).map(AchievementFriendRequest.key(for:)))
        guard viewer != target, owner != target, participants.contains(viewer), participants.contains(target) else { return false }
        return viewer == owner || (admins.contains(viewer) && !admins.contains(target))
    }

    func matches(_ thread: AchievementMessageThread, viewer: String) -> Bool {
        let viewer = AchievementFriendRequest.key(for: viewer)
        let members = Set(participantIds.map(AchievementFriendRequest.key(for:)))
        return id == thread.id && type == thread.kind && members.contains(viewer)
            && thread.knowsParticipants && members.subtracting([viewer]) == Set(thread.participantIDs)
    }
}

struct AchievementConversationMessages: Decodable, Sendable {
    let messages: [AchievementConversationMessage]
    let serverCount: Int

    private enum CodingKeys: String, CodingKey { case messages = "Messages" }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let entries = try values.decode([AchievementDecodedRow<AchievementConversationMessage>].self, forKey: .messages)
        serverCount = entries.count
        var seen = Set<String>()
        messages = entries.compactMap(\.value).filter { seen.insert($0.id).inserted }
    }

    func confirmsRemoval(of original: AchievementConversationMessage, previous: Self, limit: Int) -> Bool {
        guard serverCount == messages.count, serverCount <= limit,
              messages.allSatisfy({ $0.threadID == original.threadID }),
              !messages.contains(where: { $0.id == original.id }) else { return false }
        if serverCount < limit { return true }

        // A full page is the appended history's latest suffix. An earlier surviving
        // row proves the original could not simply have fallen off that page.
        guard previous.serverCount == previous.messages.count,
              previous.messages.allSatisfy({ $0.threadID == original.threadID }),
              let originalIndex = previous.messages.firstIndex(where: { $0.matchesHistorySnapshot(original) }) else {
            return false
        }
        let remainingIDs = Set(messages.map(\.id))
        return previous.messages[..<originalIndex].contains { remainingIDs.contains($0.id) }
    }
}

struct AchievementConversationMessage: Decodable, Identifiable, Sendable {
    let id: String
    let threadID: String
    let senderID: String
    let text: String
    let sentAt: Date?
    let editedAt: Date?
    let hasBeenSeen: Bool
    let attachmentID: String?
    private let receivedAttachmentID: String?
    private let recommendedItemID: String?

    var hasRecommendation: Bool { recommendedItemID?.isEmpty == false }
    var hasAttachment: Bool { receivedAttachmentID?.isEmpty == false }

    private enum CodingKeys: String, CodingKey {
        case id, threadID = "conversationId", senderID = "fromUserId", text, sentAt, editedAt, attachmentId, itemId, readAt, readBy
    }

    private struct ReaderKey: CodingKey {
        let stringValue: String
        var intValue: Int? { nil }
        init?(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { return nil }
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(String.self, forKey: .id)
        threadID = try values.decode(String.self, forKey: .threadID)
        guard AchievementDirectoryPerson.isValid(id), AchievementDirectoryPerson.isValid(threadID) else {
            throw DecodingError.dataCorruptedError(forKey: .id, in: values, debugDescription: "Invalid message or conversation ID.")
        }
        let sender = AchievementFriendRequest.key(for: (try? values.decode(String.self, forKey: .senderID)) ?? "")
        senderID = sender
        text = (try? values.decode(String.self, forKey: .text)) ?? ""
        sentAt = Self.timestamp(.sentAt, in: values)
        editedAt = Self.timestamp(.editedAt, in: values)
        let readers = (try? values.nestedContainer(keyedBy: ReaderKey.self, forKey: .readBy))?.allKeys ?? []
        hasBeenSeen = Self.timestamp(.readAt, in: values) != nil || readers.contains {
            AchievementFriendRequest.isValid($0.stringValue) && AchievementFriendRequest.key(for: $0.stringValue) != sender
        }
        let attachment = try? values.decode(String.self, forKey: .attachmentId)
        receivedAttachmentID = attachment
        attachmentID = attachment.flatMap { AchievementChatPhoto.isValidAttachmentID($0) ? $0 : nil }
        recommendedItemID = try? values.decode(String.self, forKey: .itemId)
    }

    func canDelete(viewer: String) -> Bool {
        !senderID.isEmpty && senderID == AchievementFriendRequest.key(for: viewer)
    }

    func canEdit(viewer: String, now: Date) -> Bool {
        guard canDelete(viewer: viewer), !text.isEmpty,
              let sentAt, sentAt <= now else { return false }
        return now.timeIntervalSince(sentAt) < 86_400
    }

    func matchesHistorySnapshot(_ original: Self) -> Bool {
        matchesHistoryIdentity(original) && text == original.text && editedAt == original.editedAt
    }

    func confirmsEdit(of original: Self, text expected: String) -> Bool {
        guard matchesHistoryIdentity(original), text == expected, let editedAt, let sentAt, editedAt >= sentAt else { return false }
        return original.editedAt.map { editedAt > $0 } ?? true
    }

    private func matchesHistoryIdentity(_ original: Self) -> Bool {
        id == original.id && threadID == original.threadID && senderID == original.senderID && sentAt == original.sentAt
            && receivedAttachmentID == original.receivedAttachmentID && recommendedItemID == original.recommendedItemID
    }

    private static func timestamp(_ key: CodingKeys, in values: KeyedDecodingContainer<CodingKeys>) -> Date? {
        guard let timestamp = try? values.decode(String.self, forKey: key) else { return nil }
        return try? Date.ISO8601FormatStyle(includingFractionalSeconds: timestamp.contains(".")).parse(timestamp)
    }
}

struct AchievementDirectoryPerson: Decodable, Equatable, Identifiable, Sendable {
    let userID: String
    let name: String
    var id: String { AchievementFriendRequest.key(for: userID) }

    enum CodingKeys: String, CodingKey { case userID = "Id", name = "Name" }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        userID = try values.decode(String.self, forKey: .userID)
        name = try values.decode(String.self, forKey: .name).trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.isValid(userID), !name.isEmpty else {
            throw DecodingError.dataCorruptedError(forKey: .userID, in: values, debugDescription: "Invalid directory identity.")
        }
    }

    static func isValid(_ userID: String) -> Bool {
        if UUID(uuidString: userID) != nil { return true }
        let hex = CharacterSet(charactersIn: "0123456789abcdefABCDEF")
        return userID.utf8.count == 32 && userID.unicodeScalars.allSatisfy(hex.contains)
    }
}

struct AchievementFriendDirectory: Decodable, Sendable {
    let people: [AchievementDirectoryPerson]

    init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer()
        let entries = try value.decode([AchievementDecodedRow<AchievementDirectoryPerson>].self)
        var seen = Set<String>()
        people = entries.compactMap(\.value).filter { seen.insert($0.id).inserted }
    }

    func candidates(matching text: String, relationships: AchievementFriendsList?, viewer: String) -> [AchievementDirectoryPerson] {
        guard let relationships, !relationships.simpleMode else { return [] }
        let excluded = relationships.relatedUserIDs.union([AchievementFriendRequest.key(for: viewer)])
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return Array(people.lazy.filter {
            !excluded.contains($0.id) && (query.isEmpty || $0.name.localizedCaseInsensitiveContains(query))
        }.prefix(50))
    }
}

enum AchievementPowerUp: String, CaseIterable, Decodable, Sendable {
    case xpBoost = "XpBoost", doubleCredit = "DoubleCredit", streakFreeze = "StreakFreeze"

    // PowerUpDefinitions and ShopService enforce these limits server-side.
    var capacity: Int { self == .streakFreeze ? 1 : 20 }
    var supportsManualActivation: Bool { self != .streakFreeze }

    init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer()
        if let name = try? value.decode(String.self),
           let type = Self.allCases.first(where: { $0.rawValue.caseInsensitiveCompare(name) == .orderedSame }) {
            self = type
        } else if let ordinal = try? value.decode(Int.self), Self.allCases.indices.contains(ordinal) {
            self = Self.allCases[ordinal]
        } else {
            throw DecodingError.dataCorruptedError(in: value, debugDescription: "Unknown achievement power-up type.")
        }
    }
}

struct AchievementShopItem: Decodable, Equatable, Identifiable, Sendable {
    let id: String
    let type: AchievementPowerUp
    let bundleSize: Int
    let price: Int

    enum CodingKeys: String, CodingKey { case id = "Id", type = "Type", bundleSize = "BundleSize", price = "PriceScore" }
}

struct AchievementShopCatalog: Decodable, Sendable {
    let items: [AchievementShopItem]

    enum CodingKeys: String, CodingKey { case items = "PowerUps" }

    init(from decoder: Decoder) throws {
        let data = try decoder.container(keyedBy: CodingKeys.self)
        let entries = (try? data.decode([AchievementDecodedRow<AchievementShopItem>].self, forKey: .items)) ?? []
        var seen = Set<String>()
        items = entries.compactMap(\.value).filter {
            !$0.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.bundleSize > 0 && $0.price >= 0
                && seen.insert($0.id).inserted
        }
    }
}

struct AchievementPowerUpInventory: Decodable, Sendable {
    struct Slot: Decodable, Identifiable, Sendable {
        let type: AchievementPowerUp
        var count: Int
        let active: Bool
        let activeUntil: Date?
        var id: AchievementPowerUp { type }

        enum CodingKeys: String, CodingKey { case type = "Type", count = "Count", active = "Active", activeUntil = "ActiveUntil" }

        init(from decoder: Decoder) throws {
            let data = try decoder.container(keyedBy: CodingKeys.self)
            type = try data.decode(AchievementPowerUp.self, forKey: .type)
            count = try data.decode(Int.self, forKey: .count)
            active = (try? data.decode(Bool.self, forKey: .active)) ?? false
            let timestamp = data.text(.activeUntil)
            activeUntil = try? Date.ISO8601FormatStyle(includingFractionalSeconds: timestamp.contains(".")).parse(timestamp)
        }

        func isInEffect(at date: Date) -> Bool {
            guard active else { return false }
            if type == .xpBoost, let activeUntil { return activeUntil > date }
            return true
        }
    }

    private(set) var balance: Int
    private(set) var slots: [Slot]

    enum CodingKeys: String, CodingKey { case balance = "ScoreBank", slots = "Inventory" }

    init(from decoder: Decoder) throws {
        let data = try decoder.container(keyedBy: CodingKeys.self)
        balance = try data.decode(Int.self, forKey: .balance)
        guard balance >= 0 else {
            throw DecodingError.dataCorruptedError(forKey: .balance, in: data, debugDescription: "Invalid score bank.")
        }
        slots = (try? data.decode(AchievementPowerUpRows.self, forKey: .slots).slots) ?? []
    }

    func held(_ type: AchievementPowerUp) -> Int? { slots.first { $0.type == type }?.count }

    mutating func accept(_ receipt: AchievementShopPurchaseReceipt, for type: AchievementPowerUp) {
        balance = receipt.balance
        if let index = slots.firstIndex(where: { $0.type == type }) { slots[index].count = receipt.inventoryAfter }
    }

    mutating func accept(_ receipt: AchievementPowerUpActivationReceipt) {
        for slot in receipt.slots {
            if let index = slots.firstIndex(where: { $0.type == slot.type }) { slots[index] = slot }
            else { slots.append(slot) }
        }
    }
}

struct AchievementPowerUpActivationReceipt: Decodable, Sendable {
    let slots: [AchievementPowerUpInventory.Slot]

    enum CodingKeys: String, CodingKey { case slots = "Inventory" }

    init(from decoder: Decoder) throws {
        let data = try decoder.container(keyedBy: CodingKeys.self)
        slots = try data.decode(AchievementPowerUpRows.self, forKey: .slots).slots
        guard !slots.isEmpty else {
            throw DecodingError.dataCorruptedError(forKey: .slots, in: data, debugDescription: "Missing power-up inventory.")
        }
    }
}

private struct AchievementPowerUpRows: Decodable {
    let slots: [AchievementPowerUpInventory.Slot]

    init(from decoder: Decoder) throws {
        let entries = try [AchievementDecodedRow<AchievementPowerUpInventory.Slot>](from: decoder)
        var seen = Set<AchievementPowerUp>()
        slots = entries.compactMap(\.value).filter { $0.count >= 0 && seen.insert($0.type).inserted }
    }
}

struct AchievementShopPurchaseReceipt: Decodable, Sendable {
    let balance: Int
    let inventoryAfter: Int

    enum CodingKeys: String, CodingKey {
        case success = "Success", balance = "ScoreBalanceAfter", inventoryAfter = "PowerUpInventoryAfter"
    }

    init(from decoder: Decoder) throws {
        let data = try decoder.container(keyedBy: CodingKeys.self)
        balance = try data.decode(Int.self, forKey: .balance)
        inventoryAfter = try data.decode(Int.self, forKey: .inventoryAfter)
        guard try data.decode(Bool.self, forKey: .success), balance >= 0, inventoryAfter >= 0 else {
            throw DecodingError.dataCorruptedError(forKey: .success, in: data, debugDescription: "Unconfirmed shop purchase.")
        }
    }
}

private struct AchievementDecodedRow<Value: Decodable>: Decodable {
    let value: Value?

    init(from decoder: Decoder) { value = try? Value(from: decoder) }
}

struct AchievementStatCounters: Decodable, Sendable {
    let values: [String: Int]

    private struct Key: CodingKey {
        let stringValue: String
        var intValue: Int? { nil }
        init(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { return nil }
    }

    init(from decoder: Decoder) throws {
        let data = try decoder.container(keyedBy: Key.self)
        values = Dictionary(uniqueKeysWithValues: data.allKeys.compactMap { key in
            let decimal = try? data.decode(Double.self, forKey: key)
            let count = (try? data.decode(Int.self, forKey: key)) ?? decimal.flatMap { Int(exactly: $0.rounded()) }
            guard let count, count >= 0 else { return nil }
            return (key.stringValue, count)
        })
    }
}

struct AchievementServerStats: Decodable, Sendable {
    let users: Int?
    let badgesUnlocked: Int?
    let itemsWatched: Int?
    let moviesWatched: Int?
    let seriesCompleted: Int?
    let score: Int?
    let mostCommonBadge: String

    enum CodingKeys: String, CodingKey {
        case users = "TotalUsers", badgesUnlocked = "TotalBadgesUnlocked", itemsWatched = "TotalItemsWatched"
        case moviesWatched = "TotalMoviesWatched", seriesCompleted = "TotalSeriesCompleted"
        case score = "TotalAchievementScore", mostCommonBadge = "MostCommonBadge"
    }

    init(from decoder: Decoder) throws {
        let data = try decoder.container(keyedBy: CodingKeys.self)
        users = data.optionalCount(.users)
        badgesUnlocked = data.optionalCount(.badgesUnlocked)
        itemsWatched = data.optionalCount(.itemsWatched)
        moviesWatched = data.optionalCount(.moviesWatched)
        seriesCompleted = data.optionalCount(.seriesCompleted)
        score = data.optionalCount(.score)
        mostCommonBadge = data.text(.mostCommonBadge).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var isEmpty: Bool {
        mostCommonBadge.isEmpty && [users, badgesUnlocked, itemsWatched, moviesWatched, seriesCompleted, score].allSatisfy { $0 == nil }
    }
}

struct AchievementStats: Sendable {
    enum Record: String, CaseIterable, Sendable {
        case totalItemsWatched = "TotalItemsWatched", moviesWatched = "MoviesWatched", seriesCompleted = "SeriesCompleted"
        case totalHoursWatched = "TotalHoursWatched", daysWatched = "DaysWatched", rewatchCount = "RewatchCount"
        case bestWatchStreak = "BestWatchStreak", bestLoginStreak = "BestLoginStreak"
        case maxEpisodesInSingleDay = "MaxEpisodesInSingleDay", maxMoviesInSingleDay = "MaxMoviesInSingleDay"
        case longestItemMinutes = "LongestItemMinutes", bestComboCount = "BestComboCount"
        case lateNightSessions = "LateNightSessions", earlyMorningSessions = "EarlyMorningSessions"
        case weekendSessions = "WeekendSessions", daysLoggedIn = "DaysLoggedIn"
        case uniqueLibrariesVisited = "UniqueLibrariesVisited", uniqueGenresWatched = "UniqueGenresWatched"
        case uniqueDecadesWatched = "UniqueDecadesWatched", uniqueCountriesWatched = "UniqueCountriesWatched"
        case uniqueLanguagesWatched = "UniqueLanguagesWatched"
    }

    struct Hour: Identifiable {
        let hour: Int
        let activity: Int
        var id: Int { hour }
    }

    let records: [Record: Int]
    let watchClock: [Int: Int]
    let server: AchievementServerStats?

    init(records: AchievementStatCounters? = nil, watchClock: AchievementStatCounters? = nil, server: AchievementServerStats? = nil) {
        self.records = Dictionary(uniqueKeysWithValues: Record.allCases.compactMap { key in
            records?.values[key.rawValue].map { (key, $0) }
        })
        self.watchClock = Dictionary(uniqueKeysWithValues: (0..<24).compactMap { hour in
            watchClock?.values[String(hour)].map { (hour, $0) }
        })
        self.server = server?.isEmpty == false ? server : nil
    }

    var hours: [Hour] { (0..<24).map { Hour(hour: $0, activity: watchClock[$0] ?? 0) } }
    var showsWatchClock: Bool { watchClock.values.contains { $0 > 0 } }
    var isEmpty: Bool { records.isEmpty && !showsWatchClock && server == nil }
}

struct AchievementQuest: Decodable, Identifiable, Sendable {
    let id: String
    let title: String
    let description: String
    let icon: String
    let reward: Int
    let target: Int
    let current: Int
    let completed: Bool

    enum CodingKeys: String, CodingKey {
        case id = "Id", title = "Title", description = "Description", icon = "Icon"
        case reward = "Reward", target = "Target", current = "Current", completed = "Completed"
    }

    init(from decoder: Decoder) throws {
        let data = try decoder.container(keyedBy: CodingKeys.self)
        id = data.text(.id)
        title = data.text(.title)
        description = data.text(.description)
        icon = data.text(.icon)
        reward = data.count(.reward)
        target = data.count(.target)
        current = data.count(.current)
        completed = (try? data.decode(Bool.self, forKey: .completed)) ?? false
    }

    var progress: Double { completed ? 1 : achievementProgress(current, target: target) }

    var symbol: String {
        if completed { return "checkmark.circle.fill" }
        switch icon {
        case "play_circle", "play_circle_filled": return "play.circle"
        case "schedule", "timer": return "clock"
        default: return achievementSymbol(icon, fallback: "target")
        }
    }
}

enum AchievementQuestPeriod: String, CaseIterable, Identifiable, Sendable {
    case daily, weekly

    var id: Self { self }
}

struct AchievementQuests: Decodable, Sendable {
    private(set) var daily: [AchievementQuest]
    private(set) var weekly: [AchievementQuest]
    private var allowances: [AchievementQuestPeriod: Int] = [:]

    enum CodingKeys: String, CodingKey {
        case daily = "Daily", weekly = "Weekly"
        case dailyAllowance = "DailyRerollsRemaining", weeklyAllowance = "WeeklyRerollsRemaining"
    }

    init(from decoder: Decoder) throws {
        let data = try decoder.container(keyedBy: CodingKeys.self)
        daily = (try? data.decode(AchievementQuestRows.self, forKey: .daily).quests) ?? []
        weekly = (try? data.decode(AchievementQuestRows.self, forKey: .weekly).quests) ?? []
        if data.number(.dailyAllowance) != nil { allowances[.daily] = data.count(.dailyAllowance) }
        if data.number(.weeklyAllowance) != nil { allowances[.weekly] = data.count(.weeklyAllowance) }
    }

    var isEmpty: Bool { daily.isEmpty && weekly.isEmpty }
    var completedCount: Int { daily.filter(\.completed).count + weekly.filter(\.completed).count }

    func quests(for period: AchievementQuestPeriod) -> [AchievementQuest] {
        switch period {
        case .daily: daily
        case .weekly: weekly
        }
    }

    func rerollsRemaining(for period: AchievementQuestPeriod) -> Int? { allowances[period] }

    mutating func replace(_ period: AchievementQuestPeriod, with response: AchievementQuestRerollReply) {
        switch period {
        case .daily: daily = response.quests
        case .weekly: weekly = response.quests
        }
        allowances[period] = response.rerollsRemaining
    }

    mutating func markUsed(_ period: AchievementQuestPeriod) { allowances[period] = 0 }
}

struct AchievementQuestRerollReply: Decodable, Sendable {
    let quests: [AchievementQuest]
    let rerollsRemaining: Int

    enum CodingKeys: String, CodingKey { case quests = "Quests", rerollsRemaining = "RerollsRemaining" }

    init(from decoder: Decoder) throws {
        let data = try decoder.container(keyedBy: CodingKeys.self)
        quests = try data.decode(AchievementQuestRows.self, forKey: .quests).quests
        rerollsRemaining = data.count(.rerollsRemaining)
    }
}

private struct AchievementQuestRows: Decodable {
    let quests: [AchievementQuest]

    init(from decoder: Decoder) throws {
        let entries = try [AchievementDecodedRow<AchievementQuest>](from: decoder)
        var seen = Set<String>()
        quests = entries.compactMap(\.value).filter { !$0.id.isEmpty && !$0.title.isEmpty && seen.insert($0.id).inserted }
        if !entries.isEmpty, quests.isEmpty {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "No valid quest rows."))
        }
    }
}

struct AchievementSummary: Decodable, Sendable {
    let unlocked: Int
    let total: Int
    let score: Int
    let currentWatchStreak: Int
    let bestWatchStreak: Int
    let percentage: Double

    enum CodingKeys: String, CodingKey {
        case unlocked = "Unlocked", total = "Total", score = "Score", percentage = "Percentage"
        case currentWatchStreak = "CurrentWatchStreak", bestWatchStreak = "BestWatchStreak"
    }

    init(from decoder: Decoder) throws {
        let data = try decoder.container(keyedBy: CodingKeys.self)
        unlocked = data.count(.unlocked)
        total = data.count(.total)
        score = data.count(.score)
        currentWatchStreak = data.count(.currentWatchStreak)
        bestWatchStreak = data.count(.bestWatchStreak)
        percentage = data.number(.percentage) ?? (total > 0 ? 100 * Double(unlocked) / Double(total) : 0)
    }

    var progress: Double { achievementFraction(percentage / 100) }
}

struct AchievementRank: Decodable, Sendable {
    struct Tier: Decodable, Sendable {
        let name: String
        let minimumScore: Int

        enum CodingKeys: String, CodingKey { case name = "Name", minimumScore = "MinScore" }

        init(from decoder: Decoder) throws {
            let data = try decoder.container(keyedBy: CodingKeys.self)
            name = data.text(.name)
            minimumScore = data.count(.minimumScore)
        }
    }

    let score: Int
    let tier: Tier?
    let nextTier: Tier?
    let progress: Double

    enum CodingKeys: String, CodingKey {
        case score = "Score", tier = "Tier", nextTier = "NextTier", progressToNext = "ProgressToNext"
    }

    init(from decoder: Decoder) throws {
        let data = try decoder.container(keyedBy: CodingKeys.self)
        score = data.count(.score)
        tier = try? data.decode(Tier.self, forKey: .tier)
        nextTier = try? data.decode(Tier.self, forKey: .nextTier)
        progress = achievementFraction((data.number(.progressToNext) ?? (nextTier == nil ? 100 : 0)) / 100)
    }

    var remainingPoints: Int? { nextTier.map { max(0, $0.minimumScore - score) } }
}

struct AchievementBadge: Decodable, Identifiable, Sendable {
    let id: String
    let title: String
    let description: String
    let icon: String
    let category: String
    let rarity: String
    let unlocked: Bool
    let unlockedAt: Date?
    let currentValue: Int
    let targetValue: Int

    enum CodingKeys: String, CodingKey {
        case id = "Id", title = "Title", description = "Description", icon = "Icon", category = "Category", rarity = "Rarity"
        case unlocked = "Unlocked", unlockedAt = "UnlockedAt", currentValue = "CurrentValue", targetValue = "TargetValue"
    }

    init(from decoder: Decoder) throws {
        let data = try decoder.container(keyedBy: CodingKeys.self)
        id = data.text(.id)
        title = data.text(.title)
        description = data.text(.description)
        icon = data.text(.icon)
        category = data.text(.category)
        rarity = data.text(.rarity)
        currentValue = data.count(.currentValue)
        targetValue = data.count(.targetValue)
        unlocked = (try? data.decode(Bool.self, forKey: .unlocked)) ?? false
        let timestamp = data.text(.unlockedAt)
        unlockedAt = try? Date.ISO8601FormatStyle(includingFractionalSeconds: timestamp.contains(".")).parse(timestamp)
    }

    var isSecret: Bool { !unlocked && title.trimmingCharacters(in: .whitespacesAndNewlines) == "???" }
    private var hidesDescription: Bool {
        !unlocked && description.trimmingCharacters(in: .whitespacesAndNewlines) == "???"
    }
    var displayTitle: String {
        if isSecret { return "Hidden achievement" }
        return title.isEmpty ? "Achievement" : title
    }
    var visibleDescription: String? { isSecret || hidesDescription || description.isEmpty ? nil : description }
    var canShowChase: Bool { !unlocked && !isSecret && !hidesDescription && !id.isEmpty }
    var progress: Double { unlocked ? 1 : achievementProgress(currentValue, target: targetValue) }
    var score: Int {
        switch rarity.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "uncommon": 20
        case "rare": 35
        case "epic": 60
        case "legendary": 100
        case "mythic": 150
        default: 10
        }
    }

    var symbol: String {
        if isSecret { return "questionmark.circle" }
        return achievementSymbol(icon, fallback: "rosette")
    }
}

enum AchievementBadgeFilter: String, CaseIterable, Identifiable {
    case all = "All", unlocked = "Unlocked", locked = "Locked"

    struct Group: Identifiable {
        let name: String
        let badges: [AchievementBadge]
        var id: String { name }
        var unlocked: Int { badges.filter(\.unlocked).count }
    }

    var id: Self { self }

    func groups(_ badges: [AchievementBadge]) -> [Group] {
        let matching = badges.filter { badge in
            switch self {
            case .all: true
            case .unlocked: badge.unlocked
            case .locked: !badge.unlocked
            }
        }
        let categories = Dictionary(grouping: matching) { $0.category.isEmpty ? "Other" : $0.category }
        return categories.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            .map { Group(name: $0, badges: categories[$0] ?? []) }
    }
}

struct AchievementChase: Decodable, Sendable {
    struct Item: Decodable, Identifiable, Sendable {
        let id: String
        let name: String
        let type: String
        let year: Int
        let runtimeMinutes: Int

        enum CodingKeys: String, CodingKey {
            case id = "Id", name = "Name", type = "Type", year = "Year", runtimeMinutes = "RunTimeMinutes"
        }

        init(from decoder: Decoder) throws {
            let data = try decoder.container(keyedBy: CodingKeys.self)
            id = data.text(.id)
            name = data.text(.name)
            type = data.text(.type)
            year = data.count(.year)
            runtimeMinutes = data.count(.runtimeMinutes)
        }

        var metadata: String {
            [
                type.isEmpty ? nil : type,
                year > 0 ? String(year) : nil,
                runtimeMinutes > 0 ? "\(runtimeMinutes.formatted()) min" : nil
            ].compactMap { $0 }.joined(separator: " · ")
        }
    }

    let current: Int
    let target: Int
    let items: [Item]

    enum CodingKeys: String, CodingKey { case progress = "Progress", items = "Items" }
    private enum ProgressKeys: String, CodingKey { case current = "Current", target = "Target" }

    init(from decoder: Decoder) throws {
        let data = try decoder.container(keyedBy: CodingKeys.self)
        let progress = try? data.nestedContainer(keyedBy: ProgressKeys.self, forKey: .progress)
        current = progress?.count(.current) ?? 0
        target = progress?.count(.target) ?? 0
        items = ((try? data.decode([Item].self, forKey: .items)) ?? []).filter { !$0.id.isEmpty && !$0.name.isEmpty }
    }
}

struct AchievementLibraryCompletion: Decodable, Sendable {
    struct Row: Identifiable, Sendable {
        let name: String
        let percent: Int
        var id: String { name }
    }

    let rows: [Row]

    enum CodingKeys: String, CodingKey { case libraries = "LibraryCompletionPercents" }

    private struct Percent: Decodable {
        let value: Int?
        init(from decoder: Decoder) throws {
            let number = try? decoder.singleValueContainer().decode(Double.self)
            value = number.flatMap { $0.isFinite ? Int(min(100, max(0, $0.rounded()))) : nil }
        }
    }

    init(from decoder: Decoder) throws {
        let data = try decoder.container(keyedBy: CodingKeys.self)
        let libraries = (try? data.decode([String: Percent].self, forKey: .libraries)) ?? [:]
        rows = libraries.compactMap { name, percent in percent.value.map { Row(name: name, percent: $0) } }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}

struct AchievementStanding: Decodable, Identifiable, Sendable {
    let id: String
    let name: String
    let score: Int
    let title: String

    enum CodingKeys: String, CodingKey {
        case id = "UserId", name = "UserName", score = "Score", title = "CustomTitle"
    }

    init(from decoder: Decoder) throws {
        let data = try decoder.container(keyedBy: CodingKeys.self)
        id = data.text(.id)
        name = data.text(.name)
        score = data.count(.score)
        title = data.text(.title)
    }
}

enum AchievementRecapPeriod: String, CaseIterable, Decodable, Identifiable, Sendable {
    case week, month, year

    var id: Self { self }
}

struct AchievementRecap: Decodable, Equatable, Sendable {
    struct Count: Decodable, Equatable, Sendable {
        let name: String
        let count: Int

        enum CodingKeys: String, CodingKey { case name = "Name", count = "Count" }

        init(from decoder: Decoder) {
            let row = try? decoder.container(keyedBy: CodingKeys.self)
            name = row?.text(.name).trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            count = row?.count(.count) ?? 0
        }
    }

    let period: AchievementRecapPeriod
    let moviesWatched: Int
    let episodesWatched: Int
    let daysWatched: Int
    let badgesUnlocked: Int
    let topGenres: [Count]
    let topDirectors: [Count]
    let topActors: [Count]

    enum CodingKeys: String, CodingKey {
        case period = "Period", moviesWatched = "MoviesWatched", episodesWatched = "EpisodesWatched"
        case daysWatched = "DaysWatched", badgesUnlocked = "BadgesUnlocked"
        case topGenres = "TopGenres", topDirectors = "TopDirectors", topActors = "TopActors"
    }

    init(from decoder: Decoder) throws {
        let data = try decoder.container(keyedBy: CodingKeys.self)
        period = try data.decode(AchievementRecapPeriod.self, forKey: .period)
        moviesWatched = data.count(.moviesWatched)
        episodesWatched = data.count(.episodesWatched)
        daysWatched = data.count(.daysWatched)
        badgesUnlocked = data.count(.badgesUnlocked)
        topGenres = data.recapCounts(.topGenres)
        topDirectors = data.recapCounts(.topDirectors)
        topActors = data.recapCounts(.topActors)
    }
}

func achievementProgress(_ current: Int, target: Int) -> Double {
    target > 0 ? achievementFraction(Double(current) / Double(target)) : 0
}

private func achievementSymbol(_ icon: String, fallback: String) -> String {
    switch icon {
    case "bolt": return "bolt.fill"
    case "movie", "local_movies", "theaters": return "film"
    case "tv", "live_tv": return "tv"
    case "rocket", "rocket_launch": return "paperplane.fill"
    case "stars", "star", "grade": return "star.fill"
    case "local_fire_department", "whatshot": return "flame.fill"
    case "military_tech": return "medal.fill"
    default: return fallback
    }
}

private func achievementFraction(_ value: Double) -> Double { min(1, max(0, value)) }

private extension KeyedDecodingContainer {
    func text(_ key: Key) -> String { (try? decode(String.self, forKey: key)) ?? "" }

    func number(_ key: Key) -> Double? {
        let value = (try? decode(Double.self, forKey: key)) ?? Double(text(key))
        return value.flatMap { $0.isFinite ? $0 : nil }
    }

    func recapCounts(_ key: Key) -> [AchievementRecap.Count] {
        ((try? decode([AchievementRecap.Count].self, forKey: key)) ?? []).filter { !$0.name.isEmpty }
    }

    func count(_ key: Key) -> Int { optionalCount(key) ?? 0 }

    func optionalCount(_ key: Key) -> Int? {
        if let value = try? decode(Int.self, forKey: key) { return max(0, value) }
        return number(key).flatMap { Int(exactly: $0.rounded()) }.map { max(0, $0) }
    }
}
