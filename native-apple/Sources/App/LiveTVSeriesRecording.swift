import CoreFoundation
import Foundation

enum SeriesRecordingEpisodes: CaseIterable, Identifiable {
    case notRecorded, newOnly, all

    var id: Self { self }

    var title: String {
        switch self {
        case .notRecorded: "Episodes Not Already Recorded"
        case .newOnly: "New Episodes Only"
        case .all: "All Episodes"
        }
    }

    init(fields: [String: Any]) {
        if fields["RecordNewOnly"] as? Bool == true {
            self = .newOnly
        } else if fields["SkipEpisodesInLibrary"] as? Bool == true {
            self = .notRecorded
        } else {
            self = .all
        }
    }

    func apply(to fields: inout [String: Any]) -> Bool {
        let newOnly = self == .newOnly
        let skipRecorded = self != .all
        let changed = fields["RecordNewOnly"] as? Bool != newOnly || fields["SkipEpisodesInLibrary"] as? Bool != skipRecorded
        fields["RecordNewOnly"] = newOnly
        fields["SkipEpisodesInLibrary"] = skipRecorded
        return changed
    }
}

struct SeriesRecordingSettings: Equatable {
    var episodes: SeriesRecordingEpisodes
    var recordAnyChannel: Bool?
    var prePaddingSeconds: Int?
    var postPaddingSeconds: Int?
    var keepUpTo: Int?
    let channelName: String?
    private let channelID: String?
    private let externalChannelID: String?

    init(fields: [String: Any], provider: ServerKind) {
        episodes = SeriesRecordingEpisodes(fields: fields)
        if provider == .jellyfin, let id = fields["ChannelId"] as? String,
           !id.isEmpty, id.contains(where: { $0 != "0" && $0 != "-" }) {
            channelID = id
            externalChannelID = fields["ExternalChannelId"] as? String
            channelName = fields["ChannelName"] as? String
            recordAnyChannel = fields["RecordAnyChannel"] as? Bool
        } else {
            channelID = nil
            externalChannelID = nil
            channelName = nil
        }
        prePaddingSeconds = Self.nonnegativeInteger(fields["PrePaddingSeconds"])
        postPaddingSeconds = Self.nonnegativeInteger(fields["PostPaddingSeconds"])
        keepUpTo = Self.nonnegativeInteger(fields["KeepUpTo"])
    }

    func applyingChanges(from original: Self, to fields: inout [String: Any], provider: ServerKind) throws -> Bool {
        let current = Self(fields: fields, provider: provider)
        var changed = false
        if episodes != original.episodes {
            changed = episodes.apply(to: &fields)
        }
        if recordAnyChannel != original.recordAnyChannel {
            guard let recordAnyChannel, original.recordAnyChannel != nil, current.recordAnyChannel != nil,
                  original.channelID == current.channelID, original.externalChannelID == current.externalChannelID else {
                throw SeriesRecordingError.ruleChanged
            }
            if recordAnyChannel != current.recordAnyChannel {
                fields["RecordAnyChannel"] = recordAnyChannel
                changed = true
            }
        }
        let numericFields: [(String, KeyPath<Self, Int?>)] = [
            ("PrePaddingSeconds", \.prePaddingSeconds), ("PostPaddingSeconds", \.postPaddingSeconds), ("KeepUpTo", \.keepUpTo)
        ]
        for (field, keyPath) in numericFields where self[keyPath: keyPath] != original[keyPath: keyPath] {
            guard let value = self[keyPath: keyPath], (0...Int(Int32.max)).contains(value),
                  original[keyPath: keyPath] != nil, let latest = current[keyPath: keyPath] else {
                throw SeriesRecordingError.ruleChanged
            }
            if value != latest {
                fields[field] = value
                changed = true
            }
        }
        return changed
    }

    private static func nonnegativeInteger(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              let integer = number as? Int32, integer >= 0 else { return nil }
        return Int(integer)
    }
}

private enum SeriesRecordingError: LocalizedError {
    case ruleChanged

    var errorDescription: String? {
        "The server changed this series rule. Reopen Series Settings to load its current values."
    }
}

extension LiveTVClient {
    func seriesRecording(_ timerID: String, exactResponse: Bool = false) async throws -> SeriesRecordingSettings {
        try await SeriesRecordingSettings(fields: seriesRecordingFields(timerID, exactResponse: exactResponse), provider: session.kind)
    }

    func updateSeriesRecording(_ timerID: String, original: SeriesRecordingSettings, draft: SeriesRecordingSettings,
                               exactResponse: Bool = false, beforeMutation: (() async throws -> Void)? = nil) async throws {
        guard original != draft else { return }
        let current = try await seriesRecordingFields(timerID, exactResponse: exactResponse)
        if let request = try seriesRecordingUpdateRequest(timerID, current: current, original: original, draft: draft) {
            try await beforeMutation?()
            try Task.checkCancellation()
            if exactResponse {
                _ = try await scheduleResponse(for: request)
            } else {
                _ = try await MediaServer(session: session).send(request)
            }
        }
    }

    @MainActor
    func confirmStandaloneSeriesRecording(_ timerID: String, original: SeriesRecordingSettings,
                                          draft: SeriesRecordingSettings, isCurrent: () -> Bool) async throws {
        func requireCurrent() throws {
            try Task.checkCancellation()
            guard isCurrent() else { throw CancellationError() }
        }

        try requireCurrent()
        var confirmed = try await seriesRecordingFields(timerID, exactResponse: true)
        try requireCurrent()
        guard try !draft.applyingChanges(from: original, to: &confirmed, provider: session.kind) else {
            throw LiveTVStandaloneGuideSeries.Failure.editNotConfirmed
        }
        _ = try await timers()
        try requireCurrent()
    }

    func seriesRecordingRequest(_ timerID: String) throws -> URLRequest {
        guard !timerID.isEmpty else { throw MediaServerError.invalidResponse }
        return try MediaServer(session: session).request(path: ["LiveTv", "SeriesTimers", timerID])
    }

    func seriesRecordingUpdateRequest(_ timerID: String, current: [String: Any],
                                      original: SeriesRecordingSettings, draft: SeriesRecordingSettings) throws -> URLRequest? {
        var fields = current
        try validateSeriesRecording(timerID, fields: fields)
        guard try draft.applyingChanges(from: original, to: &fields, provider: session.kind) else { return nil }
        let body = try JSONSerialization.data(withJSONObject: fields)
        return try MediaServer(session: session).request(path: ["LiveTv", "SeriesTimers", timerID], method: "POST", body: body)
    }

    private func seriesRecordingFields(_ timerID: String, exactResponse: Bool) async throws -> [String: Any] {
        let request = try seriesRecordingRequest(timerID)
        let data = if exactResponse {
            try await scheduleResponse(for: request).data
        } else {
            try await MediaServer(session: session).send(request)
        }
        guard let fields = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw MediaServerError.invalidResponse
        }
        try validateSeriesRecording(timerID, fields: fields)
        return fields
    }

    private func validateSeriesRecording(_ timerID: String, fields: [String: Any]) throws {
        guard !timerID.isEmpty, let received = fields["Id"] as? String,
              received == timerID || (session.kind == .jellyfin && received.caseInsensitiveCompare(timerID) == .orderedSame) else {
            throw MediaServerError.invalidResponse
        }
    }
}
