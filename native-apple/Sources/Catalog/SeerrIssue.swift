import Foundation

enum SeerrIssueFilter: String, CaseIterable, Identifiable {
    case open, resolved, all

    var id: Self { self }

    var title: String {
        switch self {
        case .open: "Open"
        case .resolved: "Resolved"
        case .all: "All"
        }
    }

    func includes(_ issue: SeerrIssue) -> Bool {
        switch self {
        case .all: true
        case .open: issue.status == .open
        case .resolved: issue.status == .resolved
        }
    }
}

enum SeerrIssueCategory: Int, CaseIterable, Identifiable {
    case video = 1, audio, subtitles, other

    var id: Self { self }

    var title: String {
        switch self {
        case .video: "Video"
        case .audio: "Audio"
        case .subtitles: "Subtitles"
        case .other: "Other"
        }
    }

    var symbol: String {
        switch self {
        case .video: "film"
        case .audio: "waveform"
        case .subtitles: "captions.bubble"
        case .other: "exclamationmark.bubble"
        }
    }
}

enum SeerrIssueStatus: Int {
    case open = 1, resolved

    var route: String { self == .open ? "open" : "resolved" }
    var title: String { self == .open ? "Open" : "Resolved" }
}

struct SeerrIssueUser: Decodable, Sendable {
    private struct Settings: Decodable, Sendable { let streamingRegion: String? }
    private enum CodingKeys: String, CodingKey {
        case id, displayName, username, email, permissions, settings, topLevelRegion = "streamingRegion"
    }

    private let settings: Settings?
    private let topLevelRegion: String?
    let id: Int
    let displayName: String?
    let username: String?
    let email: String?
    let permissions: Int?

    var streamingRegion: String? { topLevelRegion ?? settings?.streamingRegion }
    var displayTitle: String { displayName ?? username ?? email ?? "Unknown User" }
    var canManageIssues: Bool { hasPermission(1_048_576) }
    var canCreateIssues: Bool { canManageIssues || hasPermission(4_194_304) }
    var canViewAllIssues: Bool { canManageIssues || hasPermission(2_097_152) }
    var canAccessIssues: Bool { canCreateIssues || canViewAllIssues }

    var canViewRecentlyAdded: Bool { hasPermission(67_108_864) }
    var canManageRequests: Bool { hasPermission(16) }
    var requestOwnerScope: Int? { canManageRequests || hasPermission(16_384) ? nil : id }
    var initialRequestFilter: SeerrRequestFilter { canManageRequests ? .pending : .all }

    func canChange(_ issue: SeerrIssue) -> Bool {
        canManageIssues || (canCreateIssues && issue.createdBy?.id == id)
    }

    func canDelete(_ issue: SeerrIssue) -> Bool {
        canManageIssues || (canChange(issue) && issue.comments.count <= 1)
    }

    func canRequest(_ kind: SeerrKind, quality: SeerrRequestQuality) -> Bool {
        switch quality {
        case .hd:
            return hasPermission(32) || hasPermission(kind == .movie ? 262_144 : 524_288)
        case .ultraHD:
            return hasPermission(1_024) || hasPermission(kind == .movie ? 2_048 : 4_096)
        }
    }

    private func hasPermission(_ bit: Int) -> Bool { (permissions ?? 0) & (2 | bit) != 0 }
}

struct SeerrIssue: Decodable, Identifiable {
    struct Comment: Decodable, Identifiable {
        let id: Int
        let message: String?
        let user: SeerrIssueUser?
        let createdAt: String?

        var date: Date? { seerrIssueDate(createdAt) }
    }

    struct Media: Decodable {
        let id: Int?
        let mediaType: String?
        let tmdbId: Int?
        let title: String?
        let name: String?

        var kind: SeerrKind? { mediaType.flatMap(SeerrKind.init(rawValue:)) }
        var displayTitle: String? { title ?? name }
        var cacheKey: String? {
            guard let kind, let tmdbId else { return nil }
            return "\(kind.rawValue):\(tmdbId)"
        }
    }

    let id: Int
    let media: Media?
    let createdBy: SeerrIssueUser?
    let createdAt: String?
    let problemSeason: Int?
    let problemEpisode: Int?
    private let issueType: Int
    private let statusValue: Int
    private let thread: [Comment]?

    enum CodingKeys: String, CodingKey {
        case id, media, createdBy, createdAt, problemSeason, problemEpisode, issueType
        case statusValue = "status", thread = "comments"
    }

    var comments: [Comment] { thread ?? [] }
    var category: SeerrIssueCategory { SeerrIssueCategory(rawValue: issueType) ?? .other }
    var status: SeerrIssueStatus? { SeerrIssueStatus(rawValue: statusValue) }
    var date: Date? { seerrIssueDate(createdAt) }
    var problemLocation: String? {
        guard let season = problemSeason, season > 0 else { return nil }
        if let episode = problemEpisode, episode > 0 { return "Season \(season), Episode \(episode)" }
        return "Season \(season)"
    }
}

struct SeerrIssuePage: Decodable {
    static let pageSize = 20

    private struct PageInfo: Decodable { let results: Int? }

    private let pageInfo: PageInfo?
    private let entries: [SeerrIssue]?

    enum CodingKeys: String, CodingKey { case pageInfo, entries = "results" }

    var results: [SeerrIssue] { entries ?? [] }

    func nextOffset(from offset: Int) -> Int? {
        guard !results.isEmpty else { return nil }
        let next = offset + results.count
        let hasMore = pageInfo?.results.map { next < $0 } ?? (results.count >= Self.pageSize)
        return hasMore ? next : nil
    }
}

struct SeerrIssueCounts: Decodable {
    let open: Int?
    let closed: Int?
}

struct SeerrIssueReport {
    let mediaID: Int
    let kind: SeerrKind
    let category: SeerrIssueCategory
    let message: String
    let season: Int
    let episode: Int

    func payload() throws -> [String: Any] {
        guard mediaID > 0 else { throw MediaServerError.invalidURL }
        let validSeason = kind == .tv ? max(0, season) : 0
        return [
            "mediaId": mediaID,
            "issueType": category.rawValue,
            "message": try validatedSeerrIssueMessage(message),
            "problemSeason": validSeason,
            "problemEpisode": validSeason > 0 ? max(0, episode) : 0
        ]
    }
}

#if os(iOS)
struct JellyfinLocalSeerrIssueIdentity: Equatable {
    let itemID: String
    let itemType: String
    let libraryTitleID: String
    let kind: SeerrKind
    let tmdbID: Int
    let season: Int
    let episode: Int

    init?(item: MediaItem, series: MediaItem? = nil, season seasonItem: MediaItem? = nil) {
        guard !item.id.isEmpty else { return nil }
        let root: MediaItem
        switch item.type {
        case "Movie", "Series":
            root = item
            season = 0
            episode = 0
        case "Season":
            guard let series, series.type == "Series", series.id == item.seriesID, series.id != item.id,
                  let number = item.indexNumber, number > 0 else { return nil }
            root = series
            season = number
            episode = 0
        case "Episode":
            guard let series, series.type == "Series", series.id == item.seriesID, series.id != item.id,
                  let seasonItem, seasonItem.type == "Season", seasonItem.seriesID == series.id,
                  seasonItem.id == item.seasonID, !seasonItem.id.isEmpty,
                  seasonItem.id != item.id, seasonItem.id != series.id,
                  let seasonNumber = item.parentIndexNumber, seasonNumber > 0, seasonItem.indexNumber == seasonNumber,
                  let episodeNumber = item.indexNumber, episodeNumber > 0 else { return nil }
            root = series
            season = seasonNumber
            episode = episodeNumber
        default:
            return nil
        }

        guard !root.id.isEmpty,
              let providers = root.providerIDs?.filter({ $0.key.caseInsensitiveCompare("Tmdb") == .orderedSame }),
              providers.count == 1, let value = providers.first?.value,
              let id = Int(value.trimmingCharacters(in: .whitespacesAndNewlines)), id > 0 else { return nil }
        itemID = item.id
        itemType = item.type
        libraryTitleID = root.id
        kind = root.type == "Movie" ? .movie : .tv
        tmdbID = id
    }

    func issueMediaID(for title: SeerrTitle) -> Int? {
        guard title.kind == kind, title.tmdbID == tmdbID else { return nil }
        if let linked = title.mediaInfo?.jellyfinMediaId, !linked.isEmpty, linked != libraryTitleID { return nil }
        return title.issueMediaID
    }

    @MainActor
    static func resolve(_ item: MediaItem, server: MediaServer,
                        isCurrent: @MainActor () -> Bool) async throws -> Self? {
        guard isCurrent(), !Task.isCancelled else { return nil }
        if item.type == "Movie" || item.type == "Series" { return Self(item: item) }
        guard ["Season", "Episode"].contains(item.type), let seriesID = item.seriesID, !seriesID.isEmpty else { return nil }
        let series = try await server.item(seriesID)
        guard isCurrent(), !Task.isCancelled, series.id == seriesID, series.type == "Series" else { return nil }
        if item.type == "Season" { return Self(item: item, series: series) }
        guard let seasonID = item.seasonID, !seasonID.isEmpty else { return nil }
        let season = try await server.item(seasonID)
        guard isCurrent(), !Task.isCancelled else { return nil }
        return Self(item: item, series: series, season: season)
    }
}

extension SeerrIssue {
    func confirmsLocalReport(_ report: SeerrIssueReport, issueID: Int, userID: Int, tmdbID: Int) -> Bool {
        guard issueID > 0, id == issueID, userID > 0, createdBy?.id == userID,
              status == .open, media?.id == report.mediaID, media?.kind == report.kind, media?.tmdbId == tmdbID,
              issueType == report.category.rawValue, (problemSeason ?? 0) == report.season,
              (problemEpisode ?? 0) == report.episode,
              let message = try? validatedSeerrIssueMessage(report.message) else { return false }
        return comments.first?.message == message
    }
}
#endif

func validatedSeerrIssueMessage(_ value: String) throws -> String {
    let message = value.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !message.isEmpty else { throw SeerrIssueError.emptyMessage }
    return message
}

private enum SeerrIssueError: LocalizedError {
    case emptyMessage

    var errorDescription: String? { "Enter a message before sending." }
}

private func seerrIssueDate(_ value: String?) -> Date? {
    value.flatMap { try? Date.ISO8601FormatStyle(includingFractionalSeconds: $0.contains(".")).parse($0) }
}
