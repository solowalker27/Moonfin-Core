import Foundation

enum MoonbaseWatchPartyReactionKind: String, CaseIterable, Decodable, Sendable {
    case love, haha, wow, sad, fire, popcorn
}

struct MoonbaseWatchPartyReaction: Equatable, Identifiable, Sendable {
    let id = UUID()
    let receivedAt = Date.now
    let kind: MoonbaseWatchPartyReactionKind
    let displayName: String
}

struct MoonbaseWatchPartyChatEntry: Decodable, Equatable, Identifiable, Sendable {
    enum Notice: String, Sendable { case joined, left, switched }

    let id: String
    let displayName: String
    let text: String
    let sentAt: Date
    let notice: Notice?

    private enum CodingKeys: String, CodingKey {
        case id, text, displayName = "display_name", sentAt = "sent_at"
    }

    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(String.self, forKey: .id)
        displayName = try values.decodeIfPresent(String.self, forKey: .displayName) ?? ""
        text = try values.decode(String.self, forKey: .text)
        sentAt = MoonbaseWatchPartyCommand.date(try values.decodeIfPresent(String.self, forKey: .sentAt)) ?? .now
        notice = nil
    }

    init(notice: Notice, displayName: String, text: String) {
        id = UUID().uuidString
        self.displayName = displayName
        self.text = text
        sentAt = .now
        self.notice = notice
    }
}

struct MoonbaseWatchPartyConversation: Sendable {
    private static let maxLength = 500
    private static let entryLimit = 80
    private(set) var entries: [MoonbaseWatchPartyChatEntry] = []
    private(set) var latestReaction: MoonbaseWatchPartyReaction?

    static func capped(_ text: String) -> String {
        guard text.utf16.count > maxLength else { return text }
        var units = Array(text.utf16.prefix(maxLength))
        if let last = units.last, (0xD800...0xDBFF).contains(last) { units.removeLast() }
        return String(decoding: units, as: UTF16.self)
    }

    static func normalized(_ text: String) -> String {
        let clean = String(text.unicodeScalars.filter { $0.properties.generalCategory != .control })
        return capped(clean.trimmingCharacters(in: .whitespacesAndNewlines))
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    mutating func apply(_ event: MoonbaseWatchPartyEvents.Event, in room: MoonbaseWatchPartyRoom) {
        switch event.type {
        case "chat_history" where room.chatEnabled == true:
            guard let history = event.chatHistory else { return }
            entries.removeAll { $0.notice == nil }
            for entry in history { append(entry) }
            entries.sort { $0.sentAt < $1.sentAt }
        case "chat" where room.chatEnabled == true:
            if let entry = event.chatEntry { append(entry) }
        case "notice" where room.chatEnabled == true:
            guard let kind = event.notice, let name = event.displayName,
                  kind == .switched || event.memberID != room.selfMemberID else { return }
            append(.init(notice: kind, displayName: name, text: event.contentTitle ?? ""))
        case "reaction" where room.reactionsEnabled == true:
            if let kind = event.reaction {
                latestReaction = MoonbaseWatchPartyReaction(kind: kind, displayName: event.displayName ?? "")
            }
        default:
            break
        }
    }

    private mutating func append(_ entry: MoonbaseWatchPartyChatEntry) {
        guard !entry.id.isEmpty, !entries.contains(where: { $0.id == entry.id }) else { return }
        entries.append(entry)
        if entries.count > Self.entryLimit { entries.removeFirst(entries.count - Self.entryLimit) }
    }
}
