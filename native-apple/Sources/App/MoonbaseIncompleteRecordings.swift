import CoreFoundation
import Foundation

struct MoonbaseIncompleteRecording: Identifiable {
    enum CompleteShowing {
        case scheduled, recorded, notFound, none
    }

    static let itemTag = "DVRIncompleteRecording"

    let id: String
    let recordedMinutes: Int
    let expectedMinutes: Int
    let completeShowing: CompleteShowing
    let scheduledStart: Date?
    let channelName: String?
    let recordedAt: Date?

    fileprivate init(id: String, fields: [String: Any]) {
        self.id = id
        recordedMinutes = Self.minutes(fields["recordedMinutes"])
        expectedMinutes = Self.minutes(fields["expectedMinutes"])
        completeShowing = switch fields["state"] as? String {
        case "scheduled": .scheduled
        case "recorded": .recorded
        case "notFound": .notFound
        default: .none
        }
        scheduledStart = Self.date(fields["scheduledStart"])
        channelName = fields["channelName"] as? String
        recordedAt = Self.date(fields["recordedAt"])
    }

    private static func minutes(_ value: Any?) -> Int {
        var amount: Double?
        if let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() {
            amount = number.doubleValue
        } else if let text = value as? String {
            amount = Double(text)
        }
        guard let amount, amount.isFinite, amount >= 0 else { return 0 }
        return Int(exactly: amount.rounded()) ?? 0
    }

    private static func date(_ value: Any?) -> Date? {
        guard let text = value as? String else { return nil }
        return try? Date.ISO8601FormatStyle(includingFractionalSeconds: text.contains(".")).parse(text)
    }
}

struct MoonbaseIncompleteRecordingSnapshot {
    fileprivate let session: ServerSession
    fileprivate var recordings: [String: MoonbaseIncompleteRecording]
    let canManage: Bool

    func status(for recordingID: String) -> MoonbaseIncompleteRecording? {
        guard let id = MoonbaseIncompleteRecordingsClient.normalized(recordingID, provider: session.kind) else { return nil }
        return recordings[id]
    }

    mutating func remove(_ recordingID: String) {
        guard let id = MoonbaseIncompleteRecordingsClient.normalized(recordingID, provider: session.kind) else { return }
        recordings.removeValue(forKey: id)
    }
}

struct MoonbaseIncompleteRecordingsClient {
    let session: ServerSession
    var transport: MoonbaseLiveTVConnection.Transport = MediaServer.sendRequest

    private var connection: MoonbaseLiveTVConnection { .init(session: session, transport: transport) }
    private let path = ["Moonfin", "LiveTv", "Recordings"]

    func load(recordingIDs: [String]) async throws -> MoonbaseIncompleteRecordingSnapshot {
        let ids = Set(recordingIDs.compactMap { Self.normalized($0, provider: session.kind) })
        let empty = MoonbaseIncompleteRecordingSnapshot(session: session, recordings: [:], canManage: false)
        guard !ids.isEmpty, try await connection.capabilities()?.incompleteRecordingsSupported == true else {
            return empty
        }
        do {
            let recordings = try await statuses(for: ids)
            let canManage = !recordings.isEmpty ? try await connection.canManageLiveTV() : false
            return MoonbaseIncompleteRecordingSnapshot(session: session, recordings: recordings, canManage: canManage)
        } catch MediaServerError.http(let status) where status == 401 || status == 403 {
            return empty
        }
    }

    func keepAsComplete(_ recordingID: String, from snapshot: MoonbaseIncompleteRecordingSnapshot) async throws {
        guard snapshot.session == session, snapshot.canManage, let authorized = snapshot.status(for: recordingID),
              try await connection.capabilities()?.incompleteRecordingsSupported == true,
              try await connection.canManageLiveTV(),
              try await statuses(for: [authorized.id])[authorized.id] != nil else {
            throw MoonbaseIncompleteRecordingError.notAvailable
        }
        let request = try connection.request(path + [authorized.id, "Dismiss"], method: "POST")
        try Task.checkCancellation()
        _ = try await transport(request)
    }

    fileprivate static func normalized(_ id: String, provider: ServerKind) -> String? {
        switch provider {
        case .jellyfin:
            let compact = id.replacingOccurrences(of: "-", with: "").lowercased()
            guard compact.utf8.count == 32, compact.utf8.allSatisfy({
                (48...57).contains($0) || (97...102).contains($0)
            }) else { return nil }
            return compact
        case .emby:
            guard let numeric = Int64(id), numeric > 0 else { return nil }
            return String(numeric)
        case .plex:
            return nil
        }
    }

    private func statuses(for ids: Set<String>) async throws -> [String: MoonbaseIncompleteRecording] {
        let sorted = ids.sorted()
        var states: [String: MoonbaseIncompleteRecording] = [:]
        for start in stride(from: 0, to: sorted.count, by: 40) {
            let batch = Set(sorted[start..<min(start + 40, sorted.count)])
            let query = [URLQueryItem(name: "itemIds", value: batch.sorted().joined(separator: ","))]
            let request = try connection.request(path + ["Incomplete"], query: query)
            let data = try await transport(request)
            try Task.checkCancellation()
            guard let entries = try JSONSerialization.jsonObject(with: data) as? [Any] else {
                throw MediaServerError.invalidResponse
            }
            for entry in entries {
                if let fields = entry as? [String: Any], let rawID = fields["itemId"] as? String,
                   let id = Self.normalized(rawID, provider: session.kind), batch.contains(id) {
                    states[id] = MoonbaseIncompleteRecording(id: id, fields: fields)
                }
            }
        }
        return states
    }
}

private enum MoonbaseIncompleteRecordingError: LocalizedError {
    case notAvailable

    var errorDescription: String? {
        "This incomplete recording is no longer available to update."
    }
}
