import Foundation
import XCTest
@testable import MoonfinNative

final class SiloAudioSelectionTests: XCTestCase {
    func testUsesTheEffectiveFilesAudioOrdinalAndRetainsTheSubtitleAndQuality() async throws {
        let transport = SiloAudioTransport()
        let (_, session) = try await open(transport)
        let choices = try await session.audioTracks(for: session.plan)
        XCTAssertEqual(choices.map(\.title), ["English", "French"])
        XCTAssertEqual(session.plan.selectedAudioID, "file:file-22:audio:0")
        let quality = try await session.changeQuality(.mbps4, playerSeconds: 1)
        let refreshedChoices = try await session.audioTracks(for: quality)
        XCTAssertEqual(refreshedChoices, choices)
        let french = try XCTUnwrap(refreshedChoices.last)
        let updated = try await session.changeAudio(french, for: quality, playerSeconds: 8)
        XCTAssertEqual(updated.fileID, "file-22")
        XCTAssertEqual(updated.selectedAudioID, french.id)
        XCTAssertEqual(updated.embeddedSubtitles.selected?.id, "file:file-22:subtitle:4")
        let receipt = await transport.receipt
        XCTAssertEqual(receipt.versionReads, 1)
        XCTAssertEqual(receipt.audioRequests, 1)
        XCTAssertEqual(receipt.stops, 0)
    }

    func testRetiredPlanAndUnexpectedFileCannotChangeAudioOrReportItsPosition() async throws {
        let transport = SiloAudioTransport(swappedFile: "wrong-file")
        let (_, session) = try await open(transport)
        let old = session.plan
        let choices = try await session.audioTracks(for: old)
        let current = try await session.changeQuality(.mbps4, playerSeconds: 3)
        let french = try XCTUnwrap(choices.last)
        do {
            _ = try await session.changeAudio(french, for: old, playerSeconds: 8)
            XCTFail("An audio choice on a retired plan must not replan.")
        } catch is CancellationError {}
        do {
            _ = try await session.changeAudio(french, for: current, playerSeconds: 8)
            XCTFail("An audio replan must keep the effective file.")
        } catch SiloClientError.playbackUnavailable {}
        try await session.progress(playerSeconds: 10, paused: false)
        let receipt = await transport.receipt
        XCTAssertEqual(receipt.audioRequests, 1)
        XCTAssertEqual(receipt.stops, 1)
    }

    func testAudioChoiceFromThePreviousProfileCannotSendAReplan() async throws {
        let transport = SiloAudioTransport()
        let (client, session) = try await open(transport)
        let choices = try await session.audioTracks(for: session.plan)
        try await client.selectProfile(SiloProfile(id: "open", name: "Open", hasPIN: false,
                                                  isPrimary: false, isChild: false))
        do {
            _ = try await session.changeAudio(try XCTUnwrap(choices.last), for: session.plan, playerSeconds: 8)
            XCTFail("The audio selection was authorized by the previous profile.")
        } catch is CancellationError {}
        let receipt = await transport.receipt
        XCTAssertEqual(receipt.audioRequests, 0)
    }

    func testOriginalDeliveryDoesNotFetchServerAudioChoices() async throws {
        let transport = SiloAudioTransport(originalOnly: true)
        let (_, session) = try await open(transport)
        let tracks = try await session.audioTracks(for: session.plan)
        XCTAssertTrue(tracks.isEmpty)
        let receipt = await transport.receipt
        XCTAssertEqual(receipt.versionReads, 0)
    }

    private func open(_ transport: SiloAudioTransport) async throws -> (SiloClient, SiloPlaybackSession) {
        let client = SiloClient(baseURL: try XCTUnwrap(URL(string: "https://silo.example/moon")), deviceID: "fixture") {
            try await transport.answer($0)
        }
        _ = try await client.signIn(username: "alice", password: "secret")
        try await client.selectProfile(SiloProfile(id: "family", name: "Family", hasPIN: true,
                                                   isPrimary: true, isChild: false), pin: "1234")
        let item = try JSONDecoder().decode(SiloTitle.self, from: Data("""
        {"content_id":"movie-1","title":"Movie","type":"movie",
         "versions":[{"file_id":"file-11","audio_tracks":[{"title":"Wrong Audio","codec":"aac"}]}]}
        """.utf8))
        let session = try await client.startPlayback(item, startSeconds: 0)
        return (client, session)
    }
}

private actor SiloAudioTransport {
    let swappedFile: String?
    let originalOnly: Bool
    private(set) var receipt = (versionReads: 0, audioRequests: 0, stops: 0)

    init(swappedFile: String? = nil, originalOnly: Bool = false) {
        self.swappedFile = swappedFile
        self.originalOnly = originalOnly
    }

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
            XCTAssertEqual(try body(request)["file_id"] as? String, "file-11")
            return plan(revision: 0)
        case "/moon/api/v2/catalog/items/movie-1/versions":
            XCTAssertEqual(request.httpMethod, "GET")
            let query = try XCTUnwrap(URLComponents(url: try XCTUnwrap(request.url),
                                                    resolvingAgainstBaseURL: false)?.queryItems)
            XCTAssertEqual(Set(query), [URLQueryItem(name: "image_size", value: "large"),
                                       URLQueryItem(name: "file_id", value: "file-22")])
            receipt.versionReads += 1
            return json("""
            {"items":[{"file_id":"wrong-file","audio_tracks":[{"title":"Other","codec":"aac"}]},
             {"file_id":"file-22","audio_tracks":[{"title":"English","codec":"aac","language":"en"},
              {"embedded_title":"French","codec":"aac","language":"fr"}]}]}
            """)
        case "/moon/api/v2/playback/session-1/replan":
            let fields = try body(request)
            guard fields["operation"] as? String != "quality_change" else { return plan(revision: 1) }
            receipt.audioRequests += 1
            XCTAssertEqual(fields["operation"] as? String, "track_change")
            XCTAssertEqual(fields["failed_plan_id"] as? String, "audio-test-plan-1")
            XCTAssertEqual(fields["bandwidth_cap_kbps"] as? Int, 4_000)
            XCTAssertEqual(fields["position_seconds"] as? Double, 58)
            let tracks = try XCTUnwrap(fields["selected_tracks"] as? [String: Any])
            XCTAssertEqual(tracks as NSDictionary, [
                "audio": ["id": "file:file-22:audio:1", "index": 1],
                "subtitle": ["id": "file:file-22:subtitle:4", "index": 4]
            ] as NSDictionary)
            return plan(revision: 2, fileID: swappedFile ?? "file-22", audio: 1)
        case "/moon/api/v2/playback/session-1":
            XCTAssertEqual(request.httpMethod, "DELETE")
            XCTAssertNil(try body(request)["position"])
            receipt.stops += 1
            return (Data(), 204)
        default:
            XCTFail("Unexpected Silo operation \(path)")
            throw URLError(.unsupportedURL)
        }
    }

    private func plan(revision: Int, fileID: String = "file-22", audio: Int = 0) -> (Data, Int) {
        let delivery = originalOnly ? "original_http" : "server_remux_hls"
        let path = originalOnly ? "/api/v2/stream/session-1?st=signed" :
            "/api/v2/playback/transcode/session-1/main.m3u8?st=signed"
        let container = originalOnly ? "mp4" : "hls"
        return json("""
        {"outcome":"playable","session_id":"session-1","playback_plan":{
         "delivery":"\(delivery)","plan_id":"audio-test-plan-\(revision)",
         "plan_attempt_key":"audio-test-key-\(revision)","effective_media_file_id":"\(fileID)",
         "stream":{"url":"\(path)","container":"\(container)"},
         "timeline":{"player_start_seconds":0,"timeline_offset_seconds":50},
         "selected_tracks":{"audio":{"id":"file:\(fileID):audio:\(audio)","index":\(audio)},
                            "subtitle":{"id":"file:\(fileID):subtitle:4","index":4}},
         "subtitle":{"mode":"render","track_id":"file:\(fileID):subtitle:4","inventory":[
           {"track_id":"file:\(fileID):subtitle:4","source":"embedded","delivery":"sidecar","codec":"subrip",
            "combined_index":4,"url":"/api/v2/stream/session-1/subtitles/4.vtt?file_id=\(fileID)"}]}}}
        """)
    }

    private func body(_ request: URLRequest) throws -> [String: Any] {
        let data = try XCTUnwrap(request.httpBody)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func json(_ string: String) -> (Data, Int) { (Data(string.utf8), 200) }
}
