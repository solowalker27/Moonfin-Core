import Foundation

struct LiveTVRecordingTimer: Decodable {
    let id: String?
    let programID: String?
    let seriesTimerID: String?
    let status: String?
    let startDate: String?

    enum CodingKeys: String, CodingKey {
        case id = "Id", programID = "ProgramId", seriesTimerID = "SeriesTimerId", status = "Status", startDate = "StartDate"
    }

    var start: Date? {
        guard let startDate else { return nil }
        return try? Date.ISO8601FormatStyle(includingFractionalSeconds: startDate.contains(".")).parse(startDate)
    }
}

enum LiveTVRecordingAction: Hashable {
    case recordProgram, cancelProgram, recordSeries, editSeries, cancelSeries
}

struct LiveTVRecordingAiring: Identifiable {
    let channelID: String
    let program: LiveTVProgram
    let timerID: String?
    let seriesTimerID: String?
    let isRecording: Bool
    let nextSeriesRecording: Date?

    var id: String {
        "\(channelID)#\(program.id)#\(program.startDate ?? "")"
    }

    var actions: [LiveTVRecordingAction] {
        var result: [LiveTVRecordingAction] = [timerID == nil ? .recordProgram : .cancelProgram]
        if seriesTimerID != nil {
            result += [.editSeries, .cancelSeries]
        } else if program.isSeries == true {
            result.append(.recordSeries)
        }
        return result
    }

    static func current(channelID: String, programs: [LiveTVProgram], timers: [LiveTVRecordingTimer], at now: Date) -> Self? {
        guard let program = programs.first(where: {
            usableID($0.id) != nil && ($0.channelID == nil || sameID($0.channelID, channelID)) && $0.isAiring(at: now)
        }) else { return nil }

        let matching = timers.filter {
            usableID($0.id) != nil && (sameID($0.id, program.timerID) || sameID($0.programID, program.id))
        }
        let timer = matching.first { $0.status == "InProgress" } ?? matching.first { $0.status == "New" }
        let series = usableID(timer?.seriesTimerID) ?? usableID(program.seriesTimerID)
        let next = timers.filter { $0.status == "New" && sameID($0.seriesTimerID, series) }
            .compactMap(\.start)
            .filter { $0 > now }
            .min()
        return Self(channelID: channelID, program: program, timerID: timer?.id, seriesTimerID: series,
                    isRecording: timer?.status == "InProgress", nextSeriesRecording: next)
    }

    func target(for action: LiveTVRecordingAction) -> String? {
        guard actions.contains(action) else { return nil }
        switch action {
        case .recordProgram, .recordSeries: return program.id
        case .cancelProgram: return timerID
        case .editSeries, .cancelSeries: return seriesTimerID
        }
    }

    func matchesProgram(_ candidate: LiveTVProgram) -> Bool {
        Self.sameID(program.id, candidate.id) && program.start == candidate.start
            && (candidate.channelID == nil || Self.sameID(channelID, candidate.channelID))
    }

    func validateCurrent(against latest: Self?) throws {
        guard let latest, Self.sameID(channelID, latest.channelID), matchesProgram(latest.program) else {
            throw LiveTVPlaybackRecordingError.airingChanged
        }
    }

    func validate(_ action: LiveTVRecordingAction, against latest: Self?) throws {
        try validateCurrent(against: latest)
        guard Self.sameID(target(for: action), latest?.target(for: action)) else {
            throw LiveTVPlaybackRecordingError.airingChanged
        }
    }

    private static func usableID(_ id: String?) -> String? {
        guard let id, !id.isEmpty else { return nil }
        return id
    }

    private static func sameID(_ lhs: String?, _ rhs: String?) -> Bool {
        guard let lhs = usableID(lhs), let rhs = usableID(rhs) else { return false }
        return lhs.replacingOccurrences(of: "-", with: "") == rhs.replacingOccurrences(of: "-", with: "")
    }
}

enum LiveTVGuideRecording {
    static func validate(_ expected: LiveTVProgram, against programs: [LiveTVProgram], at now: Date, series: Bool) throws {
        guard !expected.id.isEmpty, let channelID = expected.channelID, !channelID.isEmpty,
              let expectedStart = expected.start, let latest = programs.first(where: {
                  $0.id == expected.id && $0.channelID == channelID && $0.start == expectedStart
              }), let end = latest.end, end > expectedStart, end > now else {
            throw LiveTVPlaybackRecordingError.airingChanged
        }
        let canRecord = series
            ? latest.isSeries == true && latest.seriesTimerID?.isEmpty != false
            : now < expectedStart && latest.timerID?.isEmpty != false
        guard canRecord else { throw LiveTVPlaybackRecordingError.airingChanged }
    }
}

struct LiveTVGuideFutureCancellation: Hashable {
    enum Failure: LocalizedError {
        case changed, notConfirmed

        var errorDescription: String? {
            switch self {
            case .changed: String(localized: "The scheduled program or recording changed. Reopen the guide to see its latest options.")
            case .notConfirmed: String(localized: "The server didn’t confirm that the recording was cancelled.")
            }
        }
    }

    let channelID: String
    let programID: String
    let start: Date
    let timerID: String

    init?(program: LiveTVProgram, channelID: String, now: Date) {
        guard !program.id.isEmpty, !channelID.isEmpty, program.channelID == channelID,
              let start = program.start, let end = program.end, now < start, start < end,
              let timerID = program.timerID, !timerID.isEmpty else { return nil }
        self.channelID = channelID
        programID = program.id
        self.start = start
        self.timerID = timerID
    }

    func validate(programs: [LiveTVProgram], timers: [LiveTVRecordingTimer], now: Date) throws {
        let airings = programs.filter { $0.id == programID && $0.channelID == channelID && $0.start == start }
        let bookings = timers.filter { $0.id == timerID }
        guard airings.count == 1, let airing = airings.first,
              Self(program: airing, channelID: channelID, now: now) == self,
              bookings.count == 1, let booking = bookings.first, matches(booking), booking.status == "New" else {
            throw Failure.changed
        }
    }

    func confirmCancellation(in timers: [LiveTVRecordingTimer]) throws {
        let bookings = timers.filter { $0.id == timerID }
        if bookings.isEmpty { return }
        guard bookings.count == 1, let booking = bookings.first, matches(booking), booking.status == "Cancelled" else {
            throw Failure.notConfirmed
        }
    }

    private func matches(_ booking: LiveTVRecordingTimer) -> Bool {
        booking.id == timerID && booking.programID == programID && booking.start == start
    }
}

enum LiveTVPlaybackRecordingError: LocalizedError {
    case airingChanged

    var errorDescription: String? {
        "The current program or recording changed. Open Record to see its latest options."
    }
}
