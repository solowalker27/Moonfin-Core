import AVFoundation
import XCTest
@testable import MoonfinNative

@MainActor
final class AudiobookNowPlayingTests: XCTestCase {
    func testCoverUsesTheBookFirstAndThenItsAlbumForBothProviders() throws {
        let input = Data("""
            [{"Id":"book","Name":"Book","Type":"AudioBook","ImageTags":{"Primary":"own-tag"},"AlbumId":"album","AlbumPrimaryImageTag":"album-tag"},
             {"Id":"part","Name":"Part","Type":"Audio","AlbumId":"album","AlbumPrimaryImageTag":"album-tag"},
             {"Id":"bare","Name":"Bare","Type":"AudioBook"}]
            """.utf8)
        let items = try JSONDecoder().decode([MediaItem].self, from: input)
        for kind in [ServerKind.jellyfin, .emby] {
            let account = ServerSession(baseURL: URL(string: "https://media.example.test/proxy")!, serverName: "Fixture", kind: kind,
                userID: "viewer", userName: "Viewer", token: "artwork-token", deviceID: "test-device")
            let server = MediaServer(session: account)
            let book = try XCTUnwrap(server.audiobookArtwork(for: items[0]))
            let album = try XCTUnwrap(server.audiobookArtwork(for: items[1]))
            XCTAssertEqual(book.path, "/proxy/Items/book/Images/Primary")
            XCTAssertEqual(album.path, "/proxy/Items/album/Images/Primary")
            let query = URLComponents(url: album, resolvingAgainstBaseURL: false)?.queryItems ?? []
            XCTAssertTrue(query.contains(URLQueryItem(name: "maxHeight", value: "720")))
            XCTAssertTrue(query.contains(URLQueryItem(name: "tag", value: "album-tag")))
            XCTAssertTrue(query.contains(URLQueryItem(name: kind.artworkTokenParameter, value: "artwork-token")))
            XCTAssertNil(server.audiobookArtwork(for: items[2]))
        }
    }

    func testObservableTransportPreservesPauseAndReportsTheOriginalTimelineAfterSeeking() async throws {
        let media = try XCTUnwrap(Bundle.main.url(forResource: "Demo", withExtension: "mp4"))
        let request = PlaybackRequest(title: "Book", itemID: "book", serverURL: nil, userID: "viewer", authorization: "",
            accessToken: "", usesJellyfinEDL: false, runtimeTicks: 180_000_000, localURL: media, isAudio: true, isAudiobook: true)
        let session = NativePlayerSession(request: request, startsPaused: true)
        await session.start()
        defer { session.stop() }
        XCTAssertFalse(session.audiobookPlaybackState.isPlaying)
        XCTAssertEqual(session.audiobookPlaybackState.duration, 18)
        await session.seekFromNavigation(to: 8)
        XCTAssertEqual(session.audiobookPlaybackState.position, 8, accuracy: 0.2)
        XCTAssertFalse(session.audiobookPlaybackState.isPlaying)
        session.togglePlayback()
        for _ in 0..<50 where !session.audiobookPlaybackState.isPlaying {
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertTrue(session.audiobookPlaybackState.isPlaying)
        XCTAssertEqual(session.player.defaultRate, 1)
    }

    #if os(iOS)
    func testOfflineCoverSurvivesReopeningTheDownloadIndexAndIsRemovedWithTheMedia() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: folder) }
        let media = try XCTUnwrap(Bundle.main.url(forResource: "Demo", withExtension: "mp4"))
        let cover = try XCTUnwrap(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jh8kAAAAASUVORK5CYII="))
        let library = DownloadLibrary(folder: folder)
        library.download(itemID: "book", title: "Book", accountID: "profile", request: URLRequest(url: media),
                         runtimeTicks: 180_000_000, mediaType: "AudioBook", coverArtwork: cover)
        for _ in 0..<50 where library.items(for: "profile").isEmpty {
            try await Task.sleep(for: .milliseconds(25))
        }
        let reopened = DownloadLibrary(folder: folder)
        let item = try XCTUnwrap(reopened.items(for: "profile").first)
        let artwork = try XCTUnwrap(reopened.audiobookArtwork(for: item))
        XCTAssertEqual(try Data(contentsOf: artwork), cover)
        reopened.remove(item)
        XCTAssertFalse(FileManager.default.fileExists(atPath: artwork.path))
    }
    #endif
}
