import Foundation
import XCTest
@testable import MoonfinNative

final class LibraryListsTests: XCTestCase {
    // test/ui/widgets/focus/context_action_playlist_and_collection_removal_test.dart
    func testPlaylistRemovalTargetsOneEntryEvenWhenTheTitleIsRepeated() throws {
        let payload = Data(#"{"Items":[{"Id":"movie","Name":"Movie","Type":"Movie","PlaylistItemId":"entry-a"},{"Id":"movie","Name":"Movie","Type":"Movie","PlaylistItemId":"entry-b"},{"Id":"other","Name":"Other","Type":"Movie"}]}"#.utf8)
        let items = try JSONDecoder().decode(MediaPage.self, from: payload).items
        XCTAssertEqual(items.map(\.id), ["movie", "movie", "other"])
        XCTAssertEqual(items.map(\.playlistEntryID), ["entry-a", "entry-b", nil])

        let request = try client(.jellyfin).request(.removePlaylistEntry(playlist: "p", entryID: "entry-b"))
        XCTAssertEqual(request.url?.path, "/prefix/Playlists/p/Items")
        XCTAssertEqual(request.httpMethod, "DELETE")
        XCTAssertEqual(query(request)["EntryIds"], "entry-b")
    }

    // packages/server_jellyfin/lib/src/api/jellyfin_items_api.dart
    func testJellyfinCreatesPrivatePlaylistAndScopesItToTheAccount() throws {
        let request = try client(.jellyfin).request(.createPlaylist(name: "   Favorites + friends   ", item: movie))
        XCTAssertEqual(request.url?.path, "/prefix/Playlists")
        XCTAssertEqual(request.httpMethod, "POST")
        let body = try XCTUnwrap(try JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
        XCTAssertEqual(body["Name"] as? String, "Favorites + friends")
        XCTAssertEqual(body["Ids"] as? [String], ["42"])
        XCTAssertEqual(body["UserId"] as? String, "owner")
        XCTAssertEqual(body["IsPublic"] as? Bool, false)
    }

    // packages/server_emby/lib/src/api/emby_items_api.dart
    func testEmbyUsesCommaSeparatedQueryAndPlaylistMoveUsesEntryID() throws {
        let emby = client(.emby)
        let create = try emby.request(.createPlaylist(name: "Trip + home", item: movie))
        XCTAssertNil(create.httpBody)
        XCTAssertEqual(query(create)["Ids"], "42")
        XCTAssertEqual(query(create)["Name"], "Trip + home")
        XCTAssertTrue(create.url?.absoluteString.contains("%2B") == true)

        let move = try emby.request(.movePlaylistEntry(playlist: "p", entryID: "row-3", index: 1, after: nil))
        XCTAssertEqual(move.url?.path, "/prefix/Playlists/p/Items/row-3/Move/1")
        XCTAssertEqual(move.httpMethod, "POST")
        XCTAssertThrowsError(try emby.request(.movePlaylistEntry(playlist: "p", entryID: "row-3", index: -1, after: nil)))
    }

    // packages/server_plex/lib/src/api/plex_items_api.dart
    func testPlexCreatesAnAudioPlaylistAndMovesEntriesRelativeToAnotherEntry() throws {
        let plex = client(.plex)
        let song = MediaItem(id: "88", name: "Song", type: "Audio")
        let create = try plex.request(.createPlaylist(name: "Songs", item: song), machineID: "machine")
        XCTAssertEqual(create.url?.path, "/prefix/playlists")
        XCTAssertEqual(query(create)["type"], "audio")
        XCTAssertEqual(query(create)["uri"], "server://machine/com.plexapp.plugins.library/library/metadata/88")

        let move = try plex.request(.movePlaylistEntry(playlist: "17", entryID: "28", index: 2, after: "27"))
        XCTAssertEqual(move.httpMethod, "PUT")
        XCTAssertEqual(move.url?.path, "/prefix/playlists/17/items/28/move")
        XCTAssertEqual(query(move)["after"], "27")
        let first = try plex.request(.movePlaylistEntry(playlist: "17", entryID: "28", index: 0, after: nil))
        XCTAssertNil(query(first)["after"])
        XCTAssertThrowsError(try plex.request(.removePlaylistEntry(playlist: "17", entryID: "../metadata/42")))
    }

    // test/viewmodels/item_detail_remove_from_collection_test.dart
    func testCollectionRemovalOnlyAddressesMembership() throws {
        let remove = try client(.jellyfin).request(.removeCollectionItem(collection: "box", itemID: "42"))
        XCTAssertEqual(remove.url?.path, "/prefix/Collections/box/Items")
        XCTAssertEqual(query(remove)["Ids"], "42")
        let plex = try client(.plex).request(.removeCollectionItem(collection: "43", itemID: "42"))
        XCTAssertEqual(plex.url?.path, "/prefix/library/collections/43/items/42")
        XCTAssertEqual(plex.httpMethod, "DELETE")
    }

    func testMoveAnchorsDistinguishRepeatedTitlesAndNeverUseAMediaIDInPlaceOfEntry() {
        let records = [
            MediaItem(id: "same", name: "First", type: "Audio", playlistEntryID: "a"),
            MediaItem(id: "same", name: "Second", type: "Audio", playlistEntryID: "b"),
            MediaItem(id: "third", name: "Third", type: "Audio", playlistEntryID: "c")
        ]
        let move = PlaylistEntryMove(entries: records, from: 0, to: 2)
        XCTAssertEqual(move?.entryID, "a")
        XCTAssertEqual(move?.after, "c")
        XCTAssertEqual(PlaylistEntryMove(entries: records, from: 1, to: 0)?.entryID, "b")
        XCTAssertNil(PlaylistEntryMove(entries: records, from: 1, to: 0)?.after)
        let unknown = MediaItem(id: "same", name: "No entry key", type: "Audio")
        XCTAssertNil(PlaylistEntryMove(entries: [unknown] + records, from: 0, to: 1))
    }

    private var movie: MediaItem { MediaItem(id: "42", name: "Movie", type: "Movie") }

    private func client(_ kind: ServerKind) -> LibraryListsClient {
        LibraryListsClient(server: MediaServer(session: ServerSession(baseURL: URL(string: "https://fixture.test/prefix")!,
            serverName: "Fixture", kind: kind, userID: "owner", userName: "Owner", token: "fixture", deviceID: "test")))
    }

    private func query(_ request: URLRequest) -> [String: String] {
        Dictionary(uniqueKeysWithValues: URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems?
            .compactMap { field in field.value.map { (field.name, $0) } } ?? [])
    }
}
