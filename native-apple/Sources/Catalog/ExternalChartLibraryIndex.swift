import Foundation

actor ExternalChartLibraryIndex {
    private struct Snapshot {
        let date: Date
        let itemsByProviderID: [String: [String]]
    }

    private struct PendingRead {
        let id = UUID()
        let task: Task<Snapshot, Error>
    }

    private let lifetime: TimeInterval = 30 * 60
    private static let candidateLimit = 4
    private var activeSession: ServerSession?
    private var snapshot: Snapshot?
    private var pending: PendingRead?

    func candidates(for title: ExternalChartTitle, session: ServerSession, now: Date = .now,
                    fetch: @escaping @Sendable (Int) async throws -> MediaPage) async throws -> [String] {
        try await candidates(for: [title], session: session, now: now, fetch: fetch)[title.id] ?? []
    }

    func candidates(for titles: [ExternalChartTitle], session: ServerSession, now: Date = .now,
                    fetch: @escaping @Sendable (Int) async throws -> MediaPage) async throws -> [String: [String]] {
        try Task.checkCancellation()
        guard session.kind == .jellyfin, !session.token.isEmpty, !session.userID.isEmpty else {
            throw MediaServerError.http(401)
        }
        guard titles.contains(where: { !$0.libraryProviderKeys.isEmpty }) else { return [:] }

        if activeSession != session {
            pending?.task.cancel()
            activeSession = session
            snapshot = nil
            pending = nil
        }
        let current: Snapshot
        if let snapshot, now.timeIntervalSince(snapshot.date) < lifetime {
            current = snapshot
        } else {
            let read: PendingRead
            if let pending {
                read = pending
            } else {
                read = PendingRead(task: Task { try await Self.read(at: now, fetch: fetch) })
                pending = read
            }
            do {
                current = try await read.task.value
                guard activeSession == session else { throw CancellationError() }
                if pending?.id == read.id {
                    snapshot = current
                    pending = nil
                }
                try Task.checkCancellation()
            } catch {
                if pending?.id == read.id { pending = nil }
                throw error
            }
        }
        var matches: [String: [String]] = [:]
        for title in titles {
            var seen = Set<String>()
            matches[title.id] = title.libraryProviderKeys.flatMap { current.itemsByProviderID[$0] ?? [] }.filter { seen.insert($0).inserted }
        }
        return matches
    }

    private static func read(at date: Date, fetch: @Sendable (Int) async throws -> MediaPage) async throws -> Snapshot {
        var itemsByProviderID: [String: [String]] = [:]
        var seen = Set<String>()
        var offset = 0
        while true {
            try Task.checkCancellation()
            let page = try await fetch(offset)
            try Task.checkCancellation()
            guard !page.items.isEmpty else { break }

            let previousCount = seen.count
            for item in page.items where seen.insert(item.id).inserted {
                for key in item.chartLibraryProviderKeys where (itemsByProviderID[key]?.count ?? 0) < candidateLimit {
                    itemsByProviderID[key, default: []].append(item.id)
                }
            }
            guard seen.count > previousCount else { throw MediaServerError.invalidResponse }
            // Servers can clamp the requested limit.
            offset += page.items.count
        }
        return Snapshot(date: date, itemsByProviderID: itemsByProviderID)
    }
}
