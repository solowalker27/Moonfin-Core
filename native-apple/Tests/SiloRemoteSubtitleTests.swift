import Foundation
import XCTest
@testable import MoonfinNative

final class SiloRemoteSubtitleTests: XCTestCase {
    func testRemoteSubtitleUsesExactProviderReceiptAndMaintainsCurrentQualityAndFile() async throws {
        let transport = SiloRemoteSubtitleTransport()
        let session = try await open(transport)
        let current = try await session.changeQuality(.mbps4, playerSeconds: 5)
        let choices = try await session.searchRemoteSubtitles(language: "eng", for: current)
        XCTAssertEqual(Set(choices.map(\.id)).count, 2, "A provider ID can be reused by another provider.")
        let choice = try XCTUnwrap(choices.first)
        let confirmation = try await session.downloadRemoteSubtitle(choice, for: current, delays: [.zero])
        let saved = try XCTUnwrap(confirmation)
        let replacement = try await session.refreshRemoteSubtitle(saved, for: current, playerSeconds: 8)
        XCTAssertEqual(replacement.plan.fileID, current.fileID)
        XCTAssertEqual(replacement.track?.id, "file:7342:subtitle:6")
        XCTAssertEqual(replacement.plan.url, current.url)
        let receipt = await transport.receipt
        XCTAssertEqual(receipt.downloads, 1)
        XCTAssertEqual(receipt.listings, 2)
        XCTAssertEqual(receipt.replans, 1)
    }

    func testRemoteSavedCaptionClearsAnActiveEmbeddedTrackAndPreservesTheStoredID() async throws {
        let transport = SiloRemoteSubtitleTransport(startsWithEmbeddedSubtitle: true)
        let session = try await open(transport)
        let current = try await session.changeQuality(.mbps4, playerSeconds: 5)
        XCTAssertEqual(current.embeddedSubtitles.selected?.id, "file:7342:subtitle:4")
        let choices = try await session.searchRemoteSubtitles(language: "eng", for: current)
        let confirmation = try await session.downloadRemoteSubtitle(try XCTUnwrap(choices.first),
                                                                   for: current, delays: [.zero])
        let result = try await session.refreshRemoteSubtitle(try XCTUnwrap(confirmation), for: current, playerSeconds: 8)
        XCTAssertNil(result.plan.embeddedSubtitles.selected)
        XCTAssertEqual(result.track?.storedID, "saved-59")
        XCTAssertEqual(result.plan.fileID, current.fileID)
    }

    func testRemoteSubtitleAbsenceUsesBoundedReadOnlyPollingAndDoesNotReplan() async throws {
        let transport = SiloRemoteSubtitleTransport(appears: false)
        let session = try await open(transport)
        let choices = try await session.searchRemoteSubtitles(language: "eng", for: session.plan)
        let downloaded = try await session.downloadRemoteSubtitle(try XCTUnwrap(choices.first),
                                                                   for: session.plan, delays: [.zero, .zero])
        XCTAssertNil(downloaded)
        let receipt = await transport.receipt
        XCTAssertEqual(receipt.downloads, 1)
        XCTAssertEqual(receipt.listings, 3)
        XCTAssertEqual(receipt.replans, 0)
    }

    func testUnauthorizedSaveIsSentOnceAndDoesNotRefreshOrPoll() async throws {
        let transport = SiloRemoteSubtitleTransport(saveStatus: 401)
        let session = try await open(transport)
        let choices = try await session.searchRemoteSubtitles(language: "eng", for: session.plan)
        do {
            _ = try await session.downloadRemoteSubtitle(try XCTUnwrap(choices.first), for: session.plan, delays: [.zero])
            XCTFail("Silo denied the send-once provider operation.")
        } catch SiloClientError.http(401) {}
        let receipt = await transport.receipt
        XCTAssertEqual(receipt.downloads, 1)
        XCTAssertEqual(receipt.listings, 0)
        XCTAssertEqual(receipt.replans, 0)
    }

    func testAChoiceFromARetiredPlanCannotSaveOnTheReplacement() async throws {
        let transport = SiloRemoteSubtitleTransport()
        let session = try await open(transport)
        let choices = try await session.searchRemoteSubtitles(language: "eng", for: session.plan)
        let updated = try await session.changeQuality(.mbps4, playerSeconds: 5)
        do {
            _ = try await session.downloadRemoteSubtitle(try XCTUnwrap(choices.first), for: updated, delays: [])
            XCTFail("The search result belonged to the old plan.")
        } catch is CancellationError {}
        let receipt = await transport.receipt
        XCTAssertEqual(receipt.downloads, 0)
        XCTAssertEqual(receipt.listings, 0)
    }

    func testAReplanThatChangesFilesCannotReplaceTheMovieOrReportAgainstTheOtherFile() async throws {
        let transport = SiloRemoteSubtitleTransport(replacementFileID: "foreign-file")
        let session = try await open(transport)
        let current = try await session.changeQuality(.mbps4, playerSeconds: 5)
        let choices = try await session.searchRemoteSubtitles(language: "eng", for: current)
        let confirmation = try await session.downloadRemoteSubtitle(try XCTUnwrap(choices.first), for: current, delays: [.zero])
        do {
            _ = try await session.refreshRemoteSubtitle(try XCTUnwrap(confirmation), for: current, playerSeconds: 8)
            XCTFail("A subtitle replan must stay on the file that was playing.")
        } catch SiloClientError.playbackUnavailable {}
        try await session.progress(playerSeconds: 9, paused: false)
        let receipt = await transport.receipt
        XCTAssertEqual(receipt.replans, 1)
        XCTAssertEqual(receipt.stops, 1)
    }

    func testAConfirmationFromThePreviousProfileCannotPollOrReplan() async throws {
        let gate = RemoteSubtitleSaveGate()
        let transport = SiloRemoteSubtitleTransport(gate: gate)
        let (client, session) = try await openClient(transport)
        let choices = try await session.searchRemoteSubtitles(language: "eng", for: session.plan)
        let choice = try XCTUnwrap(choices.first)
        let pending = Task { try await session.downloadRemoteSubtitle(choice, for: session.plan, delays: [.zero]) }
        await gate.waitForRequest()
        try await client.selectProfile(SiloProfile(id: "open", name: "Open", hasPIN: false,
                                                  isPrimary: false, isChild: false))
        await gate.finish()
        do {
            _ = try await pending.value
            XCTFail("Authorization changed while the provider was saving the subtitle.")
        } catch is CancellationError {}
        let receipt = await transport.receipt
        XCTAssertEqual(receipt.downloads, 1)
        XCTAssertEqual(receipt.listings, 0)
        XCTAssertEqual(receipt.replans, 0)
    }

    private func open(_ transport: SiloRemoteSubtitleTransport) async throws -> SiloPlaybackSession {
        try await openClient(transport).1
    }

    private func openClient(_ transport: SiloRemoteSubtitleTransport) async throws -> (SiloClient, SiloPlaybackSession) {
        let client = SiloClient(baseURL: try XCTUnwrap(URL(string: "https://silo.example/moon")), deviceID: "fixture") {
            try await transport.respond(to: $0)
        }
        _ = try await client.signIn(username: "alice", password: "secret")
        try await client.selectProfile(SiloProfile(id: "family", name: "Family", hasPIN: true,
                                                   isPrimary: true, isChild: false), pin: "1234")
        let item = try JSONDecoder().decode(SiloTitle.self, from: Data("""
        {"content_id":"movie-1","title":"Movie","type":"movie","versions":[{"file_id":"4598"}]}
        """.utf8))
        let playback = try await client.startPlayback(item, startSeconds: 0)
        return (client, playback)
    }
}

private actor SiloRemoteSubtitleTransport {
    let appears: Bool
    let saveStatus: Int
    let gate: RemoteSubtitleSaveGate?
    let replacementFileID: String
    let startsWithEmbeddedSubtitle: Bool
    private(set) var receipt = (downloads: 0, listings: 0, replans: 0, stops: 0)

    init(appears: Bool = true, saveStatus: Int = 200, gate: RemoteSubtitleSaveGate? = nil,
         replacementFileID: String = "7342", startsWithEmbeddedSubtitle: Bool = false) {
        self.appears = appears
        self.saveStatus = saveStatus
        self.gate = gate
        self.replacementFileID = replacementFileID
        self.startsWithEmbeddedSubtitle = startsWithEmbeddedSubtitle
    }

    func respond(to request: URLRequest) async throws -> (Data, Int) {
        let path = try XCTUnwrap(request.url?.path)
        if path == "/moon/api/v2/auth/login" {
            return json("""
            {"access_token":"synthetic-access","refresh_token":"synthetic-refresh","expires_in":3600,
             "user":{"id":"1","username":"alice"}}
            """)
        }
        if path == "/moon/api/v2/profiles/family/verify-pin" {
            return json(#"{"valid":true,"profile_token":"synthetic-proof"}"#)
        }
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer synthetic-access")
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-Profile-Id"), "family")
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-Profile-Token"), "synthetic-proof")
        XCTAssertNil(request.url?.query)
        switch path {
        case "/moon/api/v2/playback/capabilities":
            return json(#"{"allowed":true,"protocol_versions":[3],"installation_id":"install-1"}"#)
        case "/moon/api/v2/playback/start":
            XCTAssertEqual(try body(request)["file_id"] as? String, "4598")
            return plan("remote-plan-1")
        case "/moon/api/v2/subtitles/search":
            let fields = try body(request)
            XCTAssertEqual(fields["media_file_id"] as? String, "7342")
            XCTAssertEqual(fields["languages"] as? [String], ["en"])
            return json("""
            {"results":[{"id":"same","provider":"opensubtitles","language":"en","release_name":"Film","score":9.5,
              "format":"srt","hearing_impaired":true},{"id":"same","provider":"other","language":"en","release_name":"Decoy",
              "score":6.1,"format":"srt","hearing_impaired":false}]}
            """)
        case "/moon/api/v2/subtitles/download":
            receipt.downloads += 1
            let fields = try body(request)
            XCTAssertEqual(fields as NSDictionary, ["media_file_id": "7342", "subtitle_id": "same", "provider": "opensubtitles",
                                                      "release_name": "Film", "language": "en", "score": 9.5,
                                                      "hearing_impaired": true] as NSDictionary)
            if let gate { await gate.wait() }
            return json(#"{"subtitle":{"id":"saved-59","media_file_id":"7342","provider":"opensubtitles"}}"#,
                        status: saveStatus)
        case "/moon/api/v2/subtitles/7342":
            receipt.listings += 1
            let saved = appears && receipt.listings > 1 ? #",{"id":"saved-59","media_file_id":"7342","provider":"opensubtitles"}"# : ""
            return json("""
            {"subtitles":[{"id":"saved-59","media_file_id":"4598","provider":"opensubtitles"},
              {"id":"saved-37","media_file_id":"7342","provider":"opensubtitles"}\(saved)]}
            """)
        case "/moon/api/v2/playback/session-1/replan":
            let fields = try body(request)
            if fields["operation"] as? String == "quality_change" { return plan("remote-plan-2") }
            receipt.replans += 1
            XCTAssertEqual(fields["operation"] as? String, "track_change")
            XCTAssertEqual(fields["failed_plan_id"] as? String, "remote-plan-2")
            XCTAssertEqual(fields["bandwidth_cap_kbps"] as? Int, 4_000)
            XCTAssertEqual(fields["position_seconds"] as? Double, 28)
            let selected = try XCTUnwrap(fields["selected_tracks"] as? [String: Any])
            XCTAssertEqual((selected["audio"] as? [String: Any])?["id"] as? String, "file:7342:audio:0")
            XCTAssertNil(selected["subtitle"])
            return plan("remote-plan-3", publishesSubtitle: true, effectiveFileID: replacementFileID)
        case "/moon/api/v2/playback/session-1":
            XCTAssertEqual(request.httpMethod, "DELETE")
            XCTAssertNil(try body(request)["position"])
            receipt.stops += 1
            return (Data(), 204)
        default:
            XCTFail("Unexpected Silo route \(path)")
            throw URLError(.unsupportedURL)
        }
    }

    private func plan(_ id: String, publishesSubtitle: Bool = false, effectiveFileID: String = "7342") -> (Data, Int) {
        var subtitle = publishesSubtitle ? """
        ,"subtitle":{"mode":"off","inventory":[
          {"source":"downloaded","combined_index":0,"track_id":"file:7342:subtitle:0","delivery":"sidecar","label":"Film",
           "url":"/api/v2/stream/session-1/subtitles/0.vtt?file_id=7342&downloaded_subtitle_id=saved-37"},
          {"source":"downloaded","combined_index":6,"track_id":"file:7342:subtitle:6","delivery":"sidecar","label":"Film",
           "url":"/api/v2/stream/session-1/subtitles/6.vtt?file_id=7342&downloaded_subtitle_id=saved-59"},
          {"source":"external","combined_index":7,"track_id":"file:7342:subtitle:7","delivery":"sidecar","label":"Film",
           "url":"/api/v2/stream/session-1/subtitles/7.vtt?file_id=7342&downloaded_subtitle_id=saved-59"}]}
        """ : ""
        let embedded = startsWithEmbeddedSubtitle && !publishesSubtitle
        let selection = embedded ? #","subtitle":{"id":"file:7342:subtitle:4","index":4}"# : ""
        let delivery = startsWithEmbeddedSubtitle ? "server_remux_hls" : "original_http"
        let container = startsWithEmbeddedSubtitle ? "hls" : "mp4"
        if embedded {
            subtitle = """
            ,"subtitle":{"mode":"render","track_id":"file:7342:subtitle:4","inventory":[
              {"source":"embedded","combined_index":4,"track_id":"file:7342:subtitle:4","delivery":"sidecar",
               "codec":"subrip","label":"Embedded","url":"/api/v2/stream/session-1/subtitles/4.vtt?file_id=7342"}]}
            """
        }
        return json("""
        {"outcome":"playable","session_id":"session-1","playback_plan":{"delivery":"\(delivery)","plan_id":"\(id)",
         "plan_attempt_key":"v3:\(id)","effective_media_file_id":"\(effectiveFileID)",
         "selected_tracks":{"audio":{"id":"file:7342:audio:0","index":0}\(selection)},
         "stream":{"url":"/api/v2/stream/session-1?st=signed","container":"\(container)"},
         "timeline":{"player_start_seconds":0,"timeline_offset_seconds":20}\(subtitle)}}
        """)
    }

    private func body(_ request: URLRequest) throws -> [String: Any] {
        let data = try XCTUnwrap(request.httpBody)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func json(_ text: String, status: Int = 200) -> (Data, Int) { (Data(text.utf8), status) }
}


private actor RemoteSubtitleSaveGate {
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
