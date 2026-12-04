import XCTest
@testable import MoonfinNative

final class NativeMediaBarCollectionTests: XCTestCase {
    func testCollectionsAreScopedAndOlderSourcePreferencesKeepTheirLibraryChoice() {
        let stored = Data(#"{"profiles":{"viewer":"gallery"},"sourcesByProfile":{"viewer":{"source":"recentlyReleased","libraryIDs":["movies"]}}}"#.utf8)
        var preferences = NativeMediaBarPreferences(data: stored)
        let previous = preferences.sourceSettings(for: "viewer")
        XCTAssertEqual(previous?.collectionIDs, [])
        XCTAssertEqual(previous?.libraryIDs, ["movies"])

        preferences.setSourceSettings(.init(source: .recentlyReleased, collectionIDs: ["collection"]), for: "viewer")
        preferences.setSourceSettings(.init(source: .random, collectionIDs: ["other"]), for: "second")
        let reopened = NativeMediaBarPreferences(data: preferences.data)
        XCTAssertEqual(reopened.mode(for: "viewer"), .gallery)
        XCTAssertEqual(reopened.sourceSettings(for: "viewer")?.collectionIDs, ["collection"])
        XCTAssertEqual(reopened.sourceSettings(for: "second")?.collectionIDs, ["other"])
        XCTAssertNil(reopened.sourceSettings(for: "same-user-on-another-server"))
    }

    func testOnlyAuthorizedBoxSetsCanJoinTheExplicitLibraryChoices() {
        let movieLibrary = MediaItem(id: "movies", name: "Movies", type: "CollectionFolder", collectionType: "movies")
        let seriesLibrary = MediaItem(id: "shows", name: "Series", type: "CollectionFolder", collectionType: "tvshows")
        let boxSet = MediaItem(id: "authorized", name: "Recognized Favorites", type: "BoxSet", collectionType: "movies")
        let folder = MediaItem(id: "folder", name: "Folder Without Collection Access", type: "Folder")
        let libraries = [movieLibrary, seriesLibrary]
        let collections = [boxSet, folder, boxSet]
        XCTAssertEqual(NativeMediaBarSourceSettings.eligibleCollections(in: collections), [boxSet])

        var settings = NativeMediaBarSourceSettings(collectionIDs: ["authorized", "folder", "foreign"])
        XCTAssertEqual(settings.parents(libraries: libraries, collections: collections), [boxSet])
        settings.libraryIDs = ["shows"]
        XCTAssertEqual(settings.parents(libraries: libraries, collections: collections), [seriesLibrary, boxSet])
        settings.collectionIDs = ["foreign"]
        XCTAssertEqual(settings.parents(libraries: libraries, collections: collections), [seriesLibrary])
        settings.libraryIDs = ["foreign-library"]
        XCTAssertEqual(settings.parents(libraries: libraries, collections: collections), libraries)
        settings.content = .tvShows
        XCTAssertEqual(settings.itemTypes(in: boxSet), ["Series"])
    }

    func testCollectionQueriesKeepTheExactAuthorizedParentOnJellyfinAndEmby() throws {
        let since = Date(timeIntervalSince1970: 1_798_070_400)
        for kind in [ServerKind.jellyfin, .emby] {
            let server = MediaServer(session: session(kind))
            let titles = try server.request(for: .mediaBar(.titles(parent: .collection("selected-boxset"), types: ["Movie"],
                                                                   source: .recentlyReleased, now: since, hidesWatched: true)))
            XCTAssertEqual(titles.url?.path, "/Users/viewer/Items")
            XCTAssertEqual(query(titles)["ParentId"], "selected-boxset")
            XCTAssertEqual(query(titles)["IncludeItemTypes"], "Movie")
            XCTAssertEqual(query(titles)["SortBy"], "PremiereDate")
            XCTAssertTrue(titles.value(forHTTPHeaderField: "Authorization")?.contains("Token=\"fixture\"") == true)
            let episodes = try server.request(for: .mediaBar(.episodes(parent: .collection("selected-boxset"), since: since)))
            XCTAssertEqual(query(episodes)["Recursive"], "true")
            XCTAssertEqual(query(episodes)["IncludeItemTypes"], "Episode")
            XCTAssertEqual(query(episodes)["ParentId"], "selected-boxset")
        }
    }

    func testPlexQueriesCollectionChildrenAndLeavesWithoutTreatingTheIDAsALibrary() throws {
        let since = Date(timeIntervalSince1970: 1_798_070_400)
        let server = MediaServer(session: session(.plex))
        let titles = try server.request(for: .mediaBar(.titles(parent: .collection("42"), types: ["Movie"],
                                                               source: .recentlyAdded, now: since, hidesWatched: true)))
        XCTAssertEqual(titles.url?.path, "/library/metadata/42/children")
        XCTAssertEqual(query(titles)["sort"], "addedAt:desc")
        XCTAssertEqual(titles.value(forHTTPHeaderField: "X-Plex-Token"), "fixture")
        let episodes = try server.request(for: .mediaBar(.episodes(parent: .collection("42"), since: since)))
        XCTAssertEqual(episodes.url?.path, "/library/metadata/42/allLeaves")
        XCTAssertEqual(query(episodes)["sort"], "originallyAvailableAt:desc")
        XCTAssertThrowsError(try server.request(for: .mediaBar(.episodes(parent: .collection("plex-section:42"), since: since))))
    }

    private func session(_ kind: ServerKind) -> ServerSession {
        ServerSession(baseURL: URL(string: "https://fixture.invalid")!, serverName: "Fixture", kind: kind,
                      userID: "viewer", userName: "Viewer", token: "fixture", deviceID: "test")
    }

    private func query(_ request: URLRequest) -> [String: String] {
        let parameters = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
        return Dictionary(uniqueKeysWithValues: parameters.map { ($0.name, $0.value ?? "") })
    }
}
