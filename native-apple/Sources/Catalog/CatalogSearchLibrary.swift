import Foundation

struct CatalogSearchLibrary: Equatable, Identifiable, Sendable {
    let id: String
    let title: String
    let accountID: String
    let itemTypeBatches: [[String]]

    var limit: Int { itemTypeBatches.count == 1 ? MediaServer.pageSize : 24 }

    static func options(libraries: [MediaItem], session: ServerSession) -> [Self] {
        guard !session.userID.isEmpty, !session.token.isEmpty else { return [] }
        var seen = Set<String>()
        return libraries.compactMap { library in
            guard !library.id.isEmpty, !library.name.isEmpty, seen.insert(library.id).inserted,
                  library.hasChildren, library.collectionType?.lowercased() != "livetv" else { return nil }
            if session.kind == .plex, PlexCatalog.sectionKey(library.id) == nil { return nil }
            let types: [[String]] = switch library.collectionType?.lowercased() {
            case "books", "audiobooks": [["Book"], ["AudioBook"]]
            case "movies": [["Movie", "Video", "Trailer", "BoxSet"]]
            case "tvshows": [["Series", "Season", "Episode", "BoxSet"]]
            case "music": [["MusicArtist", "MusicAlbum", "Audio", "MusicVideo"]]
            case "photos": [["PhotoAlbum", "Photo", "Video"]]
            default: [MediaServer.searchItemTypes]
            }
            return Self(id: library.id, title: library.name, accountID: session.accountID, itemTypeBatches: types)
        }
    }

    func includes(_ item: MediaItem) -> Bool {
        itemTypeBatches.joined().contains { $0.caseInsensitiveCompare(item.type) == .orderedSame }
    }

    func search(_ term: String, on server: MediaServer, includingSeriesProgress: Bool = false) async throws -> [MediaItem] {
        try await withThrowingTaskGroup(of: (Int, [MediaItem]).self) { group in
            for (index, itemTypes) in itemTypeBatches.enumerated() {
                group.addTask {
                    try Task.checkCancellation()
                    let page = try await server.page(.librarySearch(term, scope: self, itemTypes: itemTypes,
                                                                    includingSeriesProgress: includingSeriesProgress))
                    return (index, page.items.filter(includes))
                }
            }
            var batches: [(Int, [MediaItem])] = []
            for try await batch in group { batches.append(batch) }
            try Task.checkCancellation()
            return batches.sorted { $0.0 < $1.0 }.flatMap { $0.1 }
        }
    }
}
