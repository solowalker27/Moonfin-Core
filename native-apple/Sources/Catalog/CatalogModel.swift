import Foundation
import Observation

@MainActor @Observable
final class CatalogModel {
    struct Shelf: Identifiable {
        let title: String
        let items: [MediaItem]
        var wide = false
        var id: String { title }
    }

    let server: MediaServer?
    private(set) var libraries: [MediaItem] = []
    private(set) var featured: MediaItem?
    private(set) var shelves: [Shelf] = []
    private(set) var homeError: String?
    private(set) var libraryError: String?
    private(set) var loadingHome = false
    private(set) var loadingLibraries = false
    private var loadedHome = false
    private var loadedLibraries = false
    private struct ProgressOverride {
        var positionTicks: Int64
        var played: Bool?
    }

    private var favorites: [String: Bool] = [:]
    private var playback: [String: ProgressOverride] = [:]

    var isDemo: Bool { server == nil }

    init(session: ServerSession) {
        server = MediaServer(session: session)
    }

    private init() {
        server = nil
        libraries = Self.demoLibraries
        featured = Self.demoMovie
        shelves = [
            Shelf(title: "Continue Watching", items: [Self.demoEpisode], wide: true),
            Shelf(title: "Recently Added", items: [Self.demoMovie, Self.demoSeries, Self.demoFilm]),
            Shelf(title: "New Music", items: [Self.demoAlbum])
        ]
        loadedHome = true
        loadedLibraries = true
    }

    static func demo() -> CatalogModel { CatalogModel() }

    func loadLibraries(force: Bool = false) async {
        guard let server, !loadingLibraries, !loadedLibraries || force else { return }
        loadingLibraries = true
        libraryError = nil
        defer { loadingLibraries = false }
        do {
            libraries = try await server.page(.libraries).items
            loadedLibraries = true
        } catch is CancellationError {
        } catch {
            if !Task.isCancelled { libraryError = error.localizedDescription }
        }
    }

    func loadHome(force: Bool = false) async {
        guard let server, !loadingHome, !loadedHome || force else { return }
        loadingHome = true
        homeError = nil
        defer { loadingHome = false }
        async let resume = optionalPage(server, .resume(startIndex: nil))
        async let nextUp = optionalPage(server, .nextUp(startIndex: nil))
        async let latest = optionalPage(server, .latest(parentID: nil))
        await loadLibraries(force: force)
        let (continuing, next, recentlyAdded) = await (resume, nextUp, latest)
        guard !Task.isCancelled else { return }
        let resumeIDs = Set(continuing?.map(\.id) ?? [])
        let nextItems = next?.filter { !resumeIDs.contains($0.id) } ?? []
        let latestItems = recentlyAdded ?? []
        var updated = [
            Shelf(title: "Continue Watching", items: continuing ?? [], wide: true),
            Shelf(title: "Next Up", items: nextItems, wide: true),
            Shelf(title: "Recently Added", items: latestItems)
        ].filter { !$0.items.isEmpty }
        let libraryShelves = await withTaskGroup(of: (Int, Shelf)?.self) { group in
            for (position, library) in libraries.prefix(6).enumerated() {
                group.addTask {
                    guard let items = try? await server.page(.latest(parentID: library.id)).items, !items.isEmpty else { return nil }
                    return (position, Shelf(title: "Latest in \(library.name)", items: items))
                }
            }
            var result: [(Int, Shelf)] = []
            for await entry in group { if let entry { result.append(entry) } }
            return result.sorted { $0.0 < $1.0 }.map(\.1)
        }
        guard !Task.isCancelled else { return }
        updated.append(contentsOf: libraryShelves)
        featured = (latestItems + libraryShelves.flatMap(\.items)).first { ["Movie", "Series"].contains($0.type) }
        shelves = updated
        homeError = updated.isEmpty && continuing == nil && next == nil && recentlyAdded == nil
            ? (libraryError ?? "Moonfin couldn’t load the server’s home rows.") : nil
        loadedHome = homeError == nil
    }

    func search(_ term: String) async throws -> [MediaItem] {
        if let server { return try await server.page(.search(term)).items }
        return Self.demoItems.filter { $0.name.localizedStandardContains(term) }
    }

    func browse(parent: MediaItem?, offset: Int, sort: LibrarySort, filter: LibraryFilter) async throws -> MediaPage {
        if let server { return try await server.page(.items(parentID: parent?.id, startIndex: offset, sort: sort, filter: filter)) }
        let items: [MediaItem]
        switch parent?.id {
        case "movies": items = [Self.demoMovie, Self.demoFilm]
        case "shows": items = [Self.demoSeries]
        case "music": items = [Self.demoAlbum]
        default: items = Self.demoItems
        }
        let matching = items.map(resolved).filter { item in
            switch filter {
            case .all: true
            case .favorite: item.userData?.isFavorite == true
            case .played: item.userData?.played == true
            case .unplayed: item.userData?.played != true
            }
        }
        let sorted = switch sort {
        case .title: matching.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        case .newest, .released: matching.sorted { ($0.productionYear ?? 0) > ($1.productionYear ?? 0) }
        case .rating: matching.sorted { ($0.communityRating ?? 0) > ($1.communityRating ?? 0) }
        }
        return MediaPage(items: Array(sorted.dropFirst(offset).prefix(MediaServer.pageSize)), total: sorted.count)
    }

    func details(for item: MediaItem) async throws -> MediaItem {
        guard let server else { return resolved(item) }
        return resolved(try await server.item(item.id))
    }

    func children(of item: MediaItem) async throws -> [MediaItem] {
        guard let server else {
            switch item.id {
            case Self.demoSeries.id: return [Self.demoSeason]
            case Self.demoSeason.id: return [Self.demoEpisode]
            case Self.demoAlbum.id: return [Self.demoSong]
            default: return []
            }
        }
        let route: MediaServer.Endpoint
        switch item.type {
        case "Series": route = .seasons(item.id)
        case "Season" where item.seriesID != nil: route = .episodes(seriesID: item.seriesID ?? "", seasonID: item.id)
        case "Playlist": route = .playlist(item.id)
        case "MusicArtist": route = .artistItems(item.id)
        case "MusicAlbum": route = .albumTracks(item.id)
        case "Person": route = .person(item.id)
        default: route = .items(parentID: item.id, startIndex: 0, sort: .title, filter: .all)
        }
        return try await server.page(route).items
    }

    func related(to item: MediaItem) async -> [MediaItem] {
        guard ["Movie", "Series", "MusicAlbum"].contains(item.type) else { return [] }
        guard let server else { return item.type == "Movie" ? [Self.demoMovie, Self.demoFilm].filter { $0.id != item.id } : [] }
        return await optionalPage(server, .similar(item.id)) ?? []
    }

    func extras(for item: MediaItem) async -> [MediaItem] {
        guard let server, ["Movie", "Series"].contains(item.type) else { return [] }
        return await optionalPage(server, .specialFeatures(item.id)) ?? []
    }

    func trailers(for item: MediaItem) async -> [MediaItem] {
        guard let server, ["Movie", "Series"].contains(item.type) else { return [] }
        return await optionalPage(server, .localTrailers(item.id)) ?? []
    }

    func updateFavorite(for item: MediaItem) async throws {
        let enabled = resolved(item).userData?.isFavorite != true
        if let server { _ = try await server.send(server.request(for: .favorite(item.id, enabled: enabled))) }
        favorites[item.id] = enabled
    }

    func updatePlayed(for item: MediaItem) async throws {
        let enabled = resolved(item).userData?.played != true
        if let server { _ = try await server.send(server.request(for: .played(item.id, enabled: enabled))) }
        playback[item.id] = ProgressOverride(positionTicks: 0, played: enabled)
    }

    func updateLocalProgress(itemID: String, ticks: Int64, finished: Bool) {
        let played = finished ? true : playback[itemID]?.played
        playback[itemID] = ProgressOverride(positionTicks: finished ? 0 : max(0, ticks), played: played)
    }

    func resolved(_ item: MediaItem) -> MediaItem {
        let favorite = favorites[item.id]
        let progress = playback[item.id]
        guard favorite != nil || progress != nil else { return item }
        var result = item
        var data = item.userData ?? MediaItem.UserData()
        if let favorite { data.isFavorite = favorite }
        if let progress {
            data.positionTicks = progress.positionTicks
            if let played = progress.played { data.played = played }
        }
        result.userData = data
        return result
    }

    private func optionalPage(_ server: MediaServer, _ route: MediaServer.Endpoint) async -> [MediaItem]? {
        try? await server.page(route).items
    }
}

private extension CatalogModel {
    static let demoMovie = MediaItem(id: "silent-coast", name: "The Silent Coast", type: "Movie",
        overview: "A lighthouse keeper finds a long-lost recording that sends her searching the coast for the family who left it behind.",
        productionYear: 2025, officialRating: "PG", communityRating: 8.2, runtimeTicks: 180_000_000,
        genres: ["Mystery", "Drama"])
    static let demoFilm = MediaItem(id: "last-observatory", name: "The Last Observatory", type: "Movie",
        overview: "Two astronomers spend one final night charting the skies from a soon-to-close mountain observatory.",
        productionYear: 2024, officialRating: "PG", runtimeTicks: 180_000_000, genres: ["Documentary"])
    static let demoSeries = MediaItem(id: "harbor-lights", name: "Harbor Lights", type: "Series",
        overview: "Life on a small island changes as ferries begin returning after a winter-long closure.", productionYear: 2025,
        officialRating: "TV-PG", genres: ["Drama"])
    static let demoSeason = MediaItem(id: "harbor-lights-1", name: "Season 1", type: "Season", seriesName: "Harbor Lights", seriesID: demoSeries.id)
    static let demoEpisode = MediaItem(id: "harbor-lights-pilot", name: "Landfall", type: "Episode", runtimeTicks: 180_000_000,
        indexNumber: 1, parentIndexNumber: 1, seriesName: "Harbor Lights", seriesID: demoSeries.id,
        userData: MediaItem.UserData(positionTicks: 40_000_000))
    static let demoAlbum = MediaItem(id: "soundings", name: "Soundings", type: "MusicAlbum", productionYear: 2025,
        artists: ["Low Atlas"])
    static let demoSong = MediaItem(id: "outgoing-tide", name: "Outgoing Tide", type: "Audio", runtimeTicks: 180_000_000,
        indexNumber: 1, album: "Soundings", artists: ["Low Atlas"])
    static let demoLibraries = [
        MediaItem(id: "movies", name: "Movies", type: "CollectionFolder", collectionType: "movies"),
        MediaItem(id: "shows", name: "TV Shows", type: "CollectionFolder", collectionType: "tvshows"),
        MediaItem(id: "music", name: "Music", type: "CollectionFolder", collectionType: "music")
    ]
    static let demoItems = [demoMovie, demoFilm, demoSeries, demoEpisode, demoAlbum, demoSong]
}
