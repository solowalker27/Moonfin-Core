import Foundation

struct SeerrDownloadItem: Decodable, Sendable {
    let size: Int64?
    let sizeLeft: Int64?
    let downloadId: String?
    let status: String?
    let timeLeft: String?

    var normalizedStatus: String? { status?.lowercased() }
    var isHeldBack: Bool { ["delay", "fallback"].contains(normalizedStatus ?? "") }
    var identifier: String? {
        guard let downloadId, !downloadId.isEmpty else { return nil }
        return "download:\(downloadId)"
    }

    func state(bytesComplete: Bool) -> SeerrDownloadProgress.State {
        if normalizedStatus == "failed" { return .failed }
        if bytesComplete || normalizedStatus == "completed" { return .waitingForImport }
        switch normalizedStatus {
        case "paused": return .paused
        case "queued": return .queued
        case "warning", "downloadclientunavailable": return .stalled
        default: return .downloading
        }
    }
}

struct SeerrDownloadProgress {
    enum State: Int {
        case waitingForImport, paused, queued, downloading, stalled, importBlocked, failed

        var isStuck: Bool { self == .stalled || self == .importBlocked || self == .failed }

        var title: String {
            switch self {
            case .waitingForImport: "Waiting for Import"
            case .paused: "Paused"
            case .queued: "Queued"
            case .downloading: "Downloading"
            case .stalled: "Stalled"
            case .importBlocked: "Import Blocked"
            case .failed: "Failed"
            }
        }
    }

    struct Snapshot {
        let identifier: String
        let download: SeerrDownloadItem
        var forcedState: State? = nil
        var reason: String? = nil
        var unhealthy = false
        var queueID: Int? = nil
    }

    static let refreshInterval = Duration.seconds(5)

    let fraction: Double
    let state: State
    let timeLeft: TimeInterval?
    let totalBytes: Int64
    let downloadedBytes: Int64
    let reason: String?
    let stuckQueueID: Int?

    var percent: Int { Int((fraction * 100).rounded()) }

    static func tracksMediaStatus(_ status: Int?) -> Bool {
        status == 3 || status == 4
    }

    static func summarize(_ items: [SeerrDownloadItem]?) -> Self? {
        let snapshots = (items ?? []).compactMap { item -> Snapshot? in
            guard !item.isHeldBack, let identifier = item.identifier else { return nil }
            return Snapshot(identifier: identifier, download: item)
        }
        return summarizeSnapshots(snapshots)
    }

    static func summarizeSnapshots(_ snapshots: [Snapshot]) -> Self? {
        var identifiers = Set<String>()
        var total = Int64(0)
        var downloaded = Int64(0)
        var state: State?
        var decidingID: Int?
        var reason: String?
        var slowest: TimeInterval?
        var hasCompleteEstimate = true

        for snapshot in snapshots where identifiers.insert(snapshot.identifier).inserted {
            let item = snapshot.download
            let size = max(0, item.size ?? 0)
            let sizeLeft = min(size, max(0, item.sizeLeft ?? size))
            total += min(size, Int64.max - total)
            downloaded += min(size - sizeLeft, Int64.max - downloaded)

            let current = snapshot.forcedState ?? item.state(bytesComplete: size > 0 && item.sizeLeft != nil && sizeLeft == 0)
            let currentReason = current == .downloading && !snapshot.unhealthy ? nil : snapshot.reason
            if (state?.rawValue ?? -1) < current.rawValue || (state == current && reason == nil && currentReason != nil) {
                state = current
                decidingID = snapshot.queueID
                reason = currentReason
            }
            if current == .waitingForImport || current == .importBlocked { continue }
            if current == .downloading, let estimate = Self.parseTimeLeft(item.timeLeft) {
                slowest = max(slowest ?? 0, estimate)
            } else {
                hasCompleteEstimate = false
            }
        }

        guard let state else { return nil }
        let fraction = total > 0 ? Double(downloaded) / Double(total) : 0
        let fullyDownloaded = state == .waitingForImport || state == .importBlocked
        return Self(fraction: fullyDownloaded ? 1 : min(0.99, fraction), state: state,
                    timeLeft: state == .downloading && hasCompleteEstimate ? slowest : nil,
                    totalBytes: total, downloadedBytes: downloaded, reason: reason,
                    stuckQueueID: state.isStuck ? decidingID : nil)
    }

    private static func parseTimeLeft(_ value: String?) -> TimeInterval? {
        guard let value else { return nil }
        let clock = value.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ":")
        guard clock.count == 3, let minutes = Int(clock[1]), (0..<60).contains(minutes),
              let seconds = Double(clock[2]), seconds.isFinite, seconds >= 0, seconds < 60 else { return nil }
        let dayAndHour = clock[0].split(separator: ".", omittingEmptySubsequences: false)
        guard let hourComponent = dayAndHour.last, let hours = Int(hourComponent), hours >= 0 else { return nil }
        let days: Int
        switch dayAndHour.count {
        case 1:
            days = 0
        case 2:
            guard let day = Int(dayAndHour[0]), day >= 0 else { return nil }
            days = day
        default:
            return nil
        }
        return Double(days) * 86_400 + Double(hours) * 3_600 + Double(minutes) * 60 + seconds.rounded(.down)
    }
}
