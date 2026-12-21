import AVFoundation
import Foundation

enum LiveTVSeekAction {
    case position(Double)
    case skip(Double)
    case live
}

struct LiveTVSeekWindow: Equatable {
    private static let liveSlack = 10.0
    // AVPlayer ranges have an exclusive end. Keep the destination inside the last segment.
    private static let edgePadding = 0.5

    let start: Double
    let edge: Double

    init?(ranges: [CMTimeRange], minimumDuration: Double = 60) {
        let valid = ranges.compactMap { range -> (start: Double, end: Double)? in
            let start = range.start.seconds
            let duration = range.duration.seconds
            let end = start + duration
            guard start.isFinite, start >= 0, duration.isFinite, duration > 0, end.isFinite else { return nil }
            return (start, end)
        }.sorted { $0.start < $1.start }
        var contiguous: (start: Double, end: Double)?
        for range in valid {
            if let current = contiguous, range.start <= current.end + 0.001 {
                contiguous = (current.start, max(current.end, range.end))
            } else {
                contiguous = range
            }
        }
        guard let newest = contiguous, newest.end - newest.start >= minimumDuration else { return nil }
        start = newest.start
        edge = newest.end
    }

    func behindLive(at position: Double) -> Double {
        max(0, edge - position)
    }

    func isAtLive(at position: Double) -> Bool {
        behindLive(at: position) <= Self.liveSlack
    }

    func fraction(at position: Double) -> Double {
        (clamped(position) - start) / (edge - start)
    }

    func position(atFraction fraction: Double) -> Double {
        start + (edge - start) * min(1, max(0, fraction))
    }

    func clamped(_ position: Double) -> Double {
        min(edge, max(start, position))
    }

    func target(for action: LiveTVSeekAction, from position: Double) -> Double? {
        let target: Double
        switch action {
        case .position(let value): target = value
        case .skip(let difference): target = position + difference
        case .live: target = edge
        }
        guard target.isFinite else { return nil }
        return min(edge - Self.edgePadding, max(start, target))
    }
}

struct LiveTVSkipBurst {
    private(set) var target: Double?

    mutating func append(_ seconds: Double, from position: Double, in window: LiveTVSeekWindow) {
        guard let next = window.target(for: .skip(seconds), from: target ?? position) else { return }
        target = next
    }

    func destination(in window: LiveTVSeekWindow) -> Double? {
        guard let target else { return nil }
        return window.target(for: .position(target), from: target)
    }

    mutating func cancel() {
        target = nil
    }
}

struct LiveTVTimeShiftState: Equatable {
    let window: LiveTVSeekWindow
    let position: Double

    var behindLive: Double { window.behindLive(at: position) }
    var isAtLive: Bool { window.isAtLive(at: position) }
}
