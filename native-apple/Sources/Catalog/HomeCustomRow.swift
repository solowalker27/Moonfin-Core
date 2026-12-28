import Foundation

struct HomeCustomRow: Codable, Hashable, Identifiable, Sendable {
    static let discoveredCollectionPrefix = "home-discovered-collection:"
    static let linkedDiscoveredCollectionPrefix = "home-linked-discovered-collection:"
    static let discoveredPlaylistPrefix = "home-discovered-playlist:"
    static let discoveredGenrePrefix = "home-discovered-genre:"

    enum Source: Codable, Hashable, Sendable {
        case playlist(String)
        case collection(String)
        case discoveredCollection(String)
        case linkedDiscoveredCollection(accountID: String, id: String)
        case discoveredPlaylist(String)
        case genre(libraryID: String, genreID: String, scope: GenreScope)
        case discoveredGenre(id: String, scope: GenreScope)
    }

    let source: Source
    let title: String

    var id: String {
        let parts: [String]
        switch source {
        case .playlist(let id): parts = ["playlist", id]
        case .collection(let id): parts = ["collection", id]
        case .discoveredCollection(let id): return Self.discoveredCollectionPrefix + id.lowercased()
        case .linkedDiscoveredCollection(let accountID, let id):
            return Self.linkedDiscoveredCollectionPrefix + "\(accountID.utf8.count):\(accountID):\(id.lowercased())"
        case .discoveredPlaylist(let id): return Self.discoveredPlaylistPrefix + id.lowercased()
        case .discoveredGenre(let id, _): return Self.discoveredGenrePrefix + id.lowercased()
        case .genre(let libraryID, let genreID, let scope): parts = ["genre", libraryID, genreID, scope.rawValue]
        }
        return "home-custom:" + parts.map { "\($0.utf8.count):\($0)" }.joined()
    }

    var libraryListSource: Source? {
        switch source {
        case .collection(let id), .discoveredCollection(let id): .collection(id.lowercased())
        case .playlist(let id), .discoveredPlaylist(let id): .playlist(id.lowercased())
        case .linkedDiscoveredCollection, .genre, .discoveredGenre: nil
        }
    }

    var linkedCollectionAccountID: String? {
        guard case .linkedDiscoveredCollection(let accountID, _) = source else { return nil }
        return accountID
    }

    static func isDiscoveredCollection(_ rowID: String) -> Bool {
        rowID.hasPrefix(discoveredCollectionPrefix) || rowID.hasPrefix(linkedDiscoveredCollectionPrefix)
    }

    func items(on server: MediaServer, discoveredCollectionOptions: HomeLibraryListRowOptions = .init(),
               discoveredPlaylistOptions: HomeLibraryListRowOptions = .init(),
               discoveredGenreOptions: FederatedHomeGenres.Options = .init(),
               showsDiscoveredCollectionEpisodes: Bool = false,
               showsDiscoveredPlaylistEpisodes: Bool = false) async throws -> [MediaItem] {
        switch source {
        case .playlist(let id):
            return try await listEntries(.playlist, id: id, server: server)
        case .discoveredPlaylist(let id):
            return try await LibraryListsClient(server: server).discoveredJellyfinPlaylistMembers(
                id, options: discoveredPlaylistOptions, showsEpisodes: showsDiscoveredPlaylistEpisodes
            )
        case .collection(let id):
            return try await listEntries(.collection, id: id, server: server)
        case .linkedDiscoveredCollection(let accountID, _) where accountID != server.session.accountID:
            throw ConnectionError.accountUnavailable
        case .discoveredCollection(let id), .linkedDiscoveredCollection(_, let id):
            return try await LibraryListsClient(server: server).discoveredJellyfinCollectionMembers(
                id, options: discoveredCollectionOptions, showsEpisodes: showsDiscoveredCollectionEpisodes
            )
        case .discoveredGenre(let id, let scope):
            let genre = GenreCategory(id: id, name: title, count: nil)
            return try await GenreBrowser(server: server)
                .discoveredJellyfinHomeGenreMembers(genre, scope: scope, options: discoveredGenreOptions).items
        case .genre(let libraryID, let genreID, let scope):
            let genre = GenreCategory(id: genreID, name: title, count: nil)
            return try await GenreBrowser(server: server).items(parentID: libraryID, genre: genre, scope: scope,
                offset: 0, sort: .title, filter: .all).items
        }
    }

    private func listEntries(_ kind: LibraryListKind, id: String, server: MediaServer) async throws -> [MediaItem] {
        let item = MediaItem(id: id, name: title, type: kind.itemType)
        return try await LibraryListsClient(server: server).entries(in: item, kind: kind)
    }

    static func preview(_ items: [MediaItem], limit: Int = 18, preservesOccurrences: Bool = false) -> [MediaItem] {
        guard limit > 0 else { return [] }
        if preservesOccurrences { return Array(items.prefix(limit)) }
        var seen = Set<String>()
        var titles: [MediaItem] = []
        for item in items where seen.insert(item.id).inserted {
            titles.append(item)
            if titles.count == limit { break }
        }
        return titles
    }
}
