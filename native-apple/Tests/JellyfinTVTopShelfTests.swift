#if os(tvOS)
import Foundation
import XCTest
@testable import MoonfinNative

@MainActor
final class JellyfinTVTopShelfTests: XCTestCase {
    func testSeedSignedTopShelfFixtureViewer() throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_TV_TOP_SHELF_FIXTURE"],
              let baseURL = URL(string: address), baseURL.host == "127.0.0.1" else {
            throw XCTSkip("Seed only the disposable Jellyfin Top Shelf fixture.")
        }
        let shared = try XCTUnwrap(JellyfinTVTopShelfStore.shared, "The signed host needs its real shared App Group.")
        shared.invalidate()
        let defaults = UserDefaults.standard
        defaults.set(true, forKey: "finishedWelcome")
        defaults.set(false, forKey: "alwaysAuthenticateSavedProfiles")
        defaults.set(JellyfinTVTopShelfMode.latestMedia.rawValue, forKey: JellyfinTVTopShelfMode.storageKey)
        let accounts = Accounts(demo: false, defaults: defaults)
        let viewer = ServerSession(baseURL: baseURL, serverName: "Top Shelf Fixture", kind: .jellyfin,
                                   userID: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", userName: "Selected Viewer",
                                   token: "synthetic-tvos-title-viewer-token", deviceID: "fixture-top-shelf")
        try accounts.add(viewer)
        accounts.setStartupBehavior(.useThisProfile)
        XCTAssertEqual(accounts.active, viewer)
    }

    func testTopShelfSelectsOnlyTrueLatestRowsAndCapsDistinctTitleIdentifiers() throws {
        let unrelated = item(99)
        let valid = (1...20).map(item)
        let duplicate = MediaItem(id: valid[0].id.uppercased(), name: "Duplicate", type: "Movie")
        let rows = [row("Favorite", "builtin:favorites", [unrelated]),
                    row("Latest decoy", "custom:Latest", [unrelated]),
                    row("Unstable title Latest", nil, [unrelated]),
                    row("Recently Added", HomeLayout.latest, Array(valid.prefix(3))),
                    row("Latest in Movies", HomeLayout.latestInLibrary("movies"), [duplicate] + valid),
                    row("Next Up", HomeLayout.nextUp, [unrelated]),
                    row("Recently Released", HomeLayout.recentlyReleased, [unrelated])]
        XCTAssertEqual(JellyfinTVTopShelfSelection.items(rows).map(\.id), valid.prefix(15).map(\.id))
    }

    func testTopShelfStoresOnlyAnExactViewerDisplayLinkAndLocalArtwork() async throws {
        let (store, root) = try makeStore()
        defer { try? FileManager.default.removeItem(at: root) }
        let publisher = JellyfinTVTopShelfPublisher(store: store, changed: {})
        let scope = context(session: try session(viewer: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"))
        publisher.select(scope)
        let title = item(1)
        let series = MediaItem(id: item(2).id, name: "Series", type: "Series")
        await publisher.publish([row("Recently Added", HomeLayout.latest, [title, series])], in: scope, artwork: { _ in Data([1, 2, 3]) })
        let published = try XCTUnwrap(store.read())
        let tile = try XCTUnwrap(published.items.first)
        let play = try XCTUnwrap(URLComponents(url: XCTUnwrap(tile.playURL), resolvingAgainstBaseURL: false))
        XCTAssertEqual(play.host, "play")
        XCTAssertEqual(play.queryItems, URLComponents(url: tile.displayURL, resolvingAgainstBaseURL: false)?.queryItems)
        XCTAssertEqual(published.items.last?.id, series.id)
        XCTAssertNil(published.items.last?.playURL)
        let components = try XCTUnwrap(URLComponents(url: tile.displayURL, resolvingAgainstBaseURL: false))
        XCTAssertEqual(components.scheme, "moonfin")
        XCTAssertEqual(components.host, "item")
        let fields = try XCTUnwrap(components.queryItems)
        XCTAssertEqual(fields.map(\.name), ["id", "serverId", "userId"])
        XCTAssertEqual(fields.map(\.value), [title.id, scope.session?.baseURL.absoluteString, scope.session?.userID])
        XCTAssertTrue(try XCTUnwrap(JellyfinTVTitleLink(tile.displayURL)).permits(try XCTUnwrap(scope.session)))
        let art = try XCTUnwrap(store.imageURL(for: tile))
        XCTAssertTrue(art.isFileURL)
        XCTAssertEqual(art.deletingLastPathComponent().standardizedFileURL.path, root.standardizedFileURL.path)
        XCTAssertEqual(try Data(contentsOf: art), Data([1, 2, 3]))
        let encoded = try String(contentsOf: root.appendingPathComponent("latest.json"), encoding: .utf8)
        XCTAssertFalse(encoded.contains("fixture-private-token"))
        XCTAssertFalse(encoded.contains("api_key"))
        XCTAssertFalse(encoded.contains("\"playURL\""))
    }

    // The Flutter URL parser treats Play as distinct from opening the same Details.
    func testPlayLinkRequiresTheExactSavedJellyfinViewerAndServer() throws {
        let viewer = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
        let current = try session(viewer: viewer)
        let id = item(1).id
        let display = try XCTUnwrap(JellyfinTVTopShelfSelection.displayLink(itemID: id, session: current))
        var fields = try XCTUnwrap(URLComponents(url: display, resolvingAgainstBaseURL: false))
        fields.host = "play"
        let play = try XCTUnwrap(JellyfinTVTitleLink(XCTUnwrap(fields.url)))
        XCTAssertTrue(play.permits(current))
        XCTAssertFalse(play.permits(try session(viewer: "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb")))
        fields.queryItems?.removeAll { $0.name == "userId" }
        XCTAssertNil(JellyfinTVTitleLink(try XCTUnwrap(fields.url)))
    }

    func testTopShelfClearsImmediatelyAndRejectsACompletedOldRequestAfterAuthorizationChanges() async throws {
        let (store, root) = try makeStore()
        defer { try? FileManager.default.removeItem(at: root) }
        var updates = 0
        let publisher = JellyfinTVTopShelfPublisher(store: store, changed: { updates += 1 })
        let previous = try session(viewer: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")
        let next = try session(viewer: "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb")
        for destination in [context(session: next), context(session: nil),
                            context(session: previous, kidsMode: true), context(session: previous, mode: .appBanner)] {
            let source = context(session: previous)
            publisher.select(source)
            await publisher.publish(latest(item(1)), in: source, artwork: { _ in Data([1]) })
            XCTAssertEqual(store.read()?.items.first?.title, item(1).name)
            let pendingImage = ShelfArtworkGate()
            let old = Task {
                await publisher.publish(latest(item(2)), in: source, artwork: { _ in await pendingImage.waitForRelease() })
            }
            await pendingImage.waitUntilRequested()
            let before = updates
            publisher.select(destination)
            XCTAssertNil(store.read(), "The previous viewer's manifest must disappear before the old artwork returns.")
            XCTAssertEqual(updates, before + 1)
            if destination.session == next {
                await publisher.publish(latest(item(3)), in: destination, artwork: { _ in Data([3]) })
            } else {
                await publisher.publish(latest(item(3)), in: destination, artwork: { _ in
                    XCTFail("Signed out, Kids Mode, and App Banner must not load title imagery.")
                    return nil
                })
            }
            await pendingImage.release(Data([2]))
            await old.value
            XCTAssertEqual(store.read()?.items.first?.title, destination.session == next ? item(3).name : nil)
        }
    }

    func testTopShelfOutOfOrderPublicationsCannotReplaceTheNewestSnapshot() async throws {
        let (store, root) = try makeStore()
        defer { try? FileManager.default.removeItem(at: root) }
        let publisher = JellyfinTVTopShelfPublisher(store: store, changed: {})
        let active = context(session: try session(viewer: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"))
        publisher.select(active)
        let pendingImage = ShelfArtworkGate()
        let old = Task {
            await publisher.publish(latest(item(1)), in: active, artwork: { _ in await pendingImage.waitForRelease() })
        }
        await pendingImage.waitUntilRequested()
        await publisher.publish(latest(item(2)), in: active, artwork: { _ in Data([2]) })
        await pendingImage.release(Data([1]))
        await old.value
        XCTAssertEqual(store.read()?.items.map(\.title), [item(2).name])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path).count, 2)
    }

    private func session(viewer: String) throws -> ServerSession {
        ServerSession(baseURL: try XCTUnwrap(URL(string: "https://media.example/jellyfin")), serverName: "Fixture",
                      kind: .jellyfin, userID: viewer, userName: "Fixture", token: "fixture-private-token", deviceID: "top-shelf")
    }

    private func context(session: ServerSession?, kidsMode: Bool = false,
                         mode: JellyfinTVTopShelfMode = .latestMedia) -> JellyfinTVTopShelfPublisher.Context {
        .init(session: session, profileRevision: UUID(), mode: mode, kidsMode: kidsMode)
    }

    private func makeStore() throws -> (JellyfinTVTopShelfStore, URL) {
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return (JellyfinTVTopShelfStore(directory: url), url)
    }

    private func item(_ number: Int) -> MediaItem {
        MediaItem(id: String(format: "%032x", number + 10), name: "Fixture \(number)", type: "Movie")
    }

    private func row(_ title: String, _ id: String?, _ items: [MediaItem]) -> CatalogModel.Shelf {
        .init(title: title, items: items, stableID: id)
    }

    private func latest(_ item: MediaItem) -> [CatalogModel.Shelf] {
        [row("Recently Added", HomeLayout.latest, [item])]
    }
}

private actor ShelfArtworkGate {
    private var response: CheckedContinuation<Data?, Never>?
    private var request: CheckedContinuation<Void, Never>?

    func waitForRelease() async -> Data? {
        await withCheckedContinuation { continuation in
            response = continuation
            request?.resume()
            request = nil
        }
    }

    func waitUntilRequested() async {
        if response != nil { return }
        await withCheckedContinuation { request = $0 }
    }

    func release(_ data: Data) {
        response?.resume(returning: data)
        response = nil
    }
}

final class AppleTVHomeRowOrderTests: XCTestCase {
    func testMovingDownPreservesDisabledRowsAndCanInsertAfterTheLastRow() {
        let account = "jellyfin-editor-order"
        let selected = HomeLayout.nextUp
        let disabled = HomeLayout.pinnedLibraries
        let next = HomeLayout.resume
        let custom = HomeCustomRow(source: .playlist("saved-list"), title: "Saved List")
        let trailingLayouts: [[String]] = [[], [custom.id, HomeLayout.latest]]

        for trailing in trailingLayouts {
            let defaults = [selected, disabled, next] + trailing
            var layout = HomeLayout()
            layout.setEnabled(false, row: disabled, accountID: account)
            layout.setEnabled(false, row: custom.id, accountID: account)
            layout.saveCustomRow(custom, accountID: account)
            layout.move(row: selected, aheadOf: disabled, defaults: defaults, accountID: account)
            layout = HomeLayout(data: layout.data)

            layout.move(row: selected, after: next, defaults: defaults, accountID: account)
            let saved = HomeLayout(data: layout.data)
            XCTAssertEqual(saved.rows(defaults: defaults, accountID: account), [disabled, next, selected] + trailing)
            XCTAssertEqual(Array(saved.enabledRows(defaults: defaults, accountID: account).prefix(2)), [next, selected])
            XCTAssertFalse(saved.isEnabled(row: disabled, accountID: account))
            XCTAssertFalse(saved.isEnabled(row: custom.id, accountID: account))
            XCTAssertEqual(saved.customRows(accountID: account), [custom])
        }
    }
}

final class AppleTVFavoriteRowsTests: XCTestCase {
    func testFreshMasterIsOffAndLeavingItOffPreservesSavedRowBitsAndOrder() {
        let viewer = "viewer"
        let peer = "peer"
        let movie = HomeSupplement.favoriteMovies.id
        let shows = HomeSupplement.favoriteShows.id
        let playlists = HomeSupplement.playlists.id
        let defaults = [movie, shows, HomeLayout.studios, playlists]
        var layout = HomeLayout()
        layout.setEnabled(true, row: playlists, accountID: viewer)
        XCTAssertFalse(layout.displaysFavoriteRows(accountID: viewer))
        layout.setDisplaysFavoriteRows(true, accountID: viewer)
        XCTAssertFalse(layout.isEnabled(row: movie, accountID: viewer))
        XCTAssertFalse(layout.isEnabled(row: shows, accountID: viewer))
        layout.setFavoriteRowEnabledInLayout(true, row: movie, accountID: viewer)
        layout.setFavoriteRowEnabledInLayout(true, row: shows, accountID: viewer)
        layout.move(row: shows, aheadOf: movie, defaults: defaults, accountID: viewer)
        let order = layout.rows(defaults: defaults, accountID: viewer)

        layout.setDisplaysFavoriteRows(false, accountID: viewer)
        layout = HomeLayout(data: layout.data)
        XCTAssertFalse(layout.displaysFavoriteRows(accountID: viewer))
        XCTAssertTrue(layout.isEnabled(row: movie, accountID: viewer))
        XCTAssertTrue(layout.isEnabled(row: shows, accountID: viewer))
        XCTAssertTrue(layout.isEnabled(row: playlists, accountID: viewer))
        XCTAssertFalse(layout.displaysStudioRow(accountID: viewer))
        XCTAssertEqual(layout.rows(defaults: defaults, accountID: viewer), order)
        XCTAssertFalse(layout.displaysFavoriteRows(accountID: peer))

        layout.setDisplaysFavoriteRows(true, accountID: viewer)
        XCTAssertTrue(layout.displaysFavoriteRows(accountID: viewer))
        XCTAssertEqual(layout.rows(defaults: defaults, accountID: viewer),
                       [shows, movie, HomeLayout.studios, playlists])
    }

    func testLegacyEnabledAudioRowKeepsTheMasterOnWhenTheLastIndividualRowIsDisabled() {
        let viewer = "viewer"
        let album = HomeSupplement.favoriteAlbums.id
        var legacy = HomeLayout()
        legacy.setEnabled(true, row: album, accountID: viewer)
        var layout = HomeLayout(data: legacy.data)
        XCTAssertTrue(layout.displaysFavoriteRows(accountID: viewer))
        layout.setFavoriteRowEnabledInLayout(false, row: album, accountID: viewer)

        let relaunched = HomeLayout(data: layout.data)
        XCTAssertTrue(relaunched.displaysFavoriteRows(accountID: viewer))
        XCTAssertFalse(relaunched.isEnabled(row: album, accountID: viewer))
        XCTAssertFalse(relaunched.displaysFavoriteRows(accountID: "peer"))
    }

    func testTheFavoritesSortIsIndependentOfTheMasterAndOtherViewerSettings() {
        let viewer = "viewer"
        let peer = "peer"
        var layout = HomeLayout()
        XCTAssertEqual(layout.favoriteRowOptions(accountID: viewer), .init(sort: .name, descending: false))
        let selected = HomeFavoriteRowOptions(sort: .dateAdded, descending: true)
        layout.setFavoriteRowOptions(selected, accountID: viewer)
        layout.setDisplaysFavoriteRows(false, accountID: viewer)
        layout = HomeLayout(data: layout.data)
        XCTAssertFalse(layout.displaysFavoriteRows(accountID: viewer))
        XCTAssertEqual(layout.favoriteRowOptions(accountID: viewer), selected)
        XCTAssertEqual(layout.favoriteRowOptions(accountID: peer), .init(sort: .name, descending: false))
        layout.setDisplaysFavoriteRows(true, accountID: viewer)
        XCTAssertEqual(layout.favoriteRowOptions(accountID: viewer), selected)
        XCTAssertEqual(layout.genreOptions(accountID: viewer).rowSort, .name)
        XCTAssertEqual(layout.collectionRowOptions(accountID: viewer).sort, .playlistOrder)
        XCTAssertEqual(layout.playlistRowOptions(accountID: viewer).sort, .playlistOrder)
    }

    func testTheFavoritesItemsAPISortKeepsExactViewerAndTypedRequestBoundaries() throws {
        XCTAssertEqual(HomeStudioShelf.Sort.allCases.map(\.rawValue), [
            "SortName", "DateCreated,SortName", "DateLastContentAdded,SortName", "PremiereDate,SortName",
            "OfficialRating,SortName", "Runtime,SortName", "Random", "CriticRating,SortName",
            "CommunityRating,SortName", "DatePlayed,SortName", "PlayCount,SortName", "AlbumArtist,Album,SortName",
            "Album,SortName", "Artist,Album,SortName", "IndexNumber,SortName", "Genre,SortName", "IsFolder,SortName",
        ])
        func server(_ kind: ServerKind) -> MediaServer {
            MediaServer(session: .init(
                baseURL: URL(string: "http://localhost:8096")!, serverName: "Fixture", kind: kind, userID: "viewer", userName: "Viewer",
                token: "scoped-fixture", deviceID: "favorite-sort-test"))
        }
        func query(_ request: URLRequest) throws -> [String: String] {
            let url = try XCTUnwrap(request.url)
            let parts = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
            return Dictionary(uniqueKeysWithValues: (parts.queryItems ?? []).compactMap { item in
                item.value.map { (item.name, $0) }
            })
        }

        let jellyfin = server(.jellyfin)
        let options = HomeFavoriteRowOptions(sort: .dateAdded, descending: true)
        let types: [HomeSupplement: String] = [
            .favoriteMovies: "Movie", .favoriteShows: "Series", .favoriteEpisodes: "Episode",
            .favoritePeople: "Person", .favoriteArtists: "MusicArtist", .favoriteMusicVideos: "MusicVideo",
            .favoriteAlbums: "MusicAlbum", .favoriteSongs: "Audio",
        ]
        for (section, type) in types {
            let request = try section.favoriteRequest(server: jellyfin, favoriteOptions: options)
            XCTAssertEqual(request.url?.path, "/Users/viewer/Items")
            XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.contains("scoped-fixture") == true)
            XCTAssertEqual(try query(request), [
                "IncludeItemTypes": type, "Recursive": "true", "Filters": "IsFavorite",
                "SortBy": "DateCreated,SortName", "SortOrder": "Descending", "Limit": "18", "Fields": "Overview,Genres",
            ])
        }
        let defaultJellyfin = try HomeSupplement.favoriteMovies.favoriteRequest(server: jellyfin)
        XCTAssertEqual(try query(defaultJellyfin)["SortBy"], "SortName")
        XCTAssertNil(try query(defaultJellyfin)["SortOrder"])
        let emby = try HomeSupplement.favoriteMovies.favoriteRequest(server: server(.emby), favoriteOptions: options)
        XCTAssertEqual(try query(emby)["SortBy"], "SortName")
        XCTAssertNil(try query(emby)["SortOrder"])
        XCTAssertThrowsError(try HomeSupplement.collections.favoriteRequest(server: jellyfin, favoriteOptions: options))
        XCTAssertThrowsError(try HomeSupplement.favoriteEpisodes.favoriteRequest(server: server(.emby)))
        XCTAssertThrowsError(try HomeSupplement.favoriteEpisodes.favoriteRequest(server: server(.plex)))
        XCTAssertThrowsError(try HomeSupplement.favoritePeople.favoriteRequest(server: server(.emby)))
        XCTAssertThrowsError(try HomeSupplement.favoritePeople.favoriteRequest(server: server(.plex)))
        XCTAssertThrowsError(try HomeSupplement.favoriteArtists.favoriteRequest(server: server(.emby)))
        XCTAssertThrowsError(try HomeSupplement.favoriteArtists.favoriteRequest(server: server(.plex)))
        XCTAssertThrowsError(try HomeSupplement.favoriteMusicVideos.favoriteRequest(server: server(.emby)))
        XCTAssertThrowsError(try HomeSupplement.favoriteMusicVideos.favoriteRequest(server: server(.plex)))
    }

    func testTypedFavoritePagingUsesTheRawCursorAndBoundsTheVisibleShelf() throws {
        let session = ServerSession(baseURL: URL(string: "http://localhost:8096")!, serverName: "Fixture",
                                    kind: .jellyfin, userID: "viewer", userName: "Viewer",
                                    token: "scoped-fixture", deviceID: "favorite-paging-test")
        let scope = HomeFavoriteShelfScope(session: session, profileRevision: UUID(),
                                          section: .favoriteMovies, options: .init())
        func page(_ range: Range<Int>, total: Int) -> MediaPage {
            .init(items: range.map { MediaItem(id: "movie-\($0)", name: "Movie \($0)", type: "Movie") }, total: total)
        }
        var shelf = HomeFavoriteShelfPaging(scope: scope, firstPage: page(0..<15, total: 120),
                                            pageSize: HomeSupplement.favoritePageSize)
        XCTAssertFalse(shelf.shouldLoad(near: "movie-6"))
        XCTAssertTrue(shelf.shouldLoad(near: "movie-7"))
        let first = try XCTUnwrap(shelf.start())
        XCTAssertEqual(first.offset, 15)
        XCTAssertNil(shelf.start())
        let changedSort = HomeFavoriteShelfScope(session: session, profileRevision: scope.profileRevision,
                                                section: .favoriteMovies, options: .init(sort: .dateAdded))
        let peer = ServerSession(baseURL: session.baseURL, serverName: session.serverName, kind: .jellyfin,
                                 userID: "peer", userName: "Peer", token: "peer-fixture", deviceID: session.deviceID)
        let changedViewer = HomeFavoriteShelfScope(session: peer, profileRevision: UUID(),
                                                  section: .favoriteMovies, options: scope.options)
        for staleScope in [changedSort, changedViewer, nil] {
            shelf.finish(first, page: page(15..<30, total: 120), currentScope: staleScope)
            XCTAssertEqual(shelf.items.count, 15)
        }
        shelf.cancel()
        let retried = try XCTUnwrap(shelf.start())
        XCTAssertEqual(retried.offset, 15)
        XCTAssertNotEqual(retried, first)
        shelf.finish(first, page: page(15..<30, total: 120), currentScope: scope)
        XCTAssertEqual(shelf.items.count, 15)
        shelf.finish(retried, page: page(15..<30, total: 120), currentScope: scope)
        for offset in stride(from: 30, through: 90, by: 15) {
            let request = try XCTUnwrap(shelf.start())
            XCTAssertEqual(request.offset, offset)
            shelf.finish(request, page: page(offset..<(offset + 15), total: 120), currentScope: scope)
        }
        XCTAssertEqual(shelf.items.map(\.id), (0..<100).map { "movie-\($0)" })
        XCTAssertNil(shelf.start())
    }

    func testLinkedFavoriteMoviePagesKeepEachOwnerAndRawCursor() async throws {
        struct Call: Equatable {
            let owner: String
            let offset: Int
        }
        actor Requests {
            var calls: [Call] = []

            func page(owner: String, descending: Bool, offset: Int) -> MediaPage {
                calls.append(.init(owner: owner, offset: offset))
                let part = owner == "primary" ? 0 : 1
                let indices = descending ? Array((0..<21).reversed()) : Array(0..<21)
                let items = indices.dropFirst(offset).prefix(15).map { index in
                    MediaItem(id: "colliding-\(index)", name: String(format: "Movie %02d", index * 2 + part), type: "Movie")
                }
                return .init(items: items, total: 21)
            }
        }

        let sources = linkedFavoriteMovieSessions()
        let scope = LinkedFavorites.Scope(section: .favoriteMovies, sources: sources, profileRevision: UUID(), options: .init(descending: true))
        let requests = Requests()
        let loader = LinkedFavorites(load: { source, _, options, offset in
            await requests.page(owner: source.userID, descending: options.descending, offset: offset)
        })
        let initial = try await loader.firstPage(scope)
        XCTAssertEqual(initial.hits.count, 15)
        XCTAssertEqual(initial.hits.prefix(2).map(\.item.id), ["colliding-20", "colliding-20"])
        XCTAssertNotEqual(initial.hits[0].id, initial.hits[1].id)
        XCTAssertFalse(initial.shouldLoad(near: initial.hits[6].id))
        XCTAssertTrue(initial.shouldLoad(near: initial.hits[7].id))

        let next = try await loader.nextPage(initial)
        XCTAssertEqual(next.hits.count, 30)
        XCTAssertTrue(next.canLoadMore)
        let last = try await loader.nextPage(next)
        XCTAssertEqual(last.hits.map(\.item.name), (0..<42).reversed().map { String(format: "Movie %02d", $0) })
        XCTAssertEqual(Set(last.hits.map(\.id)).count, 42)
        XCTAssertFalse(last.canLoadMore)
        let loaded = await requests.calls
        XCTAssertEqual(loaded.filter { $0.owner == "primary" }.map(\.offset), [0, 15])
        XCTAssertEqual(loaded.filter { $0.owner == "linked" }.map(\.offset), [0, 15])
    }

    func testLinkedFavoriteMovieFailureRetriesOnlyTheFailedOrigin() async throws {
        actor Requests {
            var counts: [String: Int] = [:]

            func page(owner: String, offset: Int) throws -> MediaPage {
                counts[owner, default: 0] += 1
                if owner == "linked", counts[owner] == 1 { throw MediaServerError.http(503) }
                XCTAssertEqual(offset, 0)
                let name = owner == "primary" ? "Local Film" : "Linked Film"
                return .init(items: [.init(id: "same-id", name: name, type: "Movie")], total: 1)
            }
        }

        let sources = linkedFavoriteMovieSessions()
        let scope = LinkedFavorites.Scope(section: .favoriteMovies, sources: sources, profileRevision: UUID(), options: .init())
        let requests = Requests()
        let loader = LinkedFavorites(load: { source, _, _, offset in
            try await requests.page(owner: source.userID, offset: offset)
        })
        let partial = try await loader.firstPage(scope)
        XCTAssertEqual(partial.hits.map(\.item.name), ["Local Film"])
        XCTAssertTrue(partial.hasFailure)
        XCTAssertTrue(partial.canLoadMore)
        XCTAssertFalse(partial.shouldLoad(near: partial.hits[0].id))
        let retried = try await loader.nextPage(partial)
        XCTAssertEqual(retried.hits.map(\.item.name), ["Linked Film", "Local Film"])
        XCTAssertFalse(retried.hasFailure)
        XCTAssertFalse(retried.canLoadMore)
        let counts = await requests.counts
        XCTAssertEqual(counts, ["primary": 1, "linked": 2])
    }

    func testLinkedFavoriteSeriesAndMoviesKeepIndependentTypedPages() async throws {
        struct Request: Equatable {
            let section: HomeSupplement
            let owner: String
            let offset: Int
        }
        actor Pages {
            var requests: [Request] = []

            func read(_ source: ServerSession, section: HomeSupplement, offset: Int) -> MediaPage {
                requests.append(.init(section: section, owner: source.userID, offset: offset))
                let member = source.userID == "primary" ? 0 : 1
                let items = (offset..<min(offset + 15, 21)).map { index in
                    MediaItem(id: "title-\(index)", name: String(format: "%@ %02d", section.mediaType, index * 2 + member),
                              type: section.mediaType)
                }
                return .init(items: items, total: 21)
            }
        }

        let sources = linkedFavoriteMovieSessions()
        let revision = UUID()
        let movies = LinkedFavorites.Scope(section: .favoriteMovies, sources: sources, profileRevision: revision, options: .init())
        let series = LinkedFavorites.Scope(section: .favoriteShows, sources: sources, profileRevision: revision, options: .init())
        let pages = Pages()
        let loader = LinkedFavorites(load: { source, section, _, offset in
            await pages.read(source, section: section, offset: offset)
        })
        let moviePage = try await loader.firstPage(movies)
        let seriesPage = try await loader.firstPage(series)
        let extendedSeries = try await loader.nextPage(seriesPage)
        XCTAssertEqual(moviePage.hits.count, 15)
        XCTAssertEqual(extendedSeries.hits.count, 30)
        XCTAssertEqual(Set(moviePage.hits.map(\.item.type)), ["Movie"])
        XCTAssertEqual(Set(extendedSeries.hits.map(\.item.type)), ["Series"])
        XCTAssertEqual(extendedSeries.hits.prefix(2).map(\.item.id), ["title-0", "title-0"])
        XCTAssertNotEqual(extendedSeries.hits[0].id, extendedSeries.hits[1].id)
        let requests = await pages.requests
        for owner in ["primary", "linked"] {
            XCTAssertEqual(requests.filter { $0.section == .favoriteMovies && $0.owner == owner }.map(\.offset), [0])
            XCTAssertEqual(requests.filter { $0.section == .favoriteShows && $0.owner == owner }.map(\.offset), [0, 15])
        }
    }

    private func linkedFavoriteMovieSessions() -> [ServerSession] {
        [("primary", 8096), ("linked", 8097)].map { owner, port in
            .init(baseURL: URL(string: "http://localhost:\(port)")!, serverName: owner,
                  kind: .jellyfin, userID: owner, userName: owner, token: "owned-test", deviceID: "linked-favorites-test")
        }
    }

    func testFavoritePageRequestsKeepTheAuthorizedTypeAndSort() throws {
        let session = ServerSession(baseURL: URL(string: "http://localhost:8096")!, serverName: "Fixture",
                                    kind: .jellyfin, userID: "viewer", userName: "Viewer",
                                    token: "scoped-fixture", deviceID: "favorite-paging-test")
        let server = MediaServer(session: session)
        let options = HomeFavoriteRowOptions(sort: .dateAdded, descending: true)
        for (section, type) in [(HomeSupplement.favoriteMovies, "Movie"), (.favoriteShows, "Series"),
                                (.favoriteEpisodes, "Episode"), (.favoritePeople, "Person"),
                                (.favoriteArtists, "MusicArtist"), (.favoriteMusicVideos, "MusicVideo"),
                                (.favoriteAlbums, "MusicAlbum"), (.favoriteSongs, "Audio")] {
            let request = try section.favoriteRequest(server: server, favoriteOptions: options, pageOffset: 15)
            let url = try XCTUnwrap(request.url)
            XCTAssertEqual(url.path, "/Users/viewer/Items")
            XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.contains("scoped-fixture") == true)
            let fields = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
            let query = Dictionary(uniqueKeysWithValues: fields.compactMap { item in item.value.map { (item.name, $0) } })
            XCTAssertEqual(query, [
                "IncludeItemTypes": type, "Recursive": "true", "Filters": "IsFavorite", "SortBy": "DateCreated,SortName",
                "SortOrder": "Descending", "Limit": "15", "StartIndex": "15", "EnableTotalRecordCount": "true",
                "Fields": "Overview,Genres",
            ])
        }
        XCTAssertFalse(HomeSupplement.favoriteAlbums.isJellyfinTVOnly)
        XCTAssertFalse(HomeSupplement.favoriteSongs.isJellyfinTVOnly)
        XCTAssertThrowsError(try HomeSupplement.playlists.favoriteRequest(server: server, pageOffset: 15))
        XCTAssertThrowsError(try HomeSupplement.favoriteMovies.favoriteRequest(server: server, pageOffset: -1))
    }

    func testFavoriteEpisodesRequireTheirOwnOptInAndKeepItWhenTheMasterIsOff() {
        let viewer = "viewer"
        let peer = "peer"
        let episodes = HomeSupplement.favoriteEpisodes.id
        let shows = HomeSupplement.favoriteShows.id
        var layout = HomeLayout()
        layout.setDisplaysFavoriteRows(true, accountID: viewer)
        layout.setFavoriteRowEnabledInLayout(true, row: shows, accountID: viewer)
        XCTAssertTrue(layout.displaysFavoriteRows(accountID: viewer))
        XCTAssertFalse(layout.isEnabled(row: episodes, accountID: viewer))
        layout.setFavoriteRowEnabledInLayout(true, row: episodes, accountID: viewer)
        layout.setDisplaysFavoriteRows(false, accountID: viewer)
        layout = HomeLayout(data: layout.data)
        XCTAssertFalse(layout.displaysFavoriteRows(accountID: viewer))
        XCTAssertTrue(layout.isEnabled(row: episodes, accountID: viewer))
        XCTAssertTrue(layout.isEnabled(row: shows, accountID: viewer))
        XCTAssertFalse(layout.isEnabled(row: episodes, accountID: peer))
        layout.setDisplaysFavoriteRows(true, accountID: viewer)
        XCTAssertTrue(layout.isEnabled(row: episodes, accountID: viewer))
        XCTAssertTrue(HomeSupplement.favoriteEpisodes.supportsFavoritePaging)
        XCTAssertEqual(HomeSupplement.favoriteEpisodes.mediaType, "Episode")
    }

    func testFavoriteArtistsAreIndividuallyDisabledAndOpenArtistDetails() {
        let viewer = "viewer"
        let peer = "peer"
        let artists = HomeSupplement.favoriteArtists
        let videos = HomeSupplement.favoriteMusicVideos.id
        var layout = HomeLayout()
        layout.setDisplaysFavoriteRows(true, accountID: viewer)
        layout.setFavoriteRowEnabledInLayout(true, row: videos, accountID: viewer)
        XCTAssertFalse(layout.isEnabled(row: artists.id, accountID: viewer))
        layout.setFavoriteRowEnabledInLayout(true, row: artists.id, accountID: viewer)
        layout.setDisplaysFavoriteRows(false, accountID: viewer)
        layout = HomeLayout(data: layout.data)

        XCTAssertFalse(layout.displaysFavoriteRows(accountID: viewer))
        XCTAssertTrue(layout.isEnabled(row: artists.id, accountID: viewer))
        XCTAssertTrue(layout.isEnabled(row: videos, accountID: viewer))
        XCTAssertFalse(layout.isEnabled(row: artists.id, accountID: peer))
        XCTAssertTrue(artists.isJellyfinTVOnly)
        XCTAssertTrue(artists.supportsFavoritePaging)
        XCTAssertEqual(artists.mediaType, "MusicArtist")
        let artist = MediaItem(id: "artist", name: "Synthetic Artist", type: "MusicArtist")
        XCTAssertFalse(artist.isPlayable)
        XCTAssertTrue(artist.hasChildren)
    }

    func testFavoriteMusicVideosAreIndividuallyDisabledAndRemainPlayable() {
        let viewer = "viewer"
        let peer = "peer"
        let musicVideos = HomeSupplement.favoriteMusicVideos
        let people = HomeSupplement.favoritePeople.id
        var layout = HomeLayout()
        layout.setDisplaysFavoriteRows(true, accountID: viewer)
        layout.setFavoriteRowEnabledInLayout(true, row: people, accountID: viewer)
        XCTAssertFalse(layout.isEnabled(row: musicVideos.id, accountID: viewer))
        layout.setFavoriteRowEnabledInLayout(true, row: musicVideos.id, accountID: viewer)
        layout.setDisplaysFavoriteRows(false, accountID: viewer)
        layout = HomeLayout(data: layout.data)

        XCTAssertFalse(layout.displaysFavoriteRows(accountID: viewer))
        XCTAssertTrue(layout.isEnabled(row: musicVideos.id, accountID: viewer))
        XCTAssertTrue(layout.isEnabled(row: people, accountID: viewer))
        XCTAssertFalse(layout.isEnabled(row: musicVideos.id, accountID: peer))
        XCTAssertTrue(musicVideos.isJellyfinTVOnly)
        XCTAssertTrue(musicVideos.supportsFavoritePaging)
        XCTAssertEqual(musicVideos.mediaType, "MusicVideo")
        let video = MediaItem(id: "test-pattern", name: "Silent Test Pattern", type: "MusicVideo")
        XCTAssertTrue(video.isPlayable)
        XCTAssertFalse(video.hasChildren)
    }

    func testFavoritePeopleAreIndividuallyDisabledAndRemainNonplayable() {
        let viewer = "viewer"
        let peer = "peer"
        let people = HomeSupplement.favoritePeople.id
        let episodes = HomeSupplement.favoriteEpisodes.id
        var layout = HomeLayout()
        layout.setDisplaysFavoriteRows(true, accountID: viewer)
        XCTAssertFalse(layout.isEnabled(row: people, accountID: viewer))
        layout.setFavoriteRowEnabledInLayout(true, row: people, accountID: viewer)
        layout.setDisplaysFavoriteRows(false, accountID: viewer)
        layout = HomeLayout(data: layout.data)

        XCTAssertFalse(layout.displaysFavoriteRows(accountID: viewer))
        XCTAssertTrue(layout.isEnabled(row: people, accountID: viewer))
        XCTAssertFalse(layout.isEnabled(row: people, accountID: peer))
        XCTAssertFalse(layout.isEnabled(row: episodes, accountID: viewer))
        XCTAssertTrue(HomeSupplement.favoritePeople.isJellyfinTVOnly)
        XCTAssertTrue(HomeSupplement.favoritePeople.supportsFavoritePaging)
        XCTAssertEqual(HomeSupplement.favoritePeople.mediaType, "Person")
        let person = MediaItem(id: "person", name: "Synthetic Person", type: "Person")
        XCTAssertFalse(person.isPlayable)
        XCTAssertTrue(person.hasChildren)
    }
}

final class AppleTVStudioRowTests: XCTestCase {
    func testStudioSelectionDraftBulkUsesTheFullAuthorizedMovieAndSeriesUnion() {
        let cedar = MediaItem(id: "cedar", name: "Cedar Studio", type: "Studio")
        let willow = MediaItem(id: "willow", name: "Willow Studio", type: "Studio")
        let series = MediaItem(id: "summit", name: "Summit Studio", type: "Studio")
        let catalog = StudioBrowser.SelectionCatalog(movies: [cedar, willow], series: [cedar, series])
        XCTAssertEqual(catalog.studios(in: .movies).map(\.id), ["cedar", "willow"])
        XCTAssertEqual(catalog.studios(in: .shows).map(\.id), ["cedar", "summit"])
        XCTAssertEqual(catalog.all.map(\.id), ["cedar", "summit", "willow"])

        let saved: Set<String> = ["cedar", "former"]
        var draft = HomeStudioShelf.SelectionDraft(selected: saved)
        draft.setSelected(true, studioID: "willow")
        XCTAssertFalse(draft.holdsAll(catalog.ids))
        draft.toggleAll(catalog.ids)
        XCTAssertTrue(draft.holdsAll(catalog.ids))
        XCTAssertEqual(draft.selected, ["cedar", "willow", "summit", "former"])
        draft.toggleAll(catalog.ids)
        XCTAssertEqual(draft.selected, ["former"])
        XCTAssertEqual(saved, ["cedar", "former"])
    }

    func testSavingStudioSelectionUpdatesOnlyTheViewerChoicesAndKeepsTheOrderPreference() {
        let viewer = "viewer"
        let peer = "peer"
        let retained = HomeStudioShelf.Selection(accountID: peer, studioID: "cedar")
        let previous = HomeStudioShelf.Selection(accountID: viewer, studioID: "willow")
        var layout = HomeLayout()
        layout.setDisplaysStudioRow(true, accountID: viewer)
        layout.setStudioRowEnabledInLayout(false, accountID: viewer)
        layout.setStudioOptions(.init(sort: .dateAdded, descending: true, selected: [previous, retained]), accountID: viewer)
        layout.setStudioOptions(.init(sort: .name, selected: [retained]), accountID: peer)

        XCTAssertFalse(layout.saveStudioSelection(["willow"], accountID: viewer))
        XCTAssertFalse(layout.isEnabled(row: HomeLayout.studios, accountID: viewer))
        XCTAssertTrue(layout.saveStudioSelection(["alpine"], accountID: viewer))
        XCTAssertTrue(layout.isEnabled(row: HomeLayout.studios, accountID: viewer))
        XCTAssertTrue(layout.displaysStudioRow(accountID: viewer))
        XCTAssertFalse(layout.displaysStudioRow(accountID: peer))
        let saved = HomeLayout(data: layout.data).studioOptions(accountID: viewer)
        XCTAssertEqual(saved.sort, .dateAdded)
        XCTAssertTrue(saved.descending)
        XCTAssertEqual(saved.selected, [retained, .init(accountID: viewer, studioID: "alpine")])
        XCTAssertEqual(layout.studioOptions(accountID: peer).selected, [retained])
    }

    func testStudioMasterInheritsLegacyVisibilityAndKeepsViewerOptionsAndPosition() {
        let owner = "owner"
        let peer = "peer"
        let order = [HomeLayout.nextUp, HomeLayout.studios, HomeLayout.genres]
        let choices: Set<HomeStudioShelf.Selection> = [.init(accountID: owner, studioID: "studio-a")]
        let options = HomeStudioShelf.Options(sort: .name, descending: true, selected: choices)
        var previous = HomeLayout()
        previous.setEnabled(true, row: HomeLayout.studios, accountID: owner)
        previous.setEnabled(true, row: HomeLayout.genres, accountID: owner)
        previous.setStudioOptions(options, accountID: owner)
        previous.move(row: HomeLayout.studios, after: HomeLayout.nextUp, defaults: order, accountID: owner)
        var layout = HomeLayout(data: previous.data)

        XCTAssertTrue(layout.displaysStudioRow(accountID: owner))
        XCTAssertFalse(layout.displaysStudioRow(accountID: peer))
        layout.setDisplaysStudioRow(false, accountID: owner)
        layout = HomeLayout(data: layout.data)
        XCTAssertFalse(layout.displaysStudioRow(accountID: owner))
        XCTAssertFalse(layout.isEnabled(row: HomeLayout.studios, accountID: owner))
        XCTAssertTrue(layout.isEnabled(row: HomeLayout.genres, accountID: owner))
        XCTAssertEqual(layout.studioOptions(accountID: owner), options)
        XCTAssertEqual(layout.studioOptions(accountID: peer), .init())
        XCTAssertEqual(layout.rows(defaults: order, accountID: owner), order)

        layout.setDisplaysStudioRow(true, accountID: owner)
        XCTAssertTrue(layout.displaysStudioRow(accountID: owner))
        XCTAssertTrue(layout.isEnabled(row: HomeLayout.studios, accountID: owner))
        XCTAssertFalse(layout.displaysStudioRow(accountID: peer))
        XCTAssertEqual(layout.studioOptions(accountID: owner), options)
        XCTAssertEqual(layout.rows(defaults: order, accountID: owner), order)
    }

    func testDisablingOnlyTheGroupedStudioRowRetainsTheMasterForLegacyLayouts() {
        let owner = "owner"
        var layout = HomeLayout()
        layout.setEnabled(true, row: HomeLayout.studios, accountID: owner)
        layout.setStudioRowEnabledInLayout(false, accountID: owner)
        layout = HomeLayout(data: layout.data)
        XCTAssertTrue(layout.displaysStudioRow(accountID: owner))
        XCTAssertFalse(layout.isEnabled(row: HomeLayout.studios, accountID: owner))

        layout.setStudioRowEnabledInLayout(true, accountID: owner)
        XCTAssertTrue(layout.displaysStudioRow(accountID: owner))
        XCTAssertTrue(layout.isEnabled(row: HomeLayout.studios, accountID: owner))
    }
}

final class AppleTVGenreDiscoveryTests: XCTestCase {
    func testGenreShelfCursorUsesRawOffsetsAndStopsAtStockEndOrRepeatedItems() throws {
        let scope = genrePagingScope()
        let first = genrePagingItems(0..<14)
        var paging = HomeGenreShelfPaging(scope: scope, firstPage: .init(items: first + [first[0]], total: 44), pageSize: FederatedHomeGenres.pageSize)
        XCTAssertFalse(paging.shouldLoad(near: first[5].id))
        XCTAssertTrue(paging.shouldLoad(near: first[6].id))
        XCTAssertFalse(paging.shouldLoad(near: "another-rail"))
        let second = try XCTUnwrap(paging.start())
        XCTAssertEqual(second.offset, 15)
        XCTAssertNil(paging.start())
        paging.finish(second, page: .init(items: genrePagingItems(13..<28), total: 44), currentScope: scope)
        XCTAssertEqual(paging.items.map(\.id), genrePagingItems(0..<28).map(\.id))
        let third = try XCTUnwrap(paging.start())
        XCTAssertEqual(third.offset, 30)
        paging.finish(third, page: .init(items: genrePagingItems(13..<27), total: 44), currentScope: scope)
        XCTAssertNil(paging.start())

        var repeated = HomeGenreShelfPaging(scope: scope, firstPage: .init(items: genrePagingItems(0..<15), total: 90), pageSize: FederatedHomeGenres.pageSize)
        let request = try XCTUnwrap(repeated.start())
        repeated.finish(request, page: .init(items: genrePagingItems(0..<15), total: 90), currentScope: scope)
        XCTAssertNil(repeated.start())
    }

    func testGenreShelfCursorRejectsObsoleteScopeAndAllowsExactRetry() throws {
        let scope = genrePagingScope()
        let initial = MediaPage(items: genrePagingItems(0..<15), total: nil)
        let next = MediaPage(items: genrePagingItems(15..<30), total: nil)
        var paging = HomeGenreShelfPaging(scope: scope, firstPage: initial, pageSize: FederatedHomeGenres.pageSize)
        let original = try XCTUnwrap(paging.start())
        for changed in [genrePagingScope(sort: .dateAdded), genrePagingScope(media: .shows),
                        genrePagingScope(userID: "peer"), genrePagingScope(profileRevision: UUID())] {
            paging.finish(original, page: next, currentScope: changed)
            XCTAssertEqual(paging.items.map(\.id), initial.items.map(\.id))
        }
        paging.finish(original, page: nil, currentScope: scope)
        XCTAssertTrue(paging.hasFailure)
        XCTAssertFalse(paging.shouldLoad(near: "item14"))
        let retry = try XCTUnwrap(paging.start())
        XCTAssertNotEqual(retry, original)
        XCTAssertEqual(retry.offset, original.offset)
        paging.finish(original, page: next, currentScope: scope)
        XCTAssertEqual(paging.request, retry)
        paging.finish(retry, page: next, currentScope: scope)
        XCTAssertFalse(paging.hasFailure)
        XCTAssertEqual(paging.items.map(\.id), genrePagingItems(0..<30).map(\.id))
    }

    func testGenreShelfCursorBoundsHomePreviewAndQueriesExactShowContinuation() throws {
        let scope = genrePagingScope(media: .shows, sort: .dateAdded)
        let browser = GenreBrowser(server: MediaServer(session: scope.session))
        let genre = GenreCategory(id: scope.genreID, name: "Harbor", count: nil)
        let url = try XCTUnwrap(browser.discoveredJellyfinHomeGenreMembersRequest(
            genre, scope: scope.options.videoScope, options: scope.options, offset: 30
        ).url)
        let query = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        let parameters = Dictionary(uniqueKeysWithValues: query.map { ($0.name, $0.value) })
        XCTAssertEqual(url.path, "/genre-api/Users/viewer/Items")
        XCTAssertEqual(parameters["GenreIds"], scope.genreID)
        XCTAssertEqual(parameters["IncludeItemTypes"], "Series")
        XCTAssertEqual(parameters["ExcludeItemTypes"], "Episode")
        XCTAssertEqual(parameters["StartIndex"], "30")
        XCTAssertEqual(parameters["Limit"], "15")
        XCTAssertEqual(parameters["SortBy"], "DateCreated,SortName")
        XCTAssertNil(parameters["ParentId"])

        var paging = HomeGenreShelfPaging(scope: scope, firstPage: .init(items: genrePagingItems(0..<15), total: 300), pageSize: FederatedHomeGenres.pageSize)
        for offset in stride(from: 15, through: 90, by: 15) {
            let request = try XCTUnwrap(paging.start())
            XCTAssertEqual(request.offset, offset)
            paging.finish(request, page: .init(items: genrePagingItems(offset..<(offset + 15)), total: 300), currentScope: scope)
        }
        XCTAssertEqual(paging.items.map(\.id), genrePagingItems(0..<100).map(\.id))
        XCTAssertNil(paging.start())
    }

    private func genrePagingScope(media: GenreScope = .movies, sort: HomeStudioShelf.Sort = .name,
                                  userID: String = "viewer",
                                  profileRevision: UUID = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!) -> HomeGenreShelfPaging.Scope {
        let session = ServerSession(baseURL: URL(string: "https://example.test/genre-api")!, serverName: "Fixture",
                                    kind: .jellyfin, userID: userID, userName: "Viewer", token: "fixture", deviceID: "test")
        return .init(session: session, profileRevision: profileRevision, genreID: "genre-id",
                     options: .init(scope: media, sort: sort))
    }

    private func genrePagingItems(_ indices: Range<Int>) -> [MediaItem] {
        indices.map { MediaItem(id: "item\($0)", name: "Item \($0)", type: "Movie") }
    }

    func testNewGenreDiscoveryStaysOffAndExistingAggregateOptInPersists() {
        let scope = GenreScope.movies
        let discovered = HomeCustomRow(source: .discoveredGenre(id: "Harbor", scope: scope), title: "Harbor")
        let manual = HomeCustomRow(source: .genre(libraryID: "library", genreID: "Harbor", scope: scope), title: "Manual Harbor")
        var layout = HomeLayout()
        layout.saveCustomRow(manual, accountID: "viewer")
        layout.setEnabled(true, row: HomeLayout.genres, accountID: "legacy")
        XCTAssertFalse(layout.discoversGenreRows(accountID: "viewer"))
        XCTAssertTrue(layout.discoversGenreRows(accountID: "legacy"))
        XCTAssertFalse(layout.isEnabled(row: discovered.id, accountID: "viewer"))
        XCTAssertNotEqual(discovered.id, manual.id)
        XCTAssertEqual(discovered.id, HomeCustomRow(source: .discoveredGenre(id: "harbor", scope: .shows),
                                                    title: "Renamed").id)

        layout.setDiscoversGenreRows(true, accountID: "viewer")
        layout.setEnabled(true, row: discovered.id, accountID: "viewer")
        layout.setDiscoversGenreRows(false, accountID: "legacy")
        let restored = HomeLayout(data: layout.data)
        XCTAssertTrue(restored.discoversGenreRows(accountID: "viewer"))
        XCTAssertTrue(restored.isEnabled(row: discovered.id, accountID: "viewer"))
        XCTAssertFalse(restored.isEnabled(row: HomeLayout.genres, accountID: "viewer"))
        XCTAssertFalse(restored.discoversGenreRows(accountID: "legacy"))
        XCTAssertTrue(restored.isEnabled(row: HomeLayout.genres, accountID: "legacy"))
        XCTAssertEqual(restored.customRows(accountID: "viewer"), [manual])
    }

    func testGenreOrdersUseTheSameExactStockSortWithoutChangingTheManualQuery() throws {
        let session = ServerSession(baseURL: URL(string: "https://example.test/genre-sort")!, serverName: "Fixture",
                                    kind: .jellyfin, userID: "viewer", userName: "Viewer", token: "fixture", deviceID: "test")
        let browser = GenreBrowser(server: MediaServer(session: session))
        let genre = GenreCategory(id: "harbor", name: "Harbor", count: 4)
        func query(_ request: URLRequest) throws -> [String: String] {
            let url = try XCTUnwrap(request.url)
            let items = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
            return Dictionary(uniqueKeysWithValues: items.compactMap { item in item.value.map { (item.name, $0) } })
        }
        for descending in [false, true] {
            let options = FederatedHomeGenres.Options(scope: .shows, descending: descending, sort: .dateAdded)
            let member = try browser.discoveredJellyfinHomeGenreMembersRequest(genre, scope: .shows, options: options)
            let catalog = try browser.homeGenreRequest(options: options, offset: 45, limit: 15)
            let expected = descending ? "Descending" : "Ascending"
            XCTAssertEqual(member.url?.path, "/genre-sort/Users/viewer/Items")
            XCTAssertEqual(try query(member), [
                "GenreIds": "harbor", "IncludeItemTypes": "Series", "ExcludeItemTypes": "Episode",
                "Recursive": "true", "SortBy": "DateCreated,SortName", "SortOrder": expected,
                "StartIndex": "0", "Limit": "15", "Fields": "Overview,Genres,SortName", "EnableTotalRecordCount": "true"
            ])
            XCTAssertEqual(try query(catalog)["SortBy"], "DateCreated,SortName")
            XCTAssertEqual(try query(catalog)["SortOrder"], expected)
            XCTAssertEqual(try query(catalog)["UserId"], "viewer")
            XCTAssertEqual(try query(catalog)["IncludeItemTypes"], "Series")
        }
        let manual = try browser.itemRequest(parentID: "library", genre: genre, scope: .movies, offset: 0,
                                             sort: .title, filter: .all)
        XCTAssertEqual(try query(manual)["ParentId"], "library")
        XCTAssertEqual(try query(manual)["SortBy"], "SortName")
        XCTAssertEqual(try query(manual)["SortOrder"], "Ascending")
    }

    func testGenreOrderingPreservesOlderPreferencesAndScopesTheSavedChoiceToItsViewer() throws {
        let oldData = Data(#"{"first":{"order":[],"hidden":[],"pinned":[],"genreOptions":{"scope":"shows","descending":true}}}"#.utf8)
        var layout = HomeLayout(data: oldData)
        let old = layout.genreOptions(accountID: "first")
        XCTAssertEqual(old.videoScope, .shows)
        XCTAssertEqual(old.rowSort, .name)
        XCTAssertTrue(old.descending)
        layout.setGenreOptions(.init(scope: .movies, descending: false, sort: .dateAdded), accountID: "first")
        let saved = HomeLayout(data: layout.data)
        XCTAssertEqual(saved.genreOptions(accountID: "first").rowSort, .dateAdded)
        XCTAssertEqual(saved.genreOptions(accountID: "first").scope, .movies)
        XCTAssertEqual(saved.genreOptions(accountID: "second").rowSort, .name)
        XCTAssertEqual(saved.genreOptions(accountID: "second").scope, .moviesAndShows)
        XCTAssertFalse(saved.genreOptions(accountID: "second").descending)
    }

    func testGenreAggregateKeepsServerOrderAndMergesReturnedDateValues() async throws {
        func session(_ suffix: String) -> ServerSession {
            ServerSession(baseURL: URL(string: "https://example.test/\(suffix)")!, serverName: suffix,
                          kind: .jellyfin, userID: suffix, userName: suffix, token: "fixture", deviceID: "test")
        }
        let alpha = session("alpha")
        let beta = session("beta")
        let catalog = FederatedHomeGenres { session, options, _, _ in
            XCTAssertEqual(options.rowSort, .dateAdded)
            let rows: [GenreCategory]
            if session == alpha {
                rows = [.init(id: "zulu", name: "Zulu", count: 2, sortValue: 1),
                        .init(id: "anchor", name: "Anchor", count: 3, sortValue: 3)]
            } else {
                rows = [.init(id: "bay", name: "Bay", count: 1, sortValue: 2),
                        .init(id: "cove", name: "Cove", count: 4, sortValue: 4)]
            }
            return .init(genres: rows, nextOffset: nil)
        }
        let options = FederatedHomeGenres.Options(scope: .movies, sort: .dateAdded)
        let single = try await catalog.snapshot(sources: [alpha], options: options)
        XCTAssertEqual(single.cards.map(\.genre.name), ["Zulu", "Anchor"])
        let merged = try await catalog.snapshot(sources: [beta, alpha], options: options)
        XCTAssertEqual(merged.cards.map(\.genre.name), ["Zulu", "Bay", "Anchor", "Cove"])
    }

    func testDiscoveredGenreRequestsKeepTheExactViewerGenreAndMediaScope() throws {
        let session = ServerSession(baseURL: URL(string: "https://example.test/genre-api")!, serverName: "Fixture",
                                    kind: .jellyfin, userID: "viewer", userName: "Viewer", token: "fixture", deviceID: "test")
        let browser = GenreBrowser(server: MediaServer(session: session))
        let genre = GenreCategory(id: "genre-id", name: "Harbor", count: 2)
        for (scope, types) in [(GenreScope.movies, "Movie"), (.shows, "Series"), (.moviesAndShows, "Movie,Series")] {
            let discovery = try browser.homeGenreRequest(options: .init(scope: scope), offset: 250, limit: 250)
            let members = try browser.itemRequest(parentID: nil, genre: genre, scope: scope, offset: 0, sort: .title,
                                                  filter: .all, limit: 15, excludesEpisodes: true)
            let catalogQuery = try XCTUnwrap(URLComponents(url: XCTUnwrap(discovery.url), resolvingAgainstBaseURL: false)).queryItems ?? []
            let membersQuery = try XCTUnwrap(URLComponents(url: XCTUnwrap(members.url), resolvingAgainstBaseURL: false)).queryItems ?? []
            let scopedCatalog = Dictionary(uniqueKeysWithValues: catalogQuery.map { ($0.name, $0.value) })
            let scopedMembers = Dictionary(uniqueKeysWithValues: membersQuery.map { ($0.name, $0.value) })
            XCTAssertEqual(scopedCatalog["UserId"], "viewer")
            XCTAssertEqual(scopedCatalog["IncludeItemTypes"], types)
            XCTAssertEqual(scopedCatalog["StartIndex"], "250")
            XCTAssertEqual(members.url?.path, "/genre-api/Users/viewer/Items")
            XCTAssertEqual(scopedMembers["GenreIds"], genre.id)
            XCTAssertEqual(scopedMembers["IncludeItemTypes"], types)
            XCTAssertEqual(scopedMembers["ExcludeItemTypes"], "Episode")
            XCTAssertEqual(scopedMembers["Limit"], "15")
            XCTAssertNil(scopedMembers["ParentId"])
        }
    }
}

final class AppleTVCollectionDiscoveryTests: XCTestCase {
    func testDiscoveryAdvancesByRawPageSizeAndStopsWhenARepeatAddsNothing() async throws {
        let first = MediaItem(id: "First", name: "Same Name", type: "BoxSet")
        let second = MediaItem(id: "second", name: "Same Name", type: "BoxSet")
        let filtered = (1...248).map { MediaItem(id: "blank-\($0)", name: "", type: "BoxSet") }
        let firstPage = [first, first] + filtered
        let secondPage = [first, second] + filtered
        var offsets: [Int] = []

        let rows = try await LibraryListsClient.collectJellyfinHomeListRows(.collection) { offset, size in
            XCTAssertEqual(size, 250)
            offsets.append(offset)
            switch offset {
            case 0: return .init(items: firstPage, total: nil)
            case 250: return .init(items: secondPage, total: nil)
            case 500: return .init(items: Array(secondPage.reversed()), total: nil)
            default:
                XCTFail("A page containing only previously seen IDs must terminate discovery.")
                return .init(items: [], total: nil)
            }
        }

        XCTAssertEqual(offsets, [0, 250, 500])
        XCTAssertEqual(rows.map(\.id), ["home-discovered-collection:first", "home-discovered-collection:second"])
    }

    func testDiscoveryDiscardsAPageThatReturnsAfterCancellation() async throws {
        let row = MediaItem(id: "late", name: "Late Collection", type: "BoxSet")
        let work = Task {
            try await LibraryListsClient.collectJellyfinHomeListRows(.collection) { _, _ in
                withUnsafeCurrentTask { $0?.cancel() }
                return .init(items: [row], total: 1)
            }
        }
        do {
            _ = try await work.value
            XCTFail("A cancelled discovery must discard a fetch that still returns an item.")
        } catch is CancellationError {}
    }

    func testLinkedIdentityPreservesOwnerAndLocalRowsInTheViewersLayout() {
        let local = HomeCustomRow(source: .discoveredCollection("shared"), title: "Same Name")
        let owner = HomeCustomRow(source: .linkedDiscoveredCollection(accountID: "owner", id: "Shared"), title: "Same Name")
        let peer = HomeCustomRow(source: .linkedDiscoveredCollection(accountID: "peer", id: "shared"), title: "Same Name")
        let renamed = HomeCustomRow(source: .linkedDiscoveredCollection(accountID: "owner", id: "shared"), title: "New Name")
        let manual = HomeCustomRow(source: .collection("shared"), title: "Manual")
        XCTAssertEqual(Set([local.id, manual.id, owner.id, peer.id]).count, 4)
        XCTAssertEqual(owner.id, renamed.id)
        XCTAssertNil(owner.libraryListSource)
        var layout = HomeLayout()
        layout.saveCustomRow(manual, accountID: "active")
        XCTAssertFalse(layout.isEnabled(row: owner.id, accountID: "active"))
        layout.setEnabled(true, row: owner.id, accountID: "active")
        let restored = HomeLayout(data: layout.data)
        XCTAssertTrue(restored.isEnabled(row: renamed.id, accountID: "active"))
        XCTAssertFalse(restored.isEnabled(row: peer.id, accountID: "active"))
        XCTAssertFalse(restored.isEnabled(row: local.id, accountID: "active"))
        XCTAssertFalse(restored.isEnabled(row: owner.id, accountID: "peer"))
        XCTAssertEqual(restored.customRows(accountID: "active"), [manual])
    }

    func testDiscoveryAndRowVisibilityRoundTripPerAccountWithOlderManualRows() {
        let manual = HomeCustomRow(source: .collection("shared"), title: "Shared")
        let discovered = HomeCustomRow(source: .discoveredCollection("shared"), title: "Shared")
        var older = HomeLayout()
        older.saveCustomRow(manual, accountID: "first")
        older.saveCustomRow(manual, accountID: "second")
        var layout = HomeLayout(data: older.data)
        XCTAssertFalse(layout.discoversCollectionRows(accountID: "first"))
        XCTAssertFalse(layout.isEnabled(row: discovered.id, accountID: "first"))
        layout.setDiscoversCollectionRows(true, accountID: "first")
        layout.setEnabled(true, row: discovered.id, accountID: "first")

        let restored = HomeLayout(data: layout.data)
        XCTAssertTrue(restored.discoversCollectionRows(accountID: "first"))
        XCTAssertTrue(restored.isEnabled(row: discovered.id, accountID: "first"))
        XCTAssertFalse(restored.discoversCollectionRows(accountID: "second"))
        XCTAssertFalse(restored.isEnabled(row: discovered.id, accountID: "second"))
        XCTAssertEqual(restored.customRows(accountID: "first"), [manual])
        XCTAssertEqual(restored.customRows(accountID: "second"), [manual])
        XCTAssertTrue(restored.isEnabled(row: manual.id, accountID: "first"))
    }
}

final class AppleTVCollectionShelfSortingTests: XCTestCase {
    func testAggregateCollectionSortUsesTheExactScopedJellyfinItemsRequest() throws {
        let server = MediaServer(session: ServerSession(baseURL: URL(string: "https://fixture.test/prefix")!,
            serverName: "Fixture", kind: .jellyfin, userID: "selected-viewer", userName: "Viewer",
            token: "fixture-collection-sort-token", deviceID: "fixture-device"))
        let client = LibraryListsClient(server: server)
        let expectedSorts = ["SortName", "SortName", "DateCreated,SortName", "DateLastContentAdded,SortName",
                             "PremiereDate,SortName", "OfficialRating,SortName", "Runtime,SortName", "Random",
                             "CriticRating,SortName", "CommunityRating,SortName", "SortName", "DatePlayed,SortName",
                             "PlayCount,SortName", "AlbumArtist,Album,SortName", "Album,SortName", "Artist,Album,SortName",
                             "IndexNumber,SortName", "Genre,SortName", "IsFolder,SortName"]
        XCTAssertEqual(HomeLibraryListRowOptions.Sort.allCases.map(\.sortBy), expectedSorts)

        for (option, expected) in zip(HomeLibraryListRowOptions.Sort.allCases, expectedSorts) {
            let request = try client.jellyfinSortedHomeListsRequest(.collection, options: .init(sort: option, descending: true))
            XCTAssertEqual(request.httpMethod, "GET")
            let url = try XCTUnwrap(request.url)
            XCTAssertEqual(url.path, "/prefix/Users/selected-viewer/Items")
            let query = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
            XCTAssertEqual(Dictionary(uniqueKeysWithValues: query.map { ($0.name, $0.value ?? "") }), [
                "IncludeItemTypes": "BoxSet", "Recursive": "true", "SortBy": expected,
                "SortOrder": "Descending", "Limit": "18",
            ])
        }
    }

    func testAggregatePlaylistUsesBoundedAuthorizedCatalogWithDedicatedSortFallback() throws {
        let server = MediaServer(session: ServerSession(baseURL: URL(string: "https://fixture.test/prefix")!,
            serverName: "Fixture", kind: .jellyfin, userID: "selected-viewer", userName: "Viewer",
            token: "fixture-aggregate-playlist-token", deviceID: "fixture-device"))
        let client = LibraryListsClient(server: server)
        for (sort, field) in [(HomeLibraryListRowOptions.Sort.playlistOrder, "SortName"),
                              (.myRating, "SortName"), (.items(.dateAdded), "DateCreated,SortName")] {
            let request = try client.jellyfinSortedHomeListsRequest(.playlist, options: .init(sort: sort, descending: true))
            XCTAssertEqual(request.httpMethod, "GET")
            let url = try XCTUnwrap(request.url)
            XCTAssertEqual(url.path, "/prefix/Users/selected-viewer/Items")
            XCTAssertNotNil(request.value(forHTTPHeaderField: "Authorization"))
            let parameters = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
            XCTAssertEqual(Dictionary(uniqueKeysWithValues: parameters.map { ($0.name, $0.value ?? "") }), [
                "IncludeItemTypes": "Playlist", "Recursive": "true", "SortBy": field, "SortOrder": "Descending", "Limit": "18",
            ])
        }
    }

    func testDiscoveredCollectionMembersKeepServerOrderForDedicatedFallbackAndForwardExplicitSort() throws {
        let server = MediaServer(session: ServerSession(baseURL: URL(string: "https://fixture.test/prefix")!,
            serverName: "Fixture", kind: .jellyfin, userID: "selected-viewer", userName: "Viewer",
            token: "fixture-collection-member-token", deviceID: "fixture-device"))
        let client = LibraryListsClient(server: server)
        for (sort, expected) in [(HomeLibraryListRowOptions.Sort.playlistOrder, nil),
                                 (.myRating, nil), (.items(.dateAdded), "DateCreated,SortName")] {
            let request = try client.jellyfinDiscoveredCollectionMembersRequest("the-collection",
                options: .init(sort: sort, descending: true))
            XCTAssertEqual(request.httpMethod, "GET")
            let url = try XCTUnwrap(request.url)
            XCTAssertEqual(url.path, "/prefix/Users/selected-viewer/Items")
            let items = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
            var expectedQuery = ["ParentId": "the-collection", "Recursive": "false", "Limit": "18", "SortOrder": "Descending"]
            expectedQuery["SortBy"] = expected
            XCTAssertEqual(Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") }), expectedQuery)
        }
    }

    func testDiscoveredPlaylistMembersUseExactDedicatedAndSortedCatalogRoutes() throws {
        let server = MediaServer(session: ServerSession(baseURL: URL(string: "https://fixture.test/prefix")!,
            serverName: "Fixture", kind: .jellyfin, userID: "selected-viewer", userName: "Viewer",
            token: "fixture-playlist-member-token", deviceID: "fixture-device"))
        let client = LibraryListsClient(server: server)
        for field in [HomeLibraryListRowOptions.Sort.playlistOrder, .myRating] {
            let request = try client.jellyfinDiscoveredPlaylistMembersRequest("queue",
                options: .init(sort: field, descending: true))
            let url = try XCTUnwrap(request.url)
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(url.path, "/prefix/Playlists/queue/Items")
            let parameters = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
            XCTAssertEqual(Dictionary(uniqueKeysWithValues: parameters.map { ($0.name, $0.value ?? "") }), [
                "UserId": "selected-viewer", "Limit": "500", "Fields": "Overview,Genres,UserData",
            ])
        }
        let request = try client.jellyfinDiscoveredPlaylistMembersRequest("queue",
            options: .init(sort: .items(.dateAdded), descending: true))
        let url = try XCTUnwrap(request.url)
        XCTAssertEqual(url.path, "/prefix/Users/selected-viewer/Items")
        let parameters = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        XCTAssertEqual(Dictionary(uniqueKeysWithValues: parameters.map { ($0.name, $0.value ?? "") }), [
            "ParentId": "queue", "Recursive": "false", "SortBy": "DateCreated,SortName",
            "SortOrder": "Descending", "Limit": "500", "Fields": "Overview,Genres,UserData",
        ])
    }

    func testPlaylistOccurrenceIdentityKeepsTheRepeatedTitleWithoutChangingCanonicalMedia() {
        var repeated = MediaItem(id: "same", name: "Repeated Movie", type: "Movie")
        repeated.playlistEntryID = "same-ambiguous-stock-key"
        let separator = MediaItem(id: "middle", name: "Middle Movie", type: "Movie")
        let stock = [repeated, separator, repeated]
        let entries = PlaylistShelfOccurrence.ordered(HomeCustomRow.preview(stock, preservesOccurrences: true))
        XCTAssertEqual(entries.map(\.item.id), ["same", "middle", "same"])
        XCTAssertEqual(entries.map(\.item.playlistEntryID), ["same-ambiguous-stock-key", nil, "same-ambiguous-stock-key"])
        XCTAssertEqual(Set(entries.map(\.id)).count, 3)
        XCTAssertEqual(entries.map(\.id), PlaylistShelfOccurrence.ordered(stock).map(\.id))
        XCTAssertEqual(HomeCustomRow.preview(stock).map(\.id), ["same", "middle"])
    }

    func testPlaylistSortingPersistsSeparatelyFromCollectionsAndOtherViewers() {
        var layout = HomeLayout()
        layout.setCollectionRowOptions(.init(sort: .items(.dateAdded), descending: true), accountID: "active")
        let old = HomeLayout(data: layout.data)
        XCTAssertEqual(old.playlistRowOptions(accountID: "active"), HomeLibraryListRowOptions())
        layout.setPlaylistRowOptions(.init(sort: .items(.runtime), descending: true), accountID: "active")
        let restored = HomeLayout(data: layout.data)
        XCTAssertEqual(restored.playlistRowOptions(accountID: "active").sort, .items(.runtime))
        XCTAssertEqual(restored.playlistRowOptions(accountID: "active").sortOrder, "Descending")
        XCTAssertEqual(restored.collectionRowOptions(accountID: "active").sort, .items(.dateAdded))
        XCTAssertEqual(restored.playlistRowOptions(accountID: "peer"), HomeLibraryListRowOptions())
    }

    func testPlaylistDiscoveryUsesTheExactOrdinaryViewerCatalogRequest() throws {
        let server = MediaServer(session: ServerSession(baseURL: URL(string: "https://fixture.test/prefix")!,
            serverName: "Fixture", kind: .jellyfin, userID: "active-viewer", userName: "Viewer",
            token: "fixture-playlist-discovery-token", deviceID: "fixture-device"))
        let request = try LibraryListsClient(server: server)
            .jellyfinHomeListDiscoveryRequest(.playlist, offset: 250, limit: 250)
        XCTAssertEqual(request.httpMethod, "GET")
        let url = try XCTUnwrap(request.url)
        XCTAssertEqual(url.path, "/prefix/Users/active-viewer/Items")
        let query = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        XCTAssertEqual(Dictionary(uniqueKeysWithValues: query.map { ($0.name, $0.value ?? "") }), [
            "IncludeItemTypes": "Playlist", "Recursive": "true", "SortBy": "SortName",
            "SortOrder": "Ascending", "StartIndex": "250", "Limit": "250",
        ])
        XCTAssertNotNil(request.value(forHTTPHeaderField: "Authorization"))
    }

    func testPlaylistDiscoveryKeepsDistinctSameNameListsAndSeparatesManualAndCollectionIdentity() async throws {
        let one = MediaItem(id: "First", name: "Same", type: "Playlist")
        let two = MediaItem(id: "Second", name: "Same", type: "Playlist")
        let decoy = MediaItem(id: "collection-only", name: "Same", type: "BoxSet")
        let rows = try await LibraryListsClient.collectJellyfinHomeListRows(.playlist) { offset, size in
            XCTAssertEqual(offset, 0)
            XCTAssertEqual(size, 250)
            return .init(items: [one, two, decoy], total: 3)
        }
        let manual = HomeCustomRow(source: .playlist("FIRST"), title: "Pinned")
        let collection = HomeCustomRow(source: .collection("first"), title: "Pinned Collection")
        XCTAssertEqual(rows.map(\.id), ["home-discovered-playlist:first", "home-discovered-playlist:second"])
        XCTAssertEqual(rows.first?.libraryListSource, manual.libraryListSource)
        XCTAssertNotEqual(rows.first?.libraryListSource, collection.libraryListSource)
        XCTAssertNotEqual(rows.first?.libraryListSource, rows.last?.libraryListSource)
    }

    func testPlaylistDiscoveryAndIndividualRowsDefaultOffAndPersistIndependentlyPerViewer() {
        let playlist = HomeCustomRow(source: .discoveredPlaylist("selected"), title: "Queue")
        let collection = HomeCustomRow(source: .discoveredCollection("selected"), title: "Collection")
        var layout = HomeLayout()
        XCTAssertFalse(layout.discoversPlaylistRows(accountID: "active"))
        XCTAssertFalse(layout.isEnabled(row: playlist.id, accountID: "active"))
        layout.setDiscoversPlaylistRows(true, accountID: "active")
        layout.setEnabled(true, row: playlist.id, accountID: "active")
        let restored = HomeLayout(data: layout.data)
        XCTAssertTrue(restored.discoversPlaylistRows(accountID: "active"))
        XCTAssertTrue(restored.isEnabled(row: playlist.id, accountID: "active"))
        XCTAssertFalse(restored.isEnabled(row: collection.id, accountID: "active"))
        XCTAssertFalse(restored.discoversCollectionRows(accountID: "active"))
        XCTAssertFalse(restored.discoversPlaylistRows(accountID: "peer"))
        XCTAssertFalse(restored.isEnabled(row: playlist.id, accountID: "peer"))
    }

    func testPlaylistEpisodesCollapseAtFirstSeriesOccurrenceWithoutBorrowingEpisodePlayback() throws {
        var episode = MediaItem(id: "episode", name: "Episode", type: "Episode")
        episode.seriesID = "series"
        episode.seriesName = "Authorized Series"
        episode.seriesPrimaryImageTag = "series-poster"
        episode.parentBackdropImageTags = ["series-backdrop"]
        episode.playlistEntryID = "ambiguous-entry"
        episode.userData = .init(positionTicks: 260_120_000, played: false)
        var laterEpisode = MediaItem(id: "later", name: "Later Episode", type: "Episode")
        laterEpisode.seriesID = "series"
        let existingSeries = MediaItem(id: "series", name: "Full Series", type: "Series")
        let neighbor = MediaItem(id: "movie", name: "Neighbor", type: "Movie")
        var unlinked = MediaItem(id: "unlinked", name: "Unlinked Episode", type: "Episode")
        unlinked.seriesID = ""
        unlinked.userData = .init(positionTicks: 100, played: false)

        let projected = LibraryListsClient.collapsedDiscoveredPlaylistEpisodes(
            [episode, neighbor, laterEpisode, existingSeries, episode, neighbor, unlinked]
        )
        XCTAssertEqual(projected.map(\.id), ["series", "movie", "movie", "unlinked"])
        let summary = try XCTUnwrap(projected.first)
        XCTAssertEqual(summary.type, "Series")
        XCTAssertEqual(summary.name, "Authorized Series")
        XCTAssertEqual(summary.imageTags, ["Primary": "series-poster"])
        XCTAssertEqual(summary.backdropImageTags, ["series-backdrop"])
        XCTAssertNil(summary.playlistEntryID)
        XCTAssertNil(summary.mediaSources)
        XCTAssertNil(summary.userData)
        XCTAssertEqual(projected.last?.userData?.positionTicks, 100)
        XCTAssertEqual(episode.userData?.positionTicks, 260_120_000)
    }

    func testPlaylistEpisodesKeepAnEarlierSeriesAndAnEpisodeWithMissingParentIdentity() {
        let series = MediaItem(id: "series", name: "Earlier Series", type: "Series")
        var linked = MediaItem(id: "linked", name: "Linked", type: "Episode")
        linked.seriesID = "series"
        let missing = MediaItem(id: "missing", name: "Missing Parent", type: "Episode")
        let projected = LibraryListsClient.collapsedDiscoveredPlaylistEpisodes([series, linked, missing, series])
        XCTAssertEqual(projected, [series, missing])
    }

    func testPlaylistEpisodePreferenceDefaultsOffAndPersistsIndependentlyOfCollectionsAndPeer() {
        var layout = HomeLayout()
        layout.setPlaylistRowOptions(.init(sort: .items(.dateAdded), descending: true), accountID: "active")
        let older = HomeLayout(data: layout.data)
        XCTAssertFalse(older.showsDiscoveredPlaylistEpisodes(accountID: "active"))
        layout.setShowsDiscoveredPlaylistEpisodes(true, accountID: "active")
        let restored = HomeLayout(data: layout.data)
        XCTAssertTrue(restored.showsDiscoveredPlaylistEpisodes(accountID: "active"))
        XCTAssertFalse(restored.showsDiscoveredCollectionEpisodes(accountID: "active"))
        XCTAssertFalse(restored.showsDiscoveredPlaylistEpisodes(accountID: "peer"))
        XCTAssertEqual(restored.playlistRowOptions(accountID: "active").sort.sortBy, "DateCreated,SortName")
        XCTAssertEqual(restored.playlistRowOptions(accountID: "active").sortOrder, "Descending")
    }

    func testDiscoveredCollectionEpisodePreferenceDefaultsOffAndPersistsForTheExactViewer() {
        var layout = HomeLayout()
        layout.setCollectionRowOptions(.init(sort: .items(.dateAdded), descending: true), accountID: "active")
        XCTAssertFalse(HomeLayout(data: layout.data).showsDiscoveredCollectionEpisodes(accountID: "active"))
        layout.setShowsDiscoveredCollectionEpisodes(true, accountID: "active")
        let restored = HomeLayout(data: layout.data)
        XCTAssertTrue(restored.showsDiscoveredCollectionEpisodes(accountID: "active"))
        XCTAssertFalse(restored.showsDiscoveredCollectionEpisodes(accountID: "peer"))
        XCTAssertEqual(restored.collectionRowOptions(accountID: "active").sort.sortBy, "DateCreated,SortName")
    }

    func testDiscoveredCollectionExpansionKeepsDirectItemsAndFallsBackForEmptyOrDeniedSeries() async throws {
        func item(_ id: String, type: String, series: String? = nil, season: Int? = nil, number: Int? = nil) -> MediaItem {
            var item = MediaItem(id: id, name: id, type: type)
            item.seriesID = series
            item.parentIndexNumber = season
            item.indexNumber = number
            return item
        }
        let members = [
            item("movie", type: "Movie"), item("expanded", type: "Series"),
            item("ordinary", type: "Episode", series: "expanded", season: 1, number: 3),
            item("empty", type: "Series"), item("denied", type: "Series"),
        ]
        var reads: [String] = []
        let expanded = try await LibraryListsClient.expandedDiscoveredCollectionMembers(members) { id in
            reads.append(id)
            switch id {
            case "expanded":
                return [
                    item("special", type: "Episode", series: id, season: 0, number: 1),
                    item("second-season", type: "Episode", series: id, season: 2, number: 1),
                    item("outside", type: "Episode", series: "other", season: 1, number: 1),
                    members[2],
                    item("second-episode", type: "Episode", series: id, season: 1, number: 2),
                    item("first-episode", type: "Episode", series: id, season: 1, number: 1),
                ]
            case "empty": return []
            default: throw MediaServerError.http(403)
            }
        }
        XCTAssertEqual(reads, ["expanded", "empty", "denied"])
        XCTAssertEqual(expanded.map(\.id), [
            "movie", "first-episode", "second-episode", "second-season", "special", "ordinary", "empty", "denied",
        ])
    }

    func testDiscoveredCollectionExpansionUsesOneBoundedAuthorizedSeriesRequestAndStopsWhenShelfIsFull() async throws {
        let server = MediaServer(session: ServerSession(baseURL: URL(string: "https://fixture.test/prefix")!,
            serverName: "Fixture", kind: .jellyfin, userID: "selected-viewer", userName: "Viewer",
            token: "fixture-collection-episode-token", deviceID: "fixture-device"))
        let request = try LibraryListsClient(server: server).jellyfinDiscoveredCollectionEpisodesRequest("collection-series")
        XCTAssertEqual(request.httpMethod, "GET")
        let url = try XCTUnwrap(request.url)
        XCTAssertEqual(url.path, "/prefix/Shows/collection-series/Episodes")
        let query = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        XCTAssertEqual(query.first { $0.name == "UserId" }?.value, "selected-viewer")
        XCTAssertEqual(query.first { $0.name == "Limit" }?.value, "100")
        let movies = (0..<18).map { MediaItem(id: "movie-\($0)", name: "\($0)", type: "Movie") }
        let series = MediaItem(id: "series", name: "Series", type: "Series")
        let expanded = try await LibraryListsClient.expandedDiscoveredCollectionMembers(movies + [series]) { _ in
            XCTFail("A full native shelf must not request a later series.")
            return []
        }
        XCTAssertEqual(expanded.map(\.id), movies.map(\.id))
    }

    func testCancelledDiscoveredCollectionExpansionCannotPublishFallbackAfterAnInFlightRead() async throws {
        let series = MediaItem(id: "series", name: "Series", type: "Series")
        let load = Task {
            try await LibraryListsClient.expandedDiscoveredCollectionMembers([series]) { _ in
                withUnsafeCurrentTask { $0?.cancel() }
                throw MediaServerError.http(403)
            }
        }
        do {
            _ = try await load.value
            XCTFail("A retired expanded collection load must not return a fallback card.")
        } catch is CancellationError {
            // Home discards a cancelled load after the viewer or episode option changes.
        }
    }

    func testCollectionRowSortDefaultsAndPersistsPerViewer() {
        var layout = HomeLayout()
        XCTAssertEqual(layout.collectionRowOptions(accountID: "other").sort, .playlistOrder)
        XCTAssertEqual(layout.collectionRowOptions(accountID: "other").sortOrder, "Ascending")
        layout.setCollectionRowOptions(.init(sort: .items(.dateAdded), descending: true), accountID: "active")
        let restored = HomeLayout(data: layout.data)
        XCTAssertEqual(restored.collectionRowOptions(accountID: "active").sort.sortBy, "DateCreated,SortName")
        XCTAssertEqual(restored.collectionRowOptions(accountID: "active").sortOrder, "Descending")
        XCTAssertEqual(restored.collectionRowOptions(accountID: "other"), HomeLibraryListRowOptions())
    }
}

@MainActor
final class JellyfinTVHomeMediaBarFixtureTests: XCTestCase {
    func testSeedStockJellyfinHiddenHomePagingViewer() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_TV_HIDDEN_PAGING_URL"].flatMap(URL.init(string:)),
              address.host == "127.0.0.1", let username = environment["MOONFIN_TV_HIDDEN_PAGING_USERNAME"],
              let password = environment["MOONFIN_TV_HIDDEN_PAGING_PASSWORD"],
              let fixture = environment["MOONFIN_TV_HIDDEN_PAGING_STOCK"] else {
            throw XCTSkip("Seed only the ordinary stock hidden Home paging viewer.")
        }
        struct Stock: Decodable {
            struct EditOrder: Decodable {
                let libraryIDs: [String]
                let pinnedLibraryID: String
            }
            struct Collection: Decodable {
                let title: String
                let targetTitle: String?
                let retained: String
                let added: String
                let peer: String
                let peerName: String
            }
            struct SortFixture: Decodable { let titleOrder: [String] }
            let editCollection: Collection?
            struct Playlists: Decodable {
                let manual: String
                let manualTitle: String
                let selected: String
                let peer: String
                let peerName: String
                struct Ordering: Decodable { let defaultOrder: [String] }
                struct AggregateSort: Decodable { let alpha: [String] }
                let ordering: Ordering?
                let aggregateSort: AggregateSort?
                struct Episodes: Decodable { let series: String }
                let episodes: Episodes?
            }
            let editPlaylists: Playlists?
            let collectionSort: SortFixture?
            struct MemberFixture: Decodable { let series: String }
            let collectionMembers: MemberFixture?
            let viewer: String
            let hidden: Set<String>
            let standalone: Bool
            let editOrder: EditOrder?
        }
        let stock = try JSONDecoder().decode(Stock.self, from: Data(fixture.utf8))
        let viewer = try await MediaServer.signIn(baseURL: address, kind: .jellyfin, username: username,
                                                  password: password, deviceID: "moonfin-stock-hidden-paging-tv")
        XCTAssertEqual(viewer.userID, stock.viewer)
        let defaults = UserDefaults.standard
        defaults.set(true, forKey: "finishedWelcome")
        defaults.set(false, forKey: "alwaysAuthenticateSavedProfiles")
        defaults.set(false, forKey: "mergeOpenServerLibraries")
        var bar = NativeMediaBarPreferences(data: Data())
        bar.set(.off, for: viewer.accountID)
        defaults.set(bar.data, forKey: NativeMediaBarPreferences.storageKey)
        var layout = HomeLayout()
        layout.setEnabled(false, row: HomeLayout.pinnedLibraries, accountID: viewer.accountID)
        layout.setMergesContinueWatchingAndNextUp(!stock.standalone, accountID: viewer.accountID)
        if let order = stock.editOrder {
            layout.setPinned(true, libraryID: order.pinnedLibraryID, accountID: viewer.accountID)
            let defaults = [HomeLayout.resume, HomeLayout.pinnedLibraries, HomeLayout.nextUp, HomeLayout.latest]
            layout.move(row: HomeLayout.resume, aheadOf: HomeLayout.pinnedLibraries, defaults: defaults, accountID: viewer.accountID)
            for row in [HomeLayout.featured, HomeLayout.latest, HomeLayout.rewatch]
                + order.libraryIDs.map(HomeLayout.latestInLibrary) {
                layout.setEnabled(false, row: row, accountID: viewer.accountID)
            }
        }
        var peer: ServerSession?
        if let collection = stock.editCollection {
            let second = try await MediaServer.signIn(baseURL: address, kind: .jellyfin, username: collection.peerName,
                                                      password: XCTUnwrap(environment["MOONFIN_TV_HIDDEN_PAGING_PEER_PASSWORD"]),
                                                      deviceID: "moonfin-stock-hidden-paging-tv")
            XCTAssertEqual(second.userID, collection.peer)
            XCTAssertNotEqual(viewer.accountID, second.accountID)
            layout.saveCustomRow(.init(source: .collection(collection.retained), title: collection.title), accountID: viewer.accountID)
            let targetTitle = collection.targetTitle ?? collection.title
            layout.saveCustomRow(.init(source: .collection(collection.added), title: targetTitle), accountID: second.accountID)
            if stock.collectionSort != nil || stock.collectionMembers != nil {
                let discovered = HomeCustomRow(source: .discoveredCollection(collection.added), title: targetTitle)
                layout.setDiscoversCollectionRows(true, accountID: viewer.accountID)
                layout.setEnabled(true, row: discovered.id, accountID: viewer.accountID)
                if stock.collectionSort != nil {
                    layout.setEnabled(true, row: HomeSupplement.collections.id, accountID: viewer.accountID)
                    layout.setEnabled(true, row: HomeSupplement.collections.id, accountID: second.accountID)
                }
            }
            layout.setEnabled(false, row: HomeLayout.pinnedLibraries, accountID: second.accountID)
            if let order = stock.editOrder {
                for row in [HomeLayout.featured, HomeLayout.latest, HomeLayout.rewatch] + order.libraryIDs.map(HomeLayout.latestInLibrary) {
                    layout.setEnabled(false, row: row, accountID: second.accountID)
                }
            }
            peer = second
            bar.set(.off, for: second.accountID)
            defaults.set(bar.data, forKey: NativeMediaBarPreferences.storageKey)
        }
        if let playlists = stock.editPlaylists {
            let second = try await MediaServer.signIn(baseURL: address, kind: .jellyfin, username: playlists.peerName,
                                                      password: XCTUnwrap(environment["MOONFIN_TV_HIDDEN_PAGING_PEER_PASSWORD"]),
                                                      deviceID: "moonfin-stock-hidden-paging-tv")
            XCTAssertEqual(second.userID, playlists.peer)
            XCTAssertNotEqual(viewer.accountID, second.accountID)
            layout.saveCustomRow(.init(source: .playlist(playlists.manual), title: playlists.manualTitle),
                                 accountID: viewer.accountID)
            if playlists.ordering != nil || playlists.aggregateSort != nil || playlists.episodes != nil {
                layout.setDiscoversPlaylistRows(true, accountID: viewer.accountID)
                let row = HomeCustomRow(source: .discoveredPlaylist(playlists.selected), title: "Evening Queue")
                layout.setEnabled(true, row: row.id, accountID: viewer.accountID)
            }
            if playlists.ordering != nil || playlists.episodes != nil {
                layout.setDiscoversPlaylistRows(true, accountID: second.accountID)
            }
            if playlists.aggregateSort != nil {
                layout.setEnabled(true, row: HomeSupplement.playlists.id, accountID: viewer.accountID)
                layout.setEnabled(true, row: HomeSupplement.playlists.id, accountID: second.accountID)
                layout.setEnabled(true, row: HomeSupplement.collections.id, accountID: viewer.accountID)
            }
            layout.setEnabled(false, row: HomeLayout.pinnedLibraries, accountID: second.accountID)
            if let order = stock.editOrder {
                for row in [HomeLayout.featured, HomeLayout.latest, HomeLayout.rewatch] + order.libraryIDs.map(HomeLayout.latestInLibrary) {
                    layout.setEnabled(false, row: row, accountID: second.accountID)
                }
            }
            peer = second
            bar.set(.off, for: second.accountID)
            defaults.set(bar.data, forKey: NativeMediaBarPreferences.storageKey)
        }
        defaults.set(layout.data, forKey: HomeLayout.storageKey)
        defaults.set(try JSONEncoder().encode([viewer.accountID: stock.hidden]), forKey: "hiddenHomeTitles")
        let accounts = Accounts(demo: false, defaults: defaults)
        if let peer {
            for saved in accounts.saved where saved.baseURL.host == "127.0.0.1" && [viewer.userName, peer.userName].contains(saved.userName) {
                accounts.remove(saved)
            }
            try accounts.add(peer)
        }
        try accounts.add(viewer)
        accounts.setStartupBehavior(.useThisProfile)
        XCTAssertEqual(accounts.active, viewer)
    }

    func testSeedStockJellyfinHomeNextUpHideViewers() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_TV_NEXT_UP_HIDE_URL"].flatMap(URL.init(string:)),
              address.host == "127.0.0.1", let fixture = environment["MOONFIN_TV_NEXT_UP_HIDE_STOCK"] else {
            throw XCTSkip("Seed only the two ordinary stock Jellyfin Next Up Hide viewers.")
        }
        struct Stock: Decodable {
            let viewer: String
            let otherViewer: String
            let combined: Bool
            let legacyHiddenSeries: String?
            let detailStyle: NativeDetailStyle?
        }
        func signIn(_ role: String) async throws -> ServerSession {
            let prefix = "MOONFIN_TV_NEXT_UP_HIDE_\(role)"
            let username = try XCTUnwrap(environment[prefix + "USERNAME"])
            let password = try XCTUnwrap(environment[prefix + "PASSWORD"])
            return try await MediaServer.signIn(baseURL: address, kind: .jellyfin, username: username,
                                                password: password, deviceID: "moonfin-stock-next-up-hide-tv")
        }
        let stock = try JSONDecoder().decode(Stock.self, from: Data(fixture.utf8))
        let active = try await signIn("")
        let other = try await signIn("OTHER_")
        XCTAssertEqual(active.userID, stock.viewer)
        XCTAssertEqual(other.userID, stock.otherViewer)
        XCTAssertNotEqual(active.accountID, other.accountID)
        let defaults = UserDefaults.standard
        defaults.set(true, forKey: "finishedWelcome")
        defaults.set(false, forKey: "alwaysAuthenticateSavedProfiles")
        defaults.set(false, forKey: "mergeOpenServerLibraries")
        var bar = NativeMediaBarPreferences(data: Data())
        var layout = HomeLayout()
        for viewer in [active, other] {
            bar.set(.off, for: viewer.accountID)
            layout.setEnabled(false, row: HomeLayout.pinnedLibraries, accountID: viewer.accountID)
            layout.setMergesContinueWatchingAndNextUp(stock.combined, accountID: viewer.accountID)
        }
        defaults.set(bar.data, forKey: NativeMediaBarPreferences.storageKey)
        defaults.set(layout.data, forKey: HomeLayout.storageKey)
        if let detailStyle = stock.detailStyle {
            var preferences = NativeDetailStylePreferences(data: defaults.data(forKey: NativeDetailStylePreferences.storageKey) ?? Data())
            preferences.set(detailStyle, for: active.accountID)
            defaults.set(preferences.data, forKey: NativeDetailStylePreferences.storageKey)
        }
        let legacy = stock.legacyHiddenSeries.map { [active.accountID: Set(["series:\($0)"])] } ?? [:]
        defaults.set(try JSONEncoder().encode(legacy), forKey: HomeVisibility.storageKey)
        let accounts = Accounts(demo: false, defaults: defaults)
        let fixtureViewers = Set([active.userName, other.userName])
        for saved in accounts.saved where saved.baseURL.host == "127.0.0.1" && fixtureViewers.contains(saved.userName) {
            accounts.remove(saved)
        }
        try accounts.add(other)
        try accounts.add(active)
        accounts.setStartupBehavior(.useThisProfile)
        XCTAssertEqual(accounts.active, active)
    }

    func testSeedStockJellyfinHomeHideViewer() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_TV_HOME_HIDE_URL"].flatMap(URL.init(string:)),
              address.host == "127.0.0.1", let username = environment["MOONFIN_TV_HOME_HIDE_USERNAME"],
              let password = environment["MOONFIN_TV_HOME_HIDE_PASSWORD"],
              let viewerID = environment["MOONFIN_TV_HOME_HIDE_VIEWER"] else {
            throw XCTSkip("Seed only the disposable stock Jellyfin Home Hide viewer.")
        }
        let viewer = try await MediaServer.signIn(baseURL: address, kind: .jellyfin, username: username,
                                                  password: password, deviceID: "moonfin-stock-home-hide-tv")
        XCTAssertEqual(viewer.userID, viewerID)
        let defaults = UserDefaults.standard
        defaults.set(true, forKey: "finishedWelcome")
        defaults.set(false, forKey: "alwaysAuthenticateSavedProfiles")
        defaults.set(false, forKey: "mergeOpenServerLibraries")
        defaults.set(true, forKey: "resumePlayback")
        defaults.removeObject(forKey: PlaybackRewindPreferences.resumeStorageKey)
        defaults.removeObject(forKey: "hiddenHomeTitles")
        var bar = NativeMediaBarPreferences(data: Data())
        bar.set(.off, for: viewer.accountID)
        defaults.set(bar.data, forKey: NativeMediaBarPreferences.storageKey)
        var layout = HomeLayout()
        layout.setEnabled(false, row: HomeLayout.pinnedLibraries, accountID: viewer.accountID)
        defaults.set(layout.data, forKey: HomeLayout.storageKey)
        let accounts = Accounts(demo: false, defaults: defaults)
        try accounts.add(viewer)
        accounts.setStartupBehavior(.useThisProfile)
        XCTAssertEqual(accounts.active, viewer)
    }

    func testSeedStockJellyfinFavoriteRowViewers() async throws {
        let environment = ProcessInfo.processInfo.environment
        let prefix = "MOONFIN_TV_FAVORITE_ROWS_"
        guard let address = environment[prefix + "URL"].flatMap(URL.init(string:)), address.host == "127.0.0.1",
              let fixture = environment[prefix + "STOCK"] else {
            throw XCTSkip("Seed only the disposable stock Jellyfin Favorites row viewers.")
        }
        struct Stock: Decodable {
            let viewer: String
            let peer: String
            let username: String
            let peerName: String
            let genre: String
            let peerGenre: String
            let hiddenLibraries: [String]
            let orders: [String: [String: [String]]]?
            let pages: [String: [String: [String]]]?
            let episodes: FavoriteSeedItem?
            let removal: FavoriteRemoval?
            let people: FavoriteSeedItem?
            let musicVideos: FavoriteSeedItem?
            let artists: FavoriteSeedItem?
            let albums: FavoriteSeedItem?
            let songs: FavoriteSeedItem?

            struct FavoriteSeedItem: Decodable { let target: String }
            struct FavoriteRemoval: Decodable { let type: String }
        }
        let stock = try JSONDecoder().decode(Stock.self, from: Data(fixture.utf8))
        func signIn(_ name: String, passwordKey: String, expectedID: String) async throws -> ServerSession {
            let session = try await MediaServer.signIn(baseURL: address, kind: .jellyfin, username: name,
                                                       password: try XCTUnwrap(environment[prefix + passwordKey]),
                                                       deviceID: "moonfin-stock-favorite-rows-tv")
            XCTAssertEqual(session.userID, expectedID)
            return session
        }
        let viewer = try await signIn(stock.username, passwordKey: "PASSWORD", expectedID: stock.viewer)
        let peer = try await signIn(stock.peerName, passwordKey: "PEER_PASSWORD", expectedID: stock.peer)
        let defaults = UserDefaults.standard
        defaults.set(true, forKey: "finishedWelcome")
        defaults.set(false, forKey: "alwaysAuthenticateSavedProfiles")
        defaults.set(false, forKey: "mergeOpenServerLibraries")
        defaults.set(true, forKey: "resumePlayback")
        defaults.removeObject(forKey: PlaybackRewindPreferences.resumeStorageKey)
        var bar = NativeMediaBarPreferences(data: Data())
        var layout = HomeLayout()
        for (session, genre) in [(viewer, stock.genre), (peer, stock.peerGenre)] {
            bar.set(.off, for: session.accountID)
            for row in [HomeLayout.featured, HomeLayout.pinnedLibraries, HomeLayout.latest, HomeLayout.nextUp,
                        HomeLayout.recentlyReleased, HomeLayout.rewatch, HomeLayout.resume]
                + stock.hiddenLibraries.map(HomeLayout.latestInLibrary) {
                layout.setEnabled(false, row: row, accountID: session.accountID)
            }
            layout.setDiscoversGenreRows(true, accountID: session.accountID)
            layout.setEnabled(true, row: "home-discovered-genre:\(genre.lowercased())", accountID: session.accountID)
            layout.setGenreOptions(.init(scope: .movies), accountID: session.accountID)
            if stock.episodes != nil || stock.people != nil || stock.musicVideos != nil || stock.artists != nil || stock.albums != nil || stock.songs != nil || stock.orders != nil || stock.pages != nil {
                layout.setDisplaysFavoriteRows(true, accountID: session.accountID)
                layout.setEnabled(true, row: HomeSupplement.favoriteMovies.id, accountID: session.accountID)
                layout.setEnabled(true, row: HomeSupplement.favoriteShows.id, accountID: session.accountID)
                let anchor = "home-discovered-genre:\(genre.lowercased())"
                let rowOrder = [anchor, HomeSupplement.favoriteMovies.id, HomeSupplement.favoriteShows.id]
                layout.move(row: anchor, aheadOf: HomeSupplement.favoriteMovies.id, defaults: rowOrder, accountID: session.accountID)
                let isActor = session.accountID == viewer.accountID
                if stock.removal?.type == "Episode" {
                    let row = HomeSupplement.favoriteEpisodes.id
                    layout.setEnabled(true, row: row, accountID: session.accountID)
                    layout.move(row: row, after: HomeSupplement.favoriteShows.id, defaults: rowOrder + [row],
                                accountID: session.accountID)
                    if isActor { layout.setFavoriteRowOptions(.init(sort: .dateAdded), accountID: session.accountID) }
                } else if stock.albums != nil || stock.songs != nil {
                    let row = stock.songs == nil ? HomeSupplement.favoriteAlbums.id : HomeSupplement.favoriteSongs.id
                    layout.setEnabled(true, row: row, accountID: session.accountID)
                    layout.move(row: row, after: HomeSupplement.favoriteShows.id, defaults: rowOrder + [row],
                                accountID: session.accountID)
                    if isActor { layout.setFavoriteRowOptions(.init(descending: true), accountID: session.accountID) }
                } else if stock.episodes != nil || stock.people != nil || stock.musicVideos != nil || stock.artists != nil {
                    layout.setDisplaysFavoriteRows(!isActor, accountID: session.accountID)
                    if isActor && stock.artists != nil {
                        layout.setFavoriteRowOptions(.init(descending: true), accountID: session.accountID)
                    } else if isActor && (stock.episodes != nil || stock.musicVideos != nil) {
                        layout.setFavoriteRowOptions(.init(sort: .dateAdded), accountID: session.accountID)
                    } else if !isActor {
                        let row = if stock.episodes != nil {
                            "supplement:favoriteEpisodes"
                        } else if stock.people != nil {
                            "supplement:favoritePeople"
                        } else if stock.musicVideos != nil {
                            "supplement:favoriteMusicVideos"
                        } else {
                            "supplement:favoriteArtists"
                        }
                        layout.setEnabled(true, row: row, accountID: session.accountID)
                        layout.move(row: row, after: HomeSupplement.favoriteShows.id, defaults: rowOrder + [row],
                                    accountID: session.accountID)
                    }
                }
            }
        }
        defaults.set(bar.data, forKey: NativeMediaBarPreferences.storageKey)
        defaults.set(layout.data, forKey: HomeLayout.storageKey)
        let accounts = Accounts(demo: false, defaults: defaults)
        let names = Set([viewer.userName, peer.userName])
        for saved in accounts.saved where saved.baseURL.host == "127.0.0.1" && names.contains(saved.userName) {
            accounts.remove(saved)
        }
        try accounts.add(peer)
        try accounts.add(viewer)
        accounts.setStartupBehavior(.useThisProfile)
        XCTAssertEqual(accounts.active, viewer)
    }

    func testSeedStockJellyfinStudioRowViewers() async throws {
        let environment = ProcessInfo.processInfo.environment
        let prefix = "MOONFIN_TV_STUDIO_ROW_"
        guard let address = environment[prefix + "URL"].flatMap(URL.init(string:)), address.host == "127.0.0.1",
              let fixture = environment[prefix + "STOCK"] else {
            throw XCTSkip("Seed only the disposable stock Jellyfin Studio row viewers.")
        }
        struct Stock: Decodable {
            struct Studio: Decodable { let id: String }
            let viewer: String
            let peer: String
            let username: String
            let peerName: String
            let genre: String
            let peerGenre: String
            let selected: [Studio]
            let hiddenLibraries: [String]
        }
        let stock = try JSONDecoder().decode(Stock.self, from: Data(fixture.utf8))
        func signIn(_ name: String, passwordKey: String, expectedID: String) async throws -> ServerSession {
            let session = try await MediaServer.signIn(baseURL: address, kind: .jellyfin, username: name,
                                                       password: try XCTUnwrap(environment[prefix + passwordKey]),
                                                       deviceID: "moonfin-stock-studio-row-tv")
            XCTAssertEqual(session.userID, expectedID)
            return session
        }
        let viewer = try await signIn(stock.username, passwordKey: "PASSWORD", expectedID: stock.viewer)
        let peer = try await signIn(stock.peerName, passwordKey: "PEER_PASSWORD", expectedID: stock.peer)
        let defaults = UserDefaults.standard
        defaults.set(true, forKey: "finishedWelcome")
        defaults.set(false, forKey: "alwaysAuthenticateSavedProfiles")
        defaults.set(false, forKey: "mergeOpenServerLibraries")
        defaults.set(true, forKey: "resumePlayback")
        defaults.removeObject(forKey: PlaybackRewindPreferences.resumeStorageKey)
        var bar = NativeMediaBarPreferences(data: Data())
        var layout = HomeLayout()
        let genreRow = "home-discovered-genre:\(stock.genre.lowercased())"
        for session in [viewer, peer] {
            bar.set(.off, for: session.accountID)
            for row in [HomeLayout.featured, HomeLayout.pinnedLibraries, HomeLayout.latest,
                        HomeLayout.recentlyReleased, HomeLayout.rewatch, HomeLayout.resume]
                + stock.hiddenLibraries.map(HomeLayout.latestInLibrary) {
                layout.setEnabled(false, row: row, accountID: session.accountID)
            }
        }
        layout.setDiscoversGenreRows(true, accountID: viewer.accountID)
        layout.setEnabled(true, row: genreRow, accountID: viewer.accountID)
        layout.setGenreOptions(.init(scope: .movies), accountID: viewer.accountID)
        layout.setDiscoversGenreRows(true, accountID: peer.accountID)
        layout.setEnabled(true, row: "home-discovered-genre:\(stock.peerGenre.lowercased())", accountID: peer.accountID)
        layout.setGenreOptions(.init(scope: .movies), accountID: peer.accountID)
        layout.setEnabled(true, row: HomeLayout.studios, accountID: viewer.accountID)
        layout.move(row: HomeLayout.studios, after: genreRow, defaults: [HomeLayout.nextUp, genreRow, HomeLayout.studios],
                    accountID: viewer.accountID)
        let selected = Set(stock.selected.map { HomeStudioShelf.Selection(accountID: viewer.accountID, studioID: $0.id) })
        layout.setStudioOptions(.init(sort: .name, descending: true, selected: selected), accountID: viewer.accountID)
        defaults.set(bar.data, forKey: NativeMediaBarPreferences.storageKey)
        defaults.set(layout.data, forKey: HomeLayout.storageKey)
        let accounts = Accounts(demo: false, defaults: defaults)
        let names = Set([viewer.userName, peer.userName])
        for saved in accounts.saved where saved.baseURL.host == "127.0.0.1" && names.contains(saved.userName) {
            accounts.remove(saved)
        }
        try accounts.add(peer)
        try accounts.add(viewer)
        accounts.setStartupBehavior(.useThisProfile)
        XCTAssertEqual(accounts.active, viewer)
    }

    func testSeedStockJellyfinGenreShelfViewers() async throws {
        let environment = ProcessInfo.processInfo.environment
        let prefix = "MOONFIN_TV_GENRE_SHELF_"
        guard let address = environment[prefix + "URL"].flatMap(URL.init(string:)), address.host == "127.0.0.1",
              let fixture = environment[prefix + "STOCK"] else {
            throw XCTSkip("Seed only the disposable stock Jellyfin Genre shelf viewers.")
        }
        struct Stock: Decodable {
            let viewer: String
            let peer: String
            let username: String
            let peerName: String
            let genre: String
            let manualLibrary: String
            let hiddenLibraries: [String]
            let orders: [String: [String]]?
            let pages: [String: [String]]?
        }
        let stock = try JSONDecoder().decode(Stock.self, from: Data(fixture.utf8))
        func signIn(_ name: String, passwordKey: String, expectedID: String) async throws -> ServerSession {
            let session = try await MediaServer.signIn(baseURL: address, kind: .jellyfin, username: name,
                                                       password: try XCTUnwrap(environment[prefix + passwordKey]),
                                                       deviceID: "moonfin-stock-genre-shelves-tv")
            XCTAssertEqual(session.userID, expectedID)
            return session
        }
        let viewer = try await signIn(stock.username, passwordKey: "PASSWORD", expectedID: stock.viewer)
        let peer = try await signIn(stock.peerName, passwordKey: "PEER_PASSWORD", expectedID: stock.peer)
        let defaults = UserDefaults.standard
        defaults.set(true, forKey: "finishedWelcome")
        defaults.set(false, forKey: "alwaysAuthenticateSavedProfiles")
        defaults.set(false, forKey: "mergeOpenServerLibraries")
        defaults.set(true, forKey: "resumePlayback")
        defaults.removeObject(forKey: PlaybackRewindPreferences.resumeStorageKey)
        var bar = NativeMediaBarPreferences(data: Data())
        var layout = HomeLayout()
        for session in [viewer, peer] {
            bar.set(.off, for: session.accountID)
            for row in [HomeLayout.featured, HomeLayout.pinnedLibraries, HomeLayout.latest,
                        HomeLayout.recentlyReleased, HomeLayout.rewatch, HomeLayout.resume, HomeLayout.nextUp]
                + stock.hiddenLibraries.map(HomeLayout.latestInLibrary) {
                layout.setEnabled(false, row: row, accountID: session.accountID)
            }
            if stock.orders != nil {
                layout.setDiscoversGenreRows(true, accountID: session.accountID)
                layout.setEnabled(true, row: HomeLayout.genres, accountID: session.accountID)
                layout.setEnabled(true, row: "home-discovered-genre:\(stock.genre.lowercased())", accountID: session.accountID)
            }
            if stock.pages != nil && session == viewer {
                layout.setDiscoversGenreRows(true, accountID: session.accountID)
                layout.setEnabled(true, row: "home-discovered-genre:\(stock.genre.lowercased())", accountID: session.accountID)
                layout.setGenreOptions(.init(scope: .movies), accountID: session.accountID)
            }
        }
        layout.saveCustomRow(
            .init(source: .genre(libraryID: stock.manualLibrary, genreID: stock.genre, scope: .movies),
                  title: "Manual Harbor Shelf"), accountID: viewer.accountID
        )
        defaults.set(bar.data, forKey: NativeMediaBarPreferences.storageKey)
        defaults.set(layout.data, forKey: HomeLayout.storageKey)
        let accounts = Accounts(demo: false, defaults: defaults)
        let names = Set([viewer.userName, peer.userName])
        for saved in accounts.saved where saved.baseURL.host == "127.0.0.1" && names.contains(saved.userName) {
            accounts.remove(saved)
        }
        try accounts.add(peer)
        try accounts.add(viewer)
        accounts.setStartupBehavior(.useThisProfile)
        XCTAssertEqual(accounts.active, viewer)
    }

    func testSeedStockJellyfinTVHomeRefreshViewer() async throws {
        let environment = ProcessInfo.processInfo.environment
        let prefix = "MOONFIN_TV_HOME_REFRESH_"
        guard let data = environment[prefix + "STOCK"]?.data(using: .utf8),
              let endpoint = environment[prefix + "URL"].flatMap(URL.init(string:)), endpoint.host == "127.0.0.1",
              let password = environment[prefix + "PASSWORD"] else {
            throw XCTSkip("Seed only the disposable stock Jellyfin TV Home Refresh viewer.")
        }
        struct Stock: Decodable {
            let viewer: String
            let username: String
            let library: String
        }
        let stock = try JSONDecoder().decode(Stock.self, from: data)
        let defaults = UserDefaults.standard
        defaults.set(true, forKey: "finishedWelcome")
        defaults.set(false, forKey: "alwaysAuthenticateSavedProfiles")
        defaults.set(false, forKey: "mergeOpenServerLibraries")
        defaults.set(true, forKey: "resumePlayback")
        defaults.removeObject(forKey: PlaybackRewindPreferences.resumeStorageKey)
        let accounts = Accounts(demo: false, defaults: defaults)
        let viewer = try await MediaServer.signIn(baseURL: endpoint, kind: .jellyfin, username: stock.username,
                                                  password: password, deviceID: accounts.deviceID)
        XCTAssertEqual(viewer.userID, stock.viewer)
        for saved in accounts.saved where saved.baseURL.host == "127.0.0.1" && saved.userName == viewer.userName {
            accounts.remove(saved)
        }
        try accounts.add(viewer)
        accounts.setStartupBehavior(.useThisProfile)
        XCTAssertEqual(accounts.active, viewer)
        var bar = NativeMediaBarPreferences(data: Data())
        bar.set(.off, for: viewer.accountID)
        defaults.set(bar.data, forKey: NativeMediaBarPreferences.storageKey)
        var layout = HomeLayout()
        for row in [HomeLayout.featured, HomeLayout.pinnedLibraries, HomeLayout.nextUp, HomeLayout.recentlyReleased,
                    HomeLayout.rewatch, HomeLayout.latestInLibrary(stock.library)] {
            layout.setEnabled(false, row: row, accountID: viewer.accountID)
        }
        layout.move(row: HomeLayout.latest, after: HomeLayout.resume, defaults: [HomeLayout.resume, HomeLayout.latest],
                    accountID: viewer.accountID)
        defaults.set(layout.data, forKey: HomeLayout.storageKey)
    }

    func testSeedStockJellyfinLatestSeeAllViewer() async throws {
        let environment = ProcessInfo.processInfo.environment
        let prefix = "MOONFIN_TV_LATEST_SEE_ALL_"
        guard let data = environment[prefix + "STOCK"]?.data(using: .utf8),
              let endpoint = environment[prefix + "URL"].flatMap(URL.init(string:)), endpoint.host == "127.0.0.1",
              let password = environment[prefix + "PASSWORD"] else {
            throw XCTSkip("Seed only the disposable stock Jellyfin Latest shelf viewer.")
        }
        struct Library: Decodable { let id: String }
        struct Stock: Decodable {
            struct Favorite: Decodable {
                let mode: String
                let peerViewer: String
                let peerUsername: String
            }
            let favorite: Favorite?
            let viewer: String
            let username: String
            let library: [String: Library]
        }
        let stock = try JSONDecoder().decode(Stock.self, from: data)
        let defaults = UserDefaults.standard
        defaults.set(true, forKey: "finishedWelcome")
        defaults.set(false, forKey: "alwaysAuthenticateSavedProfiles")
        defaults.set(stock.favorite?.mode == "merged", forKey: "mergeOpenServerLibraries")
        defaults.set(true, forKey: "resumePlayback")
        defaults.removeObject(forKey: PlaybackRewindPreferences.resumeStorageKey)
        let accounts = Accounts(demo: false, defaults: defaults)
        let viewer = try await MediaServer.signIn(baseURL: endpoint, kind: .jellyfin, username: stock.username,
                                                  password: password, deviceID: accounts.deviceID)
        XCTAssertEqual(viewer.userID, stock.viewer)
        let peer: ServerSession?
        if let favorite = stock.favorite {
            let address = try XCTUnwrap(environment[prefix + "PEER_URL"].flatMap(URL.init(string:)))
            XCTAssertEqual(address.host, "127.0.0.1")
            XCTAssertNotEqual(address.port, endpoint.port)
            peer = try await MediaServer.signIn(baseURL: address, kind: .jellyfin, username: favorite.peerUsername,
                                               password: try XCTUnwrap(environment[prefix + "PEER_PASSWORD"]),
                                               deviceID: accounts.deviceID)
            XCTAssertEqual(peer?.userID, favorite.peerViewer)
        } else {
            peer = nil
        }
        let names = Set([viewer.userName] + (peer.map { [$0.userName] } ?? []))
        for saved in accounts.saved where saved.baseURL.host == "127.0.0.1" && names.contains(saved.userName) {
            accounts.remove(saved)
        }
        if let peer { try accounts.add(peer) }
        try accounts.add(viewer)
        accounts.setStartupBehavior(.useThisProfile)
        XCTAssertEqual(accounts.active, viewer)
        var bar = NativeMediaBarPreferences(data: Data())
        bar.set(.off, for: viewer.accountID)
        if let peer { bar.set(.off, for: peer.accountID) }
        defaults.set(bar.data, forKey: NativeMediaBarPreferences.storageKey)
        var layout = HomeLayout()
        for session in [viewer] + (peer.map { [$0] } ?? []) {
            for row in [HomeLayout.featured, HomeLayout.pinnedLibraries, HomeLayout.latest, HomeLayout.resume,
                        HomeLayout.nextUp, HomeLayout.recentlyReleased, HomeLayout.rewatch] {
                layout.setEnabled(false, row: row, accountID: session.accountID)
            }
            if stock.favorite?.mode == "merged" {
                layout.setEnabled(true, row: HomeLayout.latest, accountID: session.accountID)
            }
        }
        let movies = HomeLayout.latestInLibrary(try XCTUnwrap(stock.library["movies"]).id)
        let shows = HomeLayout.latestInLibrary(try XCTUnwrap(stock.library["shows"]).id)
        layout.move(row: shows, after: movies, defaults: [movies, shows], accountID: viewer.accountID)
        defaults.set(layout.data, forKey: HomeLayout.storageKey)
    }

    func testSeedStockJellyfinLinkedFavoriteMovieViewers() async throws {
        let environment = ProcessInfo.processInfo.environment
        let prefix = "MOONFIN_TV_LINKED_FAVORITES_"
        guard let scenario = environment[prefix + "CASE"],
              let kind = environment[prefix + "KIND"],
              let data = environment[prefix + "STOCK"]?.data(using: .utf8) else {
            throw XCTSkip("Seed only the two disposable stock Jellyfin Favorite viewers.")
        }
        struct Profile: Decodable {
            let server: String
            let viewer: String
            let username: String
            let libraries: [String]
        }
        let profiles = try JSONDecoder().decode([String: Profile].self, from: data)
        func signIn(_ role: String) async throws -> ServerSession {
            let profile = try XCTUnwrap(profiles[role])
            let rolePrefix = prefix + role.uppercased() + "_"
            let address = try XCTUnwrap(environment[rolePrefix + "URL"].flatMap(URL.init(string:)))
            XCTAssertEqual(address.host, "127.0.0.1")
            let session = try await MediaServer.signIn(baseURL: address, kind: .jellyfin, username: profile.username,
                                                       password: try XCTUnwrap(environment[rolePrefix + "PASSWORD"]),
                                                       deviceID: "moonfin-stock-linked-favorite-movies-tv")
            XCTAssertEqual(session.userID, profile.viewer)
            XCTAssertEqual(session.serverName, profile.server)
            return session
        }
        let linked = try await signIn("linked")
        let primary = try await signIn("primary")
        let defaults = UserDefaults.standard
        defaults.set(true, forKey: "finishedWelcome")
        defaults.set(false, forKey: "alwaysAuthenticateSavedProfiles")
        defaults.set(scenario == "linked", forKey: "mergeOpenServerLibraries")
        defaults.set(true, forKey: "resumePlayback")
        defaults.removeObject(forKey: PlaybackRewindPreferences.resumeStorageKey)
        var bar = NativeMediaBarPreferences(data: Data())
        var layout = HomeLayout()
        for (role, viewer) in [("linked", linked), ("primary", primary)] {
            let profile = try XCTUnwrap(profiles[role])
            bar.set(.off, for: viewer.accountID)
            for row in [HomeLayout.featured, HomeLayout.pinnedLibraries, HomeLayout.latest,
                        HomeLayout.recentlyReleased, HomeLayout.rewatch, HomeLayout.resume, HomeLayout.nextUp] + profile.libraries.map(HomeLayout.latestInLibrary) {
                layout.setEnabled(false, row: row, accountID: viewer.accountID)
            }
            layout.setDisplaysFavoriteRows(true, accountID: viewer.accountID)
            let movies = HomeSupplement.favoriteMovies.id
            layout.setEnabled(true, row: movies, accountID: viewer.accountID)
            if kind == "Series" || kind == "Episode" {
                let series = HomeSupplement.favoriteShows.id
                layout.setEnabled(true, row: series, accountID: viewer.accountID)
                layout.move(row: series, after: movies, defaults: [movies, series], accountID: viewer.accountID)
                if kind == "Episode" {
                    let episodes = HomeSupplement.favoriteEpisodes.id
                    layout.setEnabled(true, row: episodes, accountID: viewer.accountID)
                    layout.move(row: episodes, after: series, defaults: [movies, series, episodes], accountID: viewer.accountID)
                }
            }
            layout.setFavoriteRowOptions(.init(descending: true), accountID: viewer.accountID)
        }
        defaults.set(bar.data, forKey: NativeMediaBarPreferences.storageKey)
        defaults.set(layout.data, forKey: HomeLayout.storageKey)
        let accounts = Accounts(demo: false, defaults: defaults)
        let names = Set([linked, primary].map(\.serverName))
        for saved in accounts.saved where saved.baseURL.host == "127.0.0.1" && names.contains(saved.serverName) {
            accounts.remove(saved)
        }
        try accounts.add(linked)
        try accounts.add(primary)
        accounts.setStartupBehavior(.useThisProfile)
        XCTAssertEqual(accounts.active, primary)
    }

    func testSeedStockJellyfinLinkedCollectionViewers() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let scenario = environment["MOONFIN_TV_LINKED_COLLECTIONS_CASE"],
              let data = environment["MOONFIN_TV_LINKED_COLLECTIONS_STOCK"]?.data(using: .utf8) else {
            throw XCTSkip("Seed only the disposable stock linked Collection viewers.")
        }
        struct Profile: Decodable {
            let server: String
            let viewer: String
            let username: String
            let manual: String
            let hidden: [String]
            let hiddenLibraries: [String]
        }
        let profiles = try JSONDecoder().decode([String: Profile].self, from: data)
        func signIn(_ role: String) async throws -> ServerSession {
            let profile = try XCTUnwrap(profiles[role])
            let prefix = "MOONFIN_TV_LINKED_COLLECTIONS_\(role.uppercased())_"
            let address = try XCTUnwrap(environment[prefix + "URL"].flatMap(URL.init(string:)))
            XCTAssertEqual(address.host, "127.0.0.1")
            let viewer = try await MediaServer.signIn(baseURL: address, kind: .jellyfin, username: profile.username,
                                                      password: try XCTUnwrap(environment[prefix + "PASSWORD"]),
                                                      deviceID: "moonfin-stock-linked-collections-tv")
            XCTAssertEqual(viewer.userID, profile.viewer)
            XCTAssertEqual(viewer.serverName, profile.server)
            return viewer
        }
        let owner = try await signIn("owner")
        let origin = try await signIn("origin")
        let defaults = UserDefaults.standard
        defaults.set(true, forKey: "finishedWelcome")
        defaults.set(false, forKey: "alwaysAuthenticateSavedProfiles")
        defaults.set(scenario == "linked", forKey: "mergeOpenServerLibraries")
        defaults.set(true, forKey: "resumePlayback")
        defaults.removeObject(forKey: PlaybackRewindPreferences.resumeStorageKey)
        var bar = NativeMediaBarPreferences(data: Data())
        var layout = HomeLayout()
        var hidden: [String: [String]] = [:]
        for (role, viewer) in [("owner", owner), ("origin", origin)] {
            let profile = try XCTUnwrap(profiles[role])
            bar.set(.off, for: viewer.accountID)
            for row in [HomeLayout.featured, HomeLayout.pinnedLibraries, HomeLayout.latest,
                        HomeLayout.recentlyReleased, HomeLayout.rewatch, HomeLayout.resume, HomeLayout.nextUp]
                + profile.hiddenLibraries.map(HomeLayout.latestInLibrary) {
                layout.setEnabled(false, row: row, accountID: viewer.accountID)
            }
            layout.saveCustomRow(.init(source: .collection(profile.manual), title: "Local Manual Collection"),
                                 accountID: viewer.accountID)
            hidden[viewer.accountID] = profile.hidden
        }
        defaults.set(bar.data, forKey: NativeMediaBarPreferences.storageKey)
        defaults.set(layout.data, forKey: HomeLayout.storageKey)
        defaults.set(try JSONEncoder().encode(hidden), forKey: "hiddenHomeTitles")
        let accounts = Accounts(demo: false, defaults: defaults)
        let names = Set([owner, origin].map(\.serverName))
        for saved in accounts.saved where saved.baseURL.host == "127.0.0.1" && names.contains(saved.serverName) {
            accounts.remove(saved)
        }
        try accounts.add(origin)
        try accounts.add(owner)
        accounts.setStartupBehavior(.useThisProfile)
        XCTAssertEqual(accounts.active, owner)
    }

    func testSeedStockJellyfinLinkedLibraryViewers() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["MOONFIN_LINKED_GROUPS_KEY"] != nil else {
            throw XCTSkip("Run with the two disposable stock Jellyfin library grouping servers.")
        }
        func signIn(_ role: String) async throws -> ServerSession {
            let prefix = "MOONFIN_LINKED_GROUPS_\(role.uppercased())_"
            let address = try XCTUnwrap(environment[prefix + "URL"].flatMap(URL.init(string:)))
            XCTAssertEqual(address.host, "127.0.0.1")
            let password = try XCTUnwrap(environment[prefix + "PASSWORD"])
            let viewer = try await MediaServer.signIn(baseURL: address, kind: .jellyfin, username: "fixture-viewer",
                                                      password: password, deviceID: "moonfin-stock-linked-grouping-tv")
            XCTAssertEqual(viewer.userID, environment[prefix + "VIEWER"])
            XCTAssertEqual(viewer.serverName, role + " Group")
            return viewer
        }
        let origin = try await signIn("Origin")
        let owner = try await signIn("Owner")
        XCTAssertNotEqual(origin.accountID, owner.accountID)
        let defaults = UserDefaults.standard
        defaults.set(true, forKey: "finishedWelcome")
        defaults.set(false, forKey: "alwaysAuthenticateSavedProfiles")
        defaults.set(true, forKey: "mergeOpenServerLibraries")
        defaults.removeObject(forKey: LibraryBrowsingPreferences.storageKey)
        var bar = NativeMediaBarPreferences(data: Data())
        for viewer in [origin, owner] { bar.set(.off, for: viewer.accountID) }
        defaults.set(bar.data, forKey: NativeMediaBarPreferences.storageKey)

        let accounts = Accounts(demo: false, defaults: defaults)
        for saved in accounts.saved where saved.baseURL.host == "127.0.0.1"
            && [origin.serverName, owner.serverName].contains(saved.serverName) {
            accounts.remove(saved)
        }
        try accounts.add(origin)
        try accounts.add(owner)
        accounts.setStartupBehavior(.useThisProfile)
        XCTAssertEqual(accounts.active, owner)
    }

    func testSeedStockJellyfinMergedHomeViewers() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let scenario = environment["MOONFIN_TV_MERGED_HOME_CASE"] else {
            throw XCTSkip("Seed only the two disposable stock Jellyfin Home activity viewers.")
        }
        func signIn(_ role: String) async throws -> ServerSession {
            let prefix = "MOONFIN_TV_MERGED_HOME_\(role)_"
            let address = try XCTUnwrap(environment[prefix + "URL"].flatMap(URL.init(string:)))
            XCTAssertEqual(address.host, "127.0.0.1")
            let username = try XCTUnwrap(environment[prefix + "USERNAME"])
            let password = try XCTUnwrap(environment[prefix + "PASSWORD"])
            let viewer = try await MediaServer.signIn(baseURL: address, kind: .jellyfin, username: username,
                                                      password: password, deviceID: "moonfin-stock-merged-home-tv")
            XCTAssertEqual(viewer.userID, environment[prefix + "VIEWER"])
            XCTAssertEqual(viewer.serverName, environment[prefix + "SERVER"])
            return viewer
        }
        let owner = try await signIn("OWNER")
        let origin = try await signIn("ORIGIN")
        XCTAssertNotEqual(owner.accountID, origin.accountID)
        let defaults = UserDefaults.standard
        defaults.set(true, forKey: "finishedWelcome")
        defaults.set(false, forKey: "alwaysAuthenticateSavedProfiles")
        defaults.set(true, forKey: "mergeOpenServerLibraries")
        defaults.set(true, forKey: "resumePlayback")
        defaults.removeObject(forKey: PlaybackRewindPreferences.resumeStorageKey)
        var bar = NativeMediaBarPreferences(data: Data())
        var layout = HomeLayout()
        for viewer in [owner, origin] {
            bar.set(.off, for: viewer.accountID)
            layout.setEnabled(false, row: HomeLayout.pinnedLibraries, accountID: viewer.accountID)
            if scenario == "play-on-select" {
                layout.setActivityDefaultAction(.play, accountID: viewer.accountID)
            }
        }
        defaults.set(bar.data, forKey: NativeMediaBarPreferences.storageKey)
        defaults.set(layout.data, forKey: HomeLayout.storageKey)
        let accounts = Accounts(demo: false, defaults: defaults)
        let fixtureNames = Set([owner, origin].map(\.serverName))
        for saved in accounts.saved where saved.baseURL.host == "127.0.0.1" && fixtureNames.contains(saved.serverName) {
            accounts.remove(saved)
        }
        try accounts.add(origin)
        try accounts.add(owner)
        accounts.setStartupBehavior(.useThisProfile)
        XCTAssertEqual(accounts.active, owner)
    }

    func testSeedStockJellyfinHomeActivityViewer() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_TV_HOME_ACTIVITY_URL"].flatMap(URL.init(string:)),
              address.host == "127.0.0.1", let username = environment["MOONFIN_TV_HOME_ACTIVITY_USERNAME"],
              let password = environment["MOONFIN_TV_HOME_ACTIVITY_PASSWORD"],
              let viewerID = environment["MOONFIN_TV_HOME_ACTIVITY_VIEWER"],
              let scenario = environment["MOONFIN_TV_HOME_ACTIVITY_CASE"] else {
            throw XCTSkip("Seed only the disposable stock Jellyfin Home activity fixture.")
        }
        let viewer = try await MediaServer.signIn(baseURL: address, kind: .jellyfin, username: username,
                                                  password: password, deviceID: "moonfin-stock-home-activity-tv")
        XCTAssertEqual(viewer.userID, viewerID)
        let defaults = UserDefaults.standard
        defaults.set(true, forKey: "finishedWelcome")
        defaults.set(false, forKey: "alwaysAuthenticateSavedProfiles")
        defaults.set(false, forKey: "mergeOpenServerLibraries")
        defaults.set(true, forKey: "resumePlayback")
        defaults.removeObject(forKey: PlaybackRewindPreferences.resumeStorageKey)
        var bar = NativeMediaBarPreferences(data: Data())
        bar.set(.off, for: viewer.accountID)
        defaults.set(bar.data, forKey: NativeMediaBarPreferences.storageKey)
        var layout = HomeLayout()
        layout.setEnabled(false, row: HomeLayout.pinnedLibraries, accountID: viewer.accountID)
        struct FixtureEpisode: Decodable {
            struct Parent: Decodable { let id: String }
            struct Watched: Decodable { let id: String }
            let parent: Parent?
            let watched: Watched?
        }
        if let encoded = environment["MOONFIN_TV_HOME_ACTIVITY_EPISODE"] {
            let fixture = try JSONDecoder().decode(FixtureEpisode.self, from: Data(encoded.utf8))
            if fixture.parent != nil || fixture.watched != nil {
                layout.setMergesContinueWatchingAndNextUp(false, accountID: viewer.accountID)
                if scenario != "next-up" && fixture.watched == nil {
                    layout.setEnabled(false, row: HomeLayout.nextUp, accountID: viewer.accountID)
                }
            }
        }
        if scenario == "play-on-select" {
            layout.setActivityDefaultAction(.play, accountID: viewer.accountID)
        }
        defaults.set(layout.data, forKey: HomeLayout.storageKey)
        let accounts = Accounts(demo: false, defaults: defaults)
        try accounts.add(viewer)
        accounts.setStartupBehavior(.useThisProfile)
        XCTAssertEqual(accounts.active, viewer)
    }

    func testLiteralGenreChoicesPreserveLegacyTextAndExcludeOnlyTheExactLabel() {
        let legacy = Data(#"{"family":{"parents":["movies"],"requireRating":true,"excludedGenres":"Archive Noir,Mystery","maximumAge":"12"},"peer":{"parents":["peer-movies"],"requireRating":false,"excludedGenres":"Drama"}}"#.utf8)
        let options = ["Sharp", "Sharp, Dread", "Mystery"]
        var rules = ScreensaverArtworkRules.read(for: "family", in: legacy)
        XCTAssertEqual(rules.excludedGenreNames, ["Archive Noir", "Mystery"])
        let draft = Set(["Mystery", "Sharp, Dread"].map(ScreensaverArtworkRules.genreKey))
        rules.updateExcludedGenres(available: options, selected: draft)
        XCTAssertEqual(rules.excludedGenres, "Archive Noir,Mystery")
        XCTAssertEqual(Set(rules.excludedGenreNames), ["Archive Noir", "Mystery", "Sharp, Dread"])
        XCTAssertEqual(rules.parents, ["movies"])
        XCTAssertEqual(rules.maximumAge, .age12)
        XCTAssertTrue(rules.requireRating)

        let storage = ScreensaverArtworkRules.save(rules, for: "family", in: legacy)
        let restored = ScreensaverArtworkRules.read(for: "family", in: storage)
        XCTAssertEqual(restored, rules)
        XCTAssertEqual(ScreensaverArtworkRules.read(for: "peer", in: storage),
                       ScreensaverArtworkRules.read(for: "peer", in: legacy))
        func item(_ id: String, genres: [String]) -> MediaItem {
            var item = MediaItem(id: id, name: id, type: "Movie")
            item.officialRating = "PG"
            item.backdropImageTags = ["fixture-backdrop"]
            item.genres = genres
            return item
        }
        let items = [item("part", genres: ["Sharp"]), item("second-part", genres: ["Dread"]),
                     item("exact", genres: ["SHARP, Dread"]), item("legacy", genres: ["Archive Noir"]),
                     item("ordinary", genres: ["Mystery"])]
        XCTAssertEqual(restored.slides(from: items, scope: .movies).map(\.id), ["part", "second-part"])

        rules = restored
        rules.excludedGenres = "Mystery, Drama"
        XCTAssertEqual(Set(rules.excludedGenreNames.map(ScreensaverArtworkRules.genreKey)),
                       ["mystery", "drama", "sharp, dread"])
        rules.updateExcludedGenres(available: ["Sharp"], selected: [])
        XCTAssertTrue(rules.excludedGenreNames.contains("Sharp, Dread"))
        rules.updateExcludedGenres(available: options, selected: ["mystery"])
        XCTAssertFalse(rules.excludedGenreNames.contains("Sharp, Dread"))
        XCTAssertTrue(rules.excludedGenreNames.map(ScreensaverArtworkRules.genreKey).contains("drama"))
    }

    func testSeedStockJellyfinScreensaverGenreViewer() async throws {
        let environment = ProcessInfo.processInfo.environment
        let prefix = "MOONFIN_TV_SCREENSAVER_GENRES_"
        guard let raw = environment[prefix + "URL"], let address = URL(string: raw), address.host() == "127.0.0.1",
              let username = environment[prefix + "USERNAME"], let password = environment[prefix + "PASSWORD"],
              let fixture = environment[prefix + "STOCK"] else {
            throw XCTSkip("Seed only the disposable Jellyfin screensaver genre fixture.")
        }
        struct Stock: Decodable { let viewer: String }
        let stock = try JSONDecoder().decode(Stock.self, from: Data(fixture.utf8))
        let viewer = try await MediaServer.signIn(baseURL: address, kind: .jellyfin, username: username,
                                                  password: password, deviceID: "moonfin-stock-tv-screensaver-genres")
        XCTAssertEqual(viewer.userID, stock.viewer)
        let defaults = UserDefaults.standard
        defaults.set(true, forKey: "finishedWelcome")
        defaults.set(false, forKey: "alwaysAuthenticateSavedProfiles")
        defaults.set(false, forKey: "screensaver.enabled")
        defaults.set(ScreensaverBackdrop.library.rawValue, forKey: "screensaver.backdrop")
        defaults.set(ScreensaverComponent.none.rawValue, forKey: "screensaver.component")
        defaults.set(ScreensaverArtwork.moviesAndShows.rawValue, forKey: "screensaver.artwork")
        defaults.set(ScreensaverArtworkRules.save(.init(excludedGenres: "Archive Noir"), for: viewer.accountID, in: Data()),
                     forKey: ScreensaverArtworkRules.storageKey)
        let accounts = Accounts(demo: false, defaults: defaults)
        try accounts.add(viewer)
        accounts.setStartupBehavior(.useThisProfile)
        XCTAssertEqual(accounts.active, viewer)
    }

    func testSeedStockJellyfinHomeAyaViewer() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let value = environment["MOONFIN_TV_HOME_AYA_URL"], let address = URL(string: value),
              address.host == "127.0.0.1", let username = environment["MOONFIN_TV_HOME_AYA_USERNAME"],
              let password = environment["MOONFIN_TV_HOME_AYA_PASSWORD"],
              let encoded = environment["MOONFIN_TV_HOME_AYA_STOCK"] else {
            throw XCTSkip("Seed only the disposable stock Jellyfin Aya fixture.")
        }
        struct Stock: Decodable {
            let library: String
            let viewer: String
        }
        let stock = try JSONDecoder().decode(Stock.self, from: Data(encoded.utf8))
        let viewer = try await MediaServer.signIn(baseURL: address, kind: .jellyfin, username: username,
                                                  password: password, deviceID: "moonfin-stock-home-aya-tv")
        XCTAssertEqual(viewer.userID, stock.viewer)
        let defaults = UserDefaults.standard
        defaults.set(true, forKey: "finishedWelcome")
        defaults.set(false, forKey: "alwaysAuthenticateSavedProfiles")
        defaults.set(true, forKey: "resumePlayback")
        var bar = NativeMediaBarPreferences(data: Data())
        bar.set(.aya, for: viewer.accountID)
        bar.setRotation(.init(autoAdvance: true, interval: .fiveSeconds), for: viewer.accountID)
        bar.setSourceSettings(.init(source: .recentlyReleased, content: .movies, libraryIDs: [stock.library]),
                              for: viewer.accountID)
        defaults.set(bar.data, forKey: NativeMediaBarPreferences.storageKey)
        var details = NativeDetailStylePreferences(data: Data())
        details.set(.nouveau, for: viewer.accountID)
        defaults.set(details.data, forKey: NativeDetailStylePreferences.storageKey)
        let accounts = Accounts(demo: false, defaults: defaults)
        try accounts.add(viewer)
        accounts.setStartupBehavior(.useThisProfile)
        XCTAssertEqual(accounts.active, viewer)
    }

    func testSeedSignedHomeBannerViewer() throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_TV_HOME_BANNER_FIXTURE"],
              let baseURL = URL(string: address), baseURL.host == "127.0.0.1" else {
            throw XCTSkip("Seed only the disposable Jellyfin Home Banner fixture.")
        }
        let defaults = UserDefaults.standard
        defaults.set(true, forKey: "finishedWelcome")
        defaults.set(false, forKey: "alwaysAuthenticateSavedProfiles")
        let accounts = Accounts(demo: false, defaults: defaults)
        let viewer = ServerSession(baseURL: baseURL, serverName: "Home Banner Fixture", kind: .jellyfin,
                                   userID: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", userName: "Selected Viewer",
                                   token: "synthetic-tvos-title-viewer-token", deviceID: "fixture-home-banner")
        var bar = NativeMediaBarPreferences(data: Data())
        bar.set(.banner, for: viewer.accountID)
        bar.setRotation(.init(autoAdvance: false), for: viewer.accountID)
        bar.setSourceSettings(.init(source: .recentlyAdded, content: .movies), for: viewer.accountID)
        defaults.set(bar.data, forKey: NativeMediaBarPreferences.storageKey)
        var details = NativeDetailStylePreferences(data: Data())
        details.set(.nouveau, for: viewer.accountID)
        defaults.set(details.data, forKey: NativeDetailStylePreferences.storageKey)
        try accounts.add(viewer)
        accounts.setStartupBehavior(.useThisProfile)
        XCTAssertEqual(accounts.active, viewer)
    }
}

@MainActor
final class JellyfinTVSearchFixtureTests: XCTestCase {
    func testSeedStockJellyfinMergedSearchViewers() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["MOONFIN_LINKED_SEARCH_KEY"] != nil else {
            throw XCTSkip("Seed only the two disposable ordinary Jellyfin Search viewers.")
        }
        func signIn(_ role: String) async throws -> ServerSession {
            let prefix = "MOONFIN_LINKED_SEARCH_\(role.uppercased())_"
            let address = try XCTUnwrap(environment[prefix + "URL"].flatMap(URL.init(string:)))
            XCTAssertEqual(address.host, "127.0.0.1")
            let password = try XCTUnwrap(environment[prefix + "PASSWORD"])
            let viewer = try await MediaServer.signIn(baseURL: address, kind: .jellyfin, username: "fixture-viewer",
                                                      password: password, deviceID: "moonfin-stock-linked-search-tv")
            XCTAssertEqual(viewer.userID, environment[prefix + "VIEWER"])
            XCTAssertEqual(viewer.serverName, role + " Search")
            return viewer
        }
        let origin = try await signIn("Origin")
        let owner = try await signIn("Owner")
        XCTAssertNotEqual(origin.accountID, owner.accountID)
        let defaults = UserDefaults.standard
        defaults.set(true, forKey: "finishedWelcome")
        defaults.set(false, forKey: "alwaysAuthenticateSavedProfiles")
        defaults.set(true, forKey: "mergeOpenServerLibraries")
        defaults.set(false, forKey: "searchOtherOpenServers")
        var mediaBar = NativeMediaBarPreferences(data: Data())
        var styles = NativeDetailStylePreferences(data: Data())
        for viewer in [origin, owner] {
            mediaBar.set(.off, for: viewer.accountID)
            styles.set(.nouveau, for: viewer.accountID)
        }
        defaults.set(mediaBar.data, forKey: NativeMediaBarPreferences.storageKey)
        defaults.set(styles.data, forKey: NativeDetailStylePreferences.storageKey)
        let accounts = Accounts(demo: false, defaults: defaults)
        for saved in accounts.saved where saved.baseURL.host == "127.0.0.1"
            && [origin.serverName, owner.serverName].contains(saved.serverName) {
            accounts.remove(saved)
        }
        try accounts.add(origin)
        try accounts.add(owner)
        accounts.setStartupBehavior(.useThisProfile)
        XCTAssertEqual(accounts.active, owner)
    }

    func testSeedStockJellyfinSearchCategoriesViewer() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let url = environment["MOONFIN_TV_SEARCH_CATEGORIES_URL"],
              let address = URL(string: url), address.host == "127.0.0.1",
              let username = environment["MOONFIN_TV_SEARCH_CATEGORIES_USERNAME"],
              let password = environment["MOONFIN_TV_SEARCH_CATEGORIES_PASSWORD"],
              let expectedViewer = environment["MOONFIN_TV_SEARCH_CATEGORIES_VIEWER"] else {
            throw XCTSkip("Seed only the disposable stock Jellyfin Search Categories fixture.")
        }
        let viewer = try await MediaServer.signIn(baseURL: address, kind: .jellyfin, username: username,
                                                  password: password, deviceID: "moonfin-stock-search-categories-tv")
        XCTAssertEqual(viewer.userID, expectedViewer)
        let defaults = UserDefaults.standard
        defaults.set(true, forKey: "finishedWelcome")
        defaults.set(false, forKey: "alwaysAuthenticateSavedProfiles")
        let seedsSeriesRecommendations = environment["MOONFIN_TV_SERIES_RECOMMENDATION_ROW"] == "1"
        let seedsMixedRecommendations = environment["MOONFIN_TV_MIXED_RECOMMENDATION_ROW"] == "1"
        let seedsPureRecommendationVisibility = environment["MOONFIN_TV_PURE_VISIBILITY_RECOMMENDATION_ROW"] == "1"
        if seedsSeriesRecommendations || seedsMixedRecommendations || seedsPureRecommendationVisibility
            || environment["MOONFIN_TV_MOVIE_RECOMMENDATION_ROW"] == "1" {
            var layout = HomeLayout(data: defaults.data(forKey: HomeLayout.storageKey) ?? Data())
            var options = HomeRecommendationOptions()
            options.scope = seedsMixedRecommendations ? .both : (seedsSeriesRecommendations ? .shows : .movies)
            options.rows = seedsMixedRecommendations ? 2 : 1
            layout.setRecommendations(options, accountID: viewer.accountID)
            let row = options.rowID(0)
            let defaultsOrder = [HomeLayout.featured, HomeLayout.latest] + options.rowIDs
            if seedsPureRecommendationVisibility {
                // Rewatch independently uses the same typed watch-history requests.
                layout.setEnabled(false, row: HomeLayout.rewatch, accountID: viewer.accountID)
            }
            if seedsSeriesRecommendations || seedsMixedRecommendations || seedsPureRecommendationVisibility {
                layout.move(row: row, aheadOf: HomeLayout.featured, defaults: defaultsOrder, accountID: viewer.accountID)
            } else {
                layout.move(row: row, after: HomeLayout.latest, defaults: defaultsOrder, accountID: viewer.accountID)
            }
            if seedsMixedRecommendations {
                layout.move(row: options.rowID(1), after: row, defaults: defaultsOrder, accountID: viewer.accountID)
            }
            defaults.set(layout.data, forKey: HomeLayout.storageKey)
        }
        if environment["MOONFIN_TV_REWATCH_VISIBILITY_ROW"] == "1" {
            var layout = HomeLayout(data: defaults.data(forKey: HomeLayout.storageKey) ?? Data())
            layout.move(row: HomeLayout.rewatch, aheadOf: HomeLayout.featured,
                        defaults: [HomeLayout.featured, HomeLayout.rewatch, HomeLayout.latest], accountID: viewer.accountID)
            defaults.set(layout.data, forKey: HomeLayout.storageKey)
        }
        if environment["MOONFIN_TV_EPISODE_DETAILS_STYLE"] == "modern" {
            var styles = NativeDetailStylePreferences(data: Data())
            styles.set(.modern, for: viewer.accountID)
            defaults.set(styles.data, forKey: NativeDetailStylePreferences.storageKey)
        }
        let accounts = Accounts(demo: false, defaults: defaults)
        try accounts.add(viewer)
        accounts.setStartupBehavior(.useThisProfile)
        XCTAssertEqual(accounts.active, viewer)
    }
}
#endif
