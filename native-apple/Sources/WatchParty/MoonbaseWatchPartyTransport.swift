import Foundation

enum MoonbaseWatchPartyAction: String, Codable, Sendable { case play, pause, seek }

enum MoonbaseWatchPartyMessage: Encodable, Sendable {
    case attach(sessionID: String)
    case report(sessionID: String, commandID: String?, position: Double, paused: Bool, ready: Bool, status: String)
    case transport(MoonbaseWatchPartyAction, position: Double, paused: Bool)
    case ping(Date)
    case chat(String)
    case reaction(MoonbaseWatchPartyReactionKind)

    private enum Key: String, CodingKey {
        case type, sessionID = "session_id", commandID = "command_id", position = "position_seconds"
        case paused = "is_paused", ready = "is_ready", status, action, sentAt = "client_sent_at", text, reaction
    }

    func encode(to encoder: any Encoder) throws {
        var body = encoder.container(keyedBy: Key.self)
        switch self {
        case .attach(let sessionID):
            try body.encode("attach_session", forKey: .type)
            try body.encode(sessionID, forKey: .sessionID)
        case .report(let sessionID, let commandID, let position, let paused, let ready, let status):
            try body.encode("state_report", forKey: .type)
            try body.encode(sessionID, forKey: .sessionID)
            try body.encodeIfPresent(commandID, forKey: .commandID)
            try body.encode(position, forKey: .position)
            try body.encode(paused, forKey: .paused)
            try body.encode(ready, forKey: .ready)
            try body.encode(status, forKey: .status)
        case .transport(let action, let position, let paused):
            try body.encode("transport_request", forKey: .type)
            try body.encode(action, forKey: .action)
            try body.encode(position, forKey: .position)
            try body.encode(paused, forKey: .paused)
        case .ping(let time):
            try body.encode("ping", forKey: .type)
            try body.encode(Date.ISO8601FormatStyle(includingFractionalSeconds: true).format(time), forKey: .sentAt)
        case .chat(let text):
            try body.encode("chat", forKey: .type)
            try body.encode(text, forKey: .text)
        case .reaction(let reaction):
            try body.encode("reaction", forKey: .type)
            try body.encode(reaction.rawValue, forKey: .reaction)
        }
    }
}

struct MoonbaseWatchPartyCommand: Decodable, Equatable, Sendable {
    let id: String
    let sessionID: String?
    let revision: Int
    let action: MoonbaseWatchPartyAction
    let position: Double
    let execution: String
    let playbackState: String

    enum CodingKeys: String, CodingKey {
        case id = "command_id", sessionID = "session_id", revision = "selection_revision", action
        case position = "position_seconds", execution = "execute_at", playbackState = "playback_state"
    }

    var isPlaying: Bool { playbackState == "playing" }
    var serverTime: Date? { Self.date(execution) }

    func applies(to sessionID: String, revision: Int) -> Bool {
        !id.isEmpty && serverTime != nil && position.isFinite && position >= 0 && self.revision == revision
            && (self.sessionID == nil || self.sessionID == sessionID)
    }

    func localExecutionTime(offset: Double) -> Date { (serverTime ?? .distantFuture).addingTimeInterval(-offset) }

    func targetPosition(at time: Date, offset: Double) -> Double {
        max(0, position + (isPlaying ? max(0, time.timeIntervalSince(localExecutionTime(offset: offset))) : 0))
    }

    static func date(_ text: String?) -> Date? {
        guard let text else { return nil }
        return try? Date.ISO8601FormatStyle(includingFractionalSeconds: text.contains(".")).parse(text)
    }
}

struct MoonbaseWatchPartyClock {
    private struct Sample { let roundTrip: Double; let offset: Double }
    private var samples: [Sample] = []

    var offset: Double { samples.min { $0.roundTrip < $1.roundTrip }?.offset ?? 0 }

    mutating func observe(clientSent: Date, serverReceived: Date, serverSent: Date, clientReceived: Date) {
        let roundTrip = clientReceived.timeIntervalSince(clientSent) - serverSent.timeIntervalSince(serverReceived)
        guard roundTrip >= 0, roundTrip <= 10 else { return }
        let offset = (serverReceived.timeIntervalSince(clientSent) + serverSent.timeIntervalSince(clientReceived)) / 2
        samples.append(Sample(roundTrip: roundTrip, offset: offset))
        if samples.count > 8 { samples.removeFirst() }
    }
}

struct MoonbaseWatchPartySelection: Equatable, Sendable {
    let roomID: String
    let revision: Int
    let contentID: String
    let fileID: String?
    let position: Double
    var id: String { "\(roomID)|\(revision)|\(contentID)" }
}
