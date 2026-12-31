import Foundation

enum SeerrRequestQuality: String, Codable, CaseIterable, Identifiable, Sendable {
    case hd, ultraHD = "4k"

    var id: Self { self }
    var title: String { self == .hd ? "HD" : "4K" }
    var is4K: Bool { self == .ultraHD }
}

enum SeerrRequestSelection: Equatable, Sendable {
    case movie
    case allSeasons
    case seasons([Int])

    var seasonNumbers: [Int]? {
        guard case .seasons(let numbers) = self else { return nil }
        return numbers
    }
}

enum SeerrRequestCreationError: LocalizedError, Equatable {
    case permission, titleUnavailable, seasonUnavailable, quotaExceeded, duplicate

    var errorDescription: String? {
        switch self {
        case .permission: "This account can’t request this quality."
        case .titleUnavailable: "This title is no longer available to request in this quality."
        case .seasonUnavailable: "Choose seasons that are still available to request."
        case .quotaExceeded: "This request exceeds the remaining quota."
        case .duplicate: "This title or season has already been requested."
        }
    }
}

struct SeerrRequestQuota: Decodable, Sendable {
    struct Limit: Decodable, Sendable {
        let limit: Int?
        let remaining: Int?
        let restricted: Bool?

        var remainingRequests: Int? {
            if restricted == true { return 0 }
            guard let limit, limit > 0 else { return nil }
            return remaining.map { max(0, $0) }
        }
    }

    let movie: Limit?
    let tv: Limit?

    func limit(for kind: SeerrKind) -> Limit? { kind == .movie ? movie : tv }
}

struct SeerrRequestSeasonAvailability: Decodable, Sendable {
    let seasonNumber: Int
    let status: Int?
    let status4k: Int?

    func status(for quality: SeerrRequestQuality) -> Int? { quality.is4K ? status4k : status }
}

struct SeerrRequestCoverage: Decodable, Sendable {
    struct Season: Decodable, Sendable { let seasonNumber: Int? }

    private enum CodingKeys: String, CodingKey { case id, status, is4k, seasons, requestedBy }

    let id: Int?
    private let status: Int?
    private let is4k: Bool?
    private let seasons: [Season]?
    private let requestedBy: SeerrIssueUser?

    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try? values.decode(Int.self, forKey: .id)
        status = try values.decodeIfPresent(Int.self, forKey: .status)
        is4k = try values.decodeIfPresent(Bool.self, forKey: .is4k)
        seasons = try values.decodeIfPresent([Season].self, forKey: .seasons)
        requestedBy = try? values.decode(SeerrIssueUser.self, forKey: .requestedBy)
    }

    var quality: SeerrRequestQuality { is4k == true ? .ultraHD : .hd }
    var isOpen: Bool { status == 1 || status == 2 }
    var isPending: Bool { status == 1 }
    var ownerID: Int? { requestedBy?.id }
    var coveredSeasons: Set<Int> { Set((seasons ?? []).compactMap(\.seasonNumber).filter { $0 > 0 }) }
}

struct SeerrRequestPolicy {
    let title: SeerrTitle
    let user: SeerrIssueUser?
    var settings: SeerrPublicSettings?
    var quota: SeerrRequestQuota?
    var submittedMovies: Set<SeerrRequestQuality> = []
    var submittedSeasons: [SeerrRequestQuality: Set<Int>] = [:]

    func permits(_ quality: SeerrRequestQuality) -> Bool {
        guard let kind = title.kind else { return false }
        return Self.permits(kind, quality: quality, user: user, settings: settings)
    }

    static func permits(_ kind: SeerrKind, quality: SeerrRequestQuality, user: SeerrIssueUser?,
                        settings: SeerrPublicSettings?) -> Bool {
        guard user?.canRequest(kind, quality: quality) == true else { return false }
        if !quality.is4K { return true }
        return (kind == .tv ? settings?.series4kEnabled : settings?.movie4kEnabled) == true
    }

    func canRequest(_ quality: SeerrRequestQuality) -> Bool {
        guard permits(quality) else { return false }
        return title.kind == .tv ? !eligibleSeasonNumbers(for: quality).isEmpty : movieIsRequestable(for: quality)
    }

    var knownSeasonNumbers: [Int] {
        if let seasons = title.seasons, !seasons.isEmpty {
            return Set(seasons.map(\.seasonNumber).filter { $0 > 0 }).sorted()
        }
        guard let count = title.numberOfSeasons, count > 0 else { return [] }
        return Array(1...count)
    }

    var remainingQuota: Int? {
        title.kind.flatMap { quota?.limit(for: $0)?.remainingRequests }
    }

    func eligibleSeasonNumbers(for quality: SeerrRequestQuality) -> [Int] {
        guard title.kind == .tv, title.mediaInfo?.status != 6 else { return [] }
        let status = titleStatus(for: quality)
        if status == 6 || (status == 5 && !title.mayHaveFutureSeasons) { return [] }
        let active = openRequests(for: quality)
        guard !active.contains(where: { $0.coveredSeasons.isEmpty }) else { return [] }

        var unavailable = submittedSeasons[quality] ?? []
        for request in active { unavailable.formUnion(request.coveredSeasons) }
        for season in title.mediaInfo?.seasons ?? [] where [2, 3, 4, 5, 6].contains(season.status(for: quality) ?? 0) {
            unavailable.insert(season.seasonNumber)
        }
        if [2, 3, 5].contains(status), unavailable.isEmpty { return [] }
        return knownSeasonNumbers.filter { !unavailable.contains($0) }
    }

    func selection(_ quality: SeerrRequestQuality, seasonNumbers: Set<Int>? = nil) throws -> SeerrRequestSelection {
        guard permits(quality) else { throw SeerrRequestCreationError.permission }
        if title.kind == .movie {
            guard movieIsRequestable(for: quality) else { throw SeerrRequestCreationError.titleUnavailable }
            try checkQuota(count: 1)
            return .movie
        }

        let eligible = Set(eligibleSeasonNumbers(for: quality))
        let selected = seasonNumbers ?? eligible
        guard !selected.isEmpty, selected.isSubset(of: eligible) else { throw SeerrRequestCreationError.seasonUnavailable }
        try checkQuota(count: selected.count)
        if seasonNumbers == nil, selected.count == knownSeasonNumbers.count { return .allSeasons }
        return .seasons(selected.sorted())
    }

    private func checkQuota(count: Int) throws {
        if let remainingQuota, count > remainingQuota { throw SeerrRequestCreationError.quotaExceeded }
    }

    private func movieIsRequestable(for quality: SeerrRequestQuality) -> Bool {
        title.mediaInfo?.status != 6 && ![2, 3, 4, 5, 6].contains(titleStatus(for: quality)) &&
            openRequests(for: quality).isEmpty && !submittedMovies.contains(quality)
    }

    private func titleStatus(for quality: SeerrRequestQuality) -> Int {
        (quality.is4K ? title.mediaInfo?.status4k : title.mediaInfo?.status) ?? 1
    }

    private func openRequests(for quality: SeerrRequestQuality) -> [SeerrRequestCoverage] {
        (title.mediaInfo?.requests ?? []).filter { $0.quality == quality && $0.isOpen }
    }
}

extension SeerrClient {
    func submitRequest(kind: SeerrKind, id: Int, quality: SeerrRequestQuality, selection: SeerrRequestSelection) async throws {
        let endpoint = Endpoint.create(kind: kind, id: id, seasons: selection.seasonNumbers, ultraHD: quality.is4K)
        let (data, response) = try await response(for: endpoint)
        try validateRequestResponse(status: response.statusCode, data: data)
    }

    func validateRequestResponse(status: Int, data: Data) throws {
        switch status {
        case 202: throw SeerrRequestCreationError.seasonUnavailable
        case 409: throw SeerrRequestCreationError.duplicate
        case 403:
            let payload = try? decode(SeerrRequestRejection.self, data: data)
            let reason = (payload?.message ?? payload?.error ?? "").lowercased()
            if reason.contains("quota") { throw SeerrRequestCreationError.quotaExceeded }
            if reason.contains("blocklist") { throw SeerrRequestCreationError.titleUnavailable }
            throw SeerrRequestCreationError.permission
        case 200..<300: return
        default: throw MediaServerError.http(status)
        }
    }
}

private struct SeerrRequestRejection: Decodable {
    let message: String?
    let error: String?
}

#if os(iOS)
struct JellyfinPendingSeriesRequest: Codable, Equatable {
    static let storageKey = "jellyfinLocalSeerrPendingSeriesRequests"

    struct Owner: Codable, Equatable {
        let accountID: String
        let itemID: String
        let tmdbID: Int
        let seerrUserID: Int

        private enum CodingKeys: String, CodingKey {
            case accountID, itemID = "seriesID", tmdbID, seerrUserID
        }
    }

    let owner: Owner
    let quality: SeerrRequestQuality
    let seasons: [Int]
    let precedingIDs: [Int]
}

struct JellyfinPendingSeerrCancellation: Codable, Equatable {
    static let storageKey = "jellyfinLocalPendingSeerrCancellations"

    let owner: JellyfinPendingSeriesRequest.Owner
    let requestID: Int
    let kind: String
    let quality: SeerrRequestQuality
}

@MainActor
struct JellyfinLocalSeerrRequestAccess {
    let viewer: JellyfinDetailSections.Viewer
    let item: MediaItem
    let authorizationID: UUID?
    let isCurrent: @MainActor () -> Bool

    struct Snapshot {
        let owner: JellyfinPendingSeriesRequest.Owner
        let policy: SeerrRequestPolicy
    }

    private var client: SeerrClient { SeerrClient(server: MediaServer(session: viewer.session)) }

    var allowsRequests: Bool {
        let account = client.accountScope
        let state = SeerrAccountState.shared
        return isCurrent() && !state.blocks(account) && state.authorizationID(for: account) == authorizationID &&
            !Task.isCancelled
    }

    func load(recheckTitle: Bool = false) async throws -> Snapshot {
        guard allowsRequests else { throw CancellationError() }
        let currentItem = recheckTitle ? try await client.server.item(item.id) : item
        guard allowsRequests, currentItem.id == item.id, currentItem.type == item.type,
              ["Movie", "Series"].contains(currentItem.type),
              let identity = JellyfinLocalSeerrIssueIdentity(item: currentItem),
              let user = try await client.confirmedJellyfinSeerrUser(isCurrent: { allowsRequests }), allowsRequests
        else { throw SeerrRequestCreationError.permission }

        let detail = try await client.send(.detail(kind: identity.kind, id: identity.tmdbID), as: SeerrTitleDetails.self)
        guard allowsRequests, detail.title.kind == identity.kind, detail.title.tmdbID == identity.tmdbID,
              detail.title.isVisibleInSeerrDiscovery else { throw SeerrRequestCreationError.titleUnavailable }
        if let linked = detail.title.mediaInfo?.jellyfinMediaId, !linked.isEmpty, linked != currentItem.id {
            throw SeerrRequestCreationError.titleUnavailable
        }
        let settings = identity.kind == .tv && user.canRequest(.tv, quality: .ultraHD)
            ? try? await client.send(.publicSettings, as: SeerrPublicSettings.self) : nil
        guard allowsRequests else { throw CancellationError() }
        return Snapshot(owner: .init(accountID: viewer.session.accountID, itemID: currentItem.id,
                                     tmdbID: identity.tmdbID, seerrUserID: user.id),
                        policy: .init(title: detail.title, user: user, settings: settings))
    }

    func prepare(_ selection: SeerrRequestSelection, quality: SeerrRequestQuality,
                 basedOn displayed: Snapshot) async throws -> JellyfinPendingSeriesRequest {
        guard item.type == "Series" else { throw SeerrRequestCreationError.permission }
        let fresh = try await load(recheckTitle: true)
        guard allowsRequests, fresh.owner == displayed.owner else { throw SeerrRequestCreationError.permission }
        let candidates: Set<Int>
        switch selection {
        case .movie:
            throw SeerrRequestCreationError.titleUnavailable
        case .allSeasons:
            candidates = Set(displayed.policy.eligibleSeasonNumbers(for: quality))
        case .seasons(let seasons):
            candidates = Set(seasons)
        }

        let quota = try await client.send(.quota(userID: fresh.owner.seerrUserID), as: SeerrRequestQuota.self)
        guard allowsRequests, quota.tv != nil else { throw SeerrRequestCreationError.permission }
        var policy = fresh.policy
        policy.quota = quota
        let confirmed = try policy.selection(quality, seasonNumbers: candidates)
        guard let seasons = confirmed.seasonNumbers else { throw SeerrRequestCreationError.seasonUnavailable }
        return JellyfinPendingSeriesRequest(owner: fresh.owner, quality: quality, seasons: seasons,
                                           precedingIDs: (policy.title.mediaInfo?.requests ?? []).compactMap(\.id))
    }

    func submit(_ pending: JellyfinPendingSeriesRequest) async throws {
        guard allowsRequests else { throw CancellationError() }
        try await client.submitRequest(kind: .tv, id: pending.owner.tmdbID, quality: pending.quality,
                                       selection: .seasons(pending.seasons))
    }

    func verify(_ pending: JellyfinPendingSeriesRequest) async throws -> Snapshot {
        let latest = try await load(recheckTitle: true)
        guard allowsRequests, latest.owner == pending.owner else { throw SeerrRequestCreationError.permission }
        let seasons = Set(pending.seasons)
        let matches = (latest.policy.title.mediaInfo?.requests ?? []).filter {
            guard let id = $0.id, id > 0 else { return false }
            return !pending.precedingIDs.contains(id) && $0.ownerID == pending.owner.seerrUserID &&
                $0.quality == pending.quality && $0.isOpen && $0.coveredSeasons == seasons
        }
        guard matches.count == 1, let id = matches.first?.id else { throw ReceiptUnconfirmed() }

        let receipt = try await client.send(.requestDetails(id: id), as: SeerrRequestEntry.self)
        guard allowsRequests, receipt.id == id, receipt.requestedBy?.id == pending.owner.seerrUserID,
              receipt.type == .tv, receipt.media?.tmdbId == pending.owner.tmdbID, receipt.quality == pending.quality,
              [1, 2].contains(receipt.status), receipt.seasonNumbers == pending.seasons,
              receipt.seasons?.count == pending.seasons.count else { throw ReceiptUnconfirmed() }
        return latest
    }

    func cancellations(in snapshot: Snapshot) -> [SeerrOwnedPendingRequest] {
        guard let user = snapshot.policy.user else { return [] }
        return SeerrOwnedPendingRequest.candidates(in: snapshot.policy.title, for: user, account: client.accountScope)
    }

    func prepareCancellation(_ target: SeerrOwnedPendingRequest, owner: JellyfinPendingSeriesRequest.Owner) async throws {
        let latest = try await load(recheckTitle: true)
        guard allowsRequests, latest.owner == owner, cancellations(in: latest).contains(target),
              let viewer = latest.policy.user else { throw CancellationChanged() }
        let request = try await client.send(.requestDetails(id: target.id), as: SeerrRequestEntry.self)
        guard allowsRequests, target.matches(request, viewer: viewer),
              target.kind != .tv || Set(request.seasonNumbers) == target.seasons
        else { throw CancellationChanged() }
    }

    func cancel(_ pending: JellyfinPendingSeerrCancellation) async throws {
        guard allowsRequests else { throw CancellationError() }
        _ = try await client.send(.requestAction(id: pending.requestID, action: .cancel))
    }

    func verifyCancellation(_ pending: JellyfinPendingSeerrCancellation) async throws -> Snapshot {
        let latest = try await load(recheckTitle: true)
        guard allowsRequests, latest.owner == pending.owner,
              latest.policy.title.kind?.rawValue == pending.kind,
              let requests = latest.policy.title.mediaInfo?.requests,
              !requests.contains(where: { $0.id == pending.requestID }) else { throw CancellationUnconfirmed() }
        return latest
    }

    struct CancellationChanged: LocalizedError {
        var errorDescription: String? { String(localized: "This request has changed. Review the current details.") }
    }

    struct CancellationUnconfirmed: LocalizedError {
        var errorDescription: String? { String(localized: "The cancellation could not be confirmed. Review the current details.") }
    }

    struct ReceiptUnconfirmed: LocalizedError {
        var errorDescription: String? { String(localized: "Couldn’t Verify Request") }
    }
}
#endif
