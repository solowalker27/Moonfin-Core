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

extension SiloAudioSelectionTests {
    func testExplicitSeriesAudioPersistsTheEffectiveSignatureAndSkipsAnIdenticalScopedRow() async throws {
        let transport = SiloSeriesAudioPreferenceTransport(mode: .missing)
        let (client, profile) = try await seriesAudioPreferenceSession(transport)
        let track = try seriesAudioPreferenceTrack()
        let preference = try XCTUnwrap(track.seriesPreference)
        XCTAssertEqual(track.id, "file:effective:audio:1")
        await client.persistSeriesAudioPreference(preference, seriesID: "series-imdb-tt940", forProfile: profile) { true }
        await client.persistSeriesAudioPreference(preference, seriesID: "series-imdb-tt940", forProfile: profile) { true }
        let operations = await transport.operations
        let bodies = await transport.bodies
        XCTAssertEqual(operations, ["GET", "PUT", "GET"])
        XCTAssertEqual(bodies.count, 1)
        let body = try XCTUnwrap(bodies.first)
        let expected = Data(#"{"audio_language":"fr","audio_track_index":1,"track_signature":{"language":"fr","codec":"aac","channels":2,"layout":"stereo","title":"French Mix","embedded_title":"French Movie Mix","default":false}}"#.utf8)
        XCTAssertEqual(try JSONSerialization.jsonObject(with: body) as? NSDictionary,
                       try JSONSerialization.jsonObject(with: expected) as? NSDictionary)
    }

    func testSeriesAudioPreferenceRejectsOtherProfileOrSeriesAndAnIntentRetiredDuringRead() async throws {
        for mode in [SiloSeriesAudioPreferenceTransport.Mode.otherProfile, .otherSeries, .retiredDuringRead] {
            let transport = SiloSeriesAudioPreferenceTransport(mode: mode)
            let (client, profile) = try await seriesAudioPreferenceSession(transport)
            let preference = try XCTUnwrap(try seriesAudioPreferenceTrack().seriesPreference)
            await client.persistSeriesAudioPreference(preference, seriesID: "series-imdb-tt940", forProfile: profile) {
                await transport.isCurrent
            }
            let operations = await transport.operations
            XCTAssertEqual(operations, ["GET"])
        }
    }

    func testSeriesAudioPreferenceCannotWriteForTheProfileThatNoLongerPlaysTheEpisode() async throws {
        let transport = SiloSeriesAudioPreferenceTransport(mode: .missing)
        let (client, profile) = try await seriesAudioPreferenceSession(transport)
        let preference = try XCTUnwrap(try seriesAudioPreferenceTrack().seriesPreference)
        try await client.selectProfile(.init(id: "other", name: "Other", hasPIN: false, isPrimary: false, isChild: false), pin: nil)
        await client.persistSeriesAudioPreference(preference, seriesID: "series-imdb-tt940", forProfile: profile) { true }
        let operations = await transport.operations
        XCTAssertEqual(operations, [])
    }

    private func seriesAudioPreferenceTrack() throws -> SiloAudioTrack {
        let encoded = Data(#"{"title":"French Mix","embedded_title":"French Movie Mix","language":"fr","codec":"aac","channels":2,"layout":"stereo","default":false}"#.utf8)
        return try JSONDecoder().decode(SiloAudioTrack.Metadata.self, from: encoded).track(fileID: "effective", index: 1)
    }

    private func seriesAudioPreferenceSession(_ transport: SiloSeriesAudioPreferenceTransport) async throws -> (SiloClient, SiloClient.ProfileIdentity) {
        let client = SiloClient(baseURL: try XCTUnwrap(URL(string: "https://silo.example/root")), deviceID: "fixture") {
            try await transport.answer($0)
        }
        _ = try await client.signIn(username: "fixture", password: "fixture")
        try await client.selectProfile(.init(id: "family", name: "Family", hasPIN: true, isPrimary: true, isChild: false), pin: "1234")
        let active = await client.activeProfile
        return (client, try XCTUnwrap(active))
    }
}

private actor SiloSeriesAudioPreferenceTransport {
    enum Mode: Equatable { case missing, otherProfile, otherSeries, retiredDuringRead }

    private let mode: Mode
    private var stored: Data?
    private(set) var isCurrent = true
    private(set) var operations: [String] = []
    private(set) var bodies: [Data] = []

    init(mode: Mode) { self.mode = mode }

    func answer(_ request: URLRequest) throws -> (Data, Int) {
        let url = try XCTUnwrap(request.url)
        switch url.path {
        case "/root/api/v2/auth/login":
            return (Data(#"{"access_token":"access","refresh_token":"refresh","expires_in":3600,"user":{"id":"7","username":"fixture"}}"#.utf8), 200)
        case "/root/api/v2/profiles/family/verify-pin":
            return (Data(#"{"valid":true,"profile_token":"fixture-proof"}"#.utf8), 200)
        case "/root/api/v2/audio-prefs/series-imdb-tt940":
            break
        default:
            XCTFail("Unexpected audio preference endpoint \(url.path)")
            throw URLError(.unsupportedURL)
        }
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer access")
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-Profile-Id"), "family")
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-Profile-Token"), "fixture-proof")
        XCTAssertNil(url.query())
        let method = try XCTUnwrap(request.httpMethod)
        operations.append(method)
        if method == "PUT" {
            let body = try XCTUnwrap(request.httpBody)
            bodies.append(body)
            stored = body
            return (Data(), 204)
        }
        XCTAssertEqual(method, "GET")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Cache-Control"), "no-cache")
        if mode == .retiredDuringRead { isCurrent = false }
        if mode == .otherProfile || mode == .otherSeries {
            return (try JSONSerialization.data(withJSONObject: [
                "profile_id": mode == .otherProfile ? "other" : "family",
                "series_id": mode == .otherSeries ? "series-imdb-tt999" : "series-imdb-tt940",
                "audio_track_index": 0, "audio_language": "en",
            ]), 200)
        }
        guard let stored else { return (Data(), 404) }
        var row = try XCTUnwrap(JSONSerialization.jsonObject(with: stored) as? [String: Any])
        row["profile_id"] = "family"
        row["series_id"] = "series-imdb-tt940"
        return (try JSONSerialization.data(withJSONObject: row), 200)
    }
}
