import Foundation

struct AudiobookPlaybackState: Equatable {
    var position: Double = 0
    var duration: Double?
    var isPlaying = false
    var rate: Double = 1

    func remaining(at position: Double) -> Double? {
        duration.map { max(0, $0 - position) }
    }
}

enum MusicPlaybackTimeDisplay: String, CaseIterable, Identifiable {
    case totalDuration, timeRemaining, endsAt

    enum Label: Equatable {
        case duration(String), remaining(String), endsAt(String)
    }

    var id: Self { self }

    var title: LocalizedStringResource {
        switch self {
        case .totalDuration: LocalizedStringResource("Total duration")
        case .timeRemaining: LocalizedStringResource("Time remaining")
        case .endsAt: LocalizedStringResource("Ends at")
        }
    }

    static func duration(_ seconds: Double) -> String {
        let total = max(0, Int(exactly: seconds.rounded(.down)) ?? 0)
        let hours = total / 3_600
        let minutes = (total / 60) % 60
        let remainder = total % 60
        let secondsLabel = remainder < 10 ? "0\(remainder)" : String(remainder)
        guard hours > 0 else { return "\(minutes):\(secondsLabel)" }
        let minutesLabel = minutes < 10 ? "0\(minutes)" : String(minutes)
        return "\(hours):\(minutesLabel):\(secondsLabel)"
    }

    func trailing(position: Double, duration: Double?, rate: Double, now: Date, locale: Locale,
                  timeZone: TimeZone = .current, clockFormat: Date.FormatStyle? = nil) -> Label {
        guard let duration, duration.isFinite, duration > 0 else { return .duration("0:00") }
        let total = Self.duration(duration)
        let remaining = max(0, duration - (position.isFinite ? max(0, position) : 0))
        switch self {
        case .totalDuration:
            return .duration(total)
        case .timeRemaining:
            return .remaining(Self.duration(remaining))
        case .endsAt:
            let speed = rate.isFinite && rate > 0 ? rate : 1
            let wait = (remaining / speed * 1_000).rounded() / 1_000
            guard wait.isFinite, wait > 0 else { return .duration(total) }
            let time = now.addingTimeInterval(wait)
            let style = clockFormat ?? Date.FormatStyle(date: .omitted, time: .shortened, locale: locale, timeZone: timeZone)
            return .endsAt(time.formatted(style))
        }
    }
}

struct MusicPlaybackTimePreferences {
    static let storageKey = "musicPlaybackTimeDisplayByProfile"
    static let syncStorageKey = "musicPlaybackTimeSyncByProfile"
    private var modes: [String: String]
    private var syncLocations: [String: String]

    init(data: Data, syncData: Data = Data()) {
        modes = (try? JSONDecoder().decode([String: String].self, from: data)) ?? [:]
        syncLocations = (try? JSONDecoder().decode([String: String].self, from: syncData)) ?? [:]
    }

    var data: Data { (try? JSONEncoder().encode(modes)) ?? Data() }
    var syncData: Data { (try? JSONEncoder().encode(syncLocations)) ?? Data() }

    func mode(for accountID: String?) -> MusicPlaybackTimeDisplay {
        accountID.flatMap { modes[$0] }.flatMap(MusicPlaybackTimeDisplay.init) ?? .totalDuration
    }

    mutating func set(_ mode: MusicPlaybackTimeDisplay, for accountID: String) {
        modes[accountID] = mode == .totalDuration ? nil : mode.rawValue
    }

    func syncEnabled(for context: MoonbaseFeatureContext) -> Bool {
        syncLocations[context.session.accountID] == (context.companion?.baseURL ?? context.session.baseURL).absoluteString
    }

    mutating func setSyncEnabled(_ enabled: Bool, for context: MoonbaseFeatureContext) {
        syncLocations[context.session.accountID] = enabled ? (context.companion?.baseURL ?? context.session.baseURL).absoluteString : nil
    }
}

enum AudiobookPlaybackSpeed {
    static let presets: [Double] = [0.5, 0.65, 0.8, 1, 1.25, 1.5, 1.75, 2]
    static let minimum = 0.25
    static let maximum = 3.0

    static func normalized(_ speed: Double) -> Double? {
        guard (minimum...maximum).contains(speed) else { return nil }
        return (speed * 20).rounded() / 20
    }

    static func step(from speed: Double, by direction: Int) -> Double {
        let stepped = (normalized(speed) ?? 1) + Double(direction) / 20
        return normalized(min(max(stepped, minimum), maximum)) ?? 1
    }
}

struct AudiobookSleepTimer {
    enum Setting: Equatable {
        case duration(Duration)
        case endOfChapter
    }

    struct Status: Equatable {
        let setting: Setting
        let remainingSeconds: Int
        let isSuspended: Bool
    }

    private(set) var setting: Setting?
    private(set) var isSuspended = false
    private var chapterEnd: Double?
    private var remaining: Double = 0
    private var playbackCheckpoint: ContinuousClock.Instant?

    var remainingSeconds: Int { Int(exactly: remaining.rounded(.up)) ?? 0 }
    var status: Status? {
        setting.map { Status(setting: $0, remainingSeconds: remainingSeconds, isSuspended: isSuspended) }
    }

    static func chapterEnd(chapters: [PlaybackChapter], position: Double, runtime: Double?) -> Double? {
        guard position.isFinite, position >= 0 else { return nil }
        return chapters.first(where: { $0.start > position + 1.5 })?.start
            ?? runtime.flatMap { $0.isFinite && $0 > position ? $0 : nil }
    }

    mutating func begin(_ setting: Setting, chapters: [PlaybackChapter], position: Double, runtime: Double?,
                        now: ContinuousClock.Instant, playing: Bool) {
        cancel()
        switch setting {
        case .duration(let duration):
            guard duration > .zero else { return }
            remaining = Self.seconds(duration)
        case .endOfChapter:
            guard let end = Self.chapterEnd(chapters: chapters, position: position, runtime: runtime) else { return }
            chapterEnd = end
            remaining = end - position
        }
        self.setting = setting
        if playing { playbackCheckpoint = now }
    }

    @discardableResult
    mutating func update(now: ContinuousClock.Instant, position: Double, playing: Bool, reachedEnd: Bool = false) -> Bool {
        guard !isSuspended, let setting else { return false }
        switch setting {
        case .duration:
            if let checkpoint = playbackCheckpoint {
                remaining = max(0, remaining - Self.seconds(checkpoint.duration(to: now)))
            }
            playbackCheckpoint = playing ? now : nil
        case .endOfChapter:
            guard (playing || reachedEnd), let chapterEnd, position.isFinite else { return false }
            remaining = max(0, chapterEnd - position)
        }
        guard remaining <= 0 else { return false }
        cancel()
        return true
    }

    @discardableResult
    mutating func setSuspended(_ suspended: Bool, now: ContinuousClock.Instant, position: Double, playing: Bool) -> Bool {
        let expired = update(now: now, position: position, playing: playing)
        guard setting != nil else { return expired }
        isSuspended = suspended
        playbackCheckpoint = !suspended && playing ? now : nil
        return false
    }

    mutating func extendDuration(by duration: Duration) {
        guard case .duration(let original) = setting, duration > .zero else { return }
        setting = .duration(original + duration)
        remaining += Self.seconds(duration)
    }

    mutating func cancel() {
        self = Self()
    }

    private static func seconds(_ duration: Duration) -> Double {
        let parts = duration.components
        return Double(parts.seconds) + (Double(parts.attoseconds) / 1e18)
    }
}
