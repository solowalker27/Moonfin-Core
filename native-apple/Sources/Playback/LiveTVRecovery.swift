import Foundation

struct LiveTVRecoveryTiming {
    var firstFrame: Duration = .seconds(30)
    var midStream: Duration = .seconds(8)
    var afterResume: Duration = .seconds(15)
    var secondGap: Duration = .seconds(10)
    var thirdGap: Duration = .seconds(20)
    var debounce: Duration = .seconds(4)
    var budgetWindow: Duration = .seconds(60)
    var provenPlayback: Duration = .seconds(20)
}

struct LiveTVRecoveryBudget {
    enum Action: Equatable { case resumeWindow, retune, escalate, exhausted }

    private(set) var attempts = 0
    private var lastFinished: ContinuousClock.Instant?
    private var progressSince: ContinuousClock.Instant?

    func delay(at time: ContinuousClock.Instant, timing: LiveTVRecoveryTiming) -> Duration {
        guard let lastFinished else { return .zero }
        let elapsed = lastFinished.duration(to: time)
        guard elapsed < timing.budgetWindow else { return .zero }
        let gap: Duration = switch attempts {
        case 1: timing.secondGap
        case 2: timing.thirdGap
        default: timing.debounce
        }
        return max(.zero, gap - elapsed)
    }

    mutating func begin(at time: ContinuousClock.Instant, canResume: Bool, timing: LiveTVRecoveryTiming) -> Action {
        if let lastFinished, lastFinished.duration(to: time) >= timing.budgetWindow { attempts = 0 }
        progressSince = nil
        attempts += 1
        switch attempts {
        case 1: return canResume ? .resumeWindow : .retune
        case 2: return .retune
        case 3: return .escalate
        default: return .exhausted
        }
    }

    mutating func finished(at time: ContinuousClock.Instant) {
        lastFinished = time
    }

    mutating func recordProgress(at time: ContinuousClock.Instant, timing: LiveTVRecoveryTiming) {
        guard attempts > 0 else { return }
        if let progressSince {
            if progressSince.duration(to: time) >= timing.provenPlayback { self = Self() }
        } else {
            progressSince = time
        }
    }

    mutating func interrupted() { progressSince = nil }
}

struct LiveTVRecoveryPosition {
    let behindLive: Double
    let programmeDate: Date?

    func target(in window: LiveTVSeekWindow, currentTime: Double, currentDate: Date?) -> Double? {
        let target: Double
        if let programmeDate, let currentDate {
            target = currentTime + programmeDate.timeIntervalSince(currentDate)
        } else {
            target = window.edge - behindLive
        }
        guard target.isFinite, target >= window.start, target < window.edge else { return nil }
        return window.target(for: .position(target), from: currentTime)
    }
}

struct LiveTVRecoveryState {
    enum Phase { case opening, resumed, steady }

    var budget = LiveTVRecoveryBudget()
    var phase: Phase = .opening
    var openedHLS = false
    var wantsPlayback = false
    var terminal = false
    var lastMediaTime: Double?
    var method: String?
    var retainedPosition: LiveTVRecoveryPosition?
}
