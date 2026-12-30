import Foundation
import SwiftUI

struct ScheduledLiveTVRecording: Decodable, Hashable {
    struct Airing: Hashable {
        let programID: String
        let channelID: String
        let start: Date

        func matches(_ program: LiveTVProgram) -> Bool {
            program.id == programID && program.channelID == channelID && program.start == start
        }
    }

    private struct EmbeddedProgram: Decodable, Hashable {
        let id: String?
        let name: String?
        let channelID: String?
        let start: String?

        enum CodingKeys: String, CodingKey {
            case id = "Id", name = "Name", channelID = "ChannelId", start = "StartDate"
        }
    }

    let id: String
    let name: String?
    let programID: String?
    let seriesTimerID: String?
    let channelID: String?
    let channelName: String?
    let status: String?
    let startDate: String?
    let endDate: String?
    private let embeddedProgram: EmbeddedProgram?

    enum CodingKeys: String, CodingKey {
        case id = "Id", name = "Name", programID = "ProgramId", seriesTimerID = "SeriesTimerId"
        case channelID = "ChannelId", channelName = "ChannelName", status = "Status"
        case startDate = "StartDate", endDate = "EndDate"
        case embeddedProgram = "ProgramInfo"
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(String.self, forKey: .id)
        name = try values.decodeIfPresent(String.self, forKey: .name)
        programID = try values.decodeIfPresent(String.self, forKey: .programID)
        seriesTimerID = try values.decodeIfPresent(String.self, forKey: .seriesTimerID)
        channelID = try values.decodeIfPresent(String.self, forKey: .channelID)
        channelName = try values.decodeIfPresent(String.self, forKey: .channelName)
        status = try values.decodeIfPresent(String.self, forKey: .status)
        startDate = try values.decodeIfPresent(String.self, forKey: .startDate)
        endDate = try values.decodeIfPresent(String.self, forKey: .endDate)
        embeddedProgram = try? values.decodeIfPresent(EmbeddedProgram.self, forKey: .embeddedProgram)
    }

    var start: Date? { ServerDate(startDate).date }
    var end: Date? { ServerDate(endDate).date }
    var isCancelled: Bool { status == "Cancelled" }
    var isRecording: Bool { status == "InProgress" }

    var upcomingAiring: Airing? {
        guard let start, let programID = programID ?? embeddedProgram?.id,
              let channelID = channelID ?? embeddedProgram?.channelID,
              [id, programID, channelID].allSatisfy(Self.isAiringIdentifier),
              id.caseInsensitiveCompare(programID) != .orderedSame else { return nil }
        if let embeddedProgram {
            guard embeddedProgram.id == nil || embeddedProgram.id == programID,
                  embeddedProgram.channelID == nil || embeddedProgram.channelID == channelID,
                  embeddedProgram.start == nil || ServerDate(embeddedProgram.start).date == start else { return nil }
        }
        return Airing(programID: programID, channelID: channelID, start: start)
    }

    var upcomingTitle: String? {
        if upcomingAiring != nil, let name = embeddedProgram?.name, !name.isEmpty { return name }
        return name.flatMap { $0.isEmpty ? nil : $0 }
    }

    static func next24Hours(_ timers: [Self], at now: Date) -> [Self] {
        let counts = Dictionary(grouping: timers, by: { $0.id.lowercased() }).mapValues(\.count)
        return timers.filter { !$0.id.isEmpty && counts[$0.id.lowercased()] == 1 && $0.isInNext24Hours(at: now) }
    }

    fileprivate func isInNext24Hours(at now: Date) -> Bool {
        guard let start else { return false }
        return start < now.addingTimeInterval(86_400) && isUpcoming(at: now)
    }

    private static func isAiringIdentifier(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0)
            || (97...122).contains($0) || $0 == 45 || $0 == 95 }
    }

    private enum ServerDate: Equatable {
        case unset, malformed(String), value(Date)

        private static let calendar: Calendar = {
            var calendar = Calendar(identifier: .iso8601)
            calendar.timeZone = .gmt
            return calendar
        }()

        init(_ field: String?) {
            guard let field else {
                self = .unset
                return
            }
            guard let date = try? Date.ISO8601FormatStyle(includingFractionalSeconds: field.contains(".")).parse(field) else {
                self = .malformed(field)
                return
            }
            let parts = Self.calendar.dateComponents([.era, .year], from: date)
            self = parts.era == 1 && (parts.year ?? 0) > 1 ? .value(date) : .unset
        }

        var date: Date? {
            if case .value(let date) = self { return date }
            return nil
        }
    }

    func isUpcoming(at now: Date) -> Bool {
        guard start != nil, !isCancelled, status != "Completed", status != "Error" else { return false }
        return end.map { $0 > now } ?? true
    }

    func isCancellable(at now: Date) -> Bool {
        if case .malformed = ServerDate(endDate) { return false }
        return isUpcoming(at: now)
    }

    func matches(_ other: Self) -> Bool {
        id.caseInsensitiveCompare(other.id) == .orderedSame && name == other.name && programID == other.programID &&
            seriesTimerID == other.seriesTimerID && channelID == other.channelID &&
            ServerDate(startDate) == ServerDate(other.startDate) && ServerDate(endDate) == ServerDate(other.endDate)
    }
}

struct LiveTVStandaloneGuideTimer: Hashable {
    let id: String
    let airing: ScheduledLiveTVRecording.Airing

    init?(program: LiveTVProgram, channelID: String, at now: Date) {
        guard program.channelID == channelID, !channelID.isEmpty, !program.id.isEmpty,
              let start = program.start, let end = program.end, end > max(start, now),
              let timerID = program.timerID, !timerID.isEmpty else { return nil }
        id = timerID
        airing = .init(programID: program.id, channelID: channelID, start: start)
    }

    func matches(_ timer: ScheduledLiveTVRecording, at now: Date) -> Bool {
        timer.id == id && timer.upcomingAiring == airing && timer.end.map { $0 > now } == true
            && timer.status == (now < airing.start ? "New" : "InProgress")
    }
}

struct LiveTVStandaloneGuideSeries: Hashable {
    enum Failure: LocalizedError {
        case changed, notConfirmed, editNotConfirmed, creationNotConfirmed

        var errorDescription: String? {
            switch self {
            case .changed: String(localized: "The series recording or its selected airing changed. Reopen the guide to see its latest options.")
            case .notConfirmed: String(localized: "The server didn’t confirm that the series recording was canceled.")
            case .editNotConfirmed: String(localized: "The server hasn’t confirmed the updated series settings.")
            case .creationNotConfirmed: String(localized: "The server hasn’t confirmed the new series recording.")
            }
        }
    }

    let id: String
    let airing: ScheduledLiveTVRecording.Airing

    init?(program: LiveTVProgram, channelID: String) {
        guard program.isSeries == true, program.channelID == channelID, !channelID.isEmpty, !program.id.isEmpty,
              let start = program.start, let end = program.end, start < end,
              let seriesID = program.seriesTimerID, !seriesID.isEmpty, seriesID != program.id else { return nil }
        id = seriesID
        airing = .init(programID: program.id, channelID: channelID, start: start)
    }
}

#if os(iOS) || os(tvOS)
struct LiveTVStandaloneGuideCurrentSeries: Hashable {
    let airing: ScheduledLiveTVRecording.Airing
    let end: Date
    let timerID: String?

    init?(program: LiveTVProgram, channelID: String, at now: Date) {
        guard program.isSeries == true, program.seriesTimerID == nil, program.channelID == channelID,
              !channelID.isEmpty, !program.id.isEmpty, let start = program.start, let end = program.end,
              start <= now, now < end else { return nil }
        airing = .init(programID: program.id, channelID: channelID, start: start)
        self.end = end
        timerID = program.timerID
    }
}
#endif

enum LiveTVStandaloneGuideFutureRecording: Hashable {
    case ordinary(ScheduledLiveTVRecording.Airing)
    case skippedSeries(LiveTVStandaloneGuideSeries)

    enum Failure: LocalizedError {
        case changed, notConfirmed

        var errorDescription: String? {
            switch self {
            case .changed: String(localized: "The selected airing or its recording changed. Reopen the guide to see its latest options.")
            case .notConfirmed: String(localized: "The server hasn’t confirmed this airing is scheduled.")
            }
        }
    }

    init?(program: LiveTVProgram, channelID: String) {
        if program.seriesTimerID != nil {
            guard let rule = LiveTVStandaloneGuideSeries(program: program, channelID: channelID) else { return nil }
            self = .skippedSeries(rule)
        } else {
            guard program.channelID == channelID, !channelID.isEmpty, !program.id.isEmpty,
                  let start = program.start, let end = program.end, start < end else { return nil }
            self = .ordinary(.init(programID: program.id, channelID: channelID, start: start))
        }
    }

    var airing: ScheduledLiveTVRecording.Airing {
        switch self {
        case .ordinary(let airing): airing
        case .skippedSeries(let series): series.airing
        }
    }

    var seriesTimerID: String? {
        if case .skippedSeries(let series) = self { return series.id }
        return nil
    }
}

private struct LiveTVGuideSeriesRule: Decodable {
    let id: String
    let channelID: String?
    let recordAnyChannel: Bool?

    enum CodingKeys: String, CodingKey {
        case id = "Id", channelID = "ChannelId", recordAnyChannel = "RecordAnyChannel"
    }
}

struct LiveTVStandaloneGuideRecordingScope {
    let channelID: String
    let authorized: @MainActor () -> Bool
}

private struct LiveTVScheduleResponse<Item: Decodable>: Decodable {
    let items: [Item]
    enum CodingKeys: String, CodingKey { case items = "Items" }
}

private struct LiveTVScheduleUser: Decodable {
    struct Policy: Decodable {
        let isAdministrator: Bool?
        let isDisabled: Bool?
        let canManageLiveTV: Bool?

        enum CodingKeys: String, CodingKey {
            case isAdministrator = "IsAdministrator", isDisabled = "IsDisabled", canManageLiveTV = "EnableLiveTvManagement"
        }
    }

    let id: String
    let policy: Policy?

    enum CodingKeys: String, CodingKey { case id = "Id", policy = "Policy" }
}

private enum LiveTVScheduleCancellation {
    case cancelled, changed(ScheduledLiveTVRecording), unconfirmed
}

extension LiveTVClient {
    func timers() async throws -> [ScheduledLiveTVRecording] {
        let request = try MediaServer(session: session).request(path: ["LiveTv", "Timers"], query: [
            URLQueryItem(name: "UserId", value: session.userID)
        ])
        let response = try await scheduleResponse(for: request)
        return try JSONDecoder().decode(LiveTVScheduleResponse<ScheduledLiveTVRecording>.self, from: response.data).items
    }

    @MainActor
    func upcomingRecordingDetails(_ expected: ScheduledLiveTVRecording, isCurrent: () -> Bool) async throws
        -> (channel: LiveTVItem, program: LiveTVProgram) {
        func requireCurrent() throws {
            try Task.checkCancellation()
            guard isCurrent() else { throw CancellationError() }
        }
        try requireCurrent()
        guard let airing = expected.upcomingAiring, let latest = try await exactScheduledRecording(expected.id) else {
            throw MediaServerError.invalidResponse
        }
        try requireCurrent()
        guard latest.upcomingAiring == airing, latest.isInNext24Hours(at: .now) else { throw MediaServerError.invalidResponse }

        let lineup = try await scheduleResponse(for: channelsRequest())
        try requireCurrent()
        let channels = try JSONDecoder().decode(LiveTVScheduleResponse<LiveTVItem>.self, from: lineup.data).items
        let matchingChannels = channels.filter { $0.id == airing.channelID }
        guard matchingChannels.count == 1, let channel = matchingChannels.first else {
            throw LiveTVGuideProgramWatch.Unavailable.channel
        }

        let request = try MediaServer(session: session).request(path: ["LiveTv", "Programs", airing.programID], query: [
            URLQueryItem(name: "UserId", value: session.userID),
        ])
        let response = try await scheduleResponse(for: request)
        try requireCurrent()
        let program = try JSONDecoder().decode(LiveTVProgram.self, from: response.data)
        guard airing.matches(program), let end = program.end, end > max(airing.start, .now),
              latest.isInNext24Hours(at: .now) else { throw MediaServerError.invalidResponse }
        return (channel, program)
    }

    @MainActor
    func cancelStandaloneGuideRecording(_ target: LiveTVStandaloneGuideTimer, isCurrent: () -> Bool) async throws {
        func requireCurrent() throws {
            try Task.checkCancellation()
            guard isCurrent() else { throw CancellationError() }
        }

        guard session.kind == .jellyfin else { throw MediaServerError.invalidURL }
        try requireCurrent()
        try await requireScheduledRecordingManagement()
        try requireCurrent()
        let lineup = try await scheduleResponse(for: channelsRequest())
        try requireCurrent()
        let channels = try JSONDecoder().decode(LiveTVScheduleResponse<LiveTVItem>.self, from: lineup.data).items
        guard channels.filter({ $0.id == target.airing.channelID }).count == 1 else {
            throw LiveTVGuideProgramWatch.Unavailable.channel
        }

        let request = try MediaServer(session: session).request(path: ["LiveTv", "Programs", target.airing.programID], query: [
            URLQueryItem(name: "UserId", value: session.userID),
        ])
        let response = try await scheduleResponse(for: request)
        try requireCurrent()
        let program = try JSONDecoder().decode(LiveTVProgram.self, from: response.data)
        guard LiveTVStandaloneGuideTimer(program: program, channelID: target.airing.channelID, at: .now) == target,
              let timer = try await exactScheduledRecording(target.id) else {
            throw LiveTVGuideFutureCancellation.Failure.changed
        }
        try requireCurrent()
        let now = Date.now
        guard target.matches(timer, at: now), let end = program.end, end > now else {
            throw LiveTVGuideFutureCancellation.Failure.changed
        }

        switch try await submitScheduledCancellation(timer, requireCurrent: requireCurrent) {
        case .cancelled: return
        case .changed: throw LiveTVGuideFutureCancellation.Failure.changed
        case .unconfirmed: throw LiveTVGuideFutureCancellation.Failure.notConfirmed
        }
    }

    @MainActor
    func cancelStandaloneGuideSeriesRecording(_ target: LiveTVStandaloneGuideSeries, isCurrent: () -> Bool) async throws
        -> LiveTVProgram {
        func requireCurrent() throws {
            try Task.checkCancellation()
            guard isCurrent() else { throw CancellationError() }
        }

        guard session.kind == .jellyfin else { throw MediaServerError.invalidURL }
        try requireCurrent()
        try await requireScheduledRecordingManagement()
        try requireCurrent()
        let lineup = try await scheduleResponse(for: channelsRequest())
        try requireCurrent()
        let channels = try JSONDecoder().decode(LiveTVScheduleResponse<LiveTVItem>.self, from: lineup.data).items
        guard channels.filter({ $0.id == target.airing.channelID }).count == 1 else {
            throw LiveTVGuideProgramWatch.Unavailable.channel
        }

        let request = try MediaServer(session: session).request(path: ["LiveTv", "Programs", target.airing.programID], query: [
            URLQueryItem(name: "UserId", value: session.userID),
        ])
        let result = try await scheduleResponse(for: request)
        try requireCurrent()
        let program = try JSONDecoder().decode(LiveTVProgram.self, from: result.data)
        guard LiveTVStandaloneGuideSeries(program: program, channelID: target.airing.channelID) == target,
              let rule = try await exactGuideSeriesRule(target.id),
              rule.recordAnyChannel == true || rule.channelID == target.airing.channelID else {
            throw LiveTVStandaloneGuideSeries.Failure.changed
        }
        try await submitCancellation(id: target.id, series: true, requireCurrent: requireCurrent)
        guard try await exactGuideSeriesRule(target.id) == nil else {
            throw LiveTVStandaloneGuideSeries.Failure.notConfirmed
        }
        try requireCurrent()
        let readback = try await scheduleResponse(for: request)
        try requireCurrent()
        let updated = try JSONDecoder().decode(LiveTVProgram.self, from: readback.data)
        guard target.airing.matches(updated), updated.seriesTimerID != target.id else {
            throw LiveTVStandaloneGuideSeries.Failure.notConfirmed
        }
        return updated
    }

    #if os(iOS) || os(tvOS)
    @MainActor
    func standaloneGuideSeriesAiring(
        _ target: LiveTVStandaloneGuideSeries,
        savedEdit: (original: SeriesRecordingSettings, draft: SeriesRecordingSettings)? = nil,
        isCurrent: () -> Bool
    ) async throws -> LiveTVProgram {
        guard session.kind == .jellyfin, isCurrent() else { throw CancellationError() }
        try await requireScheduledRecordingManagement()
        try Task.checkCancellation()
        guard isCurrent() else { throw CancellationError() }
        let request = try MediaServer(session: session).request(path: ["LiveTv", "Programs", target.airing.programID], query: [
            URLQueryItem(name: "UserId", value: session.userID),
        ])
        let result = try await scheduleResponse(for: request)
        try Task.checkCancellation()
        let program = try JSONDecoder().decode(LiveTVProgram.self, from: result.data)
        guard isCurrent(), LiveTVStandaloneGuideSeries(program: program, channelID: target.airing.channelID) == target,
              let rule = try await exactGuideSeriesRule(target.id, savedEdit: savedEdit),
              rule.recordAnyChannel == true || rule.channelID == target.airing.channelID else {
            throw LiveTVStandaloneGuideSeries.Failure.changed
        }
        try Task.checkCancellation()
        guard isCurrent() else { throw CancellationError() }
        return program
    }
    #endif

    #if os(iOS)
    @MainActor
    func currentPlayerSeriesAiring(
        _ expected: LiveTVProgram, target: LiveTVStandaloneGuideSeries,
        savedEdit: (original: SeriesRecordingSettings, draft: SeriesRecordingSettings)? = nil,
        isCurrent: () -> Bool
    ) async throws -> LiveTVProgram {
        guard expected.isAiring(at: .now) else { throw LiveTVStandaloneGuideSeries.Failure.changed }
        let confirmed = try await standaloneGuideSeriesAiring(target, savedEdit: savedEdit, isCurrent: isCurrent)
        guard confirmed.end == expected.end, confirmed.isAiring(at: .now) else {
            throw LiveTVStandaloneGuideSeries.Failure.changed
        }
        return confirmed
    }
    #endif

    #if os(iOS) || os(tvOS)
    @MainActor
    func recordStandaloneFutureAiring(_ target: LiveTVStandaloneGuideFutureRecording, isCurrent: () -> Bool) async throws
        -> LiveTVProgram {
        _ = try await submitStandaloneFutureRecording(target, seriesEpisodes: nil, isCurrent: isCurrent)
        let fresh = try await authorizedFutureGuideProgram(target, isCurrent: isCurrent)
        guard let active = LiveTVStandaloneGuideTimer(program: fresh, channelID: target.airing.channelID, at: .now),
              let timer = try await exactScheduledRecording(active.id), active.matches(timer, at: .now),
              timer.seriesTimerID == target.seriesTimerID, timer.end == fresh.end else {
            throw LiveTVStandaloneGuideFutureRecording.Failure.notConfirmed
        }
        try Task.checkCancellation()
        guard isCurrent() else { throw CancellationError() }
        return fresh
    }

    @MainActor
    func createStandaloneFutureSeries(_ airing: ScheduledLiveTVRecording.Airing, episodes: SeriesRecordingEpisodes,
                                      isCurrent: () -> Bool) async throws -> LiveTVProgram {
        let previous = try await submitStandaloneFutureRecording(.ordinary(airing), seriesEpisodes: episodes, isCurrent: isCurrent)
        let fresh = try await authorizedStandaloneGuideProgram(airing, isCurrent: isCurrent)
        guard let linked = LiveTVStandaloneGuideSeries(program: fresh, channelID: airing.channelID),
              linked.airing == airing, fresh.end == previous.end,
              previous.timerID == nil || previous.timerID == fresh.timerID else {
            throw LiveTVStandaloneGuideSeries.Failure.creationNotConfirmed
        }

        try await verifyCreatedGuideSeriesRule(linked, end: fresh.end, episodes: episodes)
        try Task.checkCancellation()
        guard isCurrent() else { throw CancellationError() }
        if fresh.timerID != nil {
            guard let active = LiveTVStandaloneGuideTimer(program: fresh, channelID: airing.channelID, at: .now),
                  let timer = try await exactScheduledRecording(active.id), active.matches(timer, at: .now),
                  timer.end == fresh.end,
                  timer.seriesTimerID == linked.id || (timer.id == previous.timerID && timer.seriesTimerID == nil) else {
                throw LiveTVStandaloneGuideSeries.Failure.creationNotConfirmed
            }
        }
        try Task.checkCancellation()
        guard isCurrent() else { throw CancellationError() }
        return fresh
    }

    @MainActor
    func createStandaloneCurrentSeries(
        _ target: LiveTVStandaloneGuideCurrentSeries, episodes: SeriesRecordingEpisodes, isCurrent: () -> Bool
    ) async throws -> LiveTVProgram {
        let changed = LiveTVStandaloneGuideSeries.Failure.changed
        let unconfirmed = LiveTVStandaloneGuideSeries.Failure.creationNotConfirmed
        try Task.checkCancellation()
        guard session.kind == .jellyfin, isCurrent() else { throw changed }
        let airing = target.airing
        let current = try await authorizedStandaloneGuideProgram(airing, isCurrent: isCurrent)
        guard LiveTVStandaloneGuideCurrentSeries(program: current, channelID: airing.channelID, at: .now) == target else {
            throw changed
        }
        if let id = target.timerID {
            guard let timer = try await exactScheduledRecording(id), timer.id == id,
                  timer.upcomingAiring == airing, timer.end == target.end, timer.seriesTimerID == nil,
                  timer.status == "New" || timer.isRecording else { throw changed }
        }

        let defaultsRequest = try MediaServer(session: session).request(path: ["LiveTv", "Timers", "Defaults"], query: [
            URLQueryItem(name: "ProgramId", value: airing.programID),
        ])
        let defaultsResult = try await scheduleResponse(for: defaultsRequest)
        let defaults = try JSONDecoder().decode(ScheduledLiveTVRecording.self, from: defaultsResult.data)
        guard defaults.upcomingAiring == airing, defaults.end == target.end, defaults.seriesTimerID == nil,
              let fields = try JSONSerialization.jsonObject(with: defaultsResult.data) as? [String: Any] else {
            throw changed
        }
        let request = try recordingRequest(programID: airing.programID, defaults: fields, seriesEpisodes: episodes)
        let latest = try await authorizedStandaloneGuideProgram(airing, isCurrent: isCurrent)
        guard LiveTVStandaloneGuideCurrentSeries(program: latest, channelID: airing.channelID, at: .now) == target else {
            throw changed
        }
        try await submitExactGuideRecording(request, isCurrent: isCurrent)

        var confirmedRule: LiveTVStandaloneGuideSeries?
        let attempts = 16
        for attempt in 0..<attempts {
            if attempt > 0 { try await Task.sleep(for: .milliseconds(500)) }
            let fresh = try await authorizedStandaloneGuideProgram(airing, isCurrent: isCurrent)
            guard fresh.isSeries == true, fresh.end == target.end, fresh.isAiring(at: .now),
                  target.timerID == nil || fresh.timerID == target.timerID else { throw changed }
            guard let linked = LiveTVStandaloneGuideSeries(program: fresh, channelID: airing.channelID) else {
                if confirmedRule != nil { throw changed }
                continue
            }
            if let confirmedRule {
                guard confirmedRule == linked else { throw changed }
            } else {
                try await verifyCreatedGuideSeriesRule(linked, end: target.end, episodes: episodes)
                confirmedRule = linked
            }
            try Task.checkCancellation()
            guard isCurrent() else { throw CancellationError() }

            let lastAttempt = attempt == attempts - 1
            guard let active = LiveTVStandaloneGuideTimer(program: fresh, channelID: airing.channelID, at: .now) else {
                if fresh.timerID == nil, fresh.recordingStatus == nil,
                   (lastAttempt || (episodes == .newOnly && fresh.isRepeat == true)) { return fresh }
                continue
            }
            let timer: ScheduledLiveTVRecording?
            do {
                timer = try await exactScheduledRecording(active.id)
            } catch MediaServerError.http(404) {
                continue
            }
            try Task.checkCancellation()
            guard isCurrent() else { throw CancellationError() }
            guard let timer, timer.id == active.id, timer.upcomingAiring == airing, timer.end == target.end,
                  timer.seriesTimerID == linked.id || (timer.id == target.timerID && timer.seriesTimerID == nil) else {
                throw changed
            }
            guard timer.status == "New" || timer.isRecording else { throw unconfirmed }
            if fresh.recordingStatus == timer.status, timer.isRecording || lastAttempt { return fresh }
        }
        throw unconfirmed
    }

    private func verifyCreatedGuideSeriesRule(
        _ linked: LiveTVStandaloneGuideSeries, end: Date?, episodes: SeriesRecordingEpisodes
    ) async throws {
        let response = try await scheduleResponse(for: seriesRecordingRequest(linked.id))
        let rule = try JSONDecoder().decode(ScheduledLiveTVRecording.self, from: response.data)
        guard rule.id == linked.id, rule.upcomingAiring == linked.airing, rule.end == end,
              var fields = try JSONSerialization.jsonObject(with: response.data) as? [String: Any],
              !episodes.apply(to: &fields) else {
            throw LiveTVStandaloneGuideSeries.Failure.creationNotConfirmed
        }
    }

    @MainActor
    func recordStandaloneCurrentAiring(_ captured: LiveTVRecordingAiring, isCurrent: () -> Bool) async throws
        -> LiveTVProgram {
        enum Failure: LocalizedError {
            case notConfirmed

            var errorDescription: String? {
                String(localized: "The server hasn’t confirmed that this airing is recording.")
            }
        }

        let changed = LiveTVPlaybackRecordingError.airingChanged
        try Task.checkCancellation()
        guard session.kind == .jellyfin, isCurrent(), captured.program.channelID == captured.channelID,
              let start = captured.program.start, let end = captured.program.end, captured.program.isAiring(at: .now),
              captured.target(for: .recordProgram) != nil else { throw changed }
        let airing = ScheduledLiveTVRecording.Airing(programID: captured.program.id, channelID: captured.channelID, start: start)
        let defaultsRequest = try MediaServer(session: session).request(path: ["LiveTv", "Timers", "Defaults"], query: [
            URLQueryItem(name: "ProgramId", value: airing.programID),
        ])
        let defaultsResult = try await scheduleResponse(for: defaultsRequest)
        let defaults = try JSONDecoder().decode(ScheduledLiveTVRecording.self, from: defaultsResult.data)
        let latest = try await recordingAiring(channelID: airing.channelID)
        try captured.validate(.recordProgram, against: latest)
        let current = try await authorizedStandaloneGuideProgram(airing, isCurrent: isCurrent)
        guard let latest, airing.matches(latest.program), latest.program.end == end,
              current.end == end, current.timerID == nil, current.seriesTimerID == captured.program.seriesTimerID,
              current.seriesTimerID == latest.seriesTimerID, current.isAiring(at: .now),
              defaults.upcomingAiring == airing, defaults.end == end, defaults.seriesTimerID == nil,
              let fields = try JSONSerialization.jsonObject(with: defaultsResult.data) as? [String: Any] else {
            throw changed
        }

        let request = try recordingRequest(programID: airing.programID, defaults: fields, seriesEpisodes: nil)
        try Task.checkCancellation()
        guard isCurrent() else { throw CancellationError() }
        do {
            _ = try await scheduleResponse(for: request)
        } catch MediaServerError.http(let status) where status < 500 {
            throw MediaServerError.http(status)
        } catch {
            // A lost response can follow an accepted recording. Read back without repeating the request.
            try Task.checkCancellation()
        }

        for attempt in 0..<16 {
            if attempt > 0 { try await Task.sleep(for: .milliseconds(500)) }
            let fresh = try await authorizedStandaloneGuideProgram(airing, isCurrent: isCurrent)
            guard fresh.end == end, fresh.isAiring(at: .now), fresh.seriesTimerID == current.seriesTimerID else {
                throw changed
            }
            guard let active = LiveTVStandaloneGuideTimer(program: fresh, channelID: airing.channelID, at: .now) else {
                continue
            }

            let timer: ScheduledLiveTVRecording?
            do {
                timer = try await exactScheduledRecording(active.id)
            } catch MediaServerError.http(404) {
                continue
            }
            try Task.checkCancellation()
            guard isCurrent() else { throw CancellationError() }
            guard let timer, timer.end == end, timer.id == active.id, timer.upcomingAiring == airing,
                  timer.seriesTimerID == current.seriesTimerID else { throw changed }
            if active.matches(timer, at: .now), fresh.recordingStatus == "InProgress" { return fresh }
            guard timer.status == "New" || timer.isRecording else { throw Failure.notConfirmed }
        }
        throw Failure.notConfirmed
    }

    @MainActor
    private func submitStandaloneFutureRecording(
        _ target: LiveTVStandaloneGuideFutureRecording, seriesEpisodes: SeriesRecordingEpisodes?, isCurrent: () -> Bool
    ) async throws -> LiveTVProgram {
        try Task.checkCancellation()
        guard session.kind == .jellyfin, isCurrent(), target.airing.start > .now else {
            throw LiveTVStandaloneGuideFutureRecording.Failure.changed
        }

        let defaultsRequest = try MediaServer(session: session).request(path: ["LiveTv", "Timers", "Defaults"], query: [
            URLQueryItem(name: "ProgramId", value: target.airing.programID),
        ])
        let defaultsResult = try await scheduleResponse(for: defaultsRequest)
        let settings = try JSONDecoder().decode(ScheduledLiveTVRecording.self, from: defaultsResult.data)
        let current = try await authorizedFutureGuideProgram(target, isCurrent: isCurrent)
        let isEligible = seriesEpisodes == nil ? current.timerID == nil : (current.isSeries == true && target.seriesTimerID == nil)
        guard isEligible, target.airing.start > .now, settings.upcomingAiring == target.airing,
              settings.end == current.end, settings.seriesTimerID == nil,
              let defaults = try JSONSerialization.jsonObject(with: defaultsResult.data) as? [String: Any] else {
            throw LiveTVStandaloneGuideFutureRecording.Failure.changed
        }

        let request = try recordingRequest(programID: target.airing.programID, defaults: defaults, seriesEpisodes: seriesEpisodes)
        try await submitExactGuideRecording(request, isCurrent: isCurrent)
        return current
    }

    @MainActor
    private func submitExactGuideRecording(_ request: URLRequest, isCurrent: () -> Bool) async throws {
        try Task.checkCancellation()
        guard isCurrent() else { throw CancellationError() }
        do {
            _ = try await scheduleResponse(for: request)
        } catch MediaServerError.http(let status) where status < 500 {
            throw MediaServerError.http(status)
        } catch {
            // A lost response can follow an accepted recording. Read back without repeating the request.
            try Task.checkCancellation()
        }
    }

    @MainActor
    private func authorizedFutureGuideProgram(_ target: LiveTVStandaloneGuideFutureRecording, isCurrent: () -> Bool) async throws
        -> LiveTVProgram {
        if case .skippedSeries(let series) = target {
            return try await standaloneGuideSeriesAiring(series, isCurrent: isCurrent)
        }

        let program = try await authorizedStandaloneGuideProgram(target.airing, isCurrent: isCurrent)
        guard LiveTVStandaloneGuideFutureRecording(program: program, channelID: target.airing.channelID) == target else {
            throw LiveTVStandaloneGuideFutureRecording.Failure.changed
        }
        return program
    }

    @MainActor
    private func authorizedStandaloneGuideProgram(_ airing: ScheduledLiveTVRecording.Airing, isCurrent: () -> Bool) async throws
        -> LiveTVProgram {
        guard isCurrent() else { throw CancellationError() }
        try await requireScheduledRecordingManagement()
        try Task.checkCancellation()
        guard isCurrent() else { throw CancellationError() }
        let request = try MediaServer(session: session).request(path: ["LiveTv", "Programs", airing.programID], query: [
            URLQueryItem(name: "UserId", value: session.userID),
        ])
        let result = try await scheduleResponse(for: request)
        try Task.checkCancellation()
        guard isCurrent() else { throw CancellationError() }
        let program = try JSONDecoder().decode(LiveTVProgram.self, from: result.data)
        guard airing.matches(program) else {
            throw LiveTVStandaloneGuideFutureRecording.Failure.changed
        }
        return program
    }
    #endif

    private func exactGuideSeriesRule(
        _ id: String, savedEdit: (original: SeriesRecordingSettings, draft: SeriesRecordingSettings)? = nil
    ) async throws -> LiveTVGuideSeriesRule? {
        let request = try seriesRecordingRequest(id)
        let response: (data: Data, status: Int)
        do {
            response = try await scheduleResponse(for: request)
        } catch MediaServerError.http(404) {
            return nil
        }

        let rule = try JSONDecoder().decode(LiveTVGuideSeriesRule?.self, from: response.data)
        if let rule, rule.id != id { throw LiveTVStandaloneGuideSeries.Failure.changed }
        if let savedEdit, rule != nil {
            guard var fields = try JSONSerialization.jsonObject(with: response.data) as? [String: Any],
                  try !savedEdit.draft.applyingChanges(from: savedEdit.original, to: &fields, provider: session.kind) else {
                throw LiveTVStandaloneGuideSeries.Failure.editNotConfirmed
            }
        }
        return rule
    }

    @MainActor
    fileprivate func cancelScheduledRecording(
        _ expected: ScheduledLiveTVRecording, isCurrent: () -> Bool
    ) async throws -> LiveTVScheduleCancellation {
        func requireCurrent() throws {
            try Task.checkCancellation()
            guard isCurrent() else { throw CancellationError() }
        }

        try requireCurrent()
        try await requireScheduledRecordingManagement()
        try requireCurrent()
        guard let fresh = try await exactScheduledRecording(expected.id) else {
            try requireCurrent()
            return .cancelled
        }
        try requireCurrent()
        guard expected.matches(fresh) else { return .changed(fresh) }
        if fresh.isCancelled { return .cancelled }
        guard fresh.isCancellable(at: .now) else { return .changed(fresh) }

        return try await submitScheduledCancellation(expected, requireCurrent: requireCurrent)
    }

    @MainActor
    private func submitScheduledCancellation(_ expected: ScheduledLiveTVRecording, requireCurrent: () throws -> Void) async throws
        -> LiveTVScheduleCancellation {
        try await submitCancellation(id: expected.id, series: false, requireCurrent: requireCurrent)
        let confirmed = try await exactScheduledRecording(expected.id)
        try requireCurrent()
        guard let confirmed else { return .cancelled }
        guard expected.matches(confirmed) else { return .changed(confirmed) }
        return confirmed.isCancelled ? .cancelled : .unconfirmed
    }

    @MainActor
    private func submitCancellation(id: String, series: Bool, requireCurrent: () throws -> Void) async throws {
        try requireCurrent()
        let request = try cancellationRequest(id, series: series)
        do {
            _ = try await scheduleResponse(for: request)
        } catch MediaServerError.http(let status) where status < 500 && status != 404 {
            throw MediaServerError.http(status)
        } catch {
            // A lost response may follow a committed cancellation. Read back once without replaying the DELETE.
            try requireCurrent()
        }

        try requireCurrent()
    }

    private func requireScheduledRecordingManagement() async throws {
        let accountPath = session.kind == .emby ? session.userID : "Me"
        let request = try MediaServer(session: session).request(path: ["Users", accountPath])
        let response = try await scheduleResponse(for: request)
        let user = try JSONDecoder().decode(LiveTVScheduleUser.self, from: response.data)
        guard user.id.caseInsensitiveCompare(session.userID) == .orderedSame,
              let policy = user.policy, policy.isDisabled != true,
              policy.canManageLiveTV == true || (session.kind == .jellyfin && policy.isAdministrator == true) else {
            throw MediaServerError.http(403)
        }
    }

    private func exactScheduledRecording(_ id: String) async throws -> ScheduledLiveTVRecording? {
        let request = try MediaServer(session: session).request(path: ["LiveTv", "Timers", id])
        let response: (data: Data, status: Int)
        do {
            response = try await scheduleResponse(for: request)
        } catch MediaServerError.http(404) where session.kind == .emby {
            return nil
        }
        if session.kind == .emby, response.status == 204, response.data.isEmpty {
            return nil
        }
        let timer = try JSONDecoder().decode(ScheduledLiveTVRecording?.self, from: response.data)
        if let timer, timer.id.caseInsensitiveCompare(id) != .orderedSame {
            throw MediaServerError.invalidResponse
        }
        return timer
    }

    func scheduleResponse(for request: URLRequest) async throws -> (data: Data, status: Int) {
        guard let url = request.url, PlaybackHTTP.sameOrigin(url, session.baseURL) else {
            throw MediaServerError.invalidURL
        }
        var request = request
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.httpShouldHandleCookies = false
        let (bytes, response) = try await MediaServer.stream(for: request, allowsRedirects: false)
        defer { bytes.task.cancel() }
        guard response.url == url else { throw MediaServerError.invalidResponse }
        guard (200..<300).contains(response.statusCode) else { throw MediaServerError.http(response.statusCode) }
        let data = try await withTaskCancellationHandler {
            try await MediaServer.readBoundedBody(bytes, expectedLength: response.expectedContentLength,
                                                  limit: 16 * 1024 * 1024, oversizedError: MediaServerError.invalidResponse)
        } onCancel: {
            bytes.task.cancel()
        }
        return (data, response.statusCode)
    }
}

struct LiveTVScheduleView: View {
    private struct Day: Identifiable {
        let id: Date
        let recordings: [ScheduledLiveTVRecording]
    }

    private struct Selection: Hashable {
        let scope: HomeLiveTV.Scope
        let recording: ScheduledLiveTVRecording
    }

    let client: LiveTVClient
    @Environment(Accounts.self) private var accounts
    @Environment(\.calendar) private var calendar
    @Environment(\.locale) private var locale
    @State private var loadedScope: HomeLiveTV.Scope?
    @State private var recordings: [ScheduledLiveTVRecording]?
    @State private var loadRevision = UUID()
    @State private var loadError: String?
    @State private var confirmation: Selection?
    @State private var cancellation: Selection?
    @State private var cancellationError: String?

    private var scope: HomeLiveTV.Scope? { HomeLiveTV.scope(session: client.session, accounts: accounts) }

    var body: some View {
        List {
            if let scope, loadedScope == scope {
                if let recordings {
                    schedule(recordings, scope: scope)
                } else if let loadError {
                    VStack(alignment: .leading, spacing: 12) {
                        Text(loadError).foregroundStyle(.secondary)
                        Button("Try Again") { Task { await reload(scope) } }
                    }
                } else {
                    ProgressView()
                }
            } else if scope != nil {
                ProgressView()
            }
        }
        .navigationTitle("Scheduled Recordings")
        .task(id: scope) {
            if let scope { await reload(scope) }
        }
        .task(id: cancellation) {
            if let cancellation { await cancel(cancellation) }
        }
        .onChange(of: scope) { _, _ in
            confirmation = nil
            cancellation = nil
            cancellationError = nil
        }
        .onDisappear {
            confirmation = nil
            cancellation = nil
            loadRevision = UUID()
        }
        #if os(iOS)
        .refreshable {
            if let scope { await reload(scope) }
        }
        #endif
        .confirmationDialog("Cancel Recording?", isPresented: Binding(
            get: { confirmation != nil }, set: { if !$0 { confirmation = nil } }
        ), titleVisibility: .visible, presenting: confirmation) { target in
            Button("Cancel Recording", role: .destructive) {
                guard scope == target.scope, cancellation == nil else { return }
                loadRevision = UUID()
                cancellation = target
            }
        } message: { target in
            Text(target.recording.name ?? "")
        }
        .alert("Scheduled Recording", isPresented: Binding(
            get: { cancellationError != nil }, set: { if !$0 { cancellationError = nil } }
        )) {
            Button("OK", role: .cancel) { cancellationError = nil }
        } message: {
            Text(cancellationError ?? "")
        }
    }

    @ViewBuilder
    private func schedule(_ recordings: [ScheduledLiveTVRecording], scope: HomeLiveTV.Scope) -> some View {
        let now = Date.now
        let idCounts = Dictionary(grouping: recordings, by: { $0.id.lowercased() }).mapValues(\.count)
        let upcoming = recordings.filter { timer in
            !timer.id.isEmpty && idCounts[timer.id.lowercased()] == 1 && timer.isUpcoming(at: now)
        }
        let grouped = Dictionary(grouping: upcoming) { timer in
            calendar.startOfDay(for: timer.start ?? now)
        }
        let days = grouped.map { Day(id: $0.key, recordings: $0.value) }.sorted { $0.id < $1.id }
        if days.isEmpty {
            ContentUnavailableView("No Scheduled Recordings", systemImage: "calendar")
        }
        ForEach(days) { day in
            Section {
                ForEach(day.recordings, id: \.id) { timer in
                    Button {
                        confirmation = Selection(scope: scope, recording: timer)
                    } label: {
                        Label {
                            VStack(alignment: .leading, spacing: 4) {
                                if let name = timer.name, !name.isEmpty {
                                    Text(name)
                                } else {
                                    Text("Scheduled Recording")
                                }
                                if let start = timer.start {
                                    Text(start, format: .dateTime.hour().minute())
                                        .foregroundStyle(.secondary)
                                }
                                if let channel = timer.channelName, !channel.isEmpty {
                                    Text(channel)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .foregroundStyle(Color.primary)
                        } icon: {
                            Image(systemName: timer.isRecording ? "record.circle" : "calendar.badge.clock")
                                .foregroundStyle(timer.isRecording ? Color.red : Color.accentColor)
                        }
                    }
                    .disabled(cancellation != nil || !timer.isCancellable(at: now))
                    .accessibilityIdentifier("liveTV.schedule.\(timer.id)")
                }
            } header: {
                Text(dayLabel(day.id, now: now))
            }
        }
    }

    private func dayLabel(_ day: Date, now: Date) -> String {
        let currentDay = calendar.startOfDay(for: now)
        if let offset = calendar.dateComponents([.day], from: currentDay, to: day).day, (-1...1).contains(offset) {
            let formatter = RelativeDateTimeFormatter()
            formatter.calendar = calendar
            formatter.locale = locale
            formatter.dateTimeStyle = .named
            return formatter.localizedString(from: DateComponents(day: offset)).capitalized(with: locale)
        }
        var format = Date.FormatStyle().weekday(.abbreviated).month(.abbreviated).day().locale(locale)
        format.calendar = calendar
        format.timeZone = calendar.timeZone
        return day.formatted(format)
    }

    private func reload(_ expectedScope: HomeLiveTV.Scope) async {
        guard scope == expectedScope, cancellation == nil else { return }
        if loadedScope != expectedScope {
            recordings = nil
            loadedScope = expectedScope
        }
        let revision = UUID()
        loadRevision = revision
        loadError = nil
        do {
            let loaded = try await client.timers()
            guard !Task.isCancelled, scope == expectedScope, loadRevision == revision else { return }
            recordings = loaded
        } catch {
            guard !Task.isCancelled, scope == expectedScope, loadRevision == revision else { return }
            loadError = error.localizedDescription
        }
    }

    private func cancel(_ target: Selection) async {
        defer {
            if cancellation == target { cancellation = nil }
        }
        func isCurrent() -> Bool { scope == target.scope && cancellation == target }
        do {
            let result = try await client.cancelScheduledRecording(target.recording, isCurrent: isCurrent)
            guard !Task.isCancelled, isCurrent() else { return }
            switch result {
            case .cancelled:
                recordings?.removeAll { $0.id == target.recording.id }
            case .changed(let latest):
                if let index = recordings?.firstIndex(where: { $0.id == target.recording.id }) {
                    recordings?[index] = latest
                }
                cancellationError = String(localized: "This recording changed. Review the latest schedule and try again.")
            case .unconfirmed:
                cancellationError = LiveTVGuideFutureCancellation.Failure.notConfirmed.localizedDescription
            }
        } catch {
            guard !Task.isCancelled, isCurrent(), !(error is CancellationError) else { return }
            cancellationError = error.localizedDescription
        }
    }
}
