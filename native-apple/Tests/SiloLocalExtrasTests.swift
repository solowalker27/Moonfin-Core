import Foundation
import XCTest
@testable import MoonfinNative

final class SiloLocalExtrasTests: XCTestCase {
    func testOnlyUniqueOwnedPlayableExtrasUseTheTrailerAndFeatureCategories() throws {
        let parent = try JSONDecoder().decode(SiloTitle.self, from: Data(Self.parent.utf8))
        XCTAssertEqual(parent.localExtras.filter(\.kind.isTrailer).map(\.id), ["trailer", "teaser"])
        XCTAssertEqual(parent.localExtras.filter { !$0.kind.isTrailer }.map(\.id), ["feature", "cut"])
        XCTAssertEqual(parent.localExtras.map(\.fileID), ["71", "72", "92", "93"])
        XCTAssertEqual(parent.localExtras.first?.duration, 16)
        XCTAssertEqual(parent.localExtras.map(\.kind), [.trailer, .teaser, .behindTheScenes, .deletedScene])
        XCTAssertEqual(parent.positionSeconds, 24)
    }

    func testVerifiedExtraStartsItsOwnFileAndClosesWithoutAChildDetailRequest() async throws {
        let fixture = SiloExtrasTransport()
        let (client, parent, profile) = try await signedIn(fixture)
        let child = try await client.startExtraPlayback("trailer", parent: parent, forProfile: profile)
        XCTAssertEqual(child.plan.fileID, "71")
        XCTAssertEqual(child.plan.url.path, "/silo/api/v2/stream/trailer-session/video.mp4")
        XCTAssertEqual(child.plan.startSeconds, 0)
        let audio = try await child.audioTracks(for: child.plan)
        XCTAssertTrue(audio.isEmpty, "A child with only a file ID should not load a nonexistent catalog entry.")
        try await child.progress(playerSeconds: 5, paused: false)
        try await child.stop(playerSeconds: 6)
        let calls = await fixture.history
        XCTAssertEqual(calls, ["GET movie-parent", "capabilities", "START 71", "PROGRESS trailer-session 5.0", "STOP trailer-session 6.0"])
    }

    func testMissingExtraAndPreviousProfileCannotSendAStart() async throws {
        let fixture = SiloExtrasTransport()
        let (client, parent, profile) = try await signedIn(fixture)
        do {
            _ = try await client.startExtraPlayback("foreign", parent: parent, forProfile: profile)
            XCTFail("An extra outside the authorized parent must be rejected.")
        } catch SiloClientError.playbackUnavailable {}
        try await client.selectProfile(.init(id: "other", name: "Other", hasPIN: false, isPrimary: false, isChild: false), pin: nil)
        do {
            _ = try await client.startExtraPlayback("trailer", parent: parent, forProfile: profile)
            XCTFail("Changing profiles must invalidate the parent extras selection.")
        } catch is CancellationError {}
        let calls = await fixture.history
        XCTAssertEqual(calls, ["GET movie-parent"])
    }

    func testUnexpectedEffectiveFileIsReleasedBeforeItCanReportProgress() async throws {
        let fixture = SiloExtrasTransport(foreignFile: true)
        let (client, parent, profile) = try await signedIn(fixture)
        do {
            _ = try await client.startExtraPlayback("trailer", parent: parent, forProfile: profile)
            XCTFail("An extra negotiation must never become the parent feature.")
        } catch SiloClientError.playbackUnavailable {}
        let calls = await fixture.history
        XCTAssertEqual(calls, ["GET movie-parent", "capabilities", "START 71", "STOP trailer-session nil"])
    }

    private func signedIn(_ fixture: SiloExtrasTransport) async throws -> (SiloClient, SiloTitle, SiloClient.ProfileIdentity) {
        let client = SiloClient(baseURL: try XCTUnwrap(URL(string: "https://silo.example/silo")), deviceID: "fixture") {
            try await fixture.answer($0)
        }
        _ = try await client.signIn(username: "viewer", password: "fixture")
        try await client.selectProfile(.init(id: "family", name: "Family", hasPIN: true, isPrimary: true, isChild: false), pin: "1234")
        let identity = await client.activeProfile
        let profile = try XCTUnwrap(identity)
        let summary = try JSONDecoder().decode(SiloTitle.self, from: Data(#"{"content_id":"movie-parent","type":"movie","title":"Fixture Parent"}"#.utf8))
        let parent = try await client.detail(summary, forProfile: profile)
        return (client, parent, profile)
    }

    fileprivate static let parent = """
    {"content_id":"movie-parent","type":"movie","title":"Fixture Parent","position_seconds":24,
     "versions":[{"file_id":"parent-extended"}],"extras":[
      {"content_id":"trailer","file_id":71,"kind":"trailer","title":"Local Trailer","duration_seconds":16},
      {"content_id":"teaser","file_id":"72","kind":"teaser","title":"Local Teaser"},
      {"content_id":"feature","file_id":92,"kind":"behind_the_scenes"},
      {"content_id":"cut","file_id":"93","kind":"deleted_scene","title":"The Cut"},
      {"content_id":"fileless","kind":"bloopers"},
      {"content_id":"duplicate","file_id":97,"kind":"featurette"},
      {"content_id":"duplicate","file_id":98,"kind":"featurette"},
      {"content_id":"self-file","file_id":"parent-extended","kind":"clip"},
      {"content_id":"movie-parent","file_id":99,"kind":"other"},
      "malformed row",
      {"kind":"clip","file_id":100}
     ]}
    """
}

private actor SiloExtrasTransport {
    let foreignFile: Bool
    private(set) var history: [String] = []

    init(foreignFile: Bool = false) { self.foreignFile = foreignFile }

    func answer(_ request: URLRequest) throws -> (Data, Int) {
        let path = try XCTUnwrap(request.url?.path)
        switch path {
        case "/silo/api/v2/auth/login":
            return json(#"{"access_token":"access","refresh_token":"refresh","expires_in":3600,"user":{"id":"viewer","username":"viewer"}}"#)
        case "/silo/api/v2/profiles/family/verify-pin":
            return json(#"{"valid":true,"profile_token":"fixture-proof"}"#)
        default:
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer access")
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Profile-Id"), "family")
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Profile-Token"), "fixture-proof")
        }
        switch path {
        case "/silo/api/v2/catalog/items/movie-parent":
            history.append("GET movie-parent")
            return json(SiloLocalExtrasTests.parent)
        case "/silo/api/v2/playback/capabilities":
            history.append("capabilities")
            return json(#"{"allowed":true,"protocol_versions":[3],"installation_id":"extra-fixture","features":["fixed_media_file_v1"]}"#)
        case "/silo/api/v2/playback/start":
            let body = try fields(request)
            XCTAssertEqual(body["installation_id"] as? String, "extra-fixture")
            XCTAssertEqual(body["profile_id"] as? String, "family")
            XCTAssertEqual(body["start_position"] as? Double, 0)
            XCTAssertNil(body["allow_alternate_versions"], "The extra is already a single explicit provider file.")
            let file = try XCTUnwrap(body["file_id"] as? String)
            history.append("START \(file)")
            return json("""
            {"outcome":"playable","session_id":"trailer-session","playback_plan":{
              "delivery":"server_remux_hls","plan_id":"extra-plan","plan_attempt_key":"extra-key",
              "effective_media_file_id":\(foreignFile ? #""parent-extended""# : "71"),
              "stream":{"url":"/api/v2/stream/trailer-session/video.mp4?st=signed","container":"mp4","protocol":"hls"},
              "timeline":{"player_start_seconds":0,"timeline_offset_seconds":0}}}
            """)
        case "/silo/api/v2/playback/trailer-session/progress":
            let position = try XCTUnwrap(try fields(request)["position"] as? Double)
            history.append("PROGRESS trailer-session \(position)")
            return json("{}", 204)
        case "/silo/api/v2/playback/trailer-session":
            let body = try fields(request)
            XCTAssertEqual(request.httpMethod, "DELETE")
            XCTAssertNotNil(body["stop_id"])
            let position = (body["position"] as? Double).map { String($0) } ?? "nil"
            history.append("STOP trailer-session \(position)")
            return json("{}", 204)
        default:
            XCTFail("Unexpected Silo call \(path)")
            throw URLError(.unsupportedURL)
        }
    }

    private func fields(_ request: URLRequest) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
    }

    private func json(_ value: String, _ status: Int = 200) -> (Data, Int) { (Data(value.utf8), status) }
}
