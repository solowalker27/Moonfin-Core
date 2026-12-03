import Foundation

actor ExternalChartLibraryIndex {
    private struct Snapshot {
        let date: Date
        let itemsByProviderID: [String: [String]]
    }

    private let lifetime: TimeInterval = 30 * 60
    private let candidateLimit = 4
    private var activeSession: ServerSession?
    private var generation = 0
    private var snapshot: Snapshot?

    func candidates(for title: ExternalChartTitle, session: ServerSession, now: Date = .now,
                    fetch: @Sendable (Int) async throws -> MediaPage) async throws -> [String] {
        try Task.checkCancellation()
        guard session.kind == .jellyfin, !session.token.isEmpty, !session.userID.isEmpty else {
            throw MediaServerError.http(401)
        }
        let keys = title.libraryProviderKeys
        guard !keys.isEmpty else { return [] }

        if activeSession != session {
            activeSession = session
            generation += 1
            snapshot = nil
        }
        if let snapshot, now.timeIntervalSince(snapshot.date) < lifetime {
            return match(keys, against: snapshot)
        }

        let readGeneration = generation
        var itemsByProviderID: [String: [String]] = [:]
        var seen = Set<String>()
        var offset = 0
        while true {
            let page = try await fetch(offset)
            try Task.checkCancellation()
            guard generation == readGeneration else { throw CancellationError() }
            guard !page.items.isEmpty else { break }

            let previousCount = seen.count
            for item in page.items where seen.insert(item.id).inserted {
                for key in item.chartLibraryProviderKeys where (itemsByProviderID[key]?.count ?? 0) < candidateLimit {
                    itemsByProviderID[key, default: []].append(item.id)
                }
            }
            // If the server skipped StartIndex, the repeated page cannot describe the full library.
            guard seen.count > previousCount else { throw MediaServerError.invalidResponse }
            // Advance by the actual response size because servers can clamp the requested limit.
            offset += page.items.count
        }

        let updated = Snapshot(date: now, itemsByProviderID: itemsByProviderID)
        snapshot = updated
        return match(keys, against: updated)
    }

    private func match(_ keys: [String], against snapshot: Snapshot) -> [String] {
        var seen = Set<String>()
        return keys.flatMap { snapshot.itemsByProviderID[$0] ?? [] }.filter { seen.insert($0).inserted }
    }
}
