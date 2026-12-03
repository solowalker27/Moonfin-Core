import Foundation

struct SeerrDownloadItem: Decodable, Sendable {
    let size: Int64?
    let sizeLeft: Int64?
    let downloadId: String?
    let status: String?
    let timeLeft: String?

    var normalizedStatus: String? { status?.lowercased() }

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
        case waitingForImport, paused, queued, downloading, stalled, failed

        var title: String {
            switch self {
            case .waitingForImport: "Waiting for Import"
            case .paused: "Paused"
            case .queued: "Queued"
            case .downloading: "Downloading"
            case .stalled: "Stalled"
            case .failed: "Failed"
            }
        }
    }

    static let refreshInterval = Duration.seconds(5)

    let fraction: Double
    let state: State
    let timeLeft: TimeInterval?
    let totalBytes: Int64
    let downloadedBytes: Int64

    var percent: Int { Int((fraction * 100).rounded()) }

    static func tracksMediaStatus(_ status: Int?) -> Bool {
        status == 3 || status == 4
    }

    static func summarize(_ items: [SeerrDownloadItem]?) -> Self? {
        var identifiers = Set<String>()
        var total = Int64(0)
        var downloaded = Int64(0)
        var state: State?
        var slowest: TimeInterval?
        var hasCompleteEstimate = true

        for item in items ?? [] {
            guard let id = item.downloadId, !id.isEmpty,
                  !["delay", "fallback"].contains(item.normalizedStatus ?? ""),
                  identifiers.insert(id).inserted else { continue }
            let size = max(0, item.size ?? 0)
            let sizeLeft = min(size, max(0, item.sizeLeft ?? size))
            total += min(size, Int64.max - total)
            downloaded += min(size - sizeLeft, Int64.max - downloaded)

            let currentState = item.state(bytesComplete: size > 0 && item.sizeLeft != nil && sizeLeft == 0)
            if (state?.rawValue ?? -1) < currentState.rawValue { state = currentState }
            if currentState == .waitingForImport { continue }
            if currentState == .downloading, let estimate = Self.parseTimeLeft(item.timeLeft) {
                slowest = max(slowest ?? 0, estimate)
            } else {
                hasCompleteEstimate = false
            }
        }

        guard let state else { return nil }
        let fraction = total > 0 ? Double(downloaded) / Double(total) : 0
        return Self(fraction: state == .waitingForImport ? 1 : min(0.99, fraction), state: state,
                    timeLeft: state == .downloading && hasCompleteEstimate ? slowest : nil,
                    totalBytes: total, downloadedBytes: downloaded)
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
