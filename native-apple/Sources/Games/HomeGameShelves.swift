import Foundation
import Observation

struct HomeGameShelf: Identifiable, Hashable, Sendable {
    private static let homePrefix = "games:recent:"

    let library: MoonbaseGameLibrary
    let sort: MoonbaseRecentGameSort

    var id: String { "\(Self.homePrefix)\(sort.rawValue):\(library.id)" }

    var title: String {
        switch sort {
        case .added: String(localized: "Recently Added \(library.name)")
        case .released: String(localized: "Recently Released \(library.name)")
        }
    }

    static func containsRow(_ id: String) -> Bool { id.hasPrefix(homePrefix) }

    static func choices(in libraries: [MoonbaseGameLibrary]) -> [Self] {
        libraries.flatMap { library in MoonbaseRecentGameSort.allCases.map { Self(library: library, sort: $0) } }
    }

    static func enabled(in libraries: [MoonbaseGameLibrary], layout: HomeLayout, accountID: String) -> [Self] {
        let shelves = choices(in: libraries)
        let byID = Dictionary(uniqueKeysWithValues: shelves.map { ($0.id, $0) })
        return layout.enabledRows(defaults: shelves.map(\.id), accountID: accountID).compactMap { byID[$0] }
    }

    static func load(_ shelves: [Self], client: MoonbaseGamesClient) async -> [String: [MoonbaseGame]] {
        await withTaskGroup(of: (String, [MoonbaseGame])?.self) { group in
            for shelf in shelves {
                group.addTask {
                    guard let items = try? await client.recentGames(in: shelf.library.id, sort: shelf.sort) else { return nil }
                    return (shelf.id, items)
                }
            }
            var loaded: [String: [MoonbaseGame]] = [:]
            for await result in group {
                if let (id, games) = result { loaded[id] = games }
            }
            return loaded
        }
    }
}

@MainActor @Observable
final class HomeGameShelves {
    private var inventory: (MoonbaseGamesClient.Identity, [MoonbaseGameLibrary])?
    private var results: (MoonbaseGamesClient.Identity, [String: [MoonbaseGame]])?

    func libraries(for identity: MoonbaseGamesClient.Identity) -> [MoonbaseGameLibrary] {
        guard let inventory, inventory.0 == identity else { return [] }
        return inventory.1
    }

    func items(for shelfID: String, identity: MoonbaseGamesClient.Identity) -> [MoonbaseGame] {
        guard let results, results.0 == identity else { return [] }
        return results.1[shelfID] ?? []
    }

    func discover(client: MoonbaseGamesClient, force: Bool = false) async {
        let identity = client.identity
        guard force || inventory?.0 != identity,
              let libraries = try? await client.libraries(), !Task.isCancelled else { return }
        inventory = (identity, libraries)
    }

    func load(_ shelves: [HomeGameShelf], client: MoonbaseGamesClient, force: Bool = false) async {
        let identity = client.identity
        let existing = results?.0 == identity ? results?.1 ?? [:] : [:]
        let pending = force ? shelves : shelves.filter { existing[$0.id] == nil }
        guard !pending.isEmpty else { return }
        let loaded = await HomeGameShelf.load(pending, client: client)
        guard !Task.isCancelled else { return }
        var current = results?.0 == identity ? results?.1 ?? [:] : [:]
        for shelf in pending { current[shelf.id] = loaded[shelf.id] }
        results = (identity, current)
    }
}
