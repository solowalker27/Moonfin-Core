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
