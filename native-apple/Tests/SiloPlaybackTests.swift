import Foundation
import XCTest
@testable import MoonfinNative

final class SiloPlaybackTests: XCTestCase {
    // Translates the Silo v3 start, stream-auth, progress and stop tests for AVPlayer.
    func testNativePlanPreservesSignedHLSQueryAndReportsSourceTimeline() async throws {
        let requests = PlaybackRequests()
        let client = makeClient { request in
            let path = request.url?.path
            switch path {
            case "/moon/api/v2/auth/login":
                return Self.authentication
            case "/moon/api/v2/playback/capabilities":
                return Self.capabilities
            case "/moon/api/v2/playback/start":
                let body = try Self.body(request)
                XCTAssertEqual(body["installation_id"] as? String, "install-1")
                XCTAssertEqual(body["protocol_version"] as? Int, 3)
                XCTAssertEqual(body["profile_id"] as? String, "family")
                XCTAssertEqual(body["file_id"] as? String, "4598")
                XCTAssertEqual(body["start_position"] as? Double, 600)
                XCTAssertNotNil((body["playback_attempt_id"] as? String).flatMap(UUID.init(uuidString:)))
                let context = try XCTUnwrap(body["client_playback_context"] as? [String: Any])
                let deliveries = try XCTUnwrap(context["deliveries"] as? [String: [String: Any]])
                XCTAssertEqual(deliveries["hls"]?["supported_on_device"] as? Bool, true)
                XCTAssertFalse((deliveries["original_http"]?["containers"] as? [String])?.contains("mkv") == true)
                return Self.plan(url: "/api/v2/playback/transcode/session-1/master.m3u8?st=signed%2Bquery")
            case "/moon/api/v2/playback/session-1/progress":
                let body = try Self.body(request)
                XCTAssertEqual(request.httpMethod, "POST")
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer test+token")
                XCTAssertEqual(request.value(forHTTPHeaderField: "X-Profile-Id"), "family")
                XCTAssertEqual(body["installation_id"] as? String, "install-1")
                XCTAssertEqual(body["sequence"] as? Int, 1)
                XCTAssertEqual(body["position"] as? Double, 640)
                XCTAssertEqual(body["is_paused"] as? Bool, true)
                await requests.progress()
                return (Data(), 204)
            case "/moon/api/v2/playback/session-1":
                let body = try Self.body(request)
                XCTAssertEqual(request.httpMethod, "DELETE")
                XCTAssertEqual(body["installation_id"] as? String, "install-1")
                XCTAssertEqual(body["sequence"] as? Int, 2)
                XCTAssertEqual(body["position"] as? Double, 650)
                XCTAssertEqual(body["is_paused"] as? Bool, false)
                XCTAssertNotNil((body["stop_id"] as? String).flatMap(UUID.init(uuidString:)))
                await requests.stop()
                return (Data(), 204)
            default:
                return try Self.unexpected(request)
            }
        }
        try await open(client)
        let playback = try await client.startPlayback(item(), startSeconds: 600)
        let plan = playback.plan
        XCTAssertEqual(plan.url.absoluteString,
            "https://silo.example/moon/api/v2/playback/transcode/session-1/master.m3u8?st=signed%2Bquery&token=test%2Btoken")
        XCTAssertEqual(plan.startSeconds, 6.5)
        try await playback.progress(playerSeconds: 50, paused: true)
        try await playback.stop(playerSeconds: 60)
        try await playback.stop(playerSeconds: 70)
        let counts = await requests.counts
        XCTAssertEqual(counts.progress, 1)
        XCTAssertEqual(counts.stop, 1)
    }

    func testVideoTimelineUsesTheAuthorizedSourceClockAndSeekWindow() throws {
        let progressive = timelinePlan(offset: 20, hls: false)
        let clock = try XCTUnwrap(progressive.videoTimeline(playerSeconds: 35, playerDuration: 180,
                                                            seekableRanges: [], rate: 2))
        XCTAssertEqual(clock.position, 55)
        XCTAssertEqual(clock.duration, 200)
        XCTAssertEqual(clock.seekRange, 20...200)
        XCTAssertEqual(clock.rate, 2)
        XCTAssertEqual(progressive.videoTimelineSeek(100, in: clock), 80)
        XCTAssertNil(progressive.videoTimelineSeek(15, in: clock))
        XCTAssertNil(progressive.videoTimelineSeek(201, in: clock))
        XCTAssertNil(progressive.videoTimelineSeek(.nan, in: clock))

        let hls = timelinePlan(offset: 20, hls: true)
        let window = try XCTUnwrap(hls.videoTimeline(playerSeconds: 35, playerDuration: 180,
                                                      seekableRanges: [10...15, 25...80, 100...200], rate: 1))
        XCTAssertEqual(window.seekRange, 45...100)
        XCTAssertEqual(window.duration, 200)
        XCTAssertEqual(hls.videoTimelineSeek(65, in: window), 45)
        XCTAssertNil(hls.videoTimelineSeek(115, in: window))
        XCTAssertNil(hls.videoTimeline(playerSeconds: 90, playerDuration: 180, seekableRanges: [25...80], rate: 1))
        XCTAssertNil(hls.videoTimeline(playerSeconds: 35, playerDuration: 180, seekableRanges: [], rate: 1))
        XCTAssertNil(progressive.videoTimeline(playerSeconds: 35, playerDuration: .infinity, seekableRanges: [], rate: 1))
        XCTAssertNil(progressive.videoTimeline(playerSeconds: .nan, playerDuration: 180, seekableRanges: [], rate: 1))

        let clipped = timelinePlan(offset: -5, hls: false)
        let clippedClock = try XCTUnwrap(clipped.videoTimeline(playerSeconds: 3, playerDuration: 45, seekableRanges: [], rate: 1))
        XCTAssertEqual(clippedClock.position, 0)
        XCTAssertEqual(clippedClock.seekRange, 0...40)
        XCTAssertEqual(clipped.videoTimelineSeek(0, in: clippedClock), 5)
    }

    func testChromecastRejectsForeignOriginsAndOtherSiloSessionsWithoutReporting() async throws {
        let foreignOffers = [
            "https://outside.example/api/v2/playback/transcode/session-1/master.m3u8?st=signed",
            "/api/v2/playback/transcode/another-session/master.m3u8?st=signed",
        ]
        for offer in foreignOffers {
            let requests = PlaybackRequests()
            let client = makeClient { request in
                switch request.url?.path {
                case "/moon/api/v2/auth/login": return Self.authentication
                case "/moon/api/v2/playback/capabilities": return Self.capabilities
                case "/moon/api/v2/playback/start":
                    let body = try Self.body(request)
                    let context = try XCTUnwrap(body["client_playback_context"] as? [String: Any])
                    XCTAssertEqual(context["device"] as? [String: String], ["platform": "chromecast", "manufacturer": "Google"])
                    return Self.plan(url: offer, effectiveFile: "4598")
                case "/moon/api/v2/playback/session-1":
                    XCTAssertEqual(request.httpMethod, "DELETE")
                    let body = try Self.body(request)
                    XCTAssertEqual(Set(body.keys), ["installation_id", "stop_id"])
                    await requests.stop()
                    return (Data(), 204)
                default: return try Self.unexpected(request)
                }
            }
            try await open(client)
            let active = await client.activeProfile
            let profile = try XCTUnwrap(active)
            do {
                _ = try await client.startPlayback(item(), startSeconds: 600, selectedFileID: "4598",
                                                   forProfile: profile, chromecast: true)
                XCTFail("An unauthorized stream URL must not be made available to the selected receiver.")
            } catch SiloClientError.incompatibleStream {}
            let counts = await requests.counts
            XCTAssertEqual(counts.progress, 0)
            XCTAssertEqual(counts.stop, 1)
        }
    }

    private func timelinePlan(offset: Double, hls: Bool) -> SiloPlaybackPlan {
        SiloPlaybackPlan(url: URL(string: "https://silo.example/video")!, fileID: "file-1", startSeconds: 0,
                         timelineOffset: offset, canChangeQuality: hls, isHLS: hls, supportsServerAudioSelection: false,
                         selectedAudioID: nil, subtitles: [], selectedSubtitleID: nil, embeddedSubtitles: .empty)
    }

    func testProxyURLNeverReceivesTheAccountTokenAndUnplayedSessionStopsWithoutProgress() async throws {
        let client = makeClient { request in
            switch request.url?.path {
            case "/moon/api/v2/auth/login":
                return Self.authentication
            case "/moon/api/v2/playback/capabilities":
                return Self.capabilities
            case "/moon/api/v2/playback/start":
                return Self.plan(url: "https://edge.example/hls/master.m3u8?st=proxy-signed")
            case "/moon/api/v2/playback/session-1":
                let body = try Self.body(request)
                XCTAssertNil(body["sequence"])
                XCTAssertNil(body["position"])
                return (Data(), 204)
            default:
                return try Self.unexpected(request)
            }
        }
        try await open(client)
        let playback = try await client.startPlayback(item(), startSeconds: 0)
        XCTAssertEqual(playback.plan.url.absoluteString, "https://edge.example/hls/master.m3u8?st=proxy-signed")
        try await playback.stop(playerSeconds: nil)
    }

    func testIncompatiblePlanReleasesServerSessionAndPreservesResume() async throws {
        let requests = PlaybackRequests()
        let client = makeClient { request in
            switch request.url?.path {
            case "/moon/api/v2/auth/login":
                return Self.authentication
            case "/moon/api/v2/playback/capabilities":
                return Self.capabilities
            case "/moon/api/v2/playback/start":
                return Self.plan(url: "/api/v2/stream/session-1?st=signed",
                                 delivery: "original_http", container: "mkv")
            case "/moon/api/v2/playback/session-1":
                let body = try Self.body(request)
                XCTAssertNil(body["position"])
                await requests.stop()
                return (Data(), 204)
            default:
                return try Self.unexpected(request)
            }
        }
        try await open(client)
        do {
            _ = try await client.startPlayback(item(), startSeconds: 600)
            XCTFail("AVPlayer must only be given advertised containers")
        } catch SiloClientError.incompatibleStream {}
        let counts = await requests.counts
        XCTAssertEqual(counts.stop, 1)
    }

    private func makeClient(transport: @escaping SiloClient.Transport) -> SiloClient {
        SiloClient(baseURL: URL(string: "https://silo.example/moon")!, deviceID: "fixture-1", transport: transport)
    }

    private func open(_ client: SiloClient) async throws {
        _ = try await client.signIn(username: "alice", password: "secret")
        try await client.selectProfile(SiloProfile(id: "family", name: "Family", hasPIN: false, isPrimary: true, isChild: false))
    }

    private func item() throws -> SiloTitle {
        try JSONDecoder().decode(SiloTitle.self, from: Data("""
        {"content_id":"movie-imdb-tt0295701","title":"Movie","type":"movie","versions":[{"file_id":"4598","resolution":"1080p"}]}
        """.utf8))
    }

    private static let authentication = json("""
    {"access_token":"test+token","refresh_token":"refresh","expires_in":3600,"user":{"id":"9","username":"alice"}}
    """)

    private static let capabilities = json("""
    {"allowed":true,"state":"available","protocol_versions":[3],"installation_id":"install-1",
     "deliveries":["original_http","server_remux_hls","server_transcode_hls"]}
    """)

    private static func plan(url: String, delivery: String = "server_transcode_hls", container: String = "hls",
                             effectiveFile: String? = nil) -> (Data, Int) {
        let file = effectiveFile.map { "\"effective_media_file_id\":\"\($0)\"," } ?? ""
        return json("""
        {"outcome":"playable","session_id":"session-1","playback_plan":{
          \(file) "delivery":"\(delivery)","stream":{"url":"\(url)","container":"\(container)","headers":{}},
          "timeline":{"timeline_offset_seconds":590,"player_start_seconds":6.5}
        }}
        """, status: 201)
    }

    private static func json(_ value: String, status: Int = 200) -> (Data, Int) {
        (Data(value.utf8), status)
    }

    private static func body(_ request: URLRequest) throws -> [String: Any] {
        let body = try XCTUnwrap(request.httpBody)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
    }

    private static func unexpected(_ request: URLRequest) throws -> (Data, Int) {
        XCTFail("Unexpected request \(request.httpMethod ?? "") \(request.url?.path ?? "")")
        throw URLError(.unsupportedURL)
    }
}

private actor PlaybackRequests {
    private(set) var counts = (progress: 0, stop: 0)

    func progress() { counts.progress += 1 }
    func stop() { counts.stop += 1 }
}
