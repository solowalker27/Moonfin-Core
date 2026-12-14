import Foundation

struct HomeListeningPage: Sendable {
    static let pageSize = 18

    private(set) var items: [MediaItem] = []
    private(set) var nextOffset: Int? = 0

    static func supports(_ kind: ServerKind) -> Bool {
        kind == .jellyfin || kind == .emby
    }

    static func isResumableAudio(_ item: MediaItem) -> Bool {
        guard !item.id.isEmpty, ["audio", "audiobook"].contains(item.type.lowercased()),
              item.userData?.played != true, let position = item.userData?.positionTicks, position > 0 else { return false }
        guard let duration = item.runtimeTicks, duration > 0 else { return true }
        return position < duration
    }

    static func load(from server: MediaServer, offset: Int, limit: Int = pageSize) async throws -> MediaPage {
        do {
            return try await server.page(.resumeAudio(startIndex: offset, limit: limit), timeout: 8)
        } catch let error as URLError where error.code == .timedOut {
            try Task.checkCancellation()
        } catch MediaServerError.http(let status) where (500...599).contains(status) {
            try Task.checkCancellation()
        }
        return try await server.page(.resumeAudio(startIndex: offset, limit: limit, compact: true), timeout: 6)
    }

    mutating func append(_ page: MediaPage) {
        guard let offset = nextOffset else { return }
        let received = page.items.prefix(Self.pageSize)
        var seen = Set(items.map(\.id))
        items.append(contentsOf: received.filter { Self.isResumableAudio($0) && seen.insert($0.id).inserted })
        let end = offset + received.count
        let hasMore = !received.isEmpty && (page.total.map { end < $0 } ?? (received.count == Self.pageSize))
        nextOffset = hasMore ? end : nil
    }
}
