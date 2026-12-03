import Foundation

struct SyncPlayGroup: Decodable, Equatable, Identifiable {
    enum Status: String, Decodable {
        case idle = "Idle"
        case waiting = "Waiting"
        case paused = "Paused"
        case playing = "Playing"
    }

    let id: String
    let name: String
    var participants: [String]
    var state: Status

    enum CodingKeys: String, CodingKey {
        case id = "GroupId", name = "GroupName", participants = "Participants", state = "State"
    }
}

struct SyncPlayQueueItem: Decodable, Equatable, Identifiable {
    let itemID: String
    let id: String

    enum CodingKeys: String, CodingKey {
        case itemID = "ItemId", id = "PlaylistItemId"
    }
}

struct SyncPlayQueue: Decodable, Equatable {
    enum Reason: String {
        case newPlaylist = "NewPlaylist", setCurrentItem = "SetCurrentItem"
        case nextItem = "NextItem", previousItem = "PreviousItem"

        static func selection(_ value: String?) -> Reason? { value.flatMap(Reason.init(rawValue:)) }
    }

    enum RepeatMode: String, CaseIterable {
        case none = "RepeatNone", one = "RepeatOne", all = "RepeatAll"
    }

    enum ShuffleMode: String {
        case sorted = "Sorted", shuffled = "Shuffle"
    }

    let items: [SyncPlayQueueItem]
    let index: Int
    let startPosition: TimeInterval
    let isPlaying: Bool
    let reason: Reason?
    let lastUpdate: String?
    let repeatMode: RepeatMode
    let shuffleMode: ShuffleMode

    var currentItem: SyncPlayQueueItem? { items.indices.contains(index) ? items[index] : nil }

    func replaces(_ previous: SyncPlayQueue?) -> Bool {
        if currentItem?.id != previous?.currentItem?.id { return true }
        guard currentItem != nil, reason != nil, self != previous else { return false }
        return lastUpdate == nil || lastUpdate != previous?.lastUpdate
    }

    enum CodingKeys: String, CodingKey {
        case items = "Playlist", index = "PlayingItemIndex", startTicks = "StartPositionTicks", isPlaying = "IsPlaying"
        case reason = "Reason", lastUpdate = "LastUpdate", repeatMode = "RepeatMode", shuffleMode = "ShuffleMode"
    }

    init(
        items: [SyncPlayQueueItem], index: Int, startPosition: TimeInterval, isPlaying: Bool,
        reason: Reason? = nil, lastUpdate: String? = nil, repeatMode: RepeatMode = .none, shuffleMode: ShuffleMode = .sorted
    ) {
        self.items = items
        self.index = index
        self.startPosition = startPosition
        self.isPlaying = isPlaying
        self.reason = reason
        self.lastUpdate = lastUpdate
        self.repeatMode = repeatMode
        self.shuffleMode = shuffleMode
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        items = try values.decode([SyncPlayQueueItem].self, forKey: .items)
        index = try values.decode(Int.self, forKey: .index)
        startPosition = SyncPlayTime.seconds(try values.decodeIfPresent(Int64.self, forKey: .startTicks) ?? 0)
        isPlaying = try values.decodeIfPresent(Bool.self, forKey: .isPlaying) ?? false
        reason = try Reason.selection(values.decodeIfPresent(String.self, forKey: .reason))
        lastUpdate = try values.decodeIfPresent(String.self, forKey: .lastUpdate)
        repeatMode = try values.decodeIfPresent(String.self, forKey: .repeatMode).flatMap(RepeatMode.init(rawValue:)) ?? .none
        shuffleMode = try values.decodeIfPresent(String.self, forKey: .shuffleMode).flatMap(ShuffleMode.init(rawValue:)) ?? .sorted
    }
}

struct SyncPlayCommand: Decodable, Equatable {
    enum Kind: String, Decodable {
        case unpause = "Unpause", pause = "Pause", seek = "Seek", stop = "Stop"
    }

    let groupID: String
    let kind: Kind
    let position: TimeInterval
    let when: Date
    let emittedAt: Date
    let playlistItemID: String?

    enum CodingKeys: String, CodingKey {
        case groupID = "GroupId", kind = "Command", position = "PositionTicks"
        case when = "When", emittedAt = "EmittedAt", playlistItemID = "PlaylistItemId"
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        groupID = try values.decode(String.self, forKey: .groupID)
        kind = try values.decode(Kind.self, forKey: .kind)
        position = SyncPlayTime.seconds(try values.decodeIfPresent(Int64.self, forKey: .position) ?? 0)
        let timestamp = try values.decode(String.self, forKey: .when)
        guard let parsed = SyncPlayTime.date(timestamp) else {
            throw DecodingError.dataCorruptedError(forKey: .when, in: values, debugDescription: "Invalid SyncPlay timestamp")
        }
        when = parsed
        emittedAt = try values.decodeIfPresent(String.self, forKey: .emittedAt).flatMap(SyncPlayTime.date) ?? parsed
        let playlistID = try values.decodeIfPresent(String.self, forKey: .playlistItemID)
        playlistItemID = SyncPlayIdentifier.nonempty(playlistID)
    }

    func delay(at now: Date, serverOffset: TimeInterval) -> TimeInterval {
        max(0, when.timeIntervalSince(now) - serverOffset)
    }

    func targetPosition(at now: Date, serverOffset: TimeInterval) -> TimeInterval {
        guard kind == .unpause else { return position }
        return position + max(0, now.timeIntervalSince(when) + serverOffset)
    }
}

enum SyncPlayEvent: Decodable {
    case joined(SyncPlayGroup)
    case left(groupID: String)
    case state(groupID: String, SyncPlayGroup.Status)
    case participant(groupID: String, name: String, joined: Bool)
    case queue(groupID: String, SyncPlayQueue)
    case command(SyncPlayCommand)
    case rejected(groupID: String, message: String)
    case ignored

    enum CodingKeys: String, CodingKey {
        case messageType = "MessageType", data = "Data", type = "Type", groupID = "GroupId", state = "State"
    }

    init(from decoder: Decoder) throws {
        let envelope = try decoder.container(keyedBy: CodingKeys.self)
        switch try envelope.decode(String.self, forKey: .messageType) {
        case "SyncPlayCommand":
            self = .command(try envelope.decode(SyncPlayCommand.self, forKey: .data))
        case "SyncPlayGroupUpdate":
            let update = try envelope.nestedContainer(keyedBy: CodingKeys.self, forKey: .data)
            let id = try SyncPlayIdentifier.nonempty(update.decodeIfPresent(String.self, forKey: .groupID)) ?? ""
            let type = try update.decode(String.self, forKey: .type)
            switch type {
            case "GroupJoined":
                self = .joined(try update.decode(SyncPlayGroup.self, forKey: .data))
            case "GroupLeft":
                self = .left(groupID: id)
            case "StateUpdate":
                let data = try update.nestedContainer(keyedBy: CodingKeys.self, forKey: .data)
                self = .state(groupID: id, try data.decode(SyncPlayGroup.Status.self, forKey: .state))
            case "UserJoined", "UserLeft":
                self = .participant(groupID: id, name: try update.decode(String.self, forKey: .data), joined: type == "UserJoined")
            case "PlayQueue":
                self = .queue(groupID: id, try update.decode(SyncPlayQueue.self, forKey: .data))
            case "NotInGroup":
                self = .rejected(groupID: id, message: "You’re no longer in this SyncPlay group.")
            case "GroupDoesNotExist":
                self = .rejected(groupID: id, message: "This SyncPlay group no longer exists.")
            case "LibraryAccessDenied":
                self = .rejected(groupID: id, message: "You don’t have access to one or more items in this group.")
            default:
                self = .ignored
            }
        default:
            self = .ignored
        }
    }
}

private enum SyncPlayIdentifier {
    static func nonempty(_ value: String?) -> String? {
        value?.contains { $0 != "0" && $0 != "-" } == true ? value : nil
    }
}

enum SyncPlayTime {
    static func date(_ value: String) -> Date? {
        (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(value))
            ?? (try? Date.ISO8601FormatStyle().parse(value))
    }

    static func seconds(_ ticks: Int64) -> TimeInterval { Double(max(0, ticks)) / 10_000_000 }

    static func ticks(_ seconds: TimeInterval) -> Int64 {
        guard seconds.isFinite, seconds > 0 else { return 0 }
        let ticks = (seconds * 10_000_000).rounded()
        return ticks < Double(Int64.max) ? Int64(ticks) : Int64.max
    }
}

struct SyncPlayTimeSample {
    let sent: Date
    let received: Date
    let serverReceived: Date
    let serverSent: Date

    var offset: TimeInterval { (serverReceived.timeIntervalSince(sent) + serverSent.timeIntervalSince(received)) / 2 }
    var pingMilliseconds: Int {
        let roundTrip = received.timeIntervalSince(sent) - serverSent.timeIntervalSince(serverReceived)
        return Int((min(10, max(0, roundTrip)) * 1_000).rounded())
    }
}

struct SyncPlayGroupState {
    private(set) var group: SyncPlayGroup?
    private(set) var queue: SyncPlayQueue?
    private var completed: String?

    mutating func receive(_ event: SyncPlayEvent) {
        switch event {
        case .joined(let newGroup):
            if group?.id != newGroup.id {
                queue = nil
                completed = nil
            }
            group = newGroup
        case .left(let id) where group?.id == id || id.isEmpty,
             .rejected(let id, _) where group?.id == id || id.isEmpty:
            self = SyncPlayGroupState()
        case .state(let id, let status) where group?.id == id:
            group?.state = status
        case .participant(let id, let name, let joined) where group?.id == id:
            if joined {
                if group?.participants.contains(name) == false { group?.participants.append(name) }
            } else if let index = group?.participants.firstIndex(of: name) {
                group?.participants.remove(at: index)
            }
        case .queue(let id, let update) where group?.id == id:
            if update.replaces(queue) { completed = nil }
            queue = update
        default:
            break
        }
    }

    func accepts(_ command: SyncPlayCommand) -> Bool {
        guard group?.id == command.groupID else { return false }
        guard let itemID = command.playlistItemID else { return true }
        return queue?.currentItem?.id == itemID
    }

    mutating func finish(_ itemID: String) -> SyncPlayRequest? {
        guard group != nil, queue?.currentItem?.id == itemID, completed != itemID else { return nil }
        completed = itemID
        return .next(itemID)
    }
}
