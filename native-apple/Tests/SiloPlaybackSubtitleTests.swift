import Foundation
import XCTest
@testable import MoonfinNative

final class SiloPlaybackSubtitleTests: XCTestCase {
    func testSiloLoadsOnlyCurrentFileSidecarsWithProfileProofAndPreservedURL() async throws {
        let client = makeClient { request in
            let path = request.url?.path
            switch path {
            case "/moon/api/v2/playback/start":
                let data = try XCTUnwrap(request.httpBody)
                let body = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
                let context = try XCTUnwrap(body["client_playback_context"] as? [String: Any])
                let deliveries = try XCTUnwrap(context["deliveries"] as? [String: [String: Any]])
                let support = try XCTUnwrap(deliveries["hls"]?["subtitles"] as? [String: Bool])
                XCTAssertEqual(support["sidecar_text"], true)
                XCTAssertEqual(support["embedded_bitmap"], false)
                XCTAssertEqual(support["ass_styling"], false)
                return Self.plan(url: "/api/v2/stream/session-1/subtitles/0.ass?file_id=4598&external_subtitle_key=abc%2Bdef")
            case "/moon/api/v2/stream/session-1/subtitles/0.ass":
                XCTAssertEqual(request.url?.query, "file_id=4598&external_subtitle_key=abc%2Bdef")
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer access")
                XCTAssertEqual(request.value(forHTTPHeaderField: "X-Profile-Id"), "family")
                XCTAssertEqual(request.value(forHTTPHeaderField: "X-Profile-Token"), "proof")
                return Self.ass
            default: return try Self.authenticatedFixture(request)
            }
        }
        try await open(client)
        let playback = try await client.startPlayback(item(), startSeconds: 600)
        let plan = playback.plan
        XCTAssertEqual(plan.subtitles.map(\.title), ["External"])
        let track = try XCTUnwrap(plan.subtitles.first)
        XCTAssertEqual(plan.selectedSubtitleID, track.id)
        let captions = try await playback.loadSubtitle(track, for: plan)
        XCTAssertEqual(captions.text(at: plan.sourcePosition(1)), "Example, text\nSecond line")
        XCTAssertNil(captions.text(at: plan.sourcePosition(4)))
    }

    func testSidecarsFollowTheEffectiveFileWhenSiloUsesAnotherVersion() async throws {
        let client = makeClient { request in
            switch request.url?.path {
            case "/moon/api/v2/playback/start":
                let body = try XCTUnwrap(request.httpBody)
                let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
                XCTAssertEqual(payload["file_id"] as? String, "4598")
                return Self.plan(url: "/api/v2/stream/session-1/subtitles/0.ass?file_id=7342",
                                 fileID: "7342", effectiveFile: 7342)
            case "/moon/api/v2/playback/session-1/replan":
                return Self.plan(url: "/api/v2/stream/session-1/subtitles/0.ass?file_id=7342&st=next",
                                 revision: "plan-2", fileID: "7342")
            case "/moon/api/v2/stream/session-1/subtitles/0.ass":
                let query = try XCTUnwrap(URLComponents(url: try XCTUnwrap(request.url),
                                                        resolvingAgainstBaseURL: false)?.queryItems)
                XCTAssertTrue(query.contains(URLQueryItem(name: "file_id", value: "7342")))
                XCTAssertEqual(request.value(forHTTPHeaderField: "X-Profile-Id"), "family")
                return Self.ass
            default: return try Self.authenticatedFixture(request)
            }
        }
        try await open(client)
        let playback = try await client.startPlayback(item(), startSeconds: 590)
        let original = playback.plan
        XCTAssertEqual(original.subtitles.map(\.id), ["file:7342:subtitle:0"])
        let sidecar = try XCTUnwrap(original.subtitles.first)
        let replacement = try await playback.changeQuality(.mbps4, playerSeconds: 1)
        let newSidecar = try XCTUnwrap(replacement.subtitles.first)
        XCTAssertEqual(newSidecar.id, sidecar.id)
        let cues = try await playback.loadSubtitle(newSidecar, for: replacement)
        XCTAssertNotNil(cues.text(at: replacement.sourcePosition(1)))
    }

    func testSiloDropsASidecarWhichReturnsAfterThePlanOrProfileChanges() async throws {
        for changesProfile in [false, true] {
            let pending = SubtitleRequestGate()
            let client = makeClient { request in
                switch request.url?.path {
                case "/moon/api/v2/playback/start":
                    return Self.plan(url: "/api/v2/stream/session-1/subtitles/0.ass?file_id=4598")
                case "/moon/api/v2/playback/session-1/replan":
                    return Self.plan(url: "/api/v2/stream/session-1/subtitles/0.ass?file_id=4598", revision: "plan-2")
                case "/moon/api/v2/stream/session-1/subtitles/0.ass":
                    await pending.wait()
                    return Self.ass
                default: return try Self.authenticatedFixture(request)
                }
            }
            try await open(client)
            let playback = try await client.startPlayback(item(), startSeconds: 0)
            let oldPlan = playback.plan
            let oldTrack = try XCTUnwrap(oldPlan.subtitles.first)
            let inflight = Task { try await playback.loadSubtitle(oldTrack, for: oldPlan) }
            await pending.waitForRequest()
            if changesProfile {
                try await client.selectProfile(SiloProfile(id: "open", name: "Open", hasPIN: false,
                                                          isPrimary: false, isChild: false))
            } else {
                _ = try await playback.changeQuality(.mbps4, playerSeconds: 1)
            }
            await pending.finish()
            do {
                _ = try await inflight.value
                XCTFail("A sidecar response for a retired profile or plan must be dropped.")
            } catch is CancellationError {}
        }
    }

    private func makeClient(transport: @escaping SiloClient.Transport) -> SiloClient {
        SiloClient(baseURL: URL(string: "https://silo.example/moon")!, deviceID: "fixture", transport: transport)
    }

    private func open(_ client: SiloClient) async throws {
        _ = try await client.signIn(username: "alice", password: "secret")
        try await client.selectProfile(SiloProfile(id: "family", name: "Family", hasPIN: true,
                                                   isPrimary: true, isChild: false), pin: "1234")
    }

    private func item() throws -> SiloTitle {
        try JSONDecoder().decode(SiloTitle.self, from: Data("""
        {"content_id":"movie-1","title":"Movie","type":"movie","versions":[{"file_id":"4598","resolution":"1080p"}]}
        """.utf8))
    }

    private static func plan(url: String, revision: String = "plan-1", fileID: String = "4598",
                             effectiveFile: Int? = nil) -> (Data, Int) {
        let effective = effectiveFile.map { #""effective_media_file_id":\#($0),"# } ?? ""
        return json("""
        {"outcome":"playable","session_id":"session-1","playback_plan":{
          "plan_id":"\(revision)","plan_attempt_key":"v3:\(revision)","delivery":"server_transcode_hls",
          \(effective)
          "stream":{"url":"/api/v2/playback/transcode/session-1/master.m3u8?st=signed","container":"hls"},
          "timeline":{"timeline_offset_seconds":590,"player_start_seconds":0},
          "subtitle":{"mode":"render","track_id":"file:\(fileID):subtitle:0","inventory":[
            {"track_id":"file:\(fileID):subtitle:0","combined_index":0,"source":"external","delivery":"sidecar",
             "label":"External","url":"\(url)"},
            {"track_id":"file:9999:subtitle:1","combined_index":1,"source":"downloaded","delivery":"sidecar",
             "url":"/api/v2/stream/session-1/subtitles/1.vtt?file_id=9999"},
            {"track_id":"file:4598:subtitle:2","combined_index":2,"source":"external","delivery":"sidecar",
             "url":"https://redirect.invalid/moon/api/v2/stream/session-1/subtitles/2.vtt?file_id=4598"},
            {"track_id":"file:4598:subtitle:3","combined_index":3,"source":"external","delivery":"sidecar",
             "url":"/api/v2/stream/stale/subtitles/3.vtt?file_id=4598"},
            {"track_id":"file:4598:subtitle:4","combined_index":4,"source":"external","delivery":"sidecar",
             "url":"/api/v2/stream/session-1/subtitles/4.vtt?file_id=9999"},
            {"track_id":"file:4598:subtitle:5","combined_index":5,"source":"external","delivery":"sidecar",
             "url":"/api/v2/stream/session-1/subtitles/6.vtt?file_id=4598"},
            {"track_id":"file:4598:subtitle:6","combined_index":6,"source":"external","delivery":"sidecar",
             "url":"/api/v2/stream/session-1/subtitles/6.vtt?file_id=4598&token=untrusted"}
          ]}
        }}
        """)
    }

    private static let ass = json("""
    [Script Info]
    Title: Fixture
    [Events]
    Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text
    Dialogue: 0,0:09:50.50,0:09:53.00,Default,,0,0,0,,{\\i1}Example, text\\NSecond line
    """)

    private static func authenticatedFixture(_ request: URLRequest) throws -> (Data, Int) {
        switch request.url?.path {
        case "/moon/api/v2/auth/login":
            return json("""
            {"access_token":"access","refresh_token":"refresh","expires_in":3600,"user":{"id":"1","username":"alice"}}
            """)
        case "/moon/api/v2/profiles/family/verify-pin":
            return json("""
            {"valid":true,"profile_token":"proof"}
            """)
        case "/moon/api/v2/playback/capabilities":
            return json("""
            {"allowed":true,"protocol_versions":[3],"installation_id":"install-1"}
            """)
        default:
            XCTFail("Unexpected Silo request \(request.url?.path ?? "")")
            throw URLError(.unsupportedURL)
        }
    }

    private static func json(_ text: String) -> (Data, Int) { (Data(text.utf8), 200) }
}

private actor SubtitleRequestGate {
    private var request: CheckedContinuation<Void, Never>?
    private var started: CheckedContinuation<Void, Never>?

    func wait() async {
        await withCheckedContinuation { continuation in
            request = continuation
            started?.resume()
            started = nil
        }
    }

    func waitForRequest() async {
        if request == nil { await withCheckedContinuation { started = $0 } }
    }

    func finish() {
        request?.resume()
        request = nil
    }
}
