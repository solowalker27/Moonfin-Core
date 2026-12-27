import Foundation

struct FederatedSearch: Sendable {
    enum DestinationTab: Sendable { case home, search, libraries }

    struct TitleSelection: Identifiable, Sendable {
        let id = UUID()
        let hit: Hit
        let originRevision: UUID
        let playsOnOpen: Bool
        var verifiesListeningResume = false
        var opensHomeActivityDetails = false
    }

    struct Hit: Identifiable, Equatable, Sendable {
        struct ID: Hashable, Sendable {
            let account: String
            let item: String
        }

        let session: ServerSession
        let item: MediaItem
        var id: ID { ID(account: session.accountID, item: item.id) }
    }

    struct Response: Sendable {
        let hits: [Hit]
        let failedServerCount: Int
    }

    enum Failure: LocalizedError {
        case allServersUnavailable

        var errorDescription: String? { "Moonfin couldn’t search any of the selected servers." }
    }

    typealias Loader = @Sendable (ServerSession, String) async throws -> [MediaItem]
    var load: Loader = { session, term in try await MediaServer(session: session).page(.search(term)).items }

    static func sources(active: ServerSession?, authorized: [ServerSession], includeOthers: Bool) -> [ServerSession] {
        guard let active else { return [] }
        guard includeOthers else { return [active] }
        var seen = Set<String>()
        return ([active] + authorized).filter {
            seen.insert($0.kind.rawValue + "|" + $0.baseURL.absoluteString).inserted
        }
    }

    func search(_ term: String, sources: [ServerSession]) async throws -> Response {
        guard !sources.isEmpty else { return Response(hits: [], failedServerCount: 0) }
        let responses = await withTaskGroup(of: (Int, [Hit]?).self) { group in
            for (index, source) in sources.enumerated() {
                group.addTask {
                    do {
                        let items = try await load(source, term)
                        var seen = Set<String>()
                        let hits = items.filter { seen.insert($0.id).inserted }.map { Hit(session: source, item: $0) }
                        return (index, hits)
                    } catch {
                        return (index, nil)
                    }
                }
            }
            var ordered = Array<[Hit]?>(repeating: nil, count: sources.count)
            for await (index, hits) in group { ordered[index] = hits }
            return ordered
        }
        try Task.checkCancellation()
        let successful = responses.compactMap { $0 }
        guard !successful.isEmpty else { throw Failure.allServersUnavailable }

        let longest = successful.map(\.count).max() ?? 0
        let hits = (0..<longest).flatMap { position in
            successful.compactMap { $0.indices.contains(position) ? $0[position] : nil }
        }
        return Response(hits: hits, failedServerCount: sources.count - successful.count)
    }
}
