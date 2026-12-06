import Foundation
import XCTest
@testable import MoonfinNative

final class SiloSeriesSubtitlePreferencesTests: XCTestCase {
    func testOnlyNumberedEffectiveFileTracksAndOffWriteTheExactAuthorizedPreference() async throws {
        let transport = SeriesSubtitlePreferenceTransport(failsMode: true)
        let (_, session) = try await opened(transport)
        let plan = session.plan
        for id in ["file:effective:subtitle:6", "file:requested:subtitle:3", "file:effective:subtitle:8"] {
            await session.rememberSeriesSubtitle(.track(id), for: plan)
        }
        let ignored = await transport.writes
        XCTAssertTrue(ignored.isEmpty)

        await session.rememberSeriesSubtitle(.track("file:effective:subtitle:5"), for: plan)
        await session.rememberSeriesSubtitle(.track("file:effective:subtitle:5"), for: plan)
        let off = try await session.changeEmbeddedSubtitle(nil, for: plan, playerSeconds: 7)
        await session.rememberSeriesSubtitle(.off, for: off)
        await session.rememberSeriesSubtitle(.off, for: off)
        let writes = await transport.writes
        XCTAssertEqual(writes.count, 6)
        XCTAssertEqual(Set(writes.prefix(3).map(\.key)), ["row", "language", "mode"])
        XCTAssertEqual(Set(writes.suffix(3).map(\.key)), ["row", "language", "mode"])
        XCTAssertEqual(writes.first(where: { $0.key == "row" })?.body, """
        {"subtitle_language":"fr","subtitle_mode":"always","subtitle_track_index":5,"track_signature":{"codec":"subrip","forced":false,"hearing_impaired":true,"label":"French SDH","language":"fr","source":"embedded"}}
        """)
        XCTAssertEqual(writes.last(where: { $0.key == "row" })?.body,
                       #"{"subtitle_language":"","subtitle_mode":"off","subtitle_track_index":-1}"#)
        XCTAssertEqual(writes.filter { $0.key == "language" }.map(\.body), [#"{"value":"fr"}"#, #"{"value":null}"#])
        XCTAssertEqual(writes.filter { $0.key == "mode" }.map(\.body), [#"{"value":"always"}"#, #"{"value":"off"}"#])
    }

    func testMovieOrMismatchedSeriesCannotWriteEpisodePreferences() async throws {
        for title in [#"{"content_id":"movie-1","type":"movie","title":"Movie","versions":[{"file_id":"requested"}]}"#,
                      #"{"content_id":"episode-imdb-tt940-1-1","type":"episode","title":"Wrong parent","series_id":"series-imdb-tt941","versions":[{"file_id":"requested"}]}"#] {
            let transport = SeriesSubtitlePreferenceTransport()
            let (_, session) = try await opened(transport, title: title)
            await session.rememberSeriesSubtitle(.off, for: session.plan)
            let writes = await transport.writes
            XCTAssertTrue(writes.isEmpty)
        }
    }

    func testRetiredPlanStoppedSessionAndChangedProfileCannotRememberChoices() async throws {
        for path in 0..<3 {
            let transport = SeriesSubtitlePreferenceTransport()
            let (client, session) = try await opened(transport)
            let plan = session.plan
            switch path {
            case 0: _ = try await session.changeQuality(.mbps4, playerSeconds: 8)
            case 1: try await session.stop(playerSeconds: 8)
            default:
                try await client.selectProfile(.init(id: "other", name: "Other", hasPIN: false,
                                                      isPrimary: false, isChild: false), pin: nil)
            }
            await session.rememberSeriesSubtitle(.off, for: plan)
            let writes = await transport.writes
            XCTAssertTrue(writes.isEmpty)
        }
    }

    func testCancelledPreferenceWorkCannotMakeAnAuthorizedWrite() async throws {
        let transport = SeriesSubtitlePreferenceTransport()
        let (_, session) = try await opened(transport)
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            await session.rememberSeriesSubtitle(.off, for: session.plan)
        }
        await task.value
        let writes = await transport.writes
        XCTAssertTrue(writes.isEmpty)
    }

    func testSecondEpisodeOffWaitsForTheEarlierChoiceToFinishWriting() async throws {
        let transport = SeriesSubtitlePreferenceTransport(holdsFirstMode: true)
        let (client, firstEpisode) = try await opened(transport)
        let old = Task {
            await firstEpisode.rememberSeriesSubtitle(.track("file:effective:subtitle:5"), for: firstEpisode.plan)
        }
        await transport.waitForFirstMode()
        try await firstEpisode.stop(playerSeconds: 8)

        let next = try JSONDecoder().decode(SiloTitle.self, from: Data(
            #"{"content_id":"episode-imdb-tt940-1-2","title":"Next","versions":[{"file_id":"requested"}]}"#.utf8
        ))
        let secondEpisode = try await client.startPlayback(next, startSeconds: 0)
        let off = try await secondEpisode.changeEmbeddedSubtitle(nil, for: secondEpisode.plan, playerSeconds: 3)
        let latest = Task { await secondEpisode.rememberSeriesSubtitle(.off, for: off) }
        try await Task.sleep(for: .milliseconds(100))
        let whilePending = await transport.writes
        XCTAssertFalse(whilePending.contains { $0.body.contains(#""off""#) })
        await transport.releaseFirstMode()
        await old.value
        await latest.value

        let writes = await transport.writes
        XCTAssertEqual(writes.count, 6)
        XCTAssertEqual(writes.filter { $0.key == "mode" }.map(\.body), [#"{"value":"always"}"#, #"{"value":"off"}"#])
    }

    private func opened(_ transport: SeriesSubtitlePreferenceTransport,
                        title: String = #"{"content_id":"episode-imdb-tt940-1-1","type":"episode","title":"Episode","series_id":"series-imdb-tt940","versions":[{"file_id":"requested"}]}"#)
        async throws -> (SiloClient, SiloPlaybackSession) {
        let client = SiloClient(baseURL: try XCTUnwrap(URL(string: "https://silo.example/moon")), deviceID: "fixture") {
            try await transport.reply($0)
        }
        _ = try await client.signIn(username: "viewer", password: "fixture")
        try await client.selectProfile(.init(id: "family", name: "Family", hasPIN: true, isPrimary: true, isChild: false), pin: "1234")
        let episode = try JSONDecoder().decode(SiloTitle.self, from: Data(title.utf8))
        return (client, try await client.startPlayback(episode, startSeconds: 22.25))
    }
}

private actor SeriesSubtitlePreferenceTransport {
    struct Write {
        let key: String
        let body: String
    }

    private(set) var writes: [Write] = []
    private let failsMode: Bool
    private let holdsFirstMode: Bool
    private var heldMode: CheckedContinuation<Void, Never>?
    private var modeArrived: CheckedContinuation<Void, Never>?

    init(failsMode: Bool = false, holdsFirstMode: Bool = false) {
        self.failsMode = failsMode
        self.holdsFirstMode = holdsFirstMode
    }

    func waitForFirstMode() async {
        if heldMode != nil { return }
        await withCheckedContinuation { modeArrived = $0 }
    }

    func releaseFirstMode() {
        heldMode?.resume()
        heldMode = nil
    }

    func reply(_ request: URLRequest) async throws -> (Data, Int) {
        let url = try XCTUnwrap(request.url)
        switch url.path {
        case "/moon/api/v2/auth/login":
            return json(#"{"access_token":"access","refresh_token":"refresh","expires_in":3600,"user":{"id":"viewer","username":"fixture"}}"#)
        case "/moon/api/v2/profiles/family/verify-pin":
            return json(#"{"valid":true,"profile_token":"profile-proof"}"#)
        default:
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer access")
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Profile-Id"), "family")
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Profile-Token"), "profile-proof")
        }
        switch url.path {
        case "/moon/api/v2/playback/capabilities":
            return json(#"{"allowed":true,"protocol_versions":[3],"installation_id":"fixture-install"}"#)
        case "/moon/api/v2/playback/start":
            return plan("original")
        case "/moon/api/v2/playback/session/replan":
            return plan("updated", selected: false)
        case "/moon/api/v2/playback/session":
            XCTAssertEqual(request.httpMethod, "DELETE")
            return (Data(), 204)
        case "/moon/api/v2/subtitle-prefs/series-imdb-tt940":
            XCTAssertNil(url.query)
            return try await capture(request, key: "row")
        case "/moon/api/v2/settings/values/playback.subtitle_language",
             "/moon/api/v2/settings/values/playback.subtitle_mode":
            let query = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
            XCTAssertEqual(Set(query), Set([.init(name: "scope", value: "profile_series"),
                                           .init(name: "series_id", value: "series-imdb-tt940")]))
            let key = url.path.hasSuffix("_mode") ? "mode" : "language"
            return try await capture(request, key: key)
        default:
            XCTFail("Unexpected Silo preference request: \(url.path)")
            throw URLError(.unsupportedURL)
        }
    }

    private func capture(_ request: URLRequest, key: String) async throws -> (Data, Int) {
        XCTAssertEqual(request.httpMethod, "PUT")
        let body = try JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody))
        let normalized = try JSONSerialization.data(withJSONObject: body, options: .sortedKeys)
        let payload = String(decoding: normalized, as: UTF8.self)
        if holdsFirstMode, key == "mode", payload == #"{"value":"always"}"# {
            await withCheckedContinuation { continuation in
                heldMode = continuation
                modeArrived?.resume()
                modeArrived = nil
            }
        }
        writes.append(Write(key: key, body: payload))
        return (Data(), failsMode && key == "mode" ? 503 : 204)
    }

    private func plan(_ id: String, selected: Bool = true) -> (Data, Int) {
        let selection = selected ? #","subtitle":{"id":"file:effective:subtitle:5","index":5}"# : ""
        let subtitle = selected ? #""mode":"render","track_id":"file:effective:subtitle:5""# : #""mode":"off""#
        return json("""
        {"outcome":"playable","session_id":"session","playback_plan":{
          "delivery":"server_remux_hls","plan_id":"\(id)","plan_attempt_key":"attempt",
          "effective_media_file_id":"effective","requested_media_file_id":"requested",
          "stream":{"url":"/api/v2/playback/transcode/session/fixture.m3u8?st=fixture","container":"mpegts","protocol":"hls"},
          "timeline":{"player_start_seconds":4.25,"timeline_offset_seconds":18},
          "selected_tracks":{"audio":{"id":"file:effective:audio:0","index":0}\(selection)},
          "subtitle":{\(subtitle),"inventory":[
            {"track_id":"file:effective:subtitle:5","combined_index":5,"source":"embedded",
             "codec":"subrip","label":"French SDH","language":"fr","hearing_impaired":true,
             "delivery":"sidecar","url":"/api/v2/stream/session/subtitles/5.vtt?file_id=effective"},
            {"track_id":"file:effective:subtitle:6","combined_index":6,"source":"downloaded","codec":"subrip"},
            {"track_id":"file:requested:subtitle:3","combined_index":3,"source":"external","codec":"subrip"},
            {"track_id":"file:effective:subtitle:8","combined_index":8,"source":"external","codec":"subrip"},
            {"track_id":"file:effective:subtitle:8","combined_index":8,"source":"external","codec":"subrip"}
          ]}
        }}
        """)
    }

    private func json(_ value: String) -> (Data, Int) { (Data(value.utf8), 200) }
}
