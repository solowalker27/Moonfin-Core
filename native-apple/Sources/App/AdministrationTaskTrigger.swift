import Foundation

struct AdministrationTaskTrigger: Codable, Equatable, Sendable {
    enum Kind: String, CaseIterable, Identifiable, Sendable {
        case daily = "DailyTrigger"
        case weekly = "WeeklyTrigger"
        case interval = "IntervalTrigger"
        case startup = "StartupTrigger"

        var id: Self { self }

        var title: String {
            switch self {
            case .daily: "Daily"
            case .weekly: "Weekly"
            case .interval: "Interval"
            case .startup: "At Server Startup"
            }
        }
    }

    enum Weekday: String, CaseIterable, Identifiable, Sendable {
        case sunday = "Sunday", monday = "Monday", tuesday = "Tuesday", wednesday = "Wednesday"
        case thursday = "Thursday", friday = "Friday", saturday = "Saturday"

        var id: Self { self }

        var title: String { Calendar.current.weekdaySymbols[Self.allCases.firstIndex(of: self) ?? 0] }
    }

    static let ticksPerMinute: Int64 = 600_000_000
    private let fields: [String: Value]

    var type: String? { fields["Type"]?.text }
    var kind: Kind? { type.flatMap(Kind.init(rawValue:)) }
    var timeOfDayTicks: Int64? { fields["TimeOfDayTicks"]?.integer }
    var maximumRuntimeTicks: Int64? { fields["MaxRuntimeTicks"]?.integer }
    var intervalTicks: Int64? { fields["IntervalTicks"]?.integer }
    var weekday: Weekday? { fields["DayOfWeek"]?.text.flatMap(Weekday.init(rawValue:)) }
    var isSystemEvent: Bool { type == "SystemEventTrigger" }

    static func interval(minutes: Int) -> Self {
        Self(kind: .interval, hour: 0, minute: 0, weekday: .sunday, intervalMinutes: minutes, runtimeMinutes: 0)
    }

    init(kind: Kind, hour: Int, minute: Int, weekday: Weekday, intervalMinutes: Int, runtimeMinutes: Int) {
        var fields: [String: Value] = ["Type": .string(kind.rawValue)]
        if kind == .daily || kind == .weekly {
            let minutes = min(23, max(0, hour)) * 60 + min(59, max(0, minute))
            fields["TimeOfDayTicks"] = .int(Int64(minutes) * Self.ticksPerMinute)
        }
        if kind == .weekly { fields["DayOfWeek"] = .string(weekday.rawValue) }
        if kind == .interval { fields["IntervalTicks"] = .int(Self.ticks(minutes: max(1, intervalMinutes))) }
        if runtimeMinutes > 0 { fields["MaxRuntimeTicks"] = .int(Self.ticks(minutes: runtimeMinutes)) }
        self.fields = fields
    }

    init(from decoder: Decoder) throws {
        fields = try decoder.singleValueContainer().decode([String: Value].self)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(fields)
    }

    private static func ticks(minutes: Int) -> Int64 {
        min(Int64(minutes), Int64.max / ticksPerMinute) * ticksPerMinute
    }

    private enum Value: Codable, Equatable, Sendable {
        case null
        case bool(Bool)
        case int(Int64)
        case double(Double)
        case string(String)
        case array([Self])
        case object([String: Self])

        var integer: Int64? {
            if case .int(let value) = self { value } else { nil }
        }

        var text: String? {
            if case .string(let value) = self { value } else { nil }
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if container.decodeNil() { self = .null }
            else if let value = try? container.decode(Bool.self) { self = .bool(value) }
            else if let value = try? container.decode(Int64.self) { self = .int(value) }
            else if let value = try? container.decode(Double.self) { self = .double(value) }
            else if let value = try? container.decode(String.self) { self = .string(value) }
            else if let value = try? container.decode([Self].self) { self = .array(value) }
            else { self = .object(try container.decode([String: Self].self)) }
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.singleValueContainer()
            switch self {
            case .null: try container.encodeNil()
            case .bool(let value): try container.encode(value)
            case .int(let value): try container.encode(value)
            case .double(let value): try container.encode(value)
            case .string(let value): try container.encode(value)
            case .array(let value): try container.encode(value)
            case .object(let value): try container.encode(value)
            }
        }
    }
}
