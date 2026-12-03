import Foundation

struct AudiobookPlaybackState: Equatable {
    var position: Double = 0
    var duration: Double?
    var isPlaying = false

    func remaining(at position: Double) -> Double? {
        duration.map { max(0, $0 - position) }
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
