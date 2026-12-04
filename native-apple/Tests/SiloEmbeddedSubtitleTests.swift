import Foundation
import XCTest
@testable import MoonfinNative

final class SiloEmbeddedSubtitleTests: XCTestCase {
    func testEmbeddedPlanRequestsOnlyTheChosenTextTrackAndPreservesTheSourceClock() async throws {
        let transport = EmbeddedSubtitleTransport()
        let session = try await open(transport)
        let original = session.plan
        XCTAssertEqual(original.fileID, "file-22")
        XCTAssertEqual(original.embeddedSubtitles.choices.map(\.title), ["English", "French"])
        XCTAssertNil(original.embeddedSubtitles.selected)
        XCTAssertNil(original.embeddedSubtitles.sidecar)
        let qualityPlan = try await session.changeQuality(.mbps4, playerSeconds: 4)
        let french = try XCTUnwrap(qualityPlan.embeddedSubtitles.choices.last)
        let selected = try await session.changeEmbeddedSubtitle(french, for: qualityPlan, playerSeconds: 8)
        XCTAssertEqual(selected.embeddedSubtitles.selected, french)
        let text = try await session.loadSubtitle(try XCTUnwrap(selected.embeddedSubtitles.sidecar), for: selected)
        XCTAssertEqual(text.text(at: selected.sourcePosition(8)), "Authorized extracted French")
        XCTAssertNil(text.text(at: 8))
        let off = try await session.changeEmbeddedSubtitle(nil, for: selected, playerSeconds: 12)
        XCTAssertNil(off.embeddedSubtitles.selected)
        XCTAssertNil(off.embeddedSubtitles.sidecar)
        let receipt = await transport.receipt
        XCTAssertEqual(receipt.selections, [5, nil])
        XCTAssertEqual(receipt.positions, [89, 93])
        XCTAssertEqual(receipt.captionRequests, 1)
    }

    func testRetiredPlanCannotChangeItsEmbeddedSelection() async throws {
        let transport = EmbeddedSubtitleTransport()
        let session = try await open(transport)
        let old = session.plan
        let choice = try XCTUnwrap(old.embeddedSubtitles.choices.first)
        _ = try await session.changeQuality(.mbps4, playerSeconds: 4)
        do {
            _ = try await session.changeEmbeddedSubtitle(choice, for: old, playerSeconds: 8)
            XCTFail("The selected row was from the retired playback plan.")
        } catch is CancellationError {}
        let receipt = await transport.receipt
        XCTAssertTrue(receipt.selections.isEmpty)
    }

    private func open(_ transport: EmbeddedSubtitleTransport) async throws -> SiloPlaybackSession {
        let client = SiloClient(baseURL: try XCTUnwrap(URL(string: "https://silo.example/moon")), deviceID: "device") {
            try await transport.reply($0)
        }
        _ = try await client.signIn(username: "alice", password: "secret")
        try await client.selectProfile(SiloProfile(id: "family", name: "Family", hasPIN: true,
                                                   isPrimary: true, isChild: false), pin: "1234")
        let title = try JSONDecoder().decode(SiloTitle.self, from: Data("""
        {"content_id":"movie-1","type":"movie","title":"Movie","versions":[{"file_id":"file-11"}]}
        """.utf8))
        return try await client.startPlayback(title, startSeconds: 0)
    }
}

private actor EmbeddedSubtitleTransport {
    private(set) var receipt = (selections: [Int?](), positions: [Double](), captionRequests: 0)

    func reply(_ request: URLRequest) throws -> (Data, Int) {
        let path = try XCTUnwrap(request.url?.path)
        switch path {
        case "/moon/api/v2/auth/login":
            return json(#"{"access_token":"test-access","refresh_token":"test-refresh","expires_in":3600,"user":{"id":"10","username":"alice"}}"#)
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
            XCTAssertEqual(try body(request)["file_id"] as? String, "file-11")
            return plan("embedded-plan-1", selection: nil)
        case "/moon/api/v2/playback/session-1/replan":
            let fields = try body(request)
            if fields["operation"] as? String == "quality_change" {
                return plan("embedded-plan-2", selection: nil)
            }
            let tracks = try XCTUnwrap(fields["selected_tracks"] as? [String: Any])
            let audio = try XCTUnwrap(tracks["audio"] as? [String: Any])
            XCTAssertEqual(audio["id"] as? String, "file:file-22:audio:0")
            let subtitle = tracks["subtitle"] as? [String: Any]
            let index = subtitle?["index"] as? Int
            if let index { XCTAssertEqual(subtitle?["id"] as? String, "file:file-22:subtitle:\(index)") }
            XCTAssertEqual(fields["bandwidth_cap_kbps"] as? Int, 4_000)
            XCTAssertEqual(fields["operation"] as? String, "track_change")
            XCTAssertEqual(fields["failed_plan_id"] as? String, "embedded-plan-\(2 + receipt.selections.count)")
            receipt.selections.append(index)
            receipt.positions.append(try XCTUnwrap(fields["position_seconds"] as? Double))
            return plan("embedded-plan-\(2 + receipt.selections.count)", selection: index)
        case "/moon/api/v2/stream/session-1/subtitles/5.vtt":
            XCTAssertEqual(request.timeoutInterval, 180)
            XCTAssertEqual(request.url?.query, "file_id=file-22&embedded_stream_index=19")
            receipt.captionRequests += 1
            return json("WEBVTT\n\n00:01:28.000 --> 00:01:40.000\nAuthorized extracted French\n")
        default:
            XCTFail("Unexpected Silo route \(path)")
            throw URLError(.unsupportedURL)
        }
    }

    private func plan(_ id: String, selection: Int?) -> (Data, Int) {
        let selected = selection.map { ordinal in
            """
            ,"subtitle":{"id":"file:file-22:subtitle:\(ordinal)","index":\(ordinal)}
            """
        } ?? ""
        let mode = selection == nil ? "off" : "render"
        let track = selection.map { #","track_id":"file:file-22:subtitle:\#($0)""# } ?? ""
        return json("""
        {"outcome":"playable","session_id":"session-1","playback_plan":{
         "delivery":"server_remux_hls","plan_id":"\(id)","plan_attempt_key":"key-\(id)","effective_media_file_id":"file-22",
         "stream":{"url":"/api/v2/playback/transcode/session-1/main.m3u8?st=signed","container":"mpegts","protocol":"hls"},
         "timeline":{"player_start_seconds":0,"timeline_offset_seconds":81},
         "selected_tracks":{"audio":{"id":"file:file-22:audio:0","index":0}\(selected)},
         "subtitle":{"mode":"\(mode)"\(track),"inventory":[
          {"source":"embedded","delivery":"sidecar","codec":"subrip","combined_index":3,"track_id":"file:file-22:subtitle:3","label":"English",
           "url":"/api/v2/stream/session-1/subtitles/3.vtt?file_id=file-22&embedded_stream_index=12"},
          {"source":"embedded","delivery":"sidecar","codec":"subrip","combined_index":5,"track_id":"file:file-22:subtitle:5","label":"French",
           "url":"/api/v2/stream/session-1/subtitles/5.vtt?file_id=file-22&embedded_stream_index=19"},
          {"source":"embedded","delivery":"sidecar","codec":"subrip","combined_index":6,"track_id":"file:other:subtitle:6","label":"Wrong file"},
          {"source":"embedded","delivery":"sidecar","codec":"subrip","combined_index":7,"track_id":"file:file-22:subtitle:7","label":"Duplicate A"},
          {"source":"embedded","delivery":"sidecar","codec":"subrip","combined_index":7,"track_id":"file:file-22:subtitle:7","label":"Duplicate B"},
          {"source":"embedded","delivery":"sidecar","codec":"hdmv_pgs_subtitle","combined_index":8,"track_id":"file:file-22:subtitle:8","label":"Bitmap"}
        ]}}}
        """)
    }

    private func body(_ request: URLRequest) throws -> [String: Any] {
        let data = try XCTUnwrap(request.httpBody)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func json(_ text: String) -> (Data, Int) { (Data(text.utf8), 200) }
}
