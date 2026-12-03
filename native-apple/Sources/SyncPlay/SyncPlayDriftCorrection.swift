import Foundation

struct SyncPlayDriftCorrection {
    enum Decision: Equatable {
        case hold
        case seek(TimeInterval)
        case rate(Double, duration: TimeInterval)
        case wait(TimeInterval)
    }

    private struct Sample {
        let time: TimeInterval
        let position: TimeInterval
    }

    private struct SeekAttempt {
        let time: TimeInterval
        let target: TimeInterval
        let gap: TimeInterval
        var firstRendering: TimeInterval?
        var settled = false
    }

    private var sample: Sample?
    private var advancing = false
    private var seek: SeekAttempt?
    private var seekLatency: TimeInterval = 0.15
    private var correctionUntil: TimeInterval = 0
    private var failures = 0
    private var failedGap: TimeInterval = 0
    private var skips = 0

    mutating func observe(now: TimeInterval, position: TimeInterval, playing: Bool) {
        guard playing else {
            sample = nil
            advancing = false
            return
        }

        if let previous = sample, now - previous.time >= 0.08 {
            let rate = (position - previous.position) / (now - previous.time)
            advancing = (0.4...1.6).contains(rate)
        }
        sample = Sample(time: now, position: position)

        guard var attempt = seek else { return }
        if let started = attempt.firstRendering {
            if advancing && now - started >= 0.35 { attempt.settled = true }
        } else if abs(position - attempt.target) < 0.5 {
            attempt.firstRendering = now
        }
        seek = attempt
    }

    mutating func evaluate(
        now: TimeInterval, position: TimeInterval, expected: TimeInterval, clockJitter: TimeInterval = 0,
        allowsRate: Bool = true, allowsSeek: Bool = true
    ) -> Decision {
        guard advancing, expected.isFinite, expected >= 0, position.isFinite, now >= correctionUntil else { return .hold }
        let gap = position - expected
        let magnitude = abs(gap)

        if let attempt = seek {
            guard attempt.settled || now - attempt.time >= 3 else { return .hold }
            seek = nil
            if attempt.settled, let firstRendering = attempt.firstRendering {
                seekLatency = min(2, max(seekLatency - 0.1, firstRendering - attempt.time))
            }
            if attempt.settled && magnitude <= attempt.gap * 0.6 {
                failures = 0
            } else {
                failures += 1
                failedGap = magnitude
            }
        }

        guard magnitude > 0.15 + max(0, clockJitter) / 2 else { return .hold }
        if failures >= 3, magnitude > max(6, failedGap + 5) { failures = 0 }
        let canSeek = allowsSeek && failures < 3 && skips < 10

        if gap < -2 && canSeek { return beginSeek(now: now, expected: expected, gap: magnitude) }
        if allowsRate && magnitude < 5 {
            let deviation = min(0.2, magnitude)
            let duration = magnitude / deviation
            correctionUntil = now + duration
            return .rate(gap > 0 ? 1 - deviation : 1 + deviation, duration: duration)
        }
        if gap >= 1 && gap <= 10 {
            correctionUntil = now + gap
            return .wait(gap)
        }
        if gap > 10 && canSeek { return beginSeek(now: now, expected: expected, gap: magnitude) }
        return .hold
    }

    mutating func resetForSyncPoint() {
        sample = nil
        advancing = false
        seek = nil
        correctionUntil = 0
        failures = 0
        failedGap = 0
    }

    private mutating func beginSeek(now: TimeInterval, expected: TimeInterval, gap: TimeInterval) -> Decision {
        let target = expected + seekLatency
        skips += 1
        seek = SeekAttempt(time: now, target: target, gap: gap)
        correctionUntil = now + 2
        return .seek(target)
    }
}
