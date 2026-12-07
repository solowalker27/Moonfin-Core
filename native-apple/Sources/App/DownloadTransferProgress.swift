#if os(iOS)
import Foundation

struct DownloadTransferProgress: Equatable {
    let receivedBytes: Int64
    let totalBytes: Int64?
    let bytesPerSecond: Int64?
    let etaSeconds: Int64?

    var fraction: Double? {
        totalBytes.map { min(1, Double(receivedBytes) / Double($0)) }
    }
}

struct DownloadTransferRateTracker {
    private let window: TimeInterval
    private var samples: [(time: TimeInterval, bytes: Int64)] = []

    init(window: TimeInterval = 15) {
        self.window = window
    }

    var lastSampleTime: TimeInterval? { samples.last?.time }

    mutating func add(received: Int64, at time: TimeInterval) {
        let received = max(0, received)
        if let last = samples.last {
            if received < last.bytes || time < last.time {
                samples.removeAll(keepingCapacity: true)
            } else if time - last.time < 0.5 {
                return
            }
        }
        samples.append((time, received))
        while samples.count > 1 && time - samples[0].time > window {
            samples.removeFirst()
        }
    }

    var bytesPerSecond: Int64? {
        guard let first = samples.first, let last = samples.last, last.time - first.time >= 1 else { return nil }
        let rate = (Double(last.bytes - first.bytes) / (last.time - first.time)).rounded()
        guard rate > 0 else { return nil }
        return rate < Double(Int64.max) ? Int64(rate) : Int64.max
    }

    func etaSeconds(received: Int64, expected: Int64) -> Int64? {
        let received = max(0, received)
        guard let rate = bytesPerSecond, expected > received else { return nil }
        let remaining = expected - received
        return remaining / rate + (remaining % rate == 0 ? 0 : 1)
    }
}

struct DownloadTransferProgressSampler {
    private var tracker = DownloadTransferRateTracker()
    private var published: (time: TimeInterval, progress: DownloadTransferProgress)?

    mutating func receive(received: Int64, expected: Int64, original: Bool, at time: TimeInterval) -> DownloadTransferProgress? {
        let received = max(0, received)
        let total = expected > 0 ? expected : nil
        let tracksRate = original && total != nil
        if tracksRate {
            tracker.add(received: received, at: time)
        } else {
            tracker = DownloadTransferRateTracker()
        }
        let next = DownloadTransferProgress(receivedBytes: received, totalBytes: total,
                                            bytesPerSecond: tracker.bytesPerSecond,
                                            etaSeconds: tracker.etaSeconds(received: received, expected: expected))
        if let previous = published {
            let old = previous.progress
            let fraction = next.fraction ?? 0
            let oldFraction = old.fraction ?? 0
            let moved = fraction - oldFraction >= 0.01
            let finishing = (oldFraction < 0.99 && fraction >= 0.99) || (oldFraction < 1 && fraction == 1)
            let countersChanged = old.totalBytes != total || received < old.receivedBytes || time < previous.time
            guard moved || finishing || countersChanged || time - previous.time >= 2 else { return nil }
        }
        let changed = published?.progress != next
        published = (time, next)
        return changed ? next : nil
    }

    mutating func expire(at time: TimeInterval) -> DownloadTransferProgress? {
        guard let previous = published, previous.progress.bytesPerSecond != nil,
              let last = tracker.lastSampleTime, time < last || time - last >= 5 else { return nil }
        let stale = DownloadTransferProgress(receivedBytes: previous.progress.receivedBytes,
                                             totalBytes: previous.progress.totalBytes, bytesPerSecond: nil, etaSeconds: nil)
        published = (previous.time, stale)
        return stale
    }
}
#endif
