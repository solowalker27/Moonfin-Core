import Foundation
import XCTest
@testable import MoonfinNative

final class PlexRemoteSubtitlePolicyTests: XCTestCase {
    @MainActor
    func testPlexDownloadUsesItsSearchKeyThenPollsOnlyTheCurrentPart() async throws {
        let fixture = Fixture()
        let client = try client(fixture)
        let result = try await search(client)
        let selection = try await client.download(result, delays: [.zero]) { true }
        XCTAssertEqual(selection?.track.plexSource?.path, "/library/streams/105")
        XCTAssertEqual(selection?.tracks.compactMap { $0.plexSource?.path }, ["/library/streams/104", "/library/streams/105"])
        let state = await fixture.record
        XCTAssertEqual(state.methods, ["GET", "GET", "GET", "GET", "PUT", "GET", "GET"])
        XCTAssertEqual(state.mutationPath, "/plex/library/metadata/77/subtitles")
        XCTAssertEqual(state.mutationKey, "/library/streams/901")
        XCTAssertEqual(state.polls, 2)
    }

    @MainActor
    func testPlexDoesNotMutateWhenTheSelectedPartDisappears() async throws {
        let fixture = Fixture(missingPart: true)
        let client = try client(fixture)
        let result = try await search(client)
        do {
            _ = try await client.download(result, delays: [.zero]) { true }
            XCTFail("The subtitle was accepted for a part no longer in the selected version.")
        } catch is PlaybackFailure {}
        let state = await fixture.record
        XCTAssertNil(state.mutationKey)
    }

    @MainActor
    func testPlexExpiredAccountCannotReachTheDownloadRoute() async throws {
        let fixture = Fixture(revokeAfterSearch: true)
        let client = try client(fixture)
        let result = try await search(client)
        do {
            _ = try await client.download(result, delays: [.zero]) { true }
            XCTFail("The subtitle was downloaded under a revoked Plex profile.")
        } catch MediaServerError.http(401) {}
        let state = await fixture.record
        XCTAssertEqual(state.methods, ["GET", "GET", "GET"])
        XCTAssertNil(state.mutationKey)
    }

    @MainActor
    func testPlexPartChangeDuringRefreshCannotActivateTheOutgoingCaption() async throws {
        let fixture = Fixture()
        let client = try client(fixture)
        let result = try await search(client)
        var validations = 0
        do {
            _ = try await client.download(result, delays: [.zero]) {
                validations += 1
                return validations < 7
            }
            XCTFail("The outgoing part’s download returned after playback advanced.")
        } catch is CancellationError {}
        let state = await fixture.record
        XCTAssertEqual(state.mutationKey, "/library/streams/901")
        XCTAssertEqual(state.polls, 2)
    }

    @MainActor
    private func search(_ client: RemoteSubtitleDownloadClient) async throws -> RemoteSubtitleResult {
        let results = try await client.search(language: "eng")
        return try XCTUnwrap(results.first)
    }

    private func client(_ fixture: Fixture) throws -> RemoteSubtitleDownloadClient {
        let account = ServerSession(baseURL: try XCTUnwrap(URL(string: "https://media.example.invalid/plex")),
                                    serverName: "Plex Fixture", kind: .plex, userID: "viewer", userName: "Viewer",
                                    token: "plex-subtitle-token", deviceID: "fixture-client")
        return RemoteSubtitleDownloadClient(server: MediaServer(session: account), itemID: "77", sourceID: "2",
                                            plexPartID: 22) { try await fixture.respond($0) }
    }

    private actor Fixture {
        struct State: Sendable {
            var methods: [String] = []
            var mutationPath: String?
            var mutationKey: String?
            var polls = 0
        }

        private(set) var record = State()
        let missingPart: Bool
        let revokeAfterSearch: Bool
        private var searched = false

        init(missingPart: Bool = false, revokeAfterSearch: Bool = false) {
            self.missingPart = missingPart
            self.revokeAfterSearch = revokeAfterSearch
        }

        func respond(_ request: URLRequest) throws -> Data {
            guard request.value(forHTTPHeaderField: "X-Plex-Token") == "plex-subtitle-token",
                  request.value(forHTTPHeaderField: "X-Plex-Client-Identifier") == "fixture-client" else {
                throw MediaServerError.http(401)
            }
            let method = request.httpMethod ?? "GET"
            record.methods.append(method)
            switch (method, request.url?.path()) {
            case ("GET", "/plex/"):
                if revokeAfterSearch && searched { throw MediaServerError.http(401) }
                return Data(#"{"MediaContainer":{"allowSync":false}}"#.utf8)
            case ("GET", "/plex/library/metadata/77/subtitles"):
                searched = true
                return Data(#"{"MediaContainer":{"Stream":[{"id":"901","format":"srt","title":"English","languageCode":"eng"}]}}"#.utf8)
            case ("PUT", "/plex/library/metadata/77/subtitles"):
                record.mutationPath = request.url?.path()
                let query = request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems }
                guard query == [URLQueryItem(name: "key", value: "/library/streams/901")] else {
                    throw MediaServerError.http(422)
                }
                record.mutationKey = "/library/streams/901"
                return Data()
            case ("GET", "/plex/library/metadata/77"):
                if record.mutationKey != nil { record.polls += 1 }
                let existing = #"{"id":104,"index":2,"streamType":3,"title":"English","codec":"srt","key":"/library/streams/104"}"#
                let downloaded = #"{"id":105,"index":3,"streamType":3,"title":"English","codec":"srt","key":"/library/streams/105"}"#
                let decoy = #"{"id":125,"index":3,"streamType":3,"title":"English","codec":"srt","key":"/library/streams/66"}"#
                let activeTracks = record.polls >= 2 ? [existing, downloaded] : [existing]
                let activePart = missingPart ? "" : #",{"id":22,"key":"/library/parts/22/file.mp4","Stream":[\#(activeTracks.joined(separator: ","))]}"#
                return Data(#"""
                    {"MediaContainer":{"Metadata":[{"ratingKey":"77","Media":[
                        {"id":1,"Part":[{"id":17,"key":"/library/parts/17/file.mp4","Stream":[\#(decoy)]}]},
                        {"id":2,"Part":[{"id":21,"key":"/library/parts/21/file.mp4","Stream":[\#(decoy)]}\#(activePart)]}
                    ]}]}}
                    """#.utf8)
            default:
                throw MediaServerError.http(404)
            }
        }
    }
}
