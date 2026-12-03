import Foundation

enum SeerrRequestFilter: String, CaseIterable, Identifiable {
    case all, pending, approved, processing, available, failed

    var id: Self { self }
    var title: String { rawValue.capitalized }
}

enum SeerrRequestAction: String, Identifiable {
    case approve, decline, retry, cancel

    var id: Self { self }

    var title: String {
        switch self {
        case .approve: "Approve Request"
        case .decline: "Decline Request"
        case .retry: "Retry Request"
        case .cancel: "Cancel Request"
        }
    }

    var symbol: String {
        switch self {
        case .approve: "checkmark.circle"
        case .decline, .cancel: "xmark.circle"
        case .retry: "arrow.clockwise"
        }
    }

    var isDestructive: Bool { self == .decline || self == .cancel }
}

enum SeerrRequestDisplayStatus {
    case pending, approved, declined, failed, requested, processing, partiallyAvailable, available
    case blocklisted, deleted, unknown

    var title: String {
        switch self {
        case .pending: "Pending"
        case .approved: "Approved"
        case .declined: "Declined"
        case .failed: "Failed"
        case .requested: "Requested"
        case .processing: "Processing"
        case .partiallyAvailable: "Partially Available"
        case .available: "Available"
        case .blocklisted: "Blocklisted"
        case .deleted: "Deleted"
        case .unknown: "Unknown"
        }
    }

    var symbol: String {
        switch self {
        case .pending: "clock"
        case .approved, .available: "checkmark.circle"
        case .declined, .deleted: "xmark.circle"
        case .failed, .blocklisted: "exclamationmark.circle"
        case .requested: "tray"
        case .processing: "arrow.down.circle"
        case .partiallyAvailable: "circle.lefthalf.filled"
        case .unknown: "questionmark.circle"
        }
    }
}

struct SeerrRequestPage: Decodable {
    static let pageSize = 25

    struct PageInfo: Decodable {
        let results: Int?
    }

    let pageInfo: PageInfo?
    let results: [SeerrRequestEntry]

    func nextOffset(from offset: Int) -> Int? {
        guard !results.isEmpty else { return nil }
        let next = offset + results.count
        if let total = pageInfo?.results { return next < total ? next : nil }
        return results.count == Self.pageSize ? next : nil
    }
}

struct SeerrRequestResults {
    private(set) var entries: [SeerrRequestEntry] = []
    private(set) var nextOffset: Int?

    mutating func replace(with page: SeerrRequestPage) {
        entries = []
        append(page, offset: 0)
    }

    mutating func append(_ page: SeerrRequestPage, offset: Int) {
        var seen = Set(entries.map(\.id))
        entries += page.results.filter { seen.insert($0.id).inserted }
        nextOffset = page.nextOffset(from: offset)
    }
}

struct SeerrRequestEntry: Decodable, Identifiable {
    struct Media: Decodable {
        struct Download: Decodable {}

        let tmdbId: Int?
        let title: String?
        let name: String?
        let status: Int?
        let status4k: Int?
        let downloadStatus: [Download]?
        let downloadStatus4k: [Download]?
    }

    struct Season: Decodable {
        let seasonNumber: Int
    }

    let id: Int
    let type: SeerrKind
    let status: Int
    let media: Media?
    let is4k: Bool?
    let requestedBy: SeerrIssueUser?
    let seasons: [Season]?
    let createdAt: String?

    var displayTitle: String { media?.title ?? media?.name ?? "\(type.title) Request" }
    var qualityTitle: String { is4k == true ? "4K" : "Standard" }
    var seasonNumbers: [Int] { Set((seasons ?? []).map(\.seasonNumber)).sorted() }
    var titleKey: String? {
        guard let mediaID = media?.tmdbId, mediaID > 0 else { return nil }
        return "\(type.rawValue):\(mediaID)"
    }

    var date: Date? {
        guard let createdAt else { return nil }
        return (try? Date(createdAt, strategy: .iso8601))
            ?? (try? Date(createdAt, strategy: .iso8601.time(includingFractionalSeconds: true)))
    }

    var displayStatus: SeerrRequestDisplayStatus {
        if status == 3 { return .declined }
        if status == 4 { return .failed }
        let mediaStatus = is4k == true ? media?.status4k : media?.status
        let downloads = is4k == true ? media?.downloadStatus4k : media?.downloadStatus
        let downloading = downloads?.isEmpty == false
        switch mediaStatus {
        case 2: return .pending
        case 3: return downloading ? .processing : .requested
        case 4: return downloading ? .processing : .partiallyAvailable
        case 5: return .available
        case 6: return .blocklisted
        case 7: return .deleted
        default: break
        }
        switch status {
        case 1: return .pending
        case 2: return .approved
        case 5: return .available
        default: return .unknown
        }
    }

    func actions(for user: SeerrIssueUser) -> [SeerrRequestAction] {
        switch status {
        case 1:
            var actions: [SeerrRequestAction] = user.canManageRequests ? [.approve, .decline] : []
            if user.id > 0, requestedBy?.id == user.id { actions.append(.cancel) }
            return actions
        case 4 where user.canManageRequests:
            return [.retry]
        default:
            return []
        }
    }
}
