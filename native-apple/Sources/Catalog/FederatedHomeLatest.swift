import Foundation

struct FederatedHomeLatest: Sendable {
    struct Options: Codable, Equatable, Sendable {
        var groupByType = false
        var hidesWatched = false
    }

    struct Access: Sendable {
        let libraries: [MediaItem]
        let excluded: Set<String>
    }

    struct Row: Identifiable, Sendable {
        let id: String
        let title: String
        var cards: [FederatedLibrary.Card]
        var continuation: Continuation? = nil
    }

    struct Continuation: Equatable, Sendable {
        let session: ServerSession
        let library: MediaItem
        fileprivate let collection: String
        fileprivate let hidesWatched: Bool
        fileprivate var visibleLimit: Int
        fileprivate var requestedLimit: Int
        fileprivate(set) var canLoadMore: Bool
    }

    private struct LibraryItems: Sendable {
        let session: ServerSession
        let library: MediaItem
        let collection: String
        let items: [MediaItem]
        let requestedLimit: Int
    }

    typealias AccessLoader = @Sendable (ServerSession) async throws -> Access
    typealias LatestLoader = @Sendable (ServerSession, MediaItem, Int, Bool) async throws -> [MediaItem]

    var access: AccessLoader = { try await MediaServer(session: $0).latestHomeAccess() }
    var fetch: LatestLoader = { source, library, limit, providerIDs in
        try await MediaServer(session: source).page(.latestForHome(parentID: library.id, limit: limit,
                                                                  includeProviderIDs: providerIDs)).items
    }

    func rows(sources: [ServerSession], options: Options) async throws -> [Row] {
        let batches = await withTaskGroup(of: (Int, [LibraryItems]?).self) { tasks in
            for (index, session) in sources.enumerated() {
                tasks.addTask { (index, try? await readLibraries(of: session, options: options)) }
            }
            var ordered = Array<[LibraryItems]?>(repeating: nil, count: sources.count)
            for await (index, items) in tasks { ordered[index] = items }
            return ordered.compactMap { $0 }
        }
        try Task.checkCancellation()
        guard sources.isEmpty || !batches.isEmpty else { throw MediaServerError.invalidResponse }
        let libraries = batches.flatMap { $0 }
        if options.groupByType { return groupedRows(libraries, options: options) }

        return libraries.compactMap { library in
            let hits = normalized(library.items.map { FederatedSearch.Hit(session: library.session, item: $0) },
                                  collection: library.collection, hidesWatched: options.hidesWatched)
            guard !hits.isEmpty else { return nil }
            let id = library.session == sources.first
                ? HomeLayout.latestInLibrary(library.library.id) : "federated-latest:\(library.session.accountID):\(library.library.id)"
            let name = sources.count > 1 ? "\(library.library.name) (\(library.session.serverName))" : library.library.name
            let source = Continuation(session: library.session, library: library.library, collection: library.collection,
                                      hidesWatched: options.hidesWatched, visibleLimit: 15, requestedLimit: library.requestedLimit,
                                      canLoadMore: hits.count > 15 || (library.items.count == library.requestedLimit && library.requestedLimit < 100))
            return Row(id: id, title: "Latest in \(name)", cards: hits.prefix(15).map(FederatedLibrary.Card.init), continuation: source)
        }
    }

    func extend(_ row: Row, authorized sources: [ServerSession]) async throws -> Row {
        guard var source = row.continuation, source.canLoadMore else { return row }
        try Task.checkCancellation()
        guard sources.contains(source.session) else { throw MediaServerError.http(403) }
        let current = try await access(source.session)
        guard let library = current.libraries.first(where: { $0.id == source.library.id }),
              !current.excluded.contains(library.id), library.guid.map({ !current.excluded.contains($0) }) ?? true else {
            throw MediaServerError.http(403)
        }
        try Task.checkCancellation()
        let visibleLimit = min(100, source.visibleLimit + 15)
        let watchedWindow = source.hidesWatched ? visibleLimit * 4 : visibleLimit
        let fetchLimit = min(100, max(source.requestedLimit + 15, watchedWindow))
        let raw = try await fetch(source.session, library, fetchLimit, false)
        try Task.checkCancellation()
        let items = raw.prefix(fetchLimit).map { FederatedSearch.Hit(session: source.session, item: $0) }
        let hits = normalized(items, collection: source.collection, hidesWatched: source.hidesWatched)
        var seen = Set(row.cards.map(\.id))
        let additional = hits.filter { seen.insert($0.id).inserted }
        let all = row.cards + additional.map(FederatedLibrary.Card.init)

        source.visibleLimit = visibleLimit
        source.requestedLimit = fetchLimit
        source.canLoadMore = all.count > visibleLimit || (raw.count >= fetchLimit && fetchLimit < 100)
        var updated = row
        updated.cards = Array(all.prefix(visibleLimit))
        updated.continuation = source
        return updated
    }

    private func readLibraries(of source: ServerSession, options: Options) async throws -> [LibraryItems] {
        let available = try await access(source)
        var rows: [LibraryItems] = []
        var seen = Set<String>()
        for library in available.libraries {
            try Task.checkCancellation()
            guard !library.id.isEmpty, seen.insert(library.id).inserted, !available.excluded.contains(library.id),
                  library.guid.map({ !available.excluded.contains($0) }) ?? true else { continue }
            let rawType = library.collectionType?.lowercased() ?? ""
            guard !["playlists", "boxsets", "livetv"].contains(rawType) else { continue }
            let collection = rawType == "shows" ? "tvshows" : rawType
            let limit = collection == "tvshows" || options.hidesWatched ? 60 : 15
            guard let first = try? await fetch(source, library, limit, options.groupByType) else { continue }
            var items = Array(first.prefix(limit))
            var requestedLimit = limit
            if options.hidesWatched, first.count >= limit,
               normalized(items.map { FederatedSearch.Hit(session: source, item: $0) }, collection: collection, hidesWatched: true).count < 15,
               let expanded = try? await fetch(source, library, 100, options.groupByType) {
                items = Array(expanded.prefix(100))
                requestedLimit = 100
            }
            if !items.isEmpty {
                rows.append(.init(session: source, library: library, collection: collection, items: items, requestedLimit: requestedLimit))
            }
        }
        return rows
    }

    private func groupedRows(_ libraries: [LibraryItems], options: Options) -> [Row] {
        var order: [String] = []
        var groups: [String: [FederatedSearch.Hit]] = [:]
        for library in libraries {
            if groups[library.collection] == nil { order.append(library.collection) }
            groups[library.collection, default: []].append(contentsOf: library.items.map {
                FederatedSearch.Hit(session: library.session, item: $0)
            })
        }
        return order.compactMap { collection in
            let dated = (groups[collection] ?? []).map { (hit: $0, date: Self.date($0.item.dateCreated)) }
            let hits = dated.enumerated().sorted { left, right in
                left.element.date == right.element.date ? left.offset < right.offset : left.element.date > right.element.date
            }.map(\.element.hit)
            var copies = FederatedLibrary.CardIndex()
            for hit in normalized(hits, collection: collection, hidesWatched: options.hidesWatched).prefix(100) {
                copies.insert(hit)
            }
            guard !copies.cards.isEmpty else { return nil }
            return Row(id: "federated-latest-group:\(collection)", title: "Latest in \(Self.descriptor(collection))",
                       cards: Array(copies.cards.prefix(15)))
        }
    }

    private func normalized(_ hits: [FederatedSearch.Hit], collection: String, hidesWatched: Bool) -> [FederatedSearch.Hit] {
        var seen = Set<FederatedSearch.Hit.ID>()
        return hits.compactMap { hit in
            let item = hit.item
            if hidesWatched && Self.isWatched(item) { return nil }
            var projected = hit
            if collection == "tvshows", ["Episode", "Season"].contains(item.type), let id = item.seriesID, !id.isEmpty,
               let name = item.seriesName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
                let backdrop = item.parentBackdropItemID == id ? item.parentBackdropImageTags : nil
                let poster = item.seriesPrimaryImageTag.map { ["Primary": $0] }
                let series = MediaItem(id: id, name: name, type: "Series", imageTags: poster,
                                       backdropImageTags: backdrop, dateCreated: item.dateCreated)
                projected = FederatedSearch.Hit(session: hit.session, item: series)
            }
            return seen.insert(projected.id).inserted ? projected : nil
        }
    }

    private static func isWatched(_ item: MediaItem) -> Bool {
        if item.userData?.played == true { return true }
        return ["Series", "Season"].contains(item.type) && (item.childCount.map { $0 > 0 } ?? true)
            && (item.userData?.unplayedItemCount.map { $0 <= 0 } ?? false)
    }

    private static func date(_ value: String?) -> Date {
        guard let value else { return .distantPast }
        return (try? Date.ISO8601FormatStyle(includingFractionalSeconds: value.contains(".")).parse(value)) ?? .distantPast
    }

    private static func descriptor(_ collection: String) -> String {
        switch collection {
        case "movies": "Movies"
        case "tvshows": "TV Shows"
        case "music": "Music"
        case "books": "Books"
        case "audiobooks": "Audiobooks"
        case "musicvideos": "Music Videos"
        case "homevideos", "photos": "Home Videos"
        default: "Library"
        }
    }
}
