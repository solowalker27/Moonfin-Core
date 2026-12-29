import XCTest
@testable import MoonfinNative

final class FederatedLibraryTests: XCTestCase {
    // test/data/viewmodels/library_browse_merged_test.dart and
    // test/data/utils/merged_copies_test.dart
    func testOnlyMovieAndShowLibrariesHeldByMoreThanOneServerAreGrouped() async throws {
        let a = profile("a"), b = profile("b"), unresponsive = profile("unresponsive")
        let reader = FederatedLibrary(loadLibraries: { source in
            switch source {
            case a: [library("movies-a", "movies"), library("movies-a2", "movies"), library("shows-a", "tvshows")]
            case b: [library("movies-b", "movies"), library("music-b", "music")]
            default: throw URLError(.notConnectedToInternet)
            }
        })

        let catalog = try await reader.discover([a, b, unresponsive])
        XCTAssertEqual(catalog.groups.map(\.kind), [.movies])
        XCTAssertEqual(catalog.groups.first?.members.map(\.libraryID), ["movies-a", "movies-a2", "movies-b"])
        XCTAssertEqual(catalog.failedServerCount, 1)
    }

    func testNameSortPagesAllSourcesAtTheirOwnOffsetsAndFoldsOnlyRealProviderIDs() async throws {
        let a = profile("a"), b = profile("b")
        let group = FederatedLibrary.Group(kind: .movies, members: [
            .init(session: a, libraryID: "movies-a"), .init(session: b, libraryID: "movies-b"),
        ])
        let source = PageFixture(items: [
            "movies-a": [movie("same-local-id", "Alpha"), movie("a2", "Charlie", tmdb: "42"), movie("a3", "Echo", tmdb: "0")],
            "movies-b": [movie("same-local-id", "Bravo"), movie("b2", "Charlie", tmdb: "42"), movie("b3", "Foxtrot", tmdb: "0")],
        ])
        var pager = FederatedLibrary.Pager(group: group, sort: .title, filter: .favorite, pageSize: 2,
                                           loadPage: source.loader)

        let first = try await pager.next(limit: 2)
        XCTAssertEqual(first.cards.map(\.primary.item.name), ["Alpha", "Bravo"])
        XCTAssertTrue(first.hasMore)
        let initial = await source.requests
        XCTAssertEqual(Set(initial.map(\.offset)), [0])

        _ = try await pager.next(limit: 2)
        let last = try await pager.next(limit: 2)
        XCTAssertEqual(last.cards.map(\.primary.item.name), ["Alpha", "Bravo", "Charlie", "Echo", "Foxtrot"])
        XCTAssertEqual(last.cards[2].copies.map(\.session), [a, b])
        XCTAssertEqual(last.cards[2].primary.session, a)
        XCTAssertFalse(last.hasMore)
        let completed = await source.requests
        XCTAssertEqual(completed.filter { $0.library == "movies-a" }.map(\.offset), [0, 2])
        XCTAssertEqual(completed.filter { $0.library == "movies-b" }.map(\.offset), [0, 2])
        XCTAssertEqual(Set(completed.map(\.filter)), [.favorite])
    }

    func testOtherServersRemainBrowsableIfOneLibraryIsUnavailable() async throws {
        let a = profile("a"), b = profile("b")
        let group = FederatedLibrary.Group(kind: .shows, members: [
            .init(session: a, libraryID: "shows-a"), .init(session: b, libraryID: "shows-b"),
        ])
        let source = PageFixture(items: ["shows-b": [MediaItem(id: "local", name: "The Epic", type: "Series")]])
        var pager = FederatedLibrary.Pager(group: group, sort: .title, filter: .all, pageSize: 2,
                                           loadPage: source.loader)

        let result = try await pager.next(limit: 2)
        XCTAssertEqual(result.cards.map(\.primary.item.name), ["The Epic"])
        XCTAssertEqual(result.cards.first?.primary.session, b)
        XCTAssertEqual(result.failedServerCount, 1)
        XCTAssertFalse(result.hasMore)
    }

    func testGroupingKeepsEqualItemIDsScopedToTheirOwningProfiles() {
        let origin = profile("origin"), owner = profile("owner")
        let first = MediaItem(id: "same", name: "Origin", type: "Series", productionYear: 2018, officialRating: "TV-G",
                              genres: ["Action", "Comedy"], studios: [.init(name: "A24"), .init(name: "Warner Bros.")])
        let second = MediaItem(id: "same", name: "Owner", type: "Series", productionYear: 1994, officialRating: "TV-MA",
                               genres: ["Action"], studios: [.init(name: "Warner Bros.")])
        var index = FederatedLibrary.CardIndex()
        index.insert(.init(session: origin, item: first))
        index.insert(.init(session: owner, item: second))
        let expectedOwners = [origin.accountID, owner.accountID]
        func grouped(_ option: LibraryBrowsingPreferences.Grouping) -> [LibraryTitleGroup<FederatedLibrary.Card>] {
            LibraryTitleGroup.sections(for: index.cards, grouping: option) { $0.primary.item }
        }
        let genres = grouped(.genres)
        XCTAssertEqual(genres.map(\.id), ["genre.Action", "genre.Comedy"])
        XCTAssertEqual(genres[0].items.map(\.id.account), expectedOwners)
        XCTAssertEqual(genres[1].items.map(\.id.account), [origin.accountID])
        let studios = grouped(.studio)
        XCTAssertEqual(studios.map(\.id), ["studio.A24", "studio.Warner Bros."])
        XCTAssertEqual(studios[1].items.map(\.id.account), expectedOwners)
        XCTAssertEqual(grouped(.parentalRating).map(\.id), ["rating.TV-G", "rating.TV-MA"])
        XCTAssertEqual(grouped(.decade).map(\.id), ["decade.2010", "decade.1990"])
    }

    func testGroupingMetadataUsesTheExactLinkedJellyfinViewerAndParent() throws {
        let owner = profile("owner")
        let emby = ServerSession(baseURL: owner.baseURL, serverName: owner.serverName, kind: .emby, userID: owner.userID,
                                 userName: owner.userName, token: owner.token, deviceID: owner.deviceID)
        func query(_ session: ServerSession, includeMetadata: Bool, itemType: String) throws -> [String: String] {
            let request = try MediaServer(session: session).federatedLibraryRequest(
                libraryID: "owner-library", itemType: itemType, offset: 60, sort: .title, filter: .all,
                includesGroupingMetadata: includeMetadata)
            let url = try XCTUnwrap(request.url)
            XCTAssertEqual(url.host(), "owner.example.test")
            XCTAssertEqual(url.path, "/Users/user/Items")
            XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.contains("token-owner") == true)
            let fields = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
            return Dictionary(uniqueKeysWithValues: fields.map { ($0.name, $0.value ?? "") })
        }
        for type in ["Movie", "Series"] {
            let typed = try query(owner, includeMetadata: true, itemType: type)
            XCTAssertEqual(typed["IncludeItemTypes"], type)
            XCTAssertEqual(typed["ParentId"], "owner-library")
            XCTAssertEqual(typed["StartIndex"], "60")
            XCTAssertEqual(typed["Recursive"], "true")
            XCTAssertTrue(Set(typed["Fields"]?.split(separator: ",") ?? []).isSuperset(of: ["Genres", "Studios"]))
        }
        XCTAssertFalse(try query(owner, includeMetadata: false, itemType: "Movie")["Fields"]?.contains("Studios") ?? true)
        XCTAssertFalse(try query(emby, includeMetadata: true, itemType: "Series")["Fields"]?.contains("Studios") ?? true)
    }

    func testCopyMatchingSearchesAlternativeNamesAndSortsByTheSelectedDirection() async throws {
        let a = profile("a"), b = profile("b")
        let group = FederatedLibrary.Group(kind: .movies, members: [
            .init(session: a, libraryID: "a"), .init(session: b, libraryID: "b"),
        ])
        let source = PageFixture(items: [
            "a": [movie("a1", "The Ring", tmdb: "3", rating: 9), movie("a2", "After", rating: 6)],
            "b": [movie("b1", "Ringu", tmdb: "3", rating: 8), movie("b2", "Before", rating: 5)],
        ])
        var pager = FederatedLibrary.Pager(group: group, sort: .rating, filter: .all, pageSize: 2,
                                           loadPage: source.loader)

        let result = try await pager.next(limit: 10)
        XCTAssertEqual(result.cards.map(\.primary.item.name), ["The Ring", "After", "Before"])
        XCTAssertEqual(result.cards.filter { $0.matches("ringu") }.map(\.primary.item.name), ["The Ring"])
    }

    @MainActor
    func testForeignLibraryTitleUsesPINAndRejectsSwitchAfterFreshAuthenticationPreferenceChanges() async throws {
        let domain = "org.moonfin.native.test.federated.library.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        let keychain = AccountKeychain(service: domain)
        let pins = AccountPINKeychain(service: domain + ".pins")
        let accounts = Accounts(demo: false, keychain: keychain, pins: pins, defaults: defaults,
                                pinTransport: { _ in throw URLError(.notConnectedToInternet) },
                                kidsMode: KidsMode(keychain: AccountPINKeychain(service: domain + ".kids"), restore: false))
        let a = profile("a"), b = profile("b")
        defer {
            try? pins.clear(for: b)
            try? keychain.save([])
            defaults.removePersistentDomain(forName: domain)
        }
        try accounts.add(b)
        try accounts.add(a)
        XCTAssertEqual(try pins.update("4821", for: b), .accepted)
        let hit = FederatedSearch.Hit(session: b, item: movie("same", "Foreign"))

        let missingPIN = try await accounts.openFederatedSearchHit(hit, tab: .libraries)
        XCTAssertEqual(missingPIN, .required)
        XCTAssertNil(accounts.federatedSearchDestination)
        let opened = try await accounts.openFederatedSearchHit(hit, pin: "4821", tab: .libraries)
        XCTAssertEqual(opened, .accepted)
        XCTAssertEqual(accounts.federatedDestinationTab, .libraries)
        XCTAssertEqual(accounts.federatedSearchDestination, hit)

        accounts.setAlwaysAuthenticate(true)
        XCTAssertNil(accounts.federatedSearchDestination)
        let otherHit = FederatedSearch.Hit(session: a, item: movie("same", "Another"))
        do {
            _ = try await accounts.openFederatedSearchHit(otherHit, tab: .libraries)
            XCTFail("A cross-server link must not bypass fresh authentication.")
        } catch ConnectionError.accountUnavailable {
            XCTAssertEqual(accounts.active, b)
        }
    }
}

private func profile(_ host: String) -> ServerSession {
    ServerSession(baseURL: URL(string: "https://\(host).example.test")!, serverName: host, kind: .jellyfin,
                  userID: "user", userName: "User", token: "token-\(host)", deviceID: "test")
}

private func library(_ id: String, _ type: String) -> MediaItem {
    MediaItem(id: id, name: id, type: "CollectionFolder", collectionType: type)
}

private func movie(_ id: String, _ name: String, tmdb: String? = nil, rating: Double? = nil) -> MediaItem {
    MediaItem(id: id, name: name, type: "Movie", communityRating: rating, providerIDs: tmdb.map { ["Tmdb": $0] })
}

private actor PageFixture {
    struct Request {
        let library: String
        let offset: Int
        let filter: LibraryFilter
    }

    let items: [String: [MediaItem]]
    private(set) var requests: [Request] = []

    init(items: [String: [MediaItem]]) { self.items = items }

    nonisolated var loader: FederatedLibrary.Pager.Loader {
        { try await self.page($0, $1, $2, $3) }
    }

    private func page(_ member: FederatedLibrary.Member, _ offset: Int, _ sort: LibrarySort,
              _ filter: LibraryFilter) async throws -> MediaPage {
        requests.append(Request(library: member.libraryID, offset: offset, filter: filter))
        guard let items = items[member.libraryID] else { throw URLError(.notConnectedToInternet) }
        return MediaPage(items: Array(items.dropFirst(offset).prefix(2)), total: items.count)
    }
}
