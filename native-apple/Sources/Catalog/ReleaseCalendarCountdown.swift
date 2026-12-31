import Foundation

enum ReleaseCalendarDisplay: String, Codable, CaseIterable, Identifiable {
    case agenda, month, countdown

    var id: Self { self }
    var title: String {
        switch self {
        case .agenda: "Agenda"
        case .month: "Month Grid"
        case .countdown: "Countdown"
        }
    }
}

enum ReleaseCalendarAgendaPeriod: CaseIterable, Hashable {
    case upcoming, recent

    func orderedDays(_ days: [Date], now: Date, calendar: Calendar) -> [Date] {
        let today = calendar.startOfDay(for: now)
        switch self {
        case .upcoming: return days.filter { $0 >= today }.sorted()
        case .recent: return days.filter { $0 < today }.sorted(by: >)
        }
    }

    func orderedEntries(_ entries: [ReleaseCalendarEntry]) -> [ReleaseCalendarEntry] {
        self == .recent ? Array(entries.reversed()) : entries
    }
}

struct ReleaseCalendarCountdownConfiguration: Decodable, Equatable, Sendable {
    let daysBack: Int
    let daysAhead: Int

    init(daysBack: Int = 14, daysAhead: Int = 90) {
        self.daysBack = max(0, daysBack)
        self.daysAhead = max(0, daysAhead)
    }

    private enum CodingKeys: String, CodingKey {
        case daysBack = "calendarDaysBack", daysAhead = "calendarDaysAhead"
        case capitalizedDaysBack = "CalendarDaysBack", capitalizedDaysAhead = "CalendarDaysAhead"
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let back = try? values.decode(Int.self, forKey: .daysBack)
        let ahead = try? values.decode(Int.self, forKey: .daysAhead)
        self.init(daysBack: back ?? (try? values.decode(Int.self, forKey: .capitalizedDaysBack)) ?? 14,
                  daysAhead: ahead ?? (try? values.decode(Int.self, forKey: .capitalizedDaysAhead)) ?? 90)
    }
}

struct ReleaseCalendarCountdown {
    let featured: ReleaseCalendarEntry?
    let target: Date?
    let thisWeek: [ReleaseCalendarEntry]
    let readyToWatch: [ReleaseCalendarEntry]

    init(entries: [ReleaseCalendarEntry], now: Date, calendar: Calendar) {
        let sorted = entries.sorted { $0.precedes($1, calendar: calendar) }
        let day = calendar.startOfDay(for: now)
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: day) ?? now
        let endOfWeek = calendar.date(byAdding: .day, value: 7, to: day) ?? now
        let ready = sorted.reversed().filter { $0.date < tomorrow && $0.playableID != nil }
        let next = sorted.first { $0.availability(at: now, calendar: calendar) == .upcoming }
        let featured = next ?? ready.first

        self.featured = featured
        target = next?.releaseCutoff(calendar: calendar)
        thisWeek = sorted.filter {
            $0.id != featured?.id && $0.date >= day && $0.date < endOfWeek &&
                $0.availability(at: now, calendar: calendar) == .upcoming
        }
        readyToWatch = ready.filter { $0.id != featured?.id }
    }
}

extension ReleaseCalendarWindow {
    static func countdown(containing now: Date, calendar: Calendar, configuration: ReleaseCalendarCountdownConfiguration) -> Self {
        configuredRange(containing: now, calendar: calendar, configuration: configuration)
    }

    static func configuredRange(containing now: Date, calendar: Calendar, configuration: ReleaseCalendarCountdownConfiguration) -> Self {
        let day = calendar.startOfDay(for: now)
        let start = calendar.date(byAdding: .day, value: -configuration.daysBack, to: day) ?? day
        let last = calendar.date(byAdding: .day, value: configuration.daysAhead, to: day) ?? day
        let end = calendar.date(byAdding: .day, value: 1, to: last) ?? last
        return Self(interval: DateInterval(start: start, end: end), calendar: calendar)
    }
}

extension ReleaseCalendarEntry {
    func precedes(_ other: Self, calendar: Calendar) -> Bool {
        let day = calendar.startOfDay(for: date)
        let otherDay = calendar.startOfDay(for: other.date)
        if day != otherDay { return day < otherDay }
        if hasTime != other.hasTime { return hasTime }
        if date != other.date { return date < other.date }
        return title.localizedStandardCompare(other.title) == .orderedAscending
    }
}
