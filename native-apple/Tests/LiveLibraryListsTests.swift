import Foundation
import XCTest
@testable import MoonfinNative

final class LiveLibraryListsTests: XCTestCase {
    func testJellyfinCreatesPrivatePlaylistAndEditsMembershipWithoutDeletingMedia() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["MOONFIN_LIVE_LIBRARY_LISTS"] == "1",
              let address = environment["MOONFIN_LIVE_JELLYFIN_URL"],
              let url = URL(string: address), url.scheme == "http", url.host == "127.0.0.1",
              environment["MOONFIN_LIVE_JELLYFIN_USER"] == "moonfin-test",
              let password = environment["MOONFIN_LIVE_JELLYFIN_PASSWORD"] else {
            throw XCTSkip("Run the disposable Jellyfin fixture with --library-lists.")
        }
        let session = try await MediaServer.signIn(baseURL: url, kind: .jellyfin, username: "moonfin-test",
            password: password, deviceID: "moonfin-library-fixture-\(UUID())")
        let server = MediaServer(session: session)
        let client = LibraryListsClient(server: server)
        let plainResult = try await awaitSearch(server, "Moonfin Plain Fixture")
        let editedResult = try await awaitSearch(server, "Moonfin EDL Fixture")
        let title = try XCTUnwrap(plainResult)
        let other = try XCTUnwrap(editedResult)
        let name = "Native Playlist \(UUID().uuidString)"
        try await client.create(.playlist, name: name, item: title)
        let listed = try await client.lists(.playlist)
        let playlist = try XCTUnwrap(listed.first { $0.name == name })
        try await client.add(other, to: playlist, kind: .playlist)
        let initial = try await client.entries(in: playlist, kind: .playlist)
        XCTAssertEqual(initial.map(\.id), [title.id, other.id])
        let move = try XCTUnwrap(PlaylistEntryMove(entries: initial, from: 1, to: 0))
        try await client.move(move, in: playlist)
        let moved = try await client.entries(in: playlist, kind: .playlist)
        XCTAssertEqual(moved.map(\.id), [other.id, title.id])
        let entry = try XCTUnwrap(moved.first?.playlistEntryID)
        try await client.remove(entryID: entry, itemID: other.id, from: playlist, kind: .playlist)
        let remaining = try await client.entries(in: playlist, kind: .playlist)
        XCTAssertEqual(remaining.map(\.id), [title.id])
        let preserved = try await server.item(other.id)
        XCTAssertEqual(preserved.name, other.name)
    }

    private func awaitSearch(_ server: MediaServer, _ title: String) async throws -> MediaItem? {
        try await server.page(.search(title)).items.first { $0.name == title }
    }
}
