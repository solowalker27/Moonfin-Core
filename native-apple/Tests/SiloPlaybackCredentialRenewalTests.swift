import Foundation
import XCTest
@testable import MoonfinNative

final class SiloPlaybackCredentialRenewalTests: XCTestCase {
    func testRenewedHLSLeaseReplansWithTheLatestProfileProofAndCurrentSourcePosition() async throws {
        let transport = CredentialRenewalTransport()
        let (client, session) = try await start(transport)
        let original = session.plan
        let needsUnchangedRenewal = try await session.requiresHLSAuthorizationRenewal(for: original)
        XCTAssertFalse(needsUnchangedRenewal)
        let noRotation = try await session.renewHLSAuthorization(for: original, playerSeconds: 6)
        XCTAssertNil(noRotation)
        await transport.expire()
        try await session.progress(playerSeconds: 7.5, paused: true)
        let needsRotatedRenewal = try await session.requiresHLSAuthorizationRenewal(for: original)
        XCTAssertTrue(needsRotatedRenewal)
        let preflightWrites = await transport.replans
        XCTAssertTrue(preflightWrites.isEmpty)
        let replacement = try await session.renewHLSAuthorization(for: original, playerSeconds: 7.5)
        let renewed = try XCTUnwrap(replacement)
        XCTAssertEqual(renewed.fileID, original.fileID)
        XCTAssertEqual(renewed.sourcePosition(renewed.startSeconds), 88.5)
        XCTAssertEqual(renewed.selectedAudioID, original.selectedAudioID)
        XCTAssertEqual(renewed.embeddedSubtitles.burnedSubtitleID, original.embeddedSubtitles.burnedSubtitleID)
        XCTAssertEqual(renewed.url.query(), "st=new-lease&token=new-access")
        do {
            _ = try await session.requiresHLSAuthorizationRenewal(for: original)
            XCTFail("A superseded plan must not qualify for renewal preflight.")
        } catch is CancellationError {}
        let needsReplacementRenewal = try await session.requiresHLSAuthorizationRenewal(for: renewed)
        XCTAssertFalse(needsReplacementRenewal)
        let unchanged = try await session.renewHLSAuthorization(for: renewed, playerSeconds: 8)
        XCTAssertNil(unchanged)
        let calls = await transport.replans
        XCTAssertEqual(calls, [88.5])
        let refreshes = await transport.refreshes
        XCTAssertEqual(refreshes, 1)
        _ = client
    }

    func testRenewalLeavesDirectAndExternalSignedStreamsAlone() async throws {
        for route in [CredentialRenewalTransport.Route.direct, .proxy] {
            let transport = CredentialRenewalTransport(route: route)
            let (_, session) = try await start(transport)
            await transport.expire()
            try await session.progress(playerSeconds: 7.5, paused: false)
            let needsRenewal = try await session.requiresHLSAuthorizationRenewal(for: session.plan)
            XCTAssertFalse(needsRenewal)
            let updated = try await session.renewHLSAuthorization(for: session.plan, playerSeconds: 7.5)
            XCTAssertNil(updated)
            let replans = await transport.replans
            XCTAssertTrue(replans.isEmpty)
        }
    }

    func testRenewalRejectsAClosedSessionAndChangedProfileSelection() async throws {
        let transport = CredentialRenewalTransport()
        let (client, session) = try await start(transport)
        await transport.expire()
        try await session.progress(playerSeconds: 7.5, paused: true)
        try await client.selectProfile(SiloProfile(id: "other", name: "Other", hasPIN: false,
                                                   isPrimary: false, isChild: false), pin: nil)
        do {
            _ = try await session.requiresHLSAuthorizationRenewal(for: session.plan)
            XCTFail("An old profile must not qualify for renewal preflight.")
        } catch is CancellationError {}
        do {
            _ = try await session.renewHLSAuthorization(for: session.plan, playerSeconds: 7.5)
            XCTFail("An old profile must not acquire a renewed stream.")
        } catch is CancellationError {}
        _ = try await client.selectProfile(SiloProfile(id: "family", name: "Family", hasPIN: true,
                                                       isPrimary: true, isChild: false), pin: "1234")
        let item = try fixtureTitle()
        let closed = try await client.startPlayback(item, startSeconds: 0)
        try await closed.stop(playerSeconds: 7.5)
        do {
            _ = try await closed.requiresHLSAuthorizationRenewal(for: closed.plan)
            XCTFail("Closing must invalidate renewal preflight.")
        } catch is CancellationError {}
        do {
            _ = try await closed.renewHLSAuthorization(for: closed.plan, playerSeconds: 7.5)
            XCTFail("Closing should invalidate pending or future renewals.")
        } catch is CancellationError {}
        let replans = await transport.replans
        XCTAssertTrue(replans.isEmpty)
    }

    private func fixtureTitle() throws -> SiloTitle {
        try JSONDecoder().decode(SiloTitle.self, from: Data("""
        {"content_id":"movie-1","title":"Movie","type":"movie","versions":[{"file_id":"requested"}]}
        """.utf8))
    }

    private func start(_ transport: CredentialRenewalTransport) async throws -> (SiloClient, SiloPlaybackSession) {
        let client = SiloClient(baseURL: try XCTUnwrap(URL(string: "https://silo.example/moon")), deviceID: "fixture") {
            try await transport.answer($0)
        }
        _ = try await client.signIn(username: "fixture", password: "fixture")
        try await client.selectProfile(SiloProfile(id: "family", name: "Family", hasPIN: true,
                                                   isPrimary: true, isChild: false), pin: "1234")
        let session = try await client.startPlayback(fixtureTitle(), startSeconds: 0)
        return (client, session)
    }
}

private actor CredentialRenewalTransport {
    enum Route { case hls, direct, proxy }

    let route: Route
    private var expired = false
    private(set) var refreshes = 0
    private(set) var replans: [Double] = []

    init(route: Route = .hls) { self.route = route }

    func expire() { expired = true }

    func answer(_ request: URLRequest) throws -> (Data, Int) {
        let path = try XCTUnwrap(request.url?.path)
        let token = request.value(forHTTPHeaderField: "Authorization")
        let expected = "Bearer " + (expired ? "new-access" : "old-access")
        switch path {
        case "/moon/api/v2/auth/login":
            return json(#"{"access_token":"old-access","refresh_token":"old-refresh","expires_in":3600,"user":{"id":"1","username":"fixture"}}"#)
        case "/moon/api/v2/auth/refresh":
            XCTAssertTrue(expired)
            XCTAssertNil(token)
            XCTAssertEqual(try fields(request)["refresh_token"] as? String, "old-refresh")
            refreshes += 1
            return json(#"{"access_token":"new-access","refresh_token":"new-refresh","expires_in":3600}"#)
        case "/moon/api/v2/profiles/family/verify-pin":
            XCTAssertEqual(token, expected)
            return json(#"{"valid":true,"profile_token":"test-proof"}"#)
        case "/moon/api/v2/playback/session-1/progress" where token != expected:
            return json("{}", 401)
        default:
            XCTAssertEqual(token, expected)
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Profile-Id"), "family")
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Profile-Token"), "test-proof")
        }
        switch path {
        case "/moon/api/v2/playback/capabilities":
            return json(#"{"allowed":true,"protocol_versions":[3],"installation_id":"fixture-install"}"#)
        case "/moon/api/v2/playback/start":
            XCTAssertEqual(try fields(request)["file_id"] as? String, "requested")
            return plan(renewed: false)
        case "/moon/api/v2/playback/session-1/replan":
            XCTAssertEqual(route, .hls)
            XCTAssertTrue(expired)
            let replan = try fields(request)
            XCTAssertEqual(replan["operation"] as? String, "track_change")
            XCTAssertEqual(replan["failed_plan_id"] as? String, "old-plan")
            XCTAssertEqual(replan["plan_attempt_key"] as? String, "old-lease")
            XCTAssertEqual(replan["installation_id"] as? String, "fixture-install")
            let tracks = try XCTUnwrap(replan["selected_tracks"] as? [String: [String: Any]])
            XCTAssertEqual(tracks["audio"]?["id"] as? String, "file:effective:audio:1")
            XCTAssertEqual(tracks["audio"]?["index"] as? Int, 1)
            XCTAssertEqual(tracks["subtitle"]?["id"] as? String, "file:effective:subtitle:7")
            XCTAssertEqual(tracks["subtitle"]?["index"] as? Int, 7)
            replans.append(try XCTUnwrap(replan["position_seconds"] as? Double))
            return plan(renewed: true)
        case "/moon/api/v2/playback/session-1/progress", "/moon/api/v2/playback/session-1":
            return json("{}", 204)
        default:
            XCTFail("Unexpected fixture route \(path)")
            throw URLError(.unsupportedURL)
        }
    }

    private func plan(renewed: Bool) -> (Data, Int) {
        let phase = renewed ? "new" : "old"
        let url: String
        switch route {
        case .hls: url = "/api/v2/playback/transcode/session-1/main.m3u8?st=\(phase)-lease"
        case .direct: url = "/api/v2/stream/session-1/content.mp4?st=\(phase)-lease"
        case .proxy: url = "https://stream.example/main.m3u8?st=one-lease"
        }
        return json("""
        {"outcome":"playable","session_id":"session-1","playback_plan":{
          "plan_id":"\(phase)-plan","plan_attempt_key":"\(phase)-lease","delivery":"\(route == .direct ? "original_http" : "server_transcode_hls")",
          "effective_media_file_id":"effective","stream":{"url":"\(url)","container":"mp4","protocol":"\(route == .direct ? "http" : "hls")"},
          "timeline":{"player_start_seconds":\(renewed ? 7.5 : 0),"timeline_offset_seconds":81},
          "selected_tracks":{"audio":{"id":"file:effective:audio:1","index":1},"subtitle":{"id":"file:effective:subtitle:7","index":7}},
          "subtitle":{"mode":"burn_in","track_id":"file:effective:subtitle:7","inventory":[
            {"source":"embedded","track_id":"file:effective:subtitle:7","combined_index":7,"codec":"hdmv_pgs_subtitle","delivery":"sidecar"}
          ]}}}
        """)
    }

    private func fields(_ request: URLRequest) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
    }

    private func json(_ value: String, _ status: Int = 200) -> (Data, Int) { (Data(value.utf8), status) }
}
