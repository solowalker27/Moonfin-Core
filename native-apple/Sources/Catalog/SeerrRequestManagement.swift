import Foundation

enum SeerrRequestFilter: String, CaseIterable, Identifiable {
    case all, pending, approved, processing, available, failed

    var id: Self { self }
    var title: String { rawValue.capitalized }
}

enum SeerrRequestSort: String, CaseIterable, Identifiable {
    case newest = "added"
    case lastModified = "modified"

    var id: Self { self }

    var title: LocalizedStringResource {
        switch self {
        case .newest: LocalizedStringResource("Newest")
        case .lastModified: LocalizedStringResource("Last Modified")
        }
    }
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
        let tmdbId: Int?
        let tvdbId: Int?
        let title: String?
        let name: String?
        let status: Int?
        let status4k: Int?
        let downloadStatus: [SeerrDownloadItem]?
        let downloadStatus4k: [SeerrDownloadItem]?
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
    var quality: SeerrRequestQuality { is4k == true ? .ultraHD : .hd }
    var qualityTitle: String { quality == .ultraHD ? quality.title : "Standard" }
    var qualityMediaStatus: Int? { quality == .ultraHD ? media?.status4k : media?.status }
    var qualityDownloads: [SeerrDownloadItem]? { quality == .ultraHD ? media?.downloadStatus4k : media?.downloadStatus }
    var tracksDownloads: Bool { status == 2 && SeerrDownloadProgress.tracksMediaStatus(qualityMediaStatus) }
    var downloadProgress: SeerrDownloadProgress? {
        guard status != 3, status != 4, SeerrDownloadProgress.tracksMediaStatus(qualityMediaStatus) else { return nil }
        return SeerrDownloadProgress.summarize(qualityDownloads)
    }
    var arrQueueTarget: SeerrArrTarget? {
        guard tracksDownloads, quality == .hd else { return nil }
        switch type {
        case .movie:
            guard let id = media?.tmdbId, id > 0 else { return nil }
            return .movie(tmdbID: id)
        case .tv:
            guard let id = media?.tvdbId, id > 0 else { return nil }
            return .series(tvdbID: id)
        }
    }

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
        let downloading = qualityDownloads?.isEmpty == false
        switch qualityMediaStatus {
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

struct SeerrOwnedPendingRequest: Equatable, Identifiable, Sendable {
    let account: SeerrAccountScope
    let id: Int
    let viewerID: Int
    let kind: SeerrKind
    let tmdbID: Int
    let quality: SeerrRequestQuality
    let seasons: Set<Int>

    var titleID: String { "\(kind.rawValue):\(tmdbID)" }
    var actionTitle: LocalizedStringResource {
        quality.is4K ? LocalizedStringResource("Cancel 4K Request") : LocalizedStringResource("Cancel Request")
    }

    static func candidates(in title: SeerrTitle, for viewer: SeerrIssueUser, account: SeerrAccountScope) -> [Self] {
        guard viewer.id > 0, !viewer.canManageRequests, let kind = title.kind, title.tmdbID > 0,
              let media = title.mediaInfo, media.status != 6 else { return [] }
        let requests = media.requests ?? []
        let counts = Dictionary(requests.compactMap { $0.id.map { ($0, 1) } }, uniquingKeysWith: +)
        return requests.compactMap { request in
            let status = request.quality.is4K ? media.status4k : media.status
            guard let id = request.id, id > 0, counts[id] == 1, request.isPending,
                  request.ownerID == viewer.id, status != 5, status != 6 else { return nil }
            return Self(account: account, id: id, viewerID: viewer.id, kind: kind, tmdbID: title.tmdbID,
                        quality: request.quality, seasons: request.coveredSeasons)
        }
    }

    func matches(_ request: SeerrRequestEntry, viewer: SeerrIssueUser) -> Bool {
        viewer.id == viewerID && !viewer.canManageRequests && request.id == id && request.titleKey == titleID &&
            request.quality == quality && request.qualityMediaStatus != 5 && request.qualityMediaStatus != 6 &&
            (seasons.isEmpty || Set(request.seasonNumbers) == seasons) && request.actions(for: viewer).contains(.cancel)
    }
}

extension SeerrClient {
    @MainActor
    func cancelOwnedPendingRequest(_ target: SeerrOwnedPendingRequest, whileCurrent: () -> Bool) async throws -> SeerrTitleDetails {
        func checkCurrent() throws {
            try Task.checkCancellation()
            guard accountScope == target.account, whileCurrent() else { throw CancellationError() }
        }

        try checkCurrent()
        let viewer = try await send(.issueUser, as: SeerrIssueUser.self)
        try checkCurrent()
        guard viewer.id == target.viewerID, !viewer.canManageRequests else { throw SeerrOwnedCancellationError.changed }
        let current = try await send(.requestDetails(id: target.id), as: SeerrRequestEntry.self)
        try checkCurrent()
        guard target.matches(current, viewer: viewer) else { throw SeerrOwnedCancellationError.changed }
        _ = try await send(.requestAction(id: target.id, action: .cancel))
        try checkCurrent()
        let updated = try await send(.detail(kind: target.kind, id: target.tmdbID), as: SeerrTitleDetails.self)
        try checkCurrent()
        guard updated.title.id == target.titleID,
              updated.title.mediaInfo?.requests?.contains(where: { $0.id == target.id }) != true else {
            throw SeerrOwnedCancellationError.unconfirmed
        }
        return updated
    }
}

private enum SeerrOwnedCancellationError: LocalizedError {
    case changed, unconfirmed

    var errorDescription: String? {
        switch self {
        case .changed: "This request has changed. Review the current details."
        case .unconfirmed: "The cancellation could not be confirmed. Review the current details."
        }
    }
}
