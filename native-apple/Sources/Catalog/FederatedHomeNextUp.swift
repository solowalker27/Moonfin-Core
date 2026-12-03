import Foundation

struct FederatedHomeNextUp: Sendable {
    typealias Loader = @Sendable (ServerSession, MediaServer.Endpoint) async throws -> MediaPage
    var load: Loader = { source, endpoint in try await MediaServer(session: source).page(endpoint) }

    func episodes(for source: ServerSession, limit: Int, now: Date = .now) async throws -> [MediaItem] {
        let cutoff = now.addingTimeInterval(-365 * 24 * 60 * 60)
        async let next = load(source, .nextUp(startIndex: nil, limit: limit, excludesResumable: true, cutoff: cutoff))
        async let recentlyPlayed = try? load(source, .recentlyPlayedEpisodes)
        let items = Array(try await next.items.prefix(limit))
        var seen = Set<String>()
        let seriesIDs = items.compactMap(\.seriesID).filter { !$0.isEmpty && seen.insert($0).inserted }
        guard !seriesIDs.isEmpty, let history = await recentlyPlayed else { return items }

        var playedBySeries: [String: String] = [:]
        for previous in history.items.prefix(100) {
            if let id = previous.seriesID, let date = previous.userData?.lastPlayedDate, !date.isEmpty {
                if playedBySeries[id] == nil { playedBySeries[id] = date }
            }
        }
        let missing = seriesIDs.filter { playedBySeries[$0] == nil }
        if !missing.isEmpty {
            guard let series = try? await load(source, .seriesPlaybackHistory(missing)) else {
                try Task.checkCancellation()
                return items
            }
            let requested = Set(missing)
            for item in series.items where item.type == "Series" && requested.contains(item.id) {
                if let date = item.userData?.lastPlayedDate, !date.isEmpty { playedBySeries[item.id] = date }
            }
        }
        try Task.checkCancellation()

        return items.map { item in
            let lastPlayed = item.seriesID.flatMap { playedBySeries[$0] }
            guard let recency = [lastPlayed, item.dateCreated].compactMap(Self.parse).max() else { return item }
            var ranked = item
            var userData = item.userData ?? MediaItem.UserData()
            userData.lastPlayedDate = recency.ISO8601Format(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
            ranked.userData = userData
            return ranked
        }
    }

    private static func parse(_ value: String?) -> Date? {
        guard let value else { return nil }
        return try? Date.ISO8601FormatStyle(includingFractionalSeconds: value.contains(".")).parse(value)
    }
}
