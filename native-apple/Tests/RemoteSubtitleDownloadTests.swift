import Foundation
import XCTest
@testable import MoonfinNative

final class RemoteSubtitleDownloadTests: XCTestCase {
    // packages/server_emby/test/emby_items_api_test.dart and packages/server_jellyfin/lib/src/api/jellyfin_items_api.dart
    @MainActor
    func testAuthenticatedSearchAndOpaqueDownloadUseTheProviderRoutes() async throws {
        for kind in [ServerKind.jellyfin, .emby] {
            let trace = Transport(policy: #"{"EnableSubtitleDownloading":true}"#, appearingAfter: 2)
            let client = try client(kind, trace)
            let results = try await client.search(language: "fra")
            let track = try await client.download(try XCTUnwrap(results.first), delays: [.zero]) { true }
            XCTAssertEqual(track?.track.id, 9)
            XCTAssertEqual(track?.track.title, "Downloaded French")

            let requests = await trace.requests
            let policy = kind == .jellyfin ? "/prefix/Users/Me" : "/prefix/Users/viewer"
            let detail = "/prefix/Users/viewer/Items/feature"
            XCTAssertEqual(requests.map { $0.url?.path(percentEncoded: false) }, [
                policy, "/prefix/Items/feature/RemoteSearch/Subtitles/fra", policy, detail,
                "/prefix/Items/feature/RemoteSearch/Subtitles/local_provider+fr=opaque", detail, detail,
            ])
            let mutation = try XCTUnwrap(requests.first { $0.httpMethod == "POST" })
            XCTAssertTrue(mutation.url?.absoluteString.hasSuffix("/local_provider%2Bfr%3Dopaque") == true)
            XCTAssertNil(mutation.url?.query())
            XCTAssertNil(mutation.httpBody)
            let fieldQuery = requests.compactMap(\.url).filter { $0.path(percentEncoded: false) == detail }.map {
                URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems
            }
            XCTAssertEqual(fieldQuery.count, 3)
            XCTAssertTrue(fieldQuery.allSatisfy { $0 == [URLQueryItem(name: "Fields", value: "MediaSources,MediaStreams")] })
            XCTAssertTrue(requests.allSatisfy { $0.value(forHTTPHeaderField: "Authorization") == client.server.session.authorization })
        }
    }

    // packages/server_core/test/server_models_test.dart
    @MainActor
    func testPolicyDeniesBeforeSearchOrMutationAndBoundAccountMustMatch() async throws {
        for (policy, viewer) in [(#"{}"#, "viewer"), (#"{"IsAdministrator":true,"IsDisabled":true}"#, "viewer"),
                                 (#"{"EnableSubtitleManagement":true}"#, "somebody-else")] {
            let trace = Transport(policy: policy, user: viewer)
            let client = try client(.jellyfin, trace)
            let permission = try await client.hasPermission()
            XCTAssertFalse(permission)
            do {
                _ = try await client.search(language: "fra")
                XCTFail("An account without permission reached remote search.")
            } catch MediaServerError.http(403) {}
            let requests = await trace.requests
            XCTAssertEqual(requests.map { $0.url?.path(percentEncoded: false) }, ["/prefix/Users/Me", "/prefix/Users/Me"])
        }
    }

    @MainActor
    func testProviderPolicyIsRecheckedBeforeDownloadAndNoMutationIsRetried() async throws {
        let trace = Transport(policy: #"{"EnableSubtitleManagement":true}"#, denyAfterSearch: true)
        let client = try client(.emby, trace)
        let results = try await client.search(language: "fra")
        do {
            _ = try await client.download(try XCTUnwrap(results.first), delays: [.zero]) { true }
            XCTFail("A revoked account reached the download route.")
        } catch MediaServerError.http(403) {}
        let requests = await trace.requests
        XCTAssertEqual(requests.map(\.httpMethod), ["GET", "GET", "GET"])
    }

    // lib/util/subtitle_appearance_schedule.dart
    @MainActor
    func testPollingIsBoundedAndNeverActivatesTheDecoyOnAnotherVersion() async throws {
        let trace = Transport(policy: #"{"IsAdministrator":true}"#, appearingAfter: .max)
        let client = try client(.jellyfin, trace)
        let results = try await client.search(language: "fra")
        let track = try await client.download(try XCTUnwrap(results.first), delays: [.zero, .zero]) { true }
        XCTAssertNil(track)
        let count = await trace.polls
        let downloads = await trace.downloads
        XCTAssertEqual(count, 3)
        XCTAssertEqual(downloads, 1)
    }

    @MainActor
    func testAPlaybackSourceChangeDuringPollingCancelsInsteadOfActivatingAValidResult() async throws {
        let trace = Transport(policy: #"{"EnableSubtitleDownloading":true}"#, appearingAfter: 1)
        let client = try client(.jellyfin, trace)
        let results = try await client.search(language: "fra")
        var checks = 0
        do {
            _ = try await client.download(try XCTUnwrap(results.first), delays: [.zero]) {
                checks += 1
                return checks < 5
            }
            XCTFail("An invalidated playback source activated the old source subtitle.")
        } catch is CancellationError {}
        let requests = await trace.requests
        XCTAssertEqual(requests.filter { $0.httpMethod == "POST" }.count, 1)
        XCTAssertEqual(requests.filter { $0.url?.path(percentEncoded: false) == "/prefix/Users/viewer/Items/feature" }.count, 2)
    }

    @MainActor
    func testARefreshedSubtitleIsIdentifiedWhenJellyfinReusesAnExistingIndex() async throws {
        let trace = Transport(policy: #"{"IsAdministrator":true}"#, renumbersExistingTrack: true)
        let client = try client(.jellyfin, trace)
        let results = try await client.search(language: "fra")
        let track = try await client.download(try XCTUnwrap(results.first), delays: [.zero]) { true }
        XCTAssertEqual(track?.track.id, 5)
        XCTAssertEqual(track?.track.title, "Downloaded French")
        XCTAssertEqual(track?.tracks.map(\.id), [4, 6, 5])
    }

    @MainActor
    func testMultipleNewTracksLeaveTheCurrentSelectionUnchangedWhenTheDownloadIsAmbiguous() async throws {
        let trace = Transport(policy: #"{"IsAdministrator":true}"#, multipleDownloadsAppear: true)
        let client = try client(.jellyfin, trace)
        let results = try await client.search(language: "fra")
        let track = try await client.download(try XCTUnwrap(results.first), delays: [.zero]) { true }
        XCTAssertNil(track)
    }

    private func client(_ kind: ServerKind, _ trace: Transport) throws -> RemoteSubtitleDownloadClient {
        let address = try XCTUnwrap(URL(string: "https://media.example.invalid/prefix"))
        let server = MediaServer(session: ServerSession(baseURL: address, serverName: "Fixture", kind: kind,
                                                        userID: "viewer", userName: "Viewer", token: "fixture", deviceID: "iphone"))
        return RemoteSubtitleDownloadClient(server: server, itemID: "feature", sourceID: "selected") {
            try await trace.respond(to: $0)
        }
    }

    private actor Transport {
        let policy: String
        let appearingAfter: Int
        let user: String
        let denyAfterSearch: Bool
        let renumbersExistingTrack: Bool
        let multipleDownloadsAppear: Bool
        private(set) var requests: [URLRequest] = []
        private(set) var downloads = 0
        private(set) var polls = 0
        private var searched = false

        init(policy: String, user: String = "viewer", appearingAfter: Int = 1, denyAfterSearch: Bool = false,
             renumbersExistingTrack: Bool = false, multipleDownloadsAppear: Bool = false) {
            self.policy = policy
            self.user = user
            self.appearingAfter = appearingAfter
            self.denyAfterSearch = denyAfterSearch
            self.renumbersExistingTrack = renumbersExistingTrack
            self.multipleDownloadsAppear = multipleDownloadsAppear
        }

        func respond(to request: URLRequest) throws -> Data {
            requests.append(request)
            let path = request.url?.path(percentEncoded: false) ?? ""
            if path.hasSuffix("/Users/Me") || path.hasSuffix("/Users/viewer") {
                let current = denyAfterSearch && searched ? "{}" : policy
                return Data(#"{"Id":"\#(user)","Policy":\#(current)}"#.utf8)
            }
            if path.hasSuffix("/Subtitles/fra") {
                searched = true
                return Data(#"[{"Id":"local_provider+fr=opaque","Name":"Fixture French","Language":"fra","Format":"srt"}]"#.utf8)
            }
            if request.httpMethod == "POST", path.hasSuffix("/Subtitles/local_provider+fr=opaque") {
                downloads += 1
                return Data()
            }
            if path.hasSuffix("/Items/feature") {
                if downloads > 0 { polls += 1 }
                let decoy = #"{"Index":9,"Type":"Subtitle","Codec":"srt","IsExternal":true,"Title":"Wrong version"}"#
                let existingEnglish = #"{"Index":4,"Type":"Subtitle","Codec":"srt","IsExternal":true,"Title":"Existing English","Path":"/media/feature.en.srt"}"#
                var selected = [existingEnglish]
                let ready = polls >= appearingAfter
                if renumbersExistingTrack {
                    let existingFrenchIndex = ready ? 6 : 5
                    selected.append(#"{"Index":\#(existingFrenchIndex),"Type":"Subtitle","Codec":"srt","IsExternal":true,"Title":"Existing French","Path":"/media/feature.fr.srt"}"#)
                }
                if ready {
                    let newIndex = renumbersExistingTrack ? 5 : 9
                    selected.append(#"{"Index":\#(newIndex),"Type":"Subtitle","Codec":"srt","IsExternal":true,"Title":"Downloaded French","Path":"/media/feature.fra.srt"}"#)
                    if multipleDownloadsAppear {
                        selected.append(#"{"Index":11,"Type":"Subtitle","Codec":"srt","IsExternal":true,"Title":"Another French subtitle","Path":"/media/feature.fre.srt"}"#)
                    }
                }
                return Data(#"""
                {"MediaSources":[{"Id":"other","MediaStreams":[\#(decoy)]},
                                 {"Id":"selected","MediaStreams":[\#(selected.joined(separator: ","))]}]}
                """#.utf8)
            }
            throw MediaServerError.http(404)
        }
    }
}
