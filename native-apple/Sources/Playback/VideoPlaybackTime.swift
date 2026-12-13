import Foundation

enum VideoPlaybackTimeSlot: String, CaseIterable, Identifiable {
    case none, elapsed, totalDuration, timeRemaining, endsAt, time

    var id: Self { self }

    var title: LocalizedStringResource {
        switch self {
        case .none: LocalizedStringResource("None")
        case .elapsed: LocalizedStringResource("Time elapsed")
        case .totalDuration: MusicPlaybackTimeDisplay.totalDuration.title
        case .timeRemaining: MusicPlaybackTimeDisplay.timeRemaining.title
        case .endsAt: MusicPlaybackTimeDisplay.endsAt.title
        case .time: LocalizedStringResource("Time")
        }
    }
}

struct VideoPlaybackTimeLayout: Equatable {
    enum Position: String, CaseIterable, Identifiable {
        case aboveLeft, aboveCenter, aboveRight, belowLeft, belowCenter, belowRight

        static let above: [Self] = [.aboveLeft, .aboveCenter, .aboveRight]
        static let below: [Self] = [.belowLeft, .belowCenter, .belowRight]

        var id: Self { self }

        var title: LocalizedStringResource {
            switch self {
            case .aboveLeft, .belowLeft: "Left"
            case .aboveCenter, .belowCenter: "Center"
            case .aboveRight, .belowRight: "Right"
            }
        }

        var defaultSlot: VideoPlaybackTimeSlot {
            switch self {
            case .aboveRight: .endsAt
            case .belowLeft: .elapsed
            case .belowRight: .totalDuration
            default: .none
            }
        }
    }

    var isEnabled = false
    var pauseWhileScrubbing = true
    private var slots: [Position: VideoPlaybackTimeSlot] = [:]

    subscript(position: Position) -> VideoPlaybackTimeSlot {
        get { slots[position] ?? position.defaultSlot }
        set { slots[position] = newValue == position.defaultSlot ? nil : newValue }
    }
}

struct VideoPlaybackTimePreferences {
    static let storageKey = "videoPlaybackTimeLayoutByProfile"
    private var fields: [String: [String: String]]

    init(data: Data) {
        fields = (try? JSONDecoder().decode([String: [String: String]].self, from: data)) ?? [:]
    }

    func layout(for accountID: String?) -> VideoPlaybackTimeLayout {
        var layout = VideoPlaybackTimeLayout()
        guard let accountID, let saved = fields[accountID] else { return layout }
        layout.isEnabled = saved["enabled"] == "true"
        layout.pauseWhileScrubbing = saved["pauseWhileScrubbing"] != "false"
        for position in VideoPlaybackTimeLayout.Position.allCases {
            if let value = saved[position.rawValue].flatMap(VideoPlaybackTimeSlot.init) {
                layout[position] = value
            }
        }
        return layout
    }

    mutating func set(_ layout: VideoPlaybackTimeLayout, for accountID: String) {
        fields[accountID, default: [:]]["enabled"] = String(layout.isEnabled)
        fields[accountID, default: [:]]["pauseWhileScrubbing"] = String(layout.pauseWhileScrubbing)
        for position in VideoPlaybackTimeLayout.Position.allCases {
            fields[accountID, default: [:]][position.rawValue] = layout[position].rawValue
        }
    }

    var data: Data { (try? JSONEncoder().encode(fields)) ?? Data() }
}

struct VideoPlaybackTimeClock {
    enum Label: Equatable {
        case text(String), endsAt(String)
    }

    let position: Double
    let duration: Double?
    let rate: Double
    let now: Date
    let locale: Locale
    var timeZone: TimeZone = .current

    func label(for slot: VideoPlaybackTimeSlot) -> Label? {
        switch slot {
        case .none: return nil
        case .elapsed: return .text(MusicPlaybackTimeDisplay.duration(position))
        case .time: return .text(now.formatted(clockFormat))
        case .totalDuration:
            return trailing(.totalDuration)
        case .timeRemaining:
            return trailing(.timeRemaining)
        case .endsAt:
            return trailing(.endsAt)
        }
    }

    private var clockFormat: Date.FormatStyle {
        let uses24Hours = [.zeroToTwentyThree, .oneToTwentyFour].contains(locale.hourCycle)
        return Date.FormatStyle(locale: locale, timeZone: timeZone)
            .hour(uses24Hours ? .twoDigits(amPM: .omitted) : .defaultDigits(amPM: .abbreviated))
            .minute(.twoDigits)
    }

    private func trailing(_ display: MusicPlaybackTimeDisplay) -> Label {
        switch display.trailing(position: position, duration: duration, rate: rate, now: now,
                                locale: locale, timeZone: timeZone, clockFormat: clockFormat) {
        case .duration(let value): .text(value)
        case .remaining(let value): .text("-" + value)
        case .endsAt(let value): .endsAt(value)
        }
    }
}

struct VideoPlaybackTimelineSample {
    let position: Double
    let duration: Double
    let seekRange: ClosedRange<Double>
    let rate: Double
}
