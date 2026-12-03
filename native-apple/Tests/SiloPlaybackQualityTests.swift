import Foundation
import XCTest
@testable import MoonfinNative

final class SiloPlaybackQualityTests: XCTestCase {
    // Translates the Flutter Silo v3 quality-change and session timeline tests.
    func testQualityChangesKeepTheSessionAndConvertBetweenSourceAndPlayerTime() async throws {
        let record = SiloQualityRecord()
        let client = makeClient { request in
            switch request.url?.path {
            case "/api/v2/auth/login": return Self.login
            case "/api/v2/playback/capabilities": return Self.capabilities
            case "/api/v2/playback/start":
                let body = try Self.body(request)
                let attempt = try XCTUnwrap(body["playback_attempt_id"] as? String)
                await record.start(attempt)
                return Self.plan(version: 1, offset: 100, start: 5)
            case "/api/v2/playback/session/replan":
                let body = try Self.body(request)
                XCTAssertEqual(request.value(forHTTPHeaderField: "X-Profile-Id"), "viewer")
                XCTAssertEqual(body["installation_id"] as? String, "installation")
                XCTAssertEqual(body["protocol_version"] as? Int, 3)
                XCTAssertEqual(body["operation"] as? String, "quality_change")
                XCTAssertEqual(body["quality_preference"] as? String, "auto")
                XCTAssertNil(body["failure"])
                XCTAssertEqual(body["attempt_count"] as? Int, 1)
                let requestID = try XCTUnwrap(body["replan_request_id"] as? String)
                XCTAssertNotNil(UUID(uuidString: requestID))
                XCTAssertNotNil((body["plan_attempt_id"] as? String).flatMap(UUID.init(uuidString:)))
                let attempt = await record.attempt
                XCTAssertEqual(body["playback_attempt_id"] as? String, attempt)
                let tracks = try XCTUnwrap(body["selected_tracks"] as? [String: [String: Any]])
                XCTAssertEqual(tracks["audio"]?["id"] as? String, "file:source:audio:0")
                XCTAssertEqual(tracks["audio"]?["index"] as? Int, 0)
                XCTAssertNotNil(body["client_capabilities"] as? [String: Any])
                XCTAssertNotNil(body["client_playback_context"] as? [String: Any])
                let next = await record.replan(requestID)
                if next == 1 {
                    XCTAssertEqual(body["failed_plan_id"] as? String, "plan-first")
                    XCTAssertEqual(body["plan_attempt_key"] as? String, "v3:plan-first")
                    XCTAssertEqual(body["bandwidth_cap_kbps"] as? Int, 4_000)
                    XCTAssertEqual(body["position_seconds"] as? Double, 120)
                    return Self.plan(version: 2, offset: 118.5, start: 1.5)
                }
                XCTAssertEqual(body["failed_plan_id"] as? String, "plan-second")
                XCTAssertEqual(body["plan_attempt_key"] as? String, "v3:plan-second")
                XCTAssertNil(body["bandwidth_cap_kbps"])
                XCTAssertEqual(body["position_seconds"] as? Double, 126.5)
                return Self.plan(version: 3, offset: 0, start: 126.5)
            case "/api/v2/playback/session/progress":
                let body = try Self.body(request)
                XCTAssertEqual(body["position"] as? Double, 129)
                XCTAssertEqual(body["sequence"] as? Int, 1)
                return (Data(), 204)
            case "/api/v2/playback/session":
                let body = try Self.body(request)
                XCTAssertEqual(body["position"] as? Double, 130.5)
                XCTAssertEqual(body["sequence"] as? Int, 2)
                return (Data(), 204)
            default:
                XCTFail("Unexpected request \(request.url?.path ?? "")")
                throw URLError(.unsupportedURL)
            }
        }
        try await open(client)
        let playback = try await client.startPlayback(item(), startSeconds: 105)
        XCTAssertTrue(playback.plan.canChangeQuality)
        let capped = try await playback.changeQuality(.mbps4, playerSeconds: 20)
        XCTAssertEqual(capped.startSeconds, 1.5)
        XCTAssertEqual(capped.sourcePosition(8), 126.5)
        XCTAssertTrue(capped.url.absoluteString.contains("v=2"))
        let automatic = try await playback.changeQuality(.automatic, playerSeconds: 8)
        XCTAssertEqual(automatic.startSeconds, 126.5)
        XCTAssertTrue(automatic.url.absoluteString.contains("v=3"))
        try await playback.progress(playerSeconds: 129, paused: false)
        try await playback.stop(playerSeconds: 130.5)
        let requests = await record.requestIDs
        XCTAssertEqual(requests.count, 2)
        XCTAssertNotEqual(requests[0], requests[1])
    }

    func testPlansWithoutReplanIdentityHaveNoQualityMenu() async throws {
        let client = makeClient { request in
            switch request.url?.path {
            case "/api/v2/auth/login": return Self.login
            case "/api/v2/playback/capabilities": return Self.capabilities
            case "/api/v2/playback/start":
                return Self.json("""
                {"outcome":"playable","session_id":"session","playback_plan":{"delivery":"original_http",
                 "stream":{"url":"/api/v2/stream/session?st=signed","container":"mp4"}}}
                """)
            default:
                XCTFail("A plan without identifiers must not make a replan request.")
                throw URLError(.unsupportedURL)
            }
        }
        try await open(client)
        let playback = try await client.startPlayback(item(), startSeconds: 0)
        XCTAssertFalse(playback.plan.canChangeQuality)
        do {
            _ = try await playback.changeQuality(.mbps4, playerSeconds: 20)
            XCTFail("That plan cannot be changed.")
        } catch SiloClientError.qualityChangeUnavailable {}
    }

    private func makeClient(_ transport: @escaping SiloClient.Transport) -> SiloClient {
        SiloClient(baseURL: URL(string: "https://silo.example")!, deviceID: "fixture", transport: transport)
    }

    private func open(_ client: SiloClient) async throws {
        _ = try await client.signIn(username: "viewer", password: "password")
        try await client.selectProfile(SiloProfile(id: "viewer", name: "Viewer", hasPIN: false, isPrimary: true, isChild: false))
    }

    private func item() throws -> SiloTitle {
        try JSONDecoder().decode(SiloTitle.self, from: Data("""
        {"content_id":"movie-fixture","type":"movie","title":"Fixture","versions":[{"file_id":"source"}]}
        """.utf8))
    }

    private static let login = json("""
    {"access_token":"token","refresh_token":"refresh","expires_in":3600,"user":{"id":"1","username":"viewer"}}
    """)

    private static let capabilities = json("""
    {"allowed":true,"protocol_versions":[3],"installation_id":"installation"}
    """)

    private static func plan(version: Int, offset: Double, start: Double) -> (Data, Int) {
        let id = ["plan-first", "plan-second", "plan-third"][version - 1]
        return json("""
        {"outcome":"playable","session_id":"session","playback_plan":{
         "plan_id":"\(id)","plan_attempt_key":"v3:\(id)","delivery":"server_transcode_hls",
         "selected_tracks":{"audio":{"id":"file:source:audio:0","index":0}},
         "stream":{"url":"/api/v2/playback/transcode/session/master.m3u8?st=signed&v=\(version)","container":"hls"},
         "timeline":{"player_start_seconds":\(start),"timeline_offset_seconds":\(offset)}}}
        """)
    }

    private static func body(_ request: URLRequest) throws -> [String: Any] {
        let data = try XCTUnwrap(request.httpBody)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private static func json(_ value: String) -> (Data, Int) { (Data(value.utf8), 200) }
}

private actor SiloQualityRecord {
    private(set) var attempt: String?
    private(set) var requestIDs: [String] = []

    func start(_ attempt: String) { self.attempt = attempt }

    func replan(_ requestID: String) -> Int {
        requestIDs.append(requestID)
        return requestIDs.count
    }
}
