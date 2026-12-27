import Foundation

struct FederatedHomeActivity: Sendable {
    private static let shelfLimit = 15
    private static let sourceLimit = 45

    struct Snapshot: Sendable {
        let hits: [FederatedSearch.Hit]
        let failedServerCount: Int

        func visible(to sources: [ServerSession], visibility: HomeVisibility? = nil,
                     nextUpVisibility: HomeVisibility? = nil,
                     excluding alreadyShown: Set<FederatedSearch.Hit.ID> = []) -> [FederatedSearch.Hit] {
            Array(hits.lazy.filter { hit in
                sources.contains(hit.session) && !alreadyShown.contains(hit.id)
                    && visibility?.showsInContinueWatching(hit.item, accountID: hit.session.accountID) != false
                    && (hit.session.kind != .jellyfin || nextUpVisibility?.showsInNextUp(hit.item, accountID: hit.session.accountID) != false)
            }.prefix(FederatedHomeActivity.shelfLimit))
        }
    }

    typealias Loader = @Sendable (ServerSession, Int) async throws -> [MediaItem]
    let load: Loader

    static let continueWatching = Self { source, limit in
        try await MediaServer(session: source).page(.resume(startIndex: nil, limit: limit)).items
    }

    static let continueListening = Self { source, limit in
        try await HomeListeningPage.load(from: MediaServer(session: source), offset: 0, limit: limit)
            .items.filter(HomeListeningPage.isResumableAudio)
    }

    static let nextUp = Self { source, limit in
        try await FederatedHomeNextUp().episodes(for: source, limit: limit)
    }

    func snapshot(sources: [ServerSession]) async throws -> Snapshot {
        let results = await withTaskGroup(of: (Int, [FederatedSearch.Hit]?).self) { tasks in
            for (index, source) in sources.enumerated() {
                tasks.addTask {
                    let titles = try? await load(source, Self.sourceLimit)
                    let hits = titles?.prefix(Self.sourceLimit).map { FederatedSearch.Hit(session: source, item: $0) }
                    return (index, hits)
                }
            }
            var ordered = Array<[FederatedSearch.Hit]?>(repeating: nil, count: sources.count)
            for await (index, hits) in tasks { ordered[index] = hits }
            return ordered
        }
        try Task.checkCancellation()
        let successful = results.compactMap { $0 }
        guard sources.isEmpty || !successful.isEmpty else { throw MediaServerError.invalidResponse }

        let dated = successful.flatMap { $0 }.map { (hit: $0, date: $0.item.userData?.lastPlayed ?? .distantPast) }
        let ordered = dated.enumerated().sorted { left, right in
            left.element.date == right.element.date ? left.offset < right.offset : left.element.date > right.element.date
        }
        var seen = Set<FederatedSearch.Hit.ID>()
        let unique = ordered.map(\.element.hit).filter { seen.insert($0.id).inserted }
        return Snapshot(hits: unique, failedServerCount: results.count - successful.count)
    }
}
