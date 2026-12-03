import AVFoundation
import Foundation
import XCTest
@testable import MoonfinNative

final class PlexCinemaPrerollTests: XCTestCase {
    // packages/server_plex/test/plex_items_api_test.dart
    func testCinemaQueueUsesTheAuthenticatedServerIdentityAndKeepsOnlyOrderedPrerolls() async throws {
        let server = try fixtureServer()
        let requests = RequestTrace()
        let clips = try await server.cinemaPrerolls(for: "42", transport: { request in
            await requests.record(request)
            switch request.url?.path() {
            case "/plex/identity":
                return Data(#"{"MediaContainer":{"machineIdentifier":"fixture-machine"}}"#.utf8)
            case "/plex/playQueues":
                return Data(#"""
                {"MediaContainer":{"Metadata":[
                    {"ratingKey":"8","title":"Local pre-roll","type":"clip","duration":18000},
                    {"ratingKey":"9","title":"Trailer","type":"clip","subtype":"trailer","duration":12000},
                    {"ratingKey":"42","title":"Feature","type":"movie"},
                    {"ratingKey":"10","title":"Unrelated item after the feature","type":"clip","duration":15000}
                ]}}
                """#.utf8)
            default:
                throw MediaServerError.invalidURL
            }
        })
        let recorded = await requests.entries
        XCTAssertEqual(recorded.map(\.httpMethod), ["GET", "POST"])
        XCTAssertEqual(recorded.map { $0.value(forHTTPHeaderField: "X-Plex-Token") }, ["issued-token", "issued-token"])
        XCTAssertEqual(recorded.map { $0.value(forHTTPHeaderField: "X-Plex-Client-Identifier") }, ["iPhone", "iPhone"])
        let queue = try XCTUnwrap(recorded.last?.url)
        XCTAssertEqual(URLComponents(url: queue, resolvingAgainstBaseURL: false)?.queryItems, [
            URLQueryItem(name: "type", value: "video"),
            URLQueryItem(name: "uri", value: "server://fixture-machine/com.plexapp.plugins.library/library/metadata/42"),
            URLQueryItem(name: "extrasPrefixCount", value: "2"),
        ])
        XCTAssertEqual(clips.map(\.id), ["8", "9"])
        XCTAssertEqual(clips.map(\.type), ["Video", "Trailer"])
        XCTAssertEqual(clips.map(\.runtimeTicks), [180_000_000, 120_000_000])
    }

    func testAPlayQueueWithoutItsFeatureDoesNotPromoteOtherClips() throws {
        let data = Data(#"""
        {"MediaContainer":{"Metadata":[{"ratingKey":"8","title":"Unrelated clip","type":"clip","duration":12000}]}}
        """#.utf8)
        XCTAssertEqual(try PlexCatalog.decodeCinemaPrerolls(data, before: "42").map(\.id), [])
    }

    @MainActor
    func testStockPlexPlaysItsLocalPrerollBeforeTheSelectedFeatureVersion() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_LIVE_PLEX_CINEMA_URL"],
              let url = URL(string: address), url.host() == "127.0.0.1" else {
            throw XCTSkip("Run with the disposable unclaimed Plex Cinema fixture.")
        }
        let featureID = try XCTUnwrap(environment["MOONFIN_LIVE_PLEX_CINEMA_ITEM"])
        let session = ServerSession(baseURL: url, serverName: "Plex Cinema Fixture", kind: .plex,
                                    userID: "", userName: "Local", token: "", deviceID: "moonfin-cinema-test-\(UUID())")
        let server = MediaServer(session: session)
        let movie = try await server.item(featureID)
        let source = try XCTUnwrap(movie.mediaSources?.last?.id)
        let feature = PlaybackRequest(title: movie.name, itemID: movie.id, serverURL: url,
                                      userID: session.userID, authorization: session.authorization, accessToken: session.token,
                                      usesJellyfinEDL: false, mediaSourceID: source, runtimeTicks: movie.runtimeTicks,
                                      deviceID: session.deviceID, serverKind: .plex, accountID: session.accountID)
        let clips = try await server.cinemaPrerolls(for: feature.itemID)
        var queue = PlaybackQueue(request: feature,
                                  prerolls: CinemaModePlan.requests(from: clips, before: feature, skipButton: true))
        XCTAssertEqual(clips.count, 1)
        XCTAssertEqual(queue.current.itemID, clips.first?.id)
        XCTAssertNotEqual(queue.current.itemID, feature.itemID)
        let preview = NativePlayerSession(request: queue.current)
        defer { preview.stop() }
        await preview.start()
        let previewPart = try await waitForDecodedPlayback(preview)
        try await waitForServerSession(server, playing: queue.current.itemID, excluding: feature.itemID)
        await preview.stopAndWaitForReporting()

        XCTAssertTrue(queue.advanceCinemaPreroll(playbackID: queue.playbackID))
        XCTAssertEqual(queue.current.mediaSourceID, source)
        let main = NativePlayerSession(request: queue.current)
        defer { main.stop() }
        await main.start()
        let featurePart = try await waitForDecodedPlayback(main)
        try await waitForServerSession(server, playing: feature.itemID, excluding: try XCTUnwrap(clips.first?.id))
        let expected = try await PlaybackServer(request: feature, baseURL: url).resolve()
        XCTAssertNotEqual(previewPart.path(), featurePart.path())
        XCTAssertEqual(featurePart.path(), expected.url.path())
        XCTAssertEqual(expected.sourceID, source)
    }

    @MainActor
    private func waitForDecodedPlayback(_ session: NativePlayerSession) async throws -> URL {
        let deadline = ContinuousClock.now + .seconds(12)
        repeat {
            if let prompt = session.prompt { throw PlaybackFailure(prompt.message) }
            if session.player.rate > 0, session.navigationPosition > 0.15,
               let asset = session.player.currentItem?.asset as? AVURLAsset { return asset.url }
            try await Task.sleep(for: .milliseconds(40))
        } while ContinuousClock.now < deadline
        throw PlaybackFailure("The disposable Plex media did not decode.")
    }

    private func waitForServerSession(_ server: MediaServer, playing current: String, excluding other: String) async throws {
        let request = try server.request(path: ["status", "sessions"])
        let deadline = ContinuousClock.now + .seconds(7)
        repeat {
            let data = try await server.send(request)
            let response = try JSONDecoder().decode(SessionResponse.self, from: data)
            let ids = response.MediaContainer.Metadata?.map(\.ratingKey) ?? []
            if ids.contains(current) {
                XCTAssertFalse(ids.contains(other))
                return
            }
            try await Task.sleep(for: .milliseconds(100))
        } while ContinuousClock.now < deadline
        XCTFail("Plex did not report title \(current) in its active sessions.")
    }

    private func fixtureServer() throws -> MediaServer {
        let address = try XCTUnwrap(URL(string: "https://media.example.invalid/plex"))
        return MediaServer(session: ServerSession(baseURL: address, serverName: "Fixture", kind: .plex,
                                                  userID: "viewer", userName: "Viewer", token: "issued-token", deviceID: "iPhone"))
    }

    private struct SessionResponse: Decodable {
        struct Container: Decodable {
            struct Title: Decodable { let ratingKey: String }
            let Metadata: [Title]?
        }
        let MediaContainer: Container
    }

    private actor RequestTrace {
        private(set) var entries: [URLRequest] = []
        func record(_ request: URLRequest) { entries.append(request) }
    }
}
