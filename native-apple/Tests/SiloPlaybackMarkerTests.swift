import Foundation
import XCTest
@testable import MoonfinNative

final class SiloPlaybackMarkerTests: XCTestCase {
    func testOccurrencesWinOverLegacyFieldsAndKeepDistinctIntrosInSourceOrder() throws {
        let result = try decode("""
        {"file_id":"asset","intro":{"start_seconds":1,"end_seconds":99},"marker_segments":[
         {"kind":"unknown","start_seconds":10,"end_seconds":20},
         {"kind":" intro ","start_seconds":16,"end_seconds":22},
         {"kind":"intro","start_seconds":-1,"end_seconds":7},
         {"kind":"intro","start_seconds":0,"end_seconds":7},
         {"kind":"intro","start_seconds":40,"end_seconds":33},
         {"kind":"recap","start_seconds":8,"end_seconds":12},
         {"kind":"credits","start_seconds":85},
         null]}
        """)
        XCTAssertEqual(result.fileID, "asset")
        XCTAssertEqual(result.markers(sourceDuration: nil), [
            .init(kind: .intro, start: 0, end: 7), .init(kind: .recap, start: 8, end: 12),
            .init(kind: .intro, start: 16, end: 22)
        ])
        XCTAssertEqual(result.markers(sourceDuration: 100).last, .init(kind: .credits, start: 85, end: 100))
    }

    func testEmptyOccurrenceListUsesBothLegacyTimeFieldNames() throws {
        let result = try decode("""
        {"file_id":9432,"marker_segments":[],"intro":{"start":2,"end":8},
         "credits":{"start_seconds":50,"end_seconds":75},"preview":{}}
        """)
        XCTAssertEqual(result.fileID, "9432")
        XCTAssertEqual(result.markers(sourceDuration: nil), [
            .init(kind: .intro, start: 2, end: 8), .init(kind: .credits, start: 50, end: 75)
        ])
    }

    func testDefaultPromptsAndPerKindMinimumsDedupeAndRearm() {
        let intro = SiloPlaybackMarker(kind: .intro, start: 5, end: 12)
        let shortIntro = SiloPlaybackMarker(kind: .intro, start: 14, end: 15.5)
        let recap = SiloPlaybackMarker(kind: .recap, start: 20, end: 21.5)
        let preview = SiloPlaybackMarker(kind: .preview, start: 25, end: 29)
        let credits = SiloPlaybackMarker(kind: .credits, start: 45, end: 55)
        let markers = [intro, shortIntro, recap, preview, credits]
        var choices = PlaybackMarkerPreferences(raw: PlaybackMarkerPreferences.defaultValue)
        var state = SiloMarkerPlaybackState()
        XCTAssertEqual(state.decision(at: 6, in: markers, preferences: choices), .prompt(intro))
        state.consume(intro)
        XCTAssertEqual(state.decision(at: 7, in: markers, preferences: choices), .none)
        XCTAssertEqual(state.decision(at: 14, in: markers, preferences: choices), .none)
        XCTAssertEqual(state.decision(at: 20, in: markers, preferences: choices), .none)
        XCTAssertEqual(state.decision(at: 48, in: markers, preferences: choices), .prompt(credits))
        XCTAssertEqual(state.decision(at: 4, in: markers, preferences: choices), .none)
        XCTAssertEqual(state.decision(at: 5, in: markers, preferences: choices), .prompt(intro))

        choices[.recap] = .automatic
        XCTAssertEqual(state.decision(at: 20, in: markers, preferences: choices), .automatic(recap))
        XCTAssertEqual(state.decision(at: 20, in: markers, preferences: choices), .none)
        XCTAssertEqual(state.decision(at: 20.4, in: markers, preferences: choices), .none)
        XCTAssertEqual(state.decision(at: 25.5, in: markers, preferences: choices), .none)
        XCTAssertEqual(state.decision(at: 19, in: markers, preferences: choices), .none)
        XCTAssertEqual(state.decision(at: 20.1, in: markers, preferences: choices), .automatic(recap))
        XCTAssertEqual(PlaybackMarkerPreferences(raw: choices.rawValue)[.recap], .automatic)
        XCTAssertFalse(PlaybackMarkerPreferences(raw: "intro:doNothing,recap:bad,unknown:skip").needsMarkers)
    }

    func testSeekTargetUsesTheEffectiveSourceOffsetAndStaysBeforeTheAssetEnd() throws {
        let intro = SiloPlaybackMarker(kind: .intro, start: 30, end: 43.0001)
        XCTAssertEqual(try XCTUnwrap(intro.playerTarget(offset: 32, duration: 80, position: 8)), 11.001, accuracy: 0.000001)
        let credits = SiloPlaybackMarker(kind: .credits, start: 100, end: 112)
        XCTAssertEqual(try XCTUnwrap(credits.playerTarget(offset: 32, duration: 80, position: 75)), 79, accuracy: 0.000001)
        XCTAssertNil(credits.playerTarget(offset: 32, duration: 80, position: 79.5))
        XCTAssertNil(intro.playerTarget(offset: 50, duration: 80, position: 0))
    }

    func testActiveEffectiveFileReadIsScopedAndRetainedAcrossTheSamePlan() async throws {
        let transport = SiloMarkerTransport()
        let (_, session) = try await started(transport)
        let first = try await session.loadMarkers(for: session.plan)
        let second = try await session.loadMarkers(for: session.plan)
        XCTAssertEqual(first.markers(sourceDuration: nil), second.markers(sourceDuration: nil))
        let paths = await transport.markerPaths
        XCTAssertEqual(paths, ["/api/v2/markers/files/effective"])
    }

    func testMissingMarkersRemainEmptyAndMismatchedFileOrProfileIsRejected() async throws {
        let missing = SiloMarkerTransport(markerStatus: 404)
        let (_, empty) = try await started(missing)
        let markers = try await empty.loadMarkers(for: empty.plan)
        XCTAssertTrue(markers.markers(sourceDuration: nil).isEmpty)

        let mismatch = SiloMarkerTransport(markerFile: "different")
        let (client, session) = try await started(mismatch)
        do {
            _ = try await session.loadMarkers(for: session.plan)
            XCTFail("Another file's markers could seek over unrelated content.")
        } catch SiloClientError.invalidResponse {}
        try await client.selectProfile(.init(id: "other", name: "Other", hasPIN: false,
                                              isPrimary: false, isChild: false), pin: nil)
        do {
            _ = try await session.loadMarkers(for: session.plan)
            XCTFail("A retired profile cannot fetch markers for the old session.")
        } catch is CancellationError {}
        let paths = await mismatch.markerPaths
        XCTAssertEqual(paths, ["/api/v2/markers/files/effective"])
    }

    private func started(_ fixture: SiloMarkerTransport) async throws -> (SiloClient, SiloPlaybackSession) {
        let client = SiloClient(baseURL: try XCTUnwrap(URL(string: "https://silo.example")), deviceID: "fixture") {
            try await fixture.reply($0)
        }
        _ = try await client.signIn(username: "viewer", password: "fixture")
        try await client.selectProfile(.init(id: "family", name: "Family", hasPIN: true, isPrimary: true, isChild: false), pin: "1234")
        let movie = try JSONDecoder().decode(SiloTitle.self, from: Data(
            #"{"content_id":"movie-fixture","title":"Movie","versions":[{"file_id":"requested"}]}"#.utf8
        ))
        return (client, try await client.startPlayback(movie, startSeconds: 34))
    }

    private func decode(_ value: String) throws -> SiloMarkerResponse {
        try JSONDecoder().decode(SiloMarkerResponse.self, from: Data(value.utf8))
    }
}

private actor SiloMarkerTransport {
    private(set) var markerPaths: [String] = []
    let markerStatus: Int
    let markerFile: String

    init(markerStatus: Int = 200, markerFile: String = "effective") {
        self.markerStatus = markerStatus
        self.markerFile = markerFile
    }

    func reply(_ request: URLRequest) throws -> (Data, Int) {
        let url = try XCTUnwrap(request.url)
        switch url.path {
        case "/api/v2/auth/login":
            return response(#"{"access_token":"access","refresh_token":"refresh","expires_in":3600,"user":{"id":"viewer","username":"fixture"}}"#)
        case "/api/v2/profiles/family/verify-pin":
            return response(#"{"valid":true,"profile_token":"profile-proof"}"#)
        default:
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer access")
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Profile-Id"), "family")
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Profile-Token"), "profile-proof")
        }

        switch url.path {
        case "/api/v2/playback/capabilities":
            return response(#"{"allowed":true,"protocol_versions":[3],"installation_id":"fixture-install"}"#)
        case "/api/v2/playback/start":
            return response("""
            {"outcome":"playable","session_id":"fixture-session","playback_plan":{"delivery":"original_http",
              "effective_media_file_id":"effective","stream":{"url":"/api/v2/stream/fixture-session","container":"mp4"}}}
            """)
        case "/api/v2/markers/files/effective":
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertNil(url.query)
            markerPaths.append(url.path)
            return response("""
            {"file_id":"\(markerFile)","marker_segments":[{"kind":"intro","start_seconds":38,"end_seconds":55}]}
            """, status: markerStatus)
        default:
            XCTFail("Unexpected Silo markers path \(url.path)")
            throw URLError(.unsupportedURL)
        }
    }

    private func response(_ value: String, status: Int = 200) -> (Data, Int) {
        (Data(value.utf8), status)
    }
}
