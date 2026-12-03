import Foundation

struct MoonbaseCompleteShowingOffer {
    struct Showing {
        let name: String
        let description: String
        let start: Date
        let channel: String?
        let alreadyScheduled: Bool
        fileprivate let payload: Data
    }

    let canSearch: Bool
    let showing: Showing?
    fileprivate let session: ServerSession
    fileprivate let airingID: String

    func validate(for airing: LiveTVRecordingAiring, session: ServerSession, at now: Date) throws {
        guard self.session == session, airingID == airing.id, airing.program.isAiring(at: now),
              showing.map({ $0.start > now }) ?? canSearch else {
            throw LiveTVPlaybackRecordingError.airingChanged
        }
    }
}

struct MoonbaseCompleteShowingClient {
    let session: ServerSession
    var transport: MoonbaseLiveTVConnection.Transport = MediaServer.sendRequest

    private var connection: MoonbaseLiveTVConnection { .init(session: session, transport: transport) }
    private let route = ["Moonfin", "LiveTv", "CompleteShowing"]

    func offer(for airing: LiveTVRecordingAiring, at now: Date = .now) async throws -> MoonbaseCompleteShowingOffer? {
        guard session.kind != .plex, !session.token.isEmpty, airing.target(for: .recordProgram) != nil,
              airing.program.isAiring(at: now), let start = airing.program.start, now.timeIntervalSince(start) > 60,
              let capability = try await connection.capabilities(), capability.incompleteRecordingsSupported == true,
              try await connection.canManageLiveTV() else { return nil }

        let numbered = airing.program.season != nil && airing.program.episode != nil
        let legacy = numbered ? MoonbaseCompleteShowingOffer(canSearch: true, showing: nil, session: session, airingID: airing.id) : nil
        guard capability.extendedCompleteShowingsSupported == true else { return legacy }

        let request = try connection.request(route + ["Options"], query: [URLQueryItem(name: "programId", value: airing.program.id)])
        do {
            let data = try await transport(request)
            try Task.checkCancellation()
            guard let fields = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { return legacy }
            let canSearch = fields["canSearch"] as? Bool == true
            let showing = try parseShowing(fields["showing"], canSearch: canSearch, sourceID: airing.program.id, now: now)
            guard canSearch || showing != nil else { return nil }
            return MoonbaseCompleteShowingOffer(canSearch: canSearch, showing: showing, session: session, airingID: airing.id)
        } catch where Task.isCancelled || error is CancellationError {
            throw CancellationError()
        } catch MediaServerError.http(let status) where status == 401 || status == 403 {
            return nil
        } catch {
            return legacy
        }
    }

    func schedule(_ offer: MoonbaseCompleteShowingOffer, for airing: LiveTVRecordingAiring, at now: Date = .now,
                  validateBeforeMutation: () async throws -> Void) async throws {
        try offer.validate(for: airing, session: session, at: now)
        guard let capability = try await connection.capabilities(), capability.incompleteRecordingsSupported == true,
              offer.showing == nil || capability.extendedCompleteShowingsSupported == true else {
            throw MoonbaseCompleteShowingError.unavailable
        }
        var fields: [String: Any] = ["programId": airing.program.id]
        var path = route
        if let showing = offer.showing {
            fields["showing"] = try JSONSerialization.jsonObject(with: showing.payload)
            path.append("Suggestion")
        }
        let request = try connection.request(path, method: "POST", body: JSONSerialization.data(withJSONObject: fields))
        try await validateBeforeMutation()
        try Task.checkCancellation()
        do {
            _ = try await transport(request)
        } catch MediaServerError.http(409) {
            throw MoonbaseCompleteShowingError.suggestionChanged
        }
    }

    private func parseShowing(_ raw: Any?, canSearch: Bool, sourceID: String,
                              now: Date) throws -> MoonbaseCompleteShowingOffer.Showing? {
        guard let fields = raw as? [String: Any], let id = fields["programId"] as? String,
              !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              id.replacingOccurrences(of: "-", with: "").caseInsensitiveCompare(sourceID.replacingOccurrences(of: "-", with: "")) != .orderedSame,
              let name = fields["name"] as? String, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let description = fields["description"] as? String,
              canSearch || !description.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let date = fields["startDate"] as? String,
              let start = try? Date.ISO8601FormatStyle(includingFractionalSeconds: date.contains(".")).parse(date),
              start > now else { return nil }
        let channel = [fields["channelNumber"], fields["channelName"]].compactMap { $0 as? String }
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        let payload = try JSONSerialization.data(withJSONObject: fields)
        return .init(name: name, description: description, start: start, channel: channel.isEmpty ? nil : channel,
                     alreadyScheduled: fields["alreadyScheduled"] as? Bool == true, payload: payload)
    }
}

private enum MoonbaseCompleteShowingError: LocalizedError {
    case unavailable, suggestionChanged

    var errorDescription: String? {
        switch self {
        case .unavailable: "Moonbase no longer offers later-showing recording."
        case .suggestionChanged: "The later showing changed. Open Record to see the current options."
        }
    }
}

enum MoonbaseCompleteShowingWorkflow {
    enum Choice {
        case currentOnly, laterOnly, currentAndLater
    }

    enum Outcome: Equatable {
        case currentScheduled, laterRequested, bothRequested, currentScheduledLaterFailed

        var recordedCurrentAiring: Bool { self != .laterRequested }

        var message: String {
            switch self {
            case .currentScheduled: "Recording scheduled."
            case .laterRequested: "Later showing requested."
            case .bothRequested: "Current recording scheduled and later showing requested."
            case .currentScheduledLaterFailed: "The current airing is scheduled. The later showing could not be requested."
            }
        }
    }

    static func run(_ choice: Choice, recordCurrent: () async throws -> Void,
                    scheduleLater: () async throws -> Void) async throws -> Outcome {
        if choice != .laterOnly { try await recordCurrent() }
        guard choice != .currentOnly else { return .currentScheduled }
        do {
            try await scheduleLater()
            return choice == .laterOnly ? .laterRequested : .bothRequested
        } catch where Task.isCancelled || error is CancellationError {
            throw CancellationError()
        } catch {
            guard choice == .currentAndLater else { throw error }
            return .currentScheduledLaterFailed
        }
    }
}
