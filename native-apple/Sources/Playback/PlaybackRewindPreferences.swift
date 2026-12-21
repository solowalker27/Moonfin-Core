import Foundation

enum PlaybackRewindInterval: Int, CaseIterable, Identifiable {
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

enum PlaybackOpening {
    case resume(Int64)
    case chapter(Int64)

    func position(rewind: PlaybackRewindInterval, resumeEnabled: Bool, synchronized: Bool) -> Int64 {
        switch self {
        case .resume(let ticks):
            resumeEnabled || synchronized ? rewind.startPosition(ticks, synchronized: synchronized) : 0
        case .chapter(let ticks):
            max(0, ticks)
        }
    }
}

struct PlaybackRewindPreferences {
    static let resumeStorageKey = "playback.resumeRewindByAccount"
    static let unpauseStorageKey = "playback.unpauseRewindByAccount"

    private var intervals: [String: Int]

    init(data: Data = Data()) {
        intervals = (try? JSONDecoder().decode([String: Int].self, from: data)) ?? [:]
    }

    func interval(for accountID: String) -> PlaybackRewindInterval {
        intervals[accountID].flatMap(PlaybackRewindInterval.init(rawValue:)) ?? .disabled
    }

    mutating func set(_ interval: PlaybackRewindInterval, for accountID: String) {
        intervals[accountID] = interval == .disabled ? nil : interval.rawValue
    }

    var data: Data { (try? JSONEncoder().encode(intervals)) ?? Data() }
}

struct PlaybackPauseDescription: Equatable {
    let text: String

    init?(overview: String?, tagline: String?) {
        let candidates = [overview, tagline].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard let text = candidates.first(where: { !$0.isEmpty }) else { return nil }
        self.text = text
    }
}

struct PlaybackPauseDescriptionPreferences {
    static let storageKey = "playback.pauseDescriptionByAccount"
    private var choices: [String: Bool]

    init(data: Data = Data()) {
        choices = (try? JSONDecoder().decode([String: Bool].self, from: data)) ?? [:]
    }

    func showsDescription(for accountID: String?) -> Bool {
        guard let accountID else { return false }
        return choices[accountID] == true
    }

    mutating func set(_ enabled: Bool, for accountID: String) {
        choices[accountID] = enabled ? true : nil
    }

    var data: Data { (try? JSONEncoder().encode(choices)) ?? Data() }
}
