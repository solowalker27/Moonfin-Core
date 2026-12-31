import Foundation

enum LibraryListKind: CaseIterable, Hashable, Identifiable {
    case playlist, collection

    var id: Self { self }
    var title: String { self == .playlist ? "Playlists" : "Collections" }
    var singular: String { self == .playlist ? "Playlist" : "Collection" }
    var icon: String { self == .playlist ? "music.note.list" : "rectangle.stack" }
    var itemType: String { self == .playlist ? "Playlist" : "BoxSet" }
    var path: String { self == .playlist ? "Playlists" : "Collections" }

    init?(item: MediaItem) {
        switch item.type {
        case "Playlist": self = .playlist
        case "BoxSet": self = .collection
        default: return nil
        }
    }
}

struct PlaylistEntryMove {
    let entryID: String
    let index: Int
    let after: String?

    init?(entries: [MediaItem], from source: Int, to target: Int) {
        guard entries.indices.contains(source), entries.indices.contains(target), source != target,
              let key = entries[source].playlistEntryID, !key.isEmpty else { return nil }
        var reordered = entries
        let selected = reordered.remove(at: source)
        reordered.insert(selected, at: target)
        if target > 0 {
            guard let anchor = reordered[target - 1].playlistEntryID, !anchor.isEmpty else { return nil }
            after = anchor
        } else {
            after = nil
        }
        entryID = key
        index = target
    }

    #if os(iOS)
    init?(entries: [MediaItem], moving offsets: IndexSet, insertingAt insertion: Int) {
        guard offsets.count == 1, let source = offsets.first, entries.indices.contains(source),
              (0...entries.count).contains(insertion),
              PlaylistEntryRemoval.uniqueEntryIDs(in: entries).count == entries.count else { return nil }
        // SwiftUI reports the insertion point before removing the dragged occurrence.
        let destination = insertion > source ? insertion - 1 : insertion
        self.init(entries: entries, from: source, to: destination)
    }
    #endif
}

struct PlaylistEntryRemoval {
    struct Scope: Equatable {
        let session: ServerSession
        let profileRevision: UUID
        let playlistID: String
    }

    let scope: Scope
    let playlistName: String
    let entry: MediaItem
    let entryID: String

    init?(scope: Scope, playlist: MediaItem, entry: MediaItem) {
        guard scope.session.kind == .jellyfin, playlist.type == "Playlist", !playlist.id.isEmpty,
              scope.playlistID == playlist.id, !entry.id.isEmpty,
              let entryID = entry.playlistEntryID, !entryID.isEmpty else { return nil }
        self.scope = scope
        playlistName = playlist.name
        self.entry = entry
        self.entryID = entryID
    }

    static func uniqueEntryIDs(in entries: [MediaItem]) -> Set<String> {
        var seen: Set<String> = []
        var ambiguous: Set<String> = []
        for entry in entries {
            guard let id = entry.playlistEntryID, !id.isEmpty else { continue }
            if !seen.insert(id).inserted { ambiguous.insert(id) }
        }
        return seen.subtracting(ambiguous)
    }

    func matches(_ item: MediaItem) -> Bool {
        item.id == entry.id && item.playlistEntryID == entryID
    }

    func isPresent(in entries: [MediaItem]) -> Bool {
        let keyed = entries.filter { $0.playlistEntryID == entryID }
        return keyed.count == 1 && keyed.first?.id == entry.id
    }
}

struct LibraryListsClient {
    enum Operation {
        case createPlaylist(name: String, item: MediaItem)
        case createCollection(name: String, item: MediaItem)
        case add(kind: LibraryListKind, listID: String, itemID: String)
        case removePlaylistEntry(playlist: String, entryID: String)
        case removeCollectionItem(collection: String, itemID: String)
        case movePlaylistEntry(playlist: String, entryID: String, index: Int, after: String?)
    }

    let server: MediaServer

    private var isPlex: Bool { server.session.kind == .plex }

    func lists(_ kind: LibraryListKind, limit: Int? = nil) async throws -> [MediaItem] {
        let limit = limit.map { max(1, $0) }
        let response: Data
        if isPlex {
            if kind == .playlist {
                response = try await server.send(plexRequest("/playlists"))
            } else {
                let sections = try await server.page(.libraries).items
                var collections: [MediaItem] = []
                var firstError: Error?
                var successfulSections = 0
                for section in sections {
                    do {
                        let library = section.id.replacingOccurrences(of: "plex-section:", with: "")
                        let path = try "/library/sections/\(plexID(library))/collections"
                        let data = try await server.send(plexRequest(path))
                        collections += try PlexCatalog.decodePage(data, endpoint: .detail("")).items
                        successfulSections += 1
                    } catch where Task.isCancelled {
                        throw CancellationError()
                    } catch {
                        if firstError == nil { firstError = error }
                    }
                }
                if successfulSections == 0, let firstError { throw firstError }
                var seen = Set<String>()
                let sorted = collections.filter { seen.insert($0.id).inserted }
                    .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
                return limit.map { Array(sorted.prefix($0)) } ?? sorted
            }
            return try PlexCatalog.decodePage(response, endpoint: .detail("")).items
        }
        response = try await server.send(server.request(
            path: ["Users", server.session.userID, "Items"],
            query: query(("IncludeItemTypes", kind.itemType), ("Recursive", "true"), ("SortBy", "SortName"))
                + (limit.map { [URLQueryItem(name: "Limit", value: String($0))] } ?? [])
        ))
        return try JSONDecoder().decode(MediaPage.self, from: response).items
    }

    func sortedJellyfinHomeLists(_ kind: LibraryListKind, options: HomeLibraryListRowOptions) async throws -> [MediaItem] {
        let data = try await server.send(jellyfinSortedHomeListsRequest(kind, options: options))
        return Array(try JSONDecoder().decode(MediaPage.self, from: data).items.prefix(HomeLibraryListRowOptions.limit))
    }

    func jellyfinSortedHomeListsRequest(_ kind: LibraryListKind, options: HomeLibraryListRowOptions) throws -> URLRequest {
        try jellyfinHomeListCatalogRequest(kind, sortBy: options.sort.sortBy, sortOrder: options.sortOrder,
                                          limit: HomeLibraryListRowOptions.limit)
    }

    func discoveredJellyfinCollectionMembers(_ id: String, options: HomeLibraryListRowOptions,
                                            showsEpisodes: Bool) async throws -> [MediaItem] {
        let request = try jellyfinDiscoveredCollectionMembersRequest(id, options: options)
        let data = try await server.send(request)
        let members = try JSONDecoder().decode(MediaPage.self, from: data).items
        guard showsEpisodes else { return members }
        return try await Self.expandedDiscoveredCollectionMembers(members) { seriesID in
            let request = try jellyfinDiscoveredCollectionEpisodesRequest(seriesID)
            let data = try await server.send(request)
            return try JSONDecoder().decode(MediaPage.self, from: data).items
        }
    }

    func jellyfinDiscoveredCollectionEpisodesRequest(_ seriesID: String) throws -> URLRequest {
        guard server.session.kind == .jellyfin else { throw MediaServerError.invalidURL }
        return try server.request(path: ["Shows", seriesID, "Episodes"],
                                  query: query(("UserId", server.session.userID), ("Limit", "100"),
                                               ("Fields", "Overview,Genres,UserData")))
    }

    static func expandedDiscoveredCollectionMembers(_ members: [MediaItem],
                                                      episodes: (String) async throws -> [MediaItem]) async throws -> [MediaItem] {
        let directIDs = Set(members.lazy.filter { $0.type != "Series" }.map(\.id))
        var seen = Set<String>()
        var result: [MediaItem] = []
        for member in members {
            try Task.checkCancellation()
            let candidates: [MediaItem]
            if member.type == "Series", let fetched = try? await episodes(member.id) {
                try Task.checkCancellation()
                let nested = fetched.filter { $0.type == "Episode" && $0.seriesID == member.id }
                candidates = nested.isEmpty ? [member] : nested
                    .filter { !directIDs.contains($0.id) }
                    .sorted { episodeOrder($0) < episodeOrder($1) }
            } else {
                candidates = [member]
            }
            try Task.checkCancellation()
            for card in candidates where seen.insert(card.id).inserted {
                result.append(card)
                if result.count == HomeLibraryListRowOptions.limit { return result }
            }
        }
        return result
    }

    private static func episodeOrder(_ item: MediaItem) -> (Int, Int) {
        let season = item.parentIndexNumber ?? 0
        return (season == 0 ? Int.max : season, item.indexNumber ?? 0)
    }

    func jellyfinDiscoveredCollectionMembersRequest(_ id: String, options: HomeLibraryListRowOptions) throws -> URLRequest {
        guard server.session.kind == .jellyfin else { throw MediaServerError.invalidURL }
        var fields = query(("ParentId", id), ("Recursive", "false"), ("Limit", String(HomeLibraryListRowOptions.limit)),
                           ("SortOrder", options.sortOrder))
        if let sortBy = options.sort.memberSortBy {
            fields.append(URLQueryItem(name: "SortBy", value: sortBy))
        }
        return try server.request(path: ["Users", server.session.userID, "Items"], query: fields)
    }

    func discoveredJellyfinPlaylistMembers(_ id: String, options: HomeLibraryListRowOptions,
                                            showsEpisodes: Bool) async throws -> [MediaItem] {
        let request = try jellyfinDiscoveredPlaylistMembersRequest(id, options: options)
        let data = try await server.send(request)
        let members = try JSONDecoder().decode(MediaPage.self, from: data).items
        return showsEpisodes ? members : Self.collapsedDiscoveredPlaylistEpisodes(members)
    }

    static func collapsedDiscoveredPlaylistEpisodes(_ members: [MediaItem]) -> [MediaItem] {
        var seenSeries = Set<String>()
        return members.compactMap { item in
            if item.type == "Series" {
                return seenSeries.insert(item.id).inserted ? item : nil
            }
            guard item.type == "Episode", let seriesID = item.seriesID, !seriesID.isEmpty else { return item }
            guard seenSeries.insert(seriesID).inserted else { return nil }
            var series = MediaItem(id: seriesID, name: item.seriesName ?? "", type: "Series")
            if let primary = item.seriesPrimaryImageTag { series.imageTags = ["Primary": primary] }
            series.backdropImageTags = item.parentBackdropImageTags
            return series
        }
    }

    func jellyfinDiscoveredPlaylistMembersRequest(_ id: String, options: HomeLibraryListRowOptions) throws -> URLRequest {
        guard server.session.kind == .jellyfin else { throw MediaServerError.invalidURL }
        let fields = "Overview,Genres,UserData"
        let limit = "500"
        if let sortBy = options.sort.memberSortBy {
            return try server.request(path: ["Users", server.session.userID, "Items"],
                                      query: query(("ParentId", id), ("Recursive", "false"), ("SortBy", sortBy),
                                                   ("SortOrder", options.sortOrder), ("Limit", limit), ("Fields", fields)))
        }
        return try server.request(path: ["Playlists", id, "Items"],
                                  query: query(("UserId", server.session.userID), ("Limit", limit), ("Fields", fields)))
    }

    func discoveredJellyfinHomeLists(_ kind: LibraryListKind) async throws -> [HomeCustomRow] {
        guard server.session.kind == .jellyfin else { return [] }
        return try await Self.collectJellyfinHomeListRows(kind) { offset, limit in
            let request = try jellyfinHomeListDiscoveryRequest(kind, offset: offset, limit: limit)
            let data = try await server.send(request)
            return try JSONDecoder().decode(MediaPage.self, from: data)
        }
    }

    func jellyfinHomeListDiscoveryRequest(_ kind: LibraryListKind, offset: Int, limit: Int) throws -> URLRequest {
        try jellyfinHomeListCatalogRequest(kind, sortBy: "SortName", sortOrder: "Ascending", limit: limit, offset: offset)
    }

    private func jellyfinHomeListCatalogRequest(_ kind: LibraryListKind, sortBy: String, sortOrder: String,
                                               limit: Int, offset: Int? = nil) throws -> URLRequest {
        guard server.session.kind == .jellyfin else { throw MediaServerError.invalidURL }
        var fields = query(("IncludeItemTypes", kind.itemType), ("Recursive", "true"), ("SortBy", sortBy),
                           ("SortOrder", sortOrder), ("Limit", String(limit)))
        if let offset { fields.append(URLQueryItem(name: "StartIndex", value: String(offset))) }
        return try server.request(path: ["Users", server.session.userID, "Items"], query: fields)
    }

    static func collectJellyfinHomeListRows(_ kind: LibraryListKind,
                                            fetch: (Int, Int) async throws -> MediaPage) async throws -> [HomeCustomRow] {
        let limit = 250
        var offset = 0
        var total: Int?
        var rows: [HomeCustomRow] = []
        var seen: Set<String> = []
        while true {
            try Task.checkCancellation()
            let page = try await fetch(offset, limit)
            try Task.checkCancellation()
            if total == nil { total = page.total }
            let distinct = page.items.filter { seen.insert($0.id.lowercased()).inserted }
            for item in distinct where !item.id.isEmpty && !item.name.isEmpty &&
                item.type == kind.itemType {
                let source: HomeCustomRow.Source = kind == .playlist ? .discoveredPlaylist(item.id) : .discoveredCollection(item.id)
                rows.append(.init(source: source, title: item.name))
            }
            let next = offset.addingReportingOverflow(page.items.count)
            guard page.items.count >= limit, !distinct.isEmpty, !next.overflow, next.partialValue > offset,
                  total.map({ next.partialValue < $0 }) ?? true else { return rows }
            offset = next.partialValue
        }
    }

    @MainActor
    func ownedPrivatePlaylists(whileCurrent: @MainActor () -> Bool) async throws -> [MediaItem] {
        guard whileCurrent() else { throw CancellationError() }
        var eligible: [MediaItem] = []
        for list in try await lists(.playlist) {
            try Task.checkCancellation()
            guard whileCurrent() else { throw CancellationError() }
            if try await isOwnedPrivatePlaylist(list) { eligible.append(list) }
        }
        return eligible
    }

    fileprivate enum PrivatePlaylistSeed {
        case single(id: String, type: String, seriesID: String?, seasonID: String?)
        case recordedEpisode(MediaItem)
        case series(id: String, episodeIDs: [String])
    }

    struct PrivatePlaylistCreation {
        fileprivate let id: String
        fileprivate let name: String
        fileprivate let seed: PrivatePlaylistSeed
    }

    @MainActor
    func createOwnedPrivatePlaylist(name: String, item: MediaItem, episodeSeasonID: String? = nil,
                                   allowsSeries: Bool = false, requiresCompletedRecording: Bool = false,
                                   whileCurrent: @MainActor () -> Bool,
                                   didAccept: @MainActor () -> Void) async throws -> PrivatePlaylistCreation {
        struct Reply: Decodable {
            let id: String
            enum CodingKeys: String, CodingKey { case id = "Id" }
        }
        guard server.session.kind == .jellyfin else { throw MediaServerError.invalidURL }
        let name = try validatedName(name)
        let exact: MediaItem
        let seed: PrivatePlaylistSeed
        if requiresCompletedRecording {
            guard item.type == "Episode", let seasonID = item.seasonID, !seasonID.isEmpty else {
                throw MediaServerError.invalidResponse
            }
            let episode = try await exactPlaylistSeed(item, allowsEpisode: true, seasonID: seasonID, whileCurrent: whileCurrent)
            exact = try await revalidateCompletedPlaylistRecording(episode, whileCurrent: whileCurrent)
            seed = .recordedEpisode(exact)
        } else if allowsSeries {
            exact = try await exactSeriesPlaylistSeed(item, whileCurrent: whileCurrent)
            let episodes = try await orderedSeriesPlaylistEpisodeIDs(for: exact, whileCurrent: whileCurrent)
            seed = .series(id: exact.id.lowercased(), episodeIDs: episodes)
        } else {
            exact = try await exactPlaylistSeed(item, allowsEpisode: true, seasonID: episodeSeasonID,
                                                whileCurrent: whileCurrent)
            guard !exact.isTrailer else { throw MediaServerError.invalidResponse }
            seed = .single(id: exact.id, type: exact.type, seriesID: exact.seriesID, seasonID: episodeSeasonID)
        }
        let mutation = try request(.createPlaylist(name: name, item: exact))
        let (bytes, response) = try await sendScopedPlaylistMutation(mutation, whileCurrent: whileCurrent)
        didAccept()
        let data = try await MediaServer.readBoundedBody(bytes, expectedLength: response.expectedContentLength,
                                                        limit: 32 * 1024, oversizedError: MediaServerError.invalidResponse)
        let reply = try JSONDecoder().decode(Reply.self, from: data)
        guard !reply.id.isEmpty else { throw MediaServerError.invalidResponse }
        return PrivatePlaylistCreation(id: reply.id, name: name, seed: seed)
    }

    @MainActor
    func verifyOwnedPrivatePlaylistCreation(_ creation: PrivatePlaylistCreation,
                                            whileCurrent: @MainActor () -> Bool) async throws {
        try Task.checkCancellation()
        guard whileCurrent() else { throw CancellationError() }
        let playlist = try await server.item(creation.id)
        try Task.checkCancellation()
        guard whileCurrent() else { throw CancellationError() }
        guard playlist.id.caseInsensitiveCompare(creation.id) == .orderedSame,
              playlist.type == "Playlist", playlist.name == creation.name,
              try await isOwnedPrivatePlaylist(playlist) else { throw MediaServerError.invalidResponse }
        try Task.checkCancellation()
        guard whileCurrent() else { throw CancellationError() }
        switch creation.seed {
        case .single(let id, let type, let seriesID, let seasonID):
            let page = try await server.page(.playlist(playlist.id))
            try checkPlaylistScope(whileCurrent)
            guard page.items.count == 1, page.total == nil || page.total == 1,
                  let seed = page.items.first, seed.type == type,
                  seed.id.caseInsensitiveCompare(id) == .orderedSame else { throw MediaServerError.invalidResponse }
            if let seasonID, seed.seasonID != seasonID || seed.seriesID != seriesID {
                throw MediaServerError.invalidResponse
            }
        case .recordedEpisode(let episode):
            let entries = try await orderedPlaylistPageItems(path: ["Playlists", playlist.id, "Items"], whileCurrent: whileCurrent)
            guard entries.count == 1, let entry = entries.first, entry.type == "Episode",
                  entry.id.caseInsensitiveCompare(episode.id) == .orderedSame,
                  entry.seriesID == episode.seriesID, entry.seasonID == episode.seasonID else {
                throw MediaServerError.invalidResponse
            }
        case .series(let id, let episodeIDs):
            let entries = try await orderedPlaylistPageItems(path: ["Playlists", playlist.id, "Items"], whileCurrent: whileCurrent)
                .map(PlaylistMembership.init)
            guard entries.map(\.id) == episodeIDs,
                  entries.allSatisfy({ $0.type == "Episode" && $0.seriesID == id }) else {
                throw MediaServerError.invalidResponse
            }
        }
    }

    @MainActor
    func addToOwnedPrivatePlaylist(_ item: MediaItem, list: MediaItem, verifiesMembership: Bool = false,
                                  episodeSeasonID: String? = nil,
                                  whileCurrent: @MainActor () -> Bool) async throws {
        let exact = try await exactPlaylistSeed(item, allowsEpisode: verifiesMembership, seasonID: episodeSeasonID,
                                                whileCurrent: whileCurrent)
        guard try await isOwnedPrivatePlaylist(list) else { throw MediaServerError.http(403) }
        try Task.checkCancellation()
        guard whileCurrent() else { throw CancellationError() }
        if verifiesMembership {
            guard !exact.isTrailer else { throw MediaServerError.invalidResponse }
            try await addAndVerifyPlaylistItem(exact, in: list, whileCurrent: whileCurrent)
        } else {
            try await add(item, to: list, kind: .playlist)
        }
    }

    struct RecordedEpisodePlaylistAddition {
        fileprivate let item: MediaItem
        fileprivate let list: MediaItem
        fileprivate let previousEntries: [PlaylistMembership]
    }

    @MainActor
    func prepareOwnedPrivateRecordedEpisodeAddition(_ item: MediaItem, list: MediaItem,
                                                     whileCurrent: @MainActor () -> Bool) async throws -> RecordedEpisodePlaylistAddition {
        guard item.type == "Episode", let seasonID = item.seasonID, !seasonID.isEmpty else {
            throw MediaServerError.invalidResponse
        }
        let exact = try await exactPlaylistSeed(item, allowsEpisode: true, seasonID: seasonID, whileCurrent: whileCurrent)
        guard try await isOwnedPrivatePlaylist(list) else { throw MediaServerError.http(403) }
        let previous = try await orderedPlaylistPageItems(path: ["Playlists", list.id, "Items"], whileCurrent: whileCurrent)
        guard previous.allSatisfy({ !$0.id.isEmpty && !$0.type.isEmpty }) else { throw MediaServerError.invalidResponse }
        return RecordedEpisodePlaylistAddition(item: exact, list: list, previousEntries: previous.map(PlaylistMembership.init))
    }

    @MainActor
    func submitOwnedPrivateRecordedEpisodeAddition(_ addition: RecordedEpisodePlaylistAddition,
                                                    whileCurrent: @MainActor () -> Bool) async throws {
        let saved = try await revalidateCompletedPlaylistRecording(addition.item, whileCurrent: whileCurrent)
        guard try await isOwnedPrivatePlaylist(addition.list) else { throw MediaServerError.http(403) }
        let mutation = try request(.add(kind: .playlist, listID: addition.list.id, itemID: saved.id))
        let (bytes, _) = try await sendScopedPlaylistMutation(mutation, whileCurrent: whileCurrent)
        bytes.task.cancel()
    }

    @MainActor
    private func revalidateCompletedPlaylistRecording(_ episode: MediaItem,
                                                     whileCurrent: @MainActor () -> Bool) async throws -> MediaItem {
        try checkPlaylistScope(whileCurrent)
        let recording = try await LiveTVClient(session: server.session).recordedItem(id: episode.id)
        try checkPlaylistScope(whileCurrent)
        guard let saved = recording.completedPlaylistEpisode,
              saved.id.caseInsensitiveCompare(episode.id) == .orderedSame,
              saved.seriesID == episode.seriesID, saved.seasonID == episode.seasonID else {
            throw MediaServerError.invalidResponse
        }
        return saved
    }

    @MainActor
    func verifyOwnedPrivateRecordedEpisodeAddition(_ addition: RecordedEpisodePlaylistAddition,
                                                    whileCurrent: @MainActor () -> Bool) async throws {
        let entries = try await orderedPlaylistPageItems(path: ["Playlists", addition.list.id, "Items"],
                                                      whileCurrent: whileCurrent)
        let previous = addition.previousEntries
        guard entries.count == previous.count + 1,
              entries.prefix(previous.count).map(PlaylistMembership.init).elementsEqual(previous),
              let appended = entries.last, appended.type == "Episode",
              appended.id.caseInsensitiveCompare(addition.item.id) == .orderedSame,
              appended.seriesID == addition.item.seriesID, appended.seasonID == addition.item.seasonID else {
            throw MediaServerError.invalidResponse
        }
    }

    struct SeriesPlaylistAddition {
        fileprivate let list: MediaItem
        fileprivate let seriesID: String
        fileprivate let episodeIDs: [String]
        fileprivate let previousEntries: [PlaylistMembership]
    }

    struct PlaylistMembership: Equatable {
        let id: String
        let type: String
        let seriesID: String?
        let entryID: String?

        init(_ item: MediaItem) {
            id = item.id.lowercased()
            type = item.type
            seriesID = item.seriesID?.lowercased()
            entryID = item.playlistEntryID
        }
    }

    private struct OrderedPlaylistPage: Decodable {
        let items: [MediaItem]
        let total: Int
        let start: Int

        enum CodingKeys: String, CodingKey {
            case items = "Items", total = "TotalRecordCount", start = "StartIndex"
        }
    }

    @MainActor
    func prepareOwnedPrivateSeriesPlaylistAddition(_ item: MediaItem, list: MediaItem,
                                                    whileCurrent: @MainActor () -> Bool) async throws -> SeriesPlaylistAddition {
        let series = try await exactSeriesPlaylistSeed(item, whileCurrent: whileCurrent)
        guard try await isOwnedPrivatePlaylist(list) else { throw MediaServerError.http(403) }
        let episodeIDs = try await orderedSeriesPlaylistEpisodeIDs(for: series, whileCurrent: whileCurrent)
        let existing = try await orderedPlaylistPageItems(path: ["Playlists", list.id, "Items"], whileCurrent: whileCurrent)
        guard existing.allSatisfy({ !$0.id.isEmpty && !$0.type.isEmpty }) else { throw MediaServerError.invalidResponse }
        return SeriesPlaylistAddition(list: list, seriesID: series.id, episodeIDs: episodeIDs,
                                      previousEntries: existing.map(PlaylistMembership.init))
    }

    @MainActor
    private func exactSeriesPlaylistSeed(_ item: MediaItem, whileCurrent: @MainActor () -> Bool) async throws -> MediaItem {
        guard server.session.kind == .jellyfin, item.type == "Series", !item.id.isEmpty else {
            throw MediaServerError.invalidResponse
        }
        try checkPlaylistScope(whileCurrent)
        let series = try await server.item(item.id)
        try checkPlaylistScope(whileCurrent)
        guard series.type == "Series", series.id.caseInsensitiveCompare(item.id) == .orderedSame else {
            throw MediaServerError.invalidResponse
        }
        return series
    }

    @MainActor
    private func orderedSeriesPlaylistEpisodeIDs(for series: MediaItem,
                                                 whileCurrent: @MainActor () -> Bool) async throws -> [String] {
        let episodes = try await orderedPlaylistPageItems(path: ["Shows", series.id, "Episodes"], whileCurrent: whileCurrent)
        guard !episodes.isEmpty, episodes.allSatisfy({ episode in
            episode.type == "Episode" && !episode.id.isEmpty && episode.seriesID?.caseInsensitiveCompare(series.id) == .orderedSame
                && episode.isMissing != true && episode.isVirtualItem != true && episode.isPlaceholder != true
                && episode.locationType?.caseInsensitiveCompare("Virtual") != .orderedSame && !episode.isTrailer
        }) else { throw MediaServerError.invalidResponse }
        let episodeIDs = episodes.map { $0.id.lowercased() }
        guard Set(episodeIDs).count == episodeIDs.count else { throw MediaServerError.invalidResponse }
        return episodeIDs
    }

    @MainActor
    func submitOwnedPrivateSeriesPlaylistAddition(_ addition: SeriesPlaylistAddition,
                                                   whileCurrent: @MainActor () -> Bool) async throws {
        try checkPlaylistScope(whileCurrent)
        guard try await isOwnedPrivatePlaylist(addition.list) else { throw MediaServerError.http(403) }
        let mutation = try request(.add(kind: .playlist, listID: addition.list.id, itemID: addition.seriesID))
        let (bytes, _) = try await sendScopedPlaylistMutation(mutation, whileCurrent: whileCurrent)
        bytes.task.cancel()
    }

    @MainActor
    func verifyOwnedPrivateSeriesPlaylistAddition(_ addition: SeriesPlaylistAddition,
                                                   whileCurrent: @MainActor () -> Bool) async throws {
        try checkPlaylistScope(whileCurrent)
        guard try await isOwnedPrivatePlaylist(addition.list) else { throw MediaServerError.http(403) }
        let entries = try await orderedPlaylistPageItems(path: ["Playlists", addition.list.id, "Items"], whileCurrent: whileCurrent)
            .map(PlaylistMembership.init)
        let previous = addition.previousEntries
        let appended = entries.dropFirst(previous.count)
        // Stock Jellyfin preserves duplicate rows and may reuse their occurrence IDs.
        guard entries.prefix(previous.count).elementsEqual(previous), appended.map(\.id) == addition.episodeIDs,
              appended.allSatisfy({ $0.type == "Episode" && $0.seriesID == addition.seriesID.lowercased() }) else {
            throw MediaServerError.invalidResponse
        }
    }

    @MainActor
    private func orderedPlaylistPageItems(path: [String], fields: String? = nil,
                                          whileCurrent: @MainActor () -> Bool) async throws -> [MediaItem] {
        var items: [MediaItem] = []
        var total: Int?
        repeat {
            try checkPlaylistScope(whileCurrent)
            let offset = items.count
            let paging = query(("UserId", server.session.userID), ("StartIndex", String(offset)),
                               ("Limit", String(MediaServer.pageSize)), ("EnableTotalRecordCount", "true"))
            let request = try server.request(path: path, query: paging + (fields.map { query(("Fields", $0)) } ?? []))
            let page = try JSONDecoder().decode(OrderedPlaylistPage.self, from: try await server.send(request))
            try checkPlaylistScope(whileCurrent)
            guard total == nil || page.total == total, page.start == offset, page.total >= offset,
                  page.items.count <= min(MediaServer.pageSize, page.total - offset),
                  !page.items.isEmpty || offset == page.total else { throw MediaServerError.invalidResponse }
            total = page.total
            items.append(contentsOf: page.items)
        } while items.count < (total ?? 0)
        return items
    }

    @MainActor
    private func checkPlaylistScope(_ whileCurrent: @MainActor () -> Bool) throws {
        try Task.checkCancellation()
        guard whileCurrent() else { throw CancellationError() }
    }

    @MainActor
    private func exactPlaylistSeed(_ item: MediaItem, allowsEpisode: Bool, seasonID: String? = nil,
                                   whileCurrent: @MainActor () -> Bool) async throws -> MediaItem {
        guard whileCurrent() else { throw CancellationError() }
        let expectedSeriesID: String?
        switch item.type {
        case "Movie":
            expectedSeriesID = nil
        case "Episode":
            guard allowsEpisode, let seriesID = item.seriesID, !seriesID.isEmpty,
                  seriesID.caseInsensitiveCompare(item.id) != .orderedSame else { throw MediaServerError.invalidResponse }
            expectedSeriesID = seriesID
        default:
            throw MediaServerError.invalidResponse
        }

        let exact = try await server.item(item.id)
        guard exact.type == item.type, exact.id.caseInsensitiveCompare(item.id) == .orderedSame else {
            throw MediaServerError.invalidResponse
        }
        try Task.checkCancellation()
        guard whileCurrent() else { throw CancellationError() }
        if let expectedSeriesID {
            guard exact.seriesID == expectedSeriesID, seasonID == nil || exact.seasonID == seasonID,
                  EpisodeQueuePlanner.isEligible(exact), !exact.isTrailer else {
                throw MediaServerError.invalidResponse
            }
            let parent = try await server.item(expectedSeriesID)
            try Task.checkCancellation()
            guard whileCurrent() else { throw CancellationError() }
            guard parent.type == "Series", parent.id.caseInsensitiveCompare(expectedSeriesID) == .orderedSame else {
                throw MediaServerError.invalidResponse
            }
            if let seasonID {
                let season = try await server.item(seasonID)
                try checkPlaylistScope(whileCurrent)
                guard season.id == seasonID, season.type == "Season", season.seriesID == expectedSeriesID else {
                    throw MediaServerError.invalidResponse
                }
            }
        }
        return exact
    }

    @MainActor
    private func addAndVerifyPlaylistItem(_ item: MediaItem, in list: MediaItem,
                                   whileCurrent: @MainActor () -> Bool) async throws {
        func numberOfCopies() async throws -> Int {
            try await entries(in: list, kind: .playlist).filter {
                $0.id.caseInsensitiveCompare(item.id) == .orderedSame && (item.type == "Movie" || $0.type == item.type)
            }.count
        }
        let previousCount = try await numberOfCopies()
        try Task.checkCancellation()
        guard whileCurrent() else { throw CancellationError() }
        guard try await isOwnedPrivatePlaylist(list) else { throw MediaServerError.http(403) }
        let mutation = try request(.add(kind: .playlist, listID: list.id, itemID: item.id))
        let (bytes, _) = try await sendScopedPlaylistMutation(mutation, whileCurrent: whileCurrent)
        bytes.task.cancel()
        try Task.checkCancellation()
        guard whileCurrent() else { throw CancellationError() }
        let freshCount = try await numberOfCopies()
        try Task.checkCancellation()
        guard whileCurrent() else { throw CancellationError() }
        guard freshCount > previousCount else { throw MediaServerError.invalidResponse }
    }

    @MainActor
    private func sendScopedPlaylistMutation(_ request: URLRequest, whileCurrent: @MainActor () -> Bool)
        async throws -> (URLSession.AsyncBytes, HTTPURLResponse) {
        var mutation = request
        guard let url = mutation.url, PlaybackHTTP.sameOrigin(url, server.session.baseURL) else {
            throw MediaServerError.invalidURL
        }
        mutation.httpShouldHandleCookies = false
        try Task.checkCancellation()
        guard whileCurrent() else { throw CancellationError() }
        let (bytes, response) = try await MediaServer.stream(for: mutation, allowsRedirects: false)
        guard response.url == url else {
            bytes.task.cancel()
            throw MediaServerError.invalidResponse
        }
        guard (200..<300).contains(response.statusCode) else {
            bytes.task.cancel()
            throw MediaServerError.http(response.statusCode)
        }
        return (bytes, response)
    }

    private func isOwnedPrivatePlaylist(_ list: MediaItem) async throws -> Bool {
        try await ownedPrivatePlaylistDetails(list) != nil
    }

    private func ownedPrivatePlaylistDetails(_ list: MediaItem) async throws -> (metadata: Data, users: Data)? {
        guard server.session.kind == .jellyfin, list.type == "Playlist", !list.id.isEmpty else { return nil }
        struct Visibility: Decodable {
            let openAccess: Bool?
            let isPublic: Bool?

            enum CodingKeys: String, CodingKey {
                case openAccess = "OpenAccess"
                case isPublic = "IsPublic"
            }
        }

        let path = ["Playlists", list.id]
        do {
            let data = try await server.send(server.request(path: path))
            let visibility = try JSONDecoder().decode(Visibility.self, from: data)
            guard (visibility.openAccess ?? visibility.isPublic) == false else { return nil }
            try Task.checkCancellation()
            // Jellyfin reserves the playlist users collection for the owner.
            let users = try await server.send(server.request(path: path + ["Users"]))
            return (data, users)
        } catch MediaServerError.http(403), MediaServerError.http(404) {
            return nil
        }
    }

    #if os(iOS) || os(tvOS)
    fileprivate struct PrivatePlaylistRenameState: Equatable {
        let metadata: Data
        let users: Data
    }

    struct PrivatePlaylistRename {
        fileprivate let playlist: MediaItem
        fileprivate let session: ServerSession
        fileprivate let name: String
        fileprivate let before: PrivatePlaylistRenameState
    }

    @MainActor
    func canRenameOwnedPrivatePlaylist(_ playlist: MediaItem, whileCurrent: @MainActor () -> Bool) async -> Bool {
        (try? await privatePlaylistRenameState(playlist, whileCurrent: whileCurrent)) != nil
    }

    @MainActor
    func prepareOwnedPrivatePlaylistRename(_ playlist: MediaItem, name: String,
                                           whileCurrent: @MainActor () -> Bool) async throws -> PrivatePlaylistRename {
        let name = try validatedName(name)
        guard name != playlist.name else { throw MediaServerError.invalidResponse }
        try checkPlaylistScope(whileCurrent)
        let current = try await server.item(playlist.id)
        try checkPlaylistScope(whileCurrent)
        guard current.type == "Playlist", current.id.caseInsensitiveCompare(playlist.id) == .orderedSame,
              current.name == playlist.name else { throw MediaServerError.invalidResponse }
        let before = try await privatePlaylistRenameState(playlist, whileCurrent: whileCurrent)
        return PrivatePlaylistRename(playlist: playlist, session: server.session, name: name, before: before)
    }

    @MainActor
    func submitOwnedPrivatePlaylistRename(_ rename: PrivatePlaylistRename, whileCurrent: @MainActor () -> Bool) async throws {
        guard server.session == rename.session else { throw CancellationError() }
        let body = try JSONSerialization.data(withJSONObject: ["Name": rename.name])
        let mutation = try server.request(path: ["Playlists", rename.playlist.id], method: "POST", body: body)
        let (bytes, _) = try await sendScopedPlaylistMutation(mutation, whileCurrent: whileCurrent)
        bytes.task.cancel()
    }

    @MainActor
    func verifyOwnedPrivatePlaylistRename(_ rename: PrivatePlaylistRename,
                                          whileCurrent: @MainActor () -> Bool) async throws -> MediaItem {
        try checkPlaylistScope(whileCurrent)
        guard server.session == rename.session else { throw CancellationError() }
        let updated = try await server.item(rename.playlist.id)
        try checkPlaylistScope(whileCurrent)
        guard updated.type == "Playlist", updated.id.caseInsensitiveCompare(rename.playlist.id) == .orderedSame,
              updated.name == rename.name,
              try await privatePlaylistRenameState(rename.playlist, whileCurrent: whileCurrent) == rename.before else {
            throw MediaServerError.invalidResponse
        }
        return updated
    }

    @MainActor
    private func privatePlaylistRenameState(_ playlist: MediaItem,
                                            whileCurrent: @MainActor () -> Bool) async throws -> PrivatePlaylistRenameState {
        try checkPlaylistScope(whileCurrent)
        guard let details = try await ownedPrivatePlaylistDetails(playlist) else { throw MediaServerError.http(403) }
        try checkPlaylistScope(whileCurrent)
        guard var metadata = try JSONSerialization.jsonObject(with: details.metadata) as? [String: Any],
              metadata["ItemIds"] is [String],
              let users = try JSONSerialization.jsonObject(with: details.users) as? [[String: Any]] else {
            throw MediaServerError.invalidResponse
        }
        metadata.removeValue(forKey: "Name")
        return PrivatePlaylistRenameState(metadata: try JSONSerialization.data(withJSONObject: metadata, options: .sortedKeys),
                                          users: try JSONSerialization.data(withJSONObject: users, options: .sortedKeys))
    }
    #endif

    #if os(iOS) || os(tvOS)
    @MainActor
    private func storedPrivatePlaylistOrder(in list: MediaItem, whileCurrent: @MainActor () -> Bool) async throws -> [String]? {
        struct StoredOrder: Decodable {
            let itemIDs: [String]?
            enum CodingKeys: String, CodingKey { case itemIDs = "ItemIds" }
        }

        try checkPlaylistScope(whileCurrent)
        guard let details = try await ownedPrivatePlaylistDetails(list) else { return nil }
        try checkPlaylistScope(whileCurrent)
        let stored = try JSONDecoder().decode(StoredOrder.self, from: details.metadata)
        return stored.itemIDs?.map { $0.lowercased() }
    }
    #endif

    #if os(iOS)
    @MainActor
    func ownedPrivatePlaylistBrowseEntries(in list: MediaItem, includesPlaybackSources: Bool = false,
                                           whileCurrent: @MainActor () -> Bool) async throws -> [MediaItem]? {
        try checkPlaylistScope(whileCurrent)
        guard let stored = try await storedPrivatePlaylistOrder(in: list, whileCurrent: whileCurrent), !stored.isEmpty else { return nil }
        var fields = "Overview,Genres,SortName,DateCreated,UserData"
        if includesPlaybackSources { fields += ",MediaSources" }
        let entries = try await orderedPlaylistPageItems(path: ["Playlists", list.id, "Items"], fields: fields, whileCurrent: whileCurrent)
        guard entries.map({ $0.id.lowercased() }) == stored,
              entries.allSatisfy({ !$0.id.isEmpty && $0.playlistEntryID?.isEmpty == false }) else { return nil }
        return entries
    }
    #endif

    #if os(iOS) || os(tvOS)
    @MainActor
    func ownedPrivateMusicPlaylistEntries(in list: MediaItem, acceptsTypedEmpty: Bool = false,
                                          whileCurrent: @MainActor () -> Bool) async throws -> [MediaItem]? {
        try checkPlaylistScope(whileCurrent)
        guard server.session.kind == .jellyfin, list.type == "Playlist", !list.id.isEmpty else { return nil }
        let fresh = try await server.item(list.id)
        try checkPlaylistScope(whileCurrent)
        guard fresh.type == "Playlist", fresh.id.caseInsensitiveCompare(list.id) == .orderedSame,
              let stored = try await storedPrivatePlaylistOrder(in: fresh, whileCurrent: whileCurrent),
              !stored.isEmpty || (acceptsTypedEmpty && fresh.mediaType == "Audio") else { return nil }
        let entries = try await orderedPlaylistPageItems(path: ["Playlists", fresh.id, "Items"], fields: "MediaSources,UserData",
                                                         whileCurrent: whileCurrent)
        // The stored order includes hidden members and Jellyfin can repeat an entry ID. Keep every exact ordinal.
        guard entries.map({ $0.id.lowercased() }) == stored, entries.allSatisfy({
            !$0.id.isEmpty && $0.playlistEntryID?.isEmpty == false && $0.type == "Audio" && $0.mediaType == "Audio"
                && !$0.hasChildren && !$0.isAudiobook && $0.locationType == "FileSystem"
                && $0.mediaSources?.contains(where: { !$0.id.isEmpty }) == true && EpisodeQueuePlanner.hasAvailableMedia($0)
        }) else { return nil }
        return entries
    }
    #endif

    #if os(tvOS)
    struct PlayingAudioPlaylistAddition {
        fileprivate let audio: MediaItem
        fileprivate let list: MediaItem
        fileprivate let priorEntries: [PlaylistMembership]
    }

    @MainActor
    func ownedPrivateMusicPlaylists(whileCurrent: @MainActor () -> Bool) async throws -> [MediaItem] {
        try checkPlaylistScope(whileCurrent)
        var eligible: [MediaItem] = []
        for list in try await lists(.playlist) {
            do {
                if try await ownedPrivateMusicPlaylistEntries(in: list, acceptsTypedEmpty: true, whileCurrent: whileCurrent) != nil {
                    eligible.append(list)
                }
            } catch MediaServerError.http(let status) where status == 403 || status == 404 {
                continue
            }
        }
        try checkPlaylistScope(whileCurrent)
        return eligible
    }

    @MainActor
    func playingPlaylistAudio(_ request: PlaybackRequest, whileCurrent: @MainActor () -> Bool) async throws -> MediaItem {
        guard request.matchesServerSession(server.session), request.isAudio, !request.isAudiobook, !request.isLive,
              request.localURL == nil else { throw MediaServerError.invalidResponse }
        return try await readPlayingPlaylistAudio(id: request.itemID, sourceID: request.mediaSourceID ?? request.itemID,
                                                  whileCurrent: whileCurrent)
    }

    @MainActor
    func preparePlayingAudioPlaylistAddition(_ audio: MediaItem, list: MediaItem,
                                             whileCurrent: @MainActor () -> Bool) async throws -> PlayingAudioPlaylistAddition {
        guard let entries = try await ownedPrivateMusicPlaylistEntries(in: list, acceptsTypedEmpty: true,
                                                                       whileCurrent: whileCurrent) else {
            throw MediaServerError.http(403)
        }
        return .init(audio: audio, list: list, priorEntries: entries.map(PlaylistMembership.init))
    }

    @MainActor
    func submitPlayingAudioPlaylistAddition(_ addition: PlayingAudioPlaylistAddition,
                                            whileCurrent: @MainActor () -> Bool,
                                            willSend: @MainActor () -> Void) async throws {
        guard let sourceID = addition.audio.preferredMediaSourceID else { throw MediaServerError.invalidResponse }
        let exact = try await readPlayingPlaylistAudio(id: addition.audio.id, sourceID: sourceID, whileCurrent: whileCurrent)
        guard exact.albumID == addition.audio.albumID else { throw MediaServerError.invalidResponse }
        guard try await storedPrivatePlaylistOrder(in: addition.list, whileCurrent: whileCurrent)
                == addition.priorEntries.map(\.id) else { throw MediaServerError.http(403) }
        let mutation = try request(.add(kind: .playlist, listID: addition.list.id, itemID: exact.id))
        try checkPlaylistScope(whileCurrent)
        willSend()
        let (bytes, _) = try await sendScopedPlaylistMutation(mutation, whileCurrent: whileCurrent)
        bytes.task.cancel()
    }

    @MainActor
    func verifyPlayingAudioPlaylistAddition(_ addition: PlayingAudioPlaylistAddition,
                                            whileCurrent: @MainActor () -> Bool) async throws {
        guard let entries = try await ownedPrivateMusicPlaylistEntries(in: addition.list, whileCurrent: whileCurrent),
              entries.count == addition.priorEntries.count + 1,
              entries.dropLast().map(PlaylistMembership.init) == addition.priorEntries,
              let appended = entries.last, appended.id.caseInsensitiveCompare(addition.audio.id) == .orderedSame else {
            throw MediaServerError.invalidResponse
        }
    }

    @MainActor
    private func readPlayingPlaylistAudio(id: String, sourceID: String,
                                          whileCurrent: @MainActor () -> Bool) async throws -> MediaItem {
        try checkPlaylistScope(whileCurrent)
        guard server.session.kind == .jellyfin, !id.isEmpty, !sourceID.isEmpty else { throw MediaServerError.invalidResponse }
        var request = try server.request(for: .detail(id))
        guard let url = request.url, PlaybackHTTP.sameOrigin(url, server.session.baseURL) else { throw MediaServerError.invalidURL }
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.httpShouldHandleCookies = false
        let (bytes, response) = try await MediaServer.stream(for: request, allowsRedirects: false)
        defer { bytes.task.cancel() }
        guard response.url == url else { throw MediaServerError.invalidResponse }
        guard response.statusCode == 200 else { throw MediaServerError.http(response.statusCode) }
        let data = try await MediaServer.readBoundedBody(bytes, expectedLength: response.expectedContentLength,
                                                         limit: 1_024 * 1_024, oversizedError: MediaServerError.invalidResponse)
        try checkPlaylistScope(whileCurrent)
        var audio = try JSONDecoder().decode(MediaItem.self, from: data)
        guard audio.id.caseInsensitiveCompare(id) == .orderedSame, audio.type == "Audio", audio.mediaType == "Audio",
              !audio.hasChildren, !audio.isAudiobook, audio.locationType == "FileSystem", audio.albumID?.isEmpty == false,
              EpisodeQueuePlanner.hasAvailableMedia(audio),
              let exact = audio.mediaSources?.first(where: { $0.id.caseInsensitiveCompare(sourceID) == .orderedSame }) else {
            throw MediaServerError.invalidResponse
        }
        audio.preferredMediaSourceID = exact.id
        return audio
    }
    #endif

    #if os(iOS) || os(tvOS)
    @MainActor
    func isCompleteOwnedPlaylistOrder(in list: MediaItem, visible: [MediaItem],
                                      whileCurrent: @MainActor () -> Bool) async throws -> Bool {
        // Jellyfin's numeric move index uses the stored order even when the viewer cannot see an entry.
        try await storedPrivatePlaylistOrder(in: list, whileCurrent: whileCurrent) == visible.map { $0.id.lowercased() }
    }

    @MainActor
    func moveOwnedPlaylistEntry(from source: Int, to destination: Int, in list: MediaItem, visible: [MediaItem],
                                whileCurrent: @MainActor () -> Bool) async throws -> [MediaItem] {
        let path = ["Playlists", list.id, "Items"]
        let fresh = try await orderedPlaylistPageItems(path: path, whileCurrent: whileCurrent)
        guard fresh.map(PlaylistMembership.init) == visible.map(PlaylistMembership.init),
              let move = PlaylistEntryMove(entries: fresh, from: source, to: destination),
              PlaylistEntryRemoval.uniqueEntryIDs(in: fresh).contains(move.entryID),
              try await isCompleteOwnedPlaylistOrder(in: list, visible: fresh, whileCurrent: whileCurrent) else {
            throw MediaServerError.invalidResponse
        }
        var expected = fresh.map(PlaylistMembership.init)
        let entry = expected.remove(at: source)
        expected.insert(entry, at: destination)

        let mutation = try request(.movePlaylistEntry(playlist: list.id, entryID: move.entryID,
                                                     index: move.index, after: move.after))
        let (bytes, _) = try await sendScopedPlaylistMutation(mutation, whileCurrent: whileCurrent)
        bytes.task.cancel()
        let updated = try await orderedPlaylistPageItems(path: path, whileCurrent: whileCurrent)
        guard updated.map(PlaylistMembership.init) == expected,
              try await isCompleteOwnedPlaylistOrder(in: list, visible: updated, whileCurrent: whileCurrent) else {
            throw MediaServerError.invalidResponse
        }
        return updated
    }
    #endif

    func entries(in list: MediaItem, kind: LibraryListKind) async throws -> [MediaItem] {
        switch kind {
        case .playlist:
            return try await server.page(.playlist(list.id)).items
        case .collection:
            if isPlex {
                let data = try await server.send(plexRequest(try "/library/metadata/\(plexID(list.id))/children"))
                return try PlexCatalog.decodePage(data, endpoint: .detail("")).items
            }
            let data = try await server.send(server.request(
                path: ["Users", server.session.userID, "Items"], query: query(("ParentId", list.id), ("Recursive", "false"))
            ))
            return try JSONDecoder().decode(MediaPage.self, from: data).items
        }
    }

    func create(_ kind: LibraryListKind, name: String, item: MediaItem) async throws {
        let operation: Operation = kind == .playlist ? .createPlaylist(name: name, item: item) : .createCollection(name: name, item: item)
        let machine = isPlex ? try await machineIdentifier() : nil
        let section: String?
        if isPlex, kind == .collection {
            let data = try await server.send(server.request(for: .detail(item.id)))
            section = try PlexCatalog.collectionSection(data)
        } else {
            section = nil
        }
        _ = try await server.send(request(operation, machineID: machine, plexSectionID: section))
    }

    func add(_ item: MediaItem, to list: MediaItem, kind: LibraryListKind) async throws {
        let machine = isPlex ? try await machineIdentifier() : nil
        _ = try await server.send(request(.add(kind: kind, listID: list.id, itemID: item.id), machineID: machine))
    }

    func remove(entryID: String?, itemID: String, from list: MediaItem, kind: LibraryListKind) async throws {
        switch kind {
        case .playlist:
            guard let entryID, !entryID.isEmpty else { throw MediaServerError.invalidResponse }
            _ = try await server.send(request(.removePlaylistEntry(playlist: list.id, entryID: entryID)))
        case .collection:
            _ = try await server.send(request(.removeCollectionItem(collection: list.id, itemID: itemID)))
        }
    }

    @MainActor
    func removePlaylistEntry(_ removal: PlaylistEntryRemoval, from playlist: MediaItem, whileCurrent: () -> Bool,
                             updateEntries: ([MediaItem]) -> Void) async throws {
        guard !Task.isCancelled, removal.scope.session == server.session, playlist.type == "Playlist",
              removal.scope.playlistID == playlist.id, whileCurrent() else { return }
        do {
            let fresh = try await entries(in: playlist, kind: .playlist)
            guard !Task.isCancelled, whileCurrent() else { return }
            guard removal.isPresent(in: fresh) else {
                updateEntries(fresh)
                return
            }
            try await remove(entryID: removal.entryID, itemID: removal.entry.id, from: playlist, kind: .playlist)
            guard !Task.isCancelled, whileCurrent() else { return }
            updateEntries(fresh.filter { !removal.matches($0) })
            let updated = try await entries(in: playlist, kind: .playlist)
            guard !Task.isCancelled, whileCurrent() else { return }
            updateEntries(updated)
        } catch where Task.isCancelled || !whileCurrent() {
            return
        }
    }

    func move(_ move: PlaylistEntryMove, in playlist: MediaItem) async throws {
        _ = try await server.send(request(.movePlaylistEntry(playlist: playlist.id, entryID: move.entryID,
                                                            index: move.index, after: move.after)))
    }

    func request(_ operation: Operation, machineID: String? = nil, plexSectionID: String? = nil) throws -> URLRequest {
        if isPlex {
            return try plexMutation(operation, machineID: machineID, sectionID: plexSectionID)
        }
        switch operation {
        case .createPlaylist(let name, let item):
            let title = try validatedName(name)
            if server.session.kind == .emby {
                return try server.request(path: ["Playlists"],
                    query: query(("Name", title), ("Ids", item.id), ("UserId", server.session.userID)), method: "POST")
            }
            let body = try JSONSerialization.data(withJSONObject: [
                "Name": title, "Ids": [item.id], "UserId": server.session.userID, "IsPublic": false
            ])
            return try server.request(path: ["Playlists"], method: "POST", body: body)
        case .createCollection(let name, let item):
            return try server.request(path: ["Collections"], query: query(("Name", validatedName(name)), ("Ids", item.id)), method: "POST")
        case .add(let kind, let listID, let itemID):
            return try server.request(path: [kind.path, listID, "Items"], query: query(("Ids", itemID)), method: "POST")
        case .removePlaylistEntry(let listID, let entryID):
            guard !entryID.isEmpty else { throw MediaServerError.invalidResponse }
            return try server.request(path: ["Playlists", listID, "Items"], query: query(("EntryIds", entryID)), method: "DELETE")
        case .removeCollectionItem(let listID, let itemID):
            return try server.request(path: ["Collections", listID, "Items"], query: query(("Ids", itemID)), method: "DELETE")
        case .movePlaylistEntry(let listID, let entryID, let index, _):
            guard index >= 0, !entryID.isEmpty else { throw MediaServerError.invalidResponse }
            return try server.request(path: ["Playlists", listID, "Items", entryID, "Move", String(index)], method: "POST")
        }
    }

    private func plexMutation(_ operation: Operation, machineID: String?, sectionID: String?) throws -> URLRequest {
        switch operation {
        case .createPlaylist(let name, let item):
            let type = switch item.type {
            case "Audio", "MusicArtist", "MusicAlbum": "audio"
            case "Photo": "photo"
            default: "video"
            }
            return try plexRequest("/playlists", method: "POST", query: query(
                ("title", validatedName(name)), ("type", type), ("smart", "0"), ("uri", PlexCatalog.libraryItemURI(item.id, machineID: machineID))
            ))
        case .createCollection(let name, let item):
            let types = ["Movie": "1", "Series": "2", "Season": "3", "Episode": "4", "MusicArtist": "8",
                         "MusicAlbum": "9", "Audio": "10", "Photo": "13"]
            guard let type = types[item.type], let sectionID else { throw MediaServerError.invalidResponse }
            return try plexRequest("/library/collections", method: "POST", query: query(
                ("title", validatedName(name)), ("type", type), ("smart", "0"), ("sectionId", plexID(sectionID)),
                ("uri", PlexCatalog.libraryItemURI(item.id, machineID: machineID))
            ))
        case .add(let kind, let listID, let itemID):
            let prefix = kind == .playlist ? "/playlists" : "/library/collections"
            return try plexRequest("\(prefix)/\(plexID(listID))/items", method: "PUT",
                                    query: query(("uri", PlexCatalog.libraryItemURI(itemID, machineID: machineID))))
        case .removePlaylistEntry(let listID, let entryID):
            return try plexRequest("/playlists/\(plexID(listID))/items/\(plexID(entryID))", method: "DELETE")
        case .removeCollectionItem(let listID, let itemID):
            return try plexRequest("/library/collections/\(plexID(listID))/items/\(plexID(itemID))", method: "DELETE")
        case .movePlaylistEntry(let listID, let entryID, let index, let after):
            guard index >= 0, index == 0 || after != nil else { throw MediaServerError.invalidResponse }
            let anchor = try after.map { try query(("after", plexID($0))) } ?? []
            return try plexRequest("/playlists/\(plexID(listID))/items/\(plexID(entryID))/move", method: "PUT", query: anchor)
        }
    }

    private func machineIdentifier() async throws -> String {
        let data = try await server.send(plexRequest("/identity"))
        return try PlexCatalog.decodeMachineIdentifier(data)
    }

    private func plexRequest(_ path: String, method: String = "GET", query: [URLQueryItem] = []) throws -> URLRequest {
        var request = URLRequest(url: try PlexCatalog.url(base: server.session.baseURL, path: path, query: query))
        request.httpMethod = method
        server.authorize(&request)
        return request
    }

    private func plexID(_ id: String) throws -> String {
        guard !id.isEmpty, id.utf8.allSatisfy({ (48...57).contains($0) }) else { throw MediaServerError.invalidURL }
        return id
    }

    private func validatedName(_ name: String) throws -> String {
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { throw MediaServerError.invalidResponse }
        return title
    }

    private func query(_ fields: (String, String)...) -> [URLQueryItem] {
        fields.map { URLQueryItem(name: $0.0, value: $0.1) }
    }
}
