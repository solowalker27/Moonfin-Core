import Foundation
import XCTest
@testable import MoonfinNative

final class SiloBitmapSubtitleTests: XCTestCase {
    func testBitmapUsesTheTranscodedPlanAndOffKeepsAudioAndTheSourceClock() async throws {
        let transport = SiloBitmapTransport()
        let session = try await open(transport)
        let initial = session.plan
        let choice = try XCTUnwrap(initial.embeddedSubtitles.choices.first)
        XCTAssertEqual(initial.embeddedSubtitles.choices.map(\.id), ["file:effective:subtitle:7"])
        XCTAssertNil(initial.embeddedSubtitles.burnedSubtitleID)
        let burned = try await session.changeEmbeddedSubtitle(choice, for: initial, playerSeconds: 7)
        XCTAssertEqual(burned.embeddedSubtitles.selected, choice)
        XCTAssertEqual(burned.embeddedSubtitles.burnedSubtitleID, choice.id)
        XCTAssertNil(burned.embeddedSubtitles.sidecar)
        XCTAssertEqual(burned.url, initial.url)
        XCTAssertEqual(burned.selectedAudioID, "file:effective:audio:1")
        let off = try await session.changeEmbeddedSubtitle(nil, for: burned, playerSeconds: 12)
        XCTAssertNil(off.embeddedSubtitles.burnedSubtitleID)
        XCTAssertNil(off.embeddedSubtitles.selected)
        XCTAssertEqual(off.url, burned.url)
        XCTAssertEqual(off.selectedAudioID, burned.selectedAudioID)
        let calls = await transport.operations
        XCTAssertEqual(calls, [7, nil])
    }

    func testIncompatibleBitmapResponsesDoNotAcknowledgeSelectionOrLoadSidecars() async throws {
        for response in [SiloBitmapTransport.Response.sidecar, .remux, .conflictingIdentity] {
            let transport = SiloBitmapTransport(response: response)
            let session = try await open(transport)
            let choice = try XCTUnwrap(session.plan.embeddedSubtitles.choices.first)
            let updated = try await session.changeEmbeddedSubtitle(choice, for: session.plan, playerSeconds: 7)
            XCTAssertNil(updated.embeddedSubtitles.selected)
            XCTAssertNil(updated.embeddedSubtitles.burnedSubtitleID)
            XCTAssertNil(updated.embeddedSubtitles.sidecar)
            let calls = await transport.operations
            XCTAssertEqual(calls, [7])
        }
    }

    private func open(_ transport: SiloBitmapTransport) async throws -> SiloPlaybackSession {
        let client = SiloClient(baseURL: try XCTUnwrap(URL(string: "https://silo.example/moon")), deviceID: "fixture") {
            try await transport.answer($0)
        }
        _ = try await client.signIn(username: "alice", password: "secret")
        try await client.selectProfile(SiloProfile(id: "family", name: "Family", hasPIN: true,
                                                   isPrimary: true, isChild: false), pin: "1234")
        let item = try JSONDecoder().decode(SiloTitle.self, from: Data("""
        {"content_id":"movie-1","title":"Movie","type":"movie","versions":[{"file_id":"requested"}]}
        """.utf8))
        return try await client.startPlayback(item, startSeconds: 0)
    }
}

private actor SiloBitmapTransport {
    enum Response { case burned, sidecar, remux, conflictingIdentity }

    let response: Response
    private(set) var operations: [Int?] = []

    init(response: Response = .burned) { self.response = response }

    func answer(_ request: URLRequest) throws -> (Data, Int) {
        let path = try XCTUnwrap(request.url?.path)
        switch path {
        case "/moon/api/v2/auth/login":
            return json(#"{"access_token":"test-access","refresh_token":"test-refresh","expires_in":3600,"user":{"id":"1","username":"alice"}}"#)
        case "/moon/api/v2/profiles/family/verify-pin":
            return json(#"{"valid":true,"profile_token":"test-proof"}"#)
        default:
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer test-access")
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Profile-Id"), "family")
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Profile-Token"), "test-proof")
        }
        switch path {
        case "/moon/api/v2/playback/capabilities":
            return json(#"{"allowed":true,"protocol_versions":[3],"installation_id":"fixture-install"}"#)
        case "/moon/api/v2/playback/start":
            let fields = try body(request)
            XCTAssertEqual(fields["file_id"] as? String, "requested")
            let context = try XCTUnwrap(fields["client_playback_context"] as? [String: Any])
            let deliveries = try XCTUnwrap(context["deliveries"] as? [String: [String: Any]])
            let subtitles = try XCTUnwrap(deliveries["hls"]?["subtitles"] as? [String: Bool])
            XCTAssertEqual(subtitles["sidecar_bitmap"], false)
            XCTAssertEqual(subtitles["embedded_bitmap"], false)
            return plan(revision: 0, selected: false)
        case "/moon/api/v2/playback/session-1/replan":
            let fields = try body(request)
            let tracks = try XCTUnwrap(fields["selected_tracks"] as? [String: Any])
            let audio = try XCTUnwrap(tracks["audio"] as? [String: Any])
            XCTAssertEqual(audio["id"] as? String, "file:effective:audio:1")
            XCTAssertEqual(audio["index"] as? Int, 1)
            XCTAssertEqual(fields["failed_plan_id"] as? String, "bitmap-test-plan-\(operations.count)")
            XCTAssertEqual(fields["operation"] as? String, "track_change")
            let subtitle = tracks["subtitle"] as? [String: Any]
            let index = subtitle?["index"] as? Int
            if operations.isEmpty {
                XCTAssertEqual(subtitle?["id"] as? String, "file:effective:subtitle:7")
                XCTAssertEqual(index, 7)
                XCTAssertEqual(fields["position_seconds"] as? Double, 88)
            } else {
                XCTAssertNil(subtitle)
                XCTAssertEqual(fields["position_seconds"] as? Double, 93)
            }
            operations.append(index)
            return plan(revision: operations.count, selected: index != nil)
        default:
            XCTFail("Unexpected Silo route \(path)")
            throw URLError(.unsupportedURL)
        }
    }

    private func plan(revision: Int, selected: Bool) -> (Data, Int) {
        let mode = selected ? (response == .sidecar ? "render" : "burn_in") : "off"
        let delivery = selected && response != .remux && response != .sidecar
            ? "server_transcode_hls" : "server_remux_hls"
        let ordinal = response == .conflictingIdentity ? 9 : 7
        let selection = selected ? #","subtitle":{"id":"file:effective:subtitle:\#(ordinal)","index":\#(ordinal)}"# : ""
        let track = selected ? #","track_id":"file:effective:subtitle:7""# : ""
        return json("""
        {"outcome":"playable","session_id":"session-1","playback_plan":{
         "plan_id":"bitmap-test-plan-\(revision)","plan_attempt_key":"bitmap-test-key-\(revision)",
         "delivery":"\(delivery)","effective_media_file_id":"effective",
         "selected_tracks":{"audio":{"id":"file:effective:audio:1","index":1}\(selection)},
         "stream":{"url":"/api/v2/playback/transcode/session-1/main.m3u8?st=signed","container":"mp4","protocol":"hls"},
         "timeline":{"player_start_seconds":0,"timeline_offset_seconds":81},
         "subtitle":{"mode":"\(mode)"\(track),"inventory":[
           {"track_id":"file:effective:subtitle:7","combined_index":7,"source":"embedded","codec":"hdmv_pgs_subtitle",
            "delivery":"sidecar","label":"PGS","url":"/api/v2/stream/session-1/subtitles/7.sup?file_id=effective"},
           {"track_id":"file:foreign:subtitle:8","combined_index":8,"source":"embedded","codec":"hdmv_pgs_subtitle",
            "delivery":"sidecar","label":"Foreign"}
         ]}
        }}
        """)
    }

    private func body(_ request: URLRequest) throws -> [String: Any] {
        let data = try XCTUnwrap(request.httpBody)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func json(_ value: String) -> (Data, Int) { (Data(value.utf8), 200) }
}
