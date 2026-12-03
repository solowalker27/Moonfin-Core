#if os(iOS)
import Foundation

struct BookProgressLocation: Equatable {
    let index: Int
    let offset: Double
}

struct BookProgressScale {
    let format: ReaderFormat
    let sectionCount: Int

    init(format: ReaderFormat, sectionCount: Int) {
        self.format = format
        self.sectionCount = sectionCount
    }

    init(pages: Int) {
        // Both fixed-page formats use the same Jellyfin/Emby tick scale.
        self.init(format: .comic, sectionCount: pages)
    }

    private static let ticksPerPage: Int64 = 10_000
    private static let ticksPerEPUB: Int64 = 10_000_000

    func ticks(for location: BookProgressLocation) -> Int64 {
        guard sectionCount > 0 else { return 0 }
        let index = min(sectionCount - 1, max(0, location.index))
        if format == .comic { return Int64(index) * Self.ticksPerPage }
        let offset = location.offset.isFinite ? min(1, max(0, location.offset)) : 0
        let fraction = (Double(index) + offset) / Double(sectionCount)
        return Int64((fraction * Double(Self.ticksPerEPUB)).rounded(.down))
    }

    func location(for ticks: Int64) -> BookProgressLocation? {
        guard ticks > 0, sectionCount > 0 else { return nil }
        if format == .comic {
            let index = (Double(ticks) / Double(Self.ticksPerPage)).rounded()
            return BookProgressLocation(index: Int(min(Double(sectionCount - 1), index)), offset: 0)
        }
        if ticks >= Self.ticksPerEPUB { return BookProgressLocation(index: sectionCount - 1, offset: 1) }
        let sections = Double(sectionCount)
        let scale = Double(Self.ticksPerEPUB)
        let position = Double(ticks) * sections / scale
        let nextChapter = position.rounded(.up)
        // Flooring the tick value at a chapter boundary can otherwise restore
        // one tick before it, which is the end of the previous chapter.
        if nextChapter < sections, nextChapter - position <= sections / scale {
            return BookProgressLocation(index: Int(nextChapter), offset: 0)
        }
        let index = Int(position.rounded(.down))
        return BookProgressLocation(index: index, offset: position - Double(index))
    }
}

enum BookProgressPolicy {
    static func imported(_ remote: OfflineResumeBookmark?, replacing local: ReaderBookmark?) -> OfflineResumeBookmark? {
        guard let remote, remote.ticks > 0, remote.ticks != local?.reportedTicks else { return nil }
        guard let local else { return remote }
        guard let serverDate = remote.updatedAt, let localDate = local.savedAt, serverDate > localDate else { return nil }
        return remote
    }
}

struct BookProgressAPI: Sendable {
    let server: MediaServer
    let itemID: String

    var supportsPagedBooks: Bool { server.session.kind != .plex }

    func supports(_ format: ReaderFormat) -> Bool {
        switch server.session.kind {
        case .jellyfin: true
        case .emby: format == .comic
        case .plex: false
        }
    }

    func remote() async throws -> OfflineResumeBookmark? {
        guard server.session.kind != .plex else { return nil }
        return try await OfflineResumeReader(server: server).bookmark(for: itemID)
    }

    func request(ticks: Int64, readAt: Date) throws -> URLRequest {
        let path: [String]
        switch server.session.kind {
        case .jellyfin: path = ["UserItems", itemID, "UserData"]
        case .emby: path = ["Users", server.session.userID, "Items", itemID, "UserData"]
        case .plex: throw MediaServerError.invalidResponse
        }
        let body = try JSONEncoder().encode(ServerProgress(ticks: ticks, readAt: readAt.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))))
        return try server.request(path: path, method: "POST", body: body)
    }

    func setRead() async throws {
        let request = try server.request(for: .played(itemID, enabled: true))
        _ = try await server.send(request)
    }

    private struct ServerProgress: Encodable {
        let ticks: Int64
        let readAt: String

        enum CodingKeys: String, CodingKey {
            case ticks = "PlaybackPositionTicks"
            case readAt = "LastPlayedDate"
        }
    }
}

@MainActor final class BookProgressWriter {
    static let shared = BookProgressWriter()

    private struct Report {
        let api: BookProgressAPI
        let bookmark: ReaderBookmark
        let ticks: Int64
        let finished: Bool
    }

    private let bookmarks = ReaderBookmarkStore()
    private var queued: [ReaderBookmarkKey: Report] = [:]
    private var running: Set<ReaderBookmarkKey> = []

    func submit(api: BookProgressAPI, key: ReaderBookmarkKey, bookmark: ReaderBookmark, ticks: Int64, finished: Bool) {
        guard ticks != bookmark.reportedTicks || finished else { return }
        queued[key] = Report(api: api, bookmark: bookmark, ticks: ticks, finished: finished)
        if running.insert(key).inserted { Task { await publish(for: key) } }
    }

    private func publish(for key: ReaderBookmarkKey) async {
        defer { running.remove(key) }
        while let report = queued.removeValue(forKey: key) {
            guard let savedAt = report.bookmark.savedAt, matchesLatest(report.bookmark, key: key) else { continue }
            do {
                let request = try report.api.request(ticks: report.ticks, readAt: savedAt)
                _ = try await report.api.server.send(request)
                guard matchesLatest(report.bookmark, key: key) else { continue }
                var acknowledged = report.bookmark
                acknowledged.reportedTicks = report.ticks
                bookmarks.save(acknowledged, for: key)
                if report.finished { try await report.api.setRead() }
            } catch {
                // Local progress is already durable and remains authoritative
                // when a server is unreachable or rejects its update.
            }
        }
    }

    private func matchesLatest(_ candidate: ReaderBookmark, key: ReaderBookmarkKey) -> Bool {
        guard let saved = bookmarks.load(for: key) else { return false }
        return saved.savedAt == candidate.savedAt && saved.section == candidate.section && saved.scrollFraction == candidate.scrollFraction
    }
}
#endif
