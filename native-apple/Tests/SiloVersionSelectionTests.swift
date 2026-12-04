import Foundation
import XCTest
@testable import MoonfinNative

final class SiloVersionSelectionTests: XCTestCase {
    func testAutomaticDefaultAndOnlyFileMayUseServerFallback() async throws {
        for (choice, onlyFile) in [(nil, false), ("main", false), ("main", true)] as [(String?, Bool)] {
            let fixture = SiloVersionTransport(startFile: "fallback")
            let client = try await signedIn(fixture)
            let session = try await client.startPlayback(title(single: onlyFile), startSeconds: 5, selectedFileID: choice)
            XCTAssertEqual(session.plan.fileID, "fallback")
            let starts = await fixture.starts
            XCTAssertEqual(starts, [.init(fileID: "main", fixed: nil, position: 5)])
        }
    }

    func testLegacyServerReceivesChosenEditionWithoutAnUnsupportedFlag() async throws {
        let fixture = SiloVersionTransport(fixedFileSupported: false, startFile: "main")
        let client = try await signedIn(fixture)
        let session = try await client.startPlayback(title(), startSeconds: 0, selectedFileID: "alternate")
        XCTAssertEqual(session.plan.fileID, "main")
        let starts = await fixture.starts
        XCTAssertEqual(starts, [.init(fileID: "alternate", fixed: nil, position: 0)])
    }

    func testSignedNondefaultEditionRemainsFixedAcrossAudioCaptionsCredentialsAndQuality() async throws {
        let fixture = SiloVersionTransport()
        let client = try await signedIn(fixture)
        let session = try await client.startPlayback(title(), startSeconds: 0, selectedFileID: "alternate")
        XCTAssertEqual(session.plan.fileID, "alternate")
        let starts = await fixture.starts
        XCTAssertEqual(starts, [.init(fileID: "alternate", fixed: false, position: 0)])
        let choices = try await session.audioTracks(for: session.plan)
        let chosen = try XCTUnwrap(choices.first { $0.index == 1 })
        let audio = try await session.changeAudio(chosen, for: session.plan, playerSeconds: 6)
        XCTAssertEqual(audio.selectedAudioID, "file:alternate:audio:1")
        XCTAssertEqual(audio.embeddedSubtitles.burnedSubtitleID, "file:alternate:subtitle:7")
        let captionsOff = try await session.changeEmbeddedSubtitle(nil, for: audio, playerSeconds: 9)
        XCTAssertNil(captionsOff.embeddedSubtitles.selected)
        XCTAssertEqual(captionsOff.fileID, "alternate")
        await fixture.expire()
        try await session.progress(playerSeconds: 12, paused: true)
        let rotated = try await session.renewHLSAuthorization(for: captionsOff, playerSeconds: 12)
        let renewed = try XCTUnwrap(rotated)
        XCTAssertEqual(renewed.fileID, "alternate")
        XCTAssertEqual(renewed.sourcePosition(renewed.startSeconds), 93)
        XCTAssertEqual(renewed.selectedAudioID, audio.selectedAudioID)
        XCTAssertNil(renewed.embeddedSubtitles.burnedSubtitleID)
        await fixture.returnForeignQualityPlan()
        do {
            _ = try await session.changeQuality(.mbps4, playerSeconds: 15)
            XCTFail("A fixed edition must not switch to another media file.")
        } catch SiloClientError.playbackUnavailable {}
        let replans = await fixture.replans
        XCTAssertEqual(replans, [
            .init(operation: "track_change", failedPlanID: "plan-0", audioID: "file:alternate:audio:1",
                  subtitleID: "file:alternate:subtitle:7", position: 87),
            .init(operation: "track_change", failedPlanID: "plan-1", audioID: "file:alternate:audio:1",
                  subtitleID: nil, position: 90),
            .init(operation: "track_change", failedPlanID: "plan-2", audioID: "file:alternate:audio:1",
                  subtitleID: nil, position: 93),
            .init(operation: "quality_change", failedPlanID: "plan-3", audioID: "file:alternate:audio:1",
                  subtitleID: nil, position: 96),
        ])
        let stops = await fixture.stops
        XCTAssertEqual(stops, 1)
    }

    func testUnownedChoiceCannotStartAndFixedForeignResponseIsReleased() async throws {
        let fixture = SiloVersionTransport(startFile: "fallback")
        let client = try await signedIn(fixture)
        do {
            _ = try await client.startPlayback(title(), startSeconds: 0, selectedFileID: "foreign")
            XCTFail("The selected edition must be in the authorized title's version list.")
        } catch SiloClientError.playbackUnavailable {}
        let before = await fixture.starts
        XCTAssertTrue(before.isEmpty)
        do {
            _ = try await client.startPlayback(title(), startSeconds: 0, selectedFileID: "alternate")
            XCTFail("An unexpected file must not play on a fixed edition attempt.")
        } catch SiloClientError.playbackUnavailable {}
        let after = await fixture.starts
        XCTAssertEqual(after, [.init(fileID: "alternate", fixed: false, position: 0)])
        let stops = await fixture.stops
        XCTAssertEqual(stops, 1)
    }

    private func signedIn(_ fixture: SiloVersionTransport) async throws -> SiloClient {
        let client = SiloClient(baseURL: try XCTUnwrap(URL(string: "https://silo.example/moon")), deviceID: "fixture") {
            try await fixture.answer($0)
        }
        _ = try await client.signIn(username: "fixture", password: "fixture")
        try await client.selectProfile(.init(id: "family", name: "Family", hasPIN: true, isPrimary: true, isChild: false), pin: "1234")
        return client
    }

    private func title(single: Bool = false) throws -> SiloTitle {
        let alternate = single ? "" : #", {"file_id":"alternate","edition_raw":"Director's Cut","resolution":"1080p","audio_tracks":[{"title":"Main","codec":"aac"},{"title":"Commentary","codec":"aac"}]}"#
        return try JSONDecoder().decode(SiloTitle.self, from: Data("""
        {"content_id":"item-1","type":"movie","title":"Fixture Movie","versions":[{"file_id":"main","resolution":"720p"}\(alternate)]}
        """.utf8))
    }
}

private actor SiloVersionTransport {
    struct Start: Equatable {
        let fileID: String
        let fixed: Bool?
        let position: Double
    }

    struct Replan: Equatable {
        let operation: String
        let failedPlanID: String
        let audioID: String?
        let subtitleID: String?
        let position: Double
    }

    let fixedFileSupported: Bool
    let startFile: String
    private var expired = false
    private var foreignQualityPlan = false
    private(set) var starts: [Start] = []
    private(set) var replans: [Replan] = []
    private(set) var stops = 0

    init(fixedFileSupported: Bool = true, startFile: String = "alternate") {
        self.fixedFileSupported = fixedFileSupported
        self.startFile = startFile
    }

    func expire() { expired = true }
    func returnForeignQualityPlan() { foreignQualityPlan = true }

    func answer(_ request: URLRequest) throws -> (Data, Int) {
        let path = try XCTUnwrap(request.url?.path)
        let expectedAuthorization = expired ? "Bearer renewed" : "Bearer original"
        let authorization = request.value(forHTTPHeaderField: "Authorization")
        switch path {
        case "/moon/api/v2/auth/login":
            return json(#"{"access_token":"original","refresh_token":"refresh","expires_in":3600,"user":{"id":"viewer","username":"fixture"}}"#)
        case "/moon/api/v2/auth/refresh":
            return json(#"{"access_token":"renewed","refresh_token":"rotated","expires_in":3600}"#)
        case "/moon/api/v2/profiles/family/verify-pin":
            return json(#"{"valid":true,"profile_token":"fixture-proof"}"#)
        case "/moon/api/v2/playback/session-1/progress" where authorization != expectedAuthorization:
            return json("{}", 401)
        default:
            XCTAssertEqual(authorization, expectedAuthorization)
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Profile-Id"), "family")
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Profile-Token"), "fixture-proof")
        }
        switch path {
        case "/moon/api/v2/playback/capabilities":
            let features = fixedFileSupported ? #"["fixed_media_file_v1"]"# : "[]"
            return json("""
            {"allowed":true,"protocol_versions":[3],"installation_id":"fixture-install","features":\(features)}
            """)
        case "/moon/api/v2/playback/start":
            let fields = try body(request)
            starts.append(.init(fileID: try XCTUnwrap(fields["file_id"] as? String),
                                fixed: fields["allow_alternate_versions"] as? Bool,
                                position: try XCTUnwrap(fields["start_position"] as? Double)))
            return plan(file: startFile, revision: 0, position: 0, audio: 0, subtitle: true)
        case "/moon/api/v2/playback/session-1/replan":
            let fields = try body(request)
            XCTAssertNil(fields["allow_alternate_versions"], "The original attempt carries the fixed-file contract.")
            XCTAssertEqual(fields["plan_attempt_key"] as? String, "key-\(replans.count)")
            let tracks = try XCTUnwrap(fields["selected_tracks"] as? [String: [String: Any]])
            let subtitle = tracks["subtitle"]?["id"] as? String
            let audio = tracks["audio"]?["id"] as? String
            let operation = try XCTUnwrap(fields["operation"] as? String)
            let position = try XCTUnwrap(fields["position_seconds"] as? Double)
            replans.append(.init(operation: operation, failedPlanID: try XCTUnwrap(fields["failed_plan_id"] as? String),
                                 audioID: audio, subtitleID: subtitle, position: position))
            let file = foreignQualityPlan && operation == "quality_change" ? "main" : "alternate"
            return plan(file: file, revision: replans.count, position: position - 81, audio: tracks["audio"]?["index"] as? Int ?? 0,
                        subtitle: subtitle != nil)
        case "/moon/api/v2/playback/session-1":
            XCTAssertEqual(request.httpMethod, "DELETE")
            XCTAssertNil(try body(request)["position"])
            stops += 1
            return json("{}", 204)
        case "/moon/api/v2/playback/session-1/progress":
            return json("{}", 204)
        default:
            XCTFail("Unexpected fixture route \(path)")
            throw URLError(.unsupportedURL)
        }
    }

    private func plan(file: String, revision: Int, position: Double, audio: Int, subtitle: Bool) -> (Data, Int) {
        let fields = subtitle ? #","subtitle":{"id":"file:\#(file):subtitle:7","index":7}"# : ""
        let selection = subtitle ? #","track_id":"file:\#(file):subtitle:7""# : ""
        return json("""
        {"outcome":"playable","session_id":"session-1","playback_plan":{
          "plan_id":"plan-\(revision)","plan_attempt_key":"key-\(revision)","delivery":"server_transcode_hls",
          "effective_media_file_id":"\(file)","stream":{"url":"/api/v2/playback/transcode/session-1/main.m3u8?st=lease-\(revision)","container":"mp4","protocol":"hls"},
          "timeline":{"player_start_seconds":\(position),"timeline_offset_seconds":81},
          "selected_tracks":{"audio":{"id":"file:\(file):audio:\(audio)","index":\(audio)}\(fields)},
          "subtitle":{"mode":"\(subtitle ? "burn_in" : "off")"\(selection),"inventory":[
            {"source":"embedded","track_id":"file:\(file):subtitle:7","combined_index":7,"codec":"hdmv_pgs_subtitle","delivery":"sidecar"}
          ]}}}
        """)
    }

    private func body(_ request: URLRequest) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
    }

    private func json(_ value: String, _ status: Int = 200) -> (Data, Int) { (Data(value.utf8), status) }
}
