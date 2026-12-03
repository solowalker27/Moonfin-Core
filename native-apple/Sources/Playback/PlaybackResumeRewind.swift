import Foundation

enum PlaybackResumeRewind: Int, CaseIterable, Identifiable {
    case disabled = 0
    case five = 5
    case ten = 10
    case fifteen = 15
    case thirty = 30

    var id: Int { rawValue }

    var title: String {
        if self == .disabled { return String(localized: "Disabled") }
        return Duration.seconds(rawValue).formatted(.units(allowed: [.seconds], width: .wide))
    }

    func startPosition(_ ticks: Int64, synchronized: Bool = false) -> Int64 {
        let position = max(0, ticks)
        return synchronized ? position : max(0, position - Int64(rawValue) * 10_000_000)
    }
}

struct PlaybackResumeRewindPreferences {
    static let storageKey = "playback.resumeRewindByAccount"

    private var intervals: [String: Int]

    init(data: Data = Data()) {
        intervals = (try? JSONDecoder().decode([String: Int].self, from: data)) ?? [:]
    }

    func interval(for accountID: String) -> PlaybackResumeRewind {
        intervals[accountID].flatMap(PlaybackResumeRewind.init(rawValue:)) ?? .disabled
    }

    mutating func set(_ interval: PlaybackResumeRewind, for accountID: String) {
        intervals[accountID] = interval == .disabled ? nil : interval.rawValue
    }

    var data: Data { (try? JSONEncoder().encode(intervals)) ?? Data() }
}
