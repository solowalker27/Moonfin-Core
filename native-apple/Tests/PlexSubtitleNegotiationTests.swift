import Foundation
import XCTest
@testable import MoonfinNative

final class PlexSubtitleNegotiationTests: XCTestCase {
    // Translates Flutter's selected-part stream mapping and sidecar delivery.
    func testDirectAndHLSExposeOnlyTheSelectedPartsPlayableTextSidecars() async throws {
        let metadata = Data("""
        {"MediaContainer":{"Metadata":[{"ratingKey":"42","title":"Fixture","Media":[{"id":17,
          "Part":[
            {"key":"/library/parts/1/part.mp4","duration":10000,"Stream":[
              {"streamType":3,"index":2,"id":91,"codec":"srt","key":"/library/streams/91","displayTitle":"First part"}]},
            {"key":"/library/parts/2/part.mp4","duration":12000,"Stream":[
              {"streamType":3,"index":2,"id":92,"codec":"srt","key":"/library/streams/92","displayTitle":"French","selected":true},
              {"streamType":3,"id":93,"codec":"webvtt","key":"/library/streams/93","language":"English"},
              {"streamType":3,"id":94,"codec":"pgs","key":"/library/streams/94"},
              {"streamType":3,"id":95,"codec":"srt","key":"https://untrusted.example/subtitles"},
              {"streamType":3,"id":96,"codec":"srt","key":"/library/streams/%2E%2E/private"},
              {"streamType":3,"id":97,"codec":"mov_text","selected":false}
            ]}]
        }]}]}}
        """.utf8)
        let client = streamClient { request in
            let url = try XCTUnwrap(request.url)
            if url.path == "/plex/library/metadata/42" { return metadata }
            XCTAssertEqual(url.path, "/plex/video/:/transcode/universal/decision")
            XCTAssertEqual(Self.query(url)["subtitles"], "none")
            XCTAssertEqual(Self.query(url)["partIndex"], "1")
            return Data()
        }
        let request = makeRequest()
        let direct = try await client.resolve(request, forceTranscoding: false, initialTime: 11)
        XCTAssertEqual(direct.method, "DirectPlay")
        XCTAssertEqual(direct.partOffset, 10)
        XCTAssertEqual(direct.externalSubtitles.map(\.id), [2, 93])
        XCTAssertEqual(direct.externalSubtitles.map(\.title), ["French", "English"])
        XCTAssertEqual(direct.preferredExternalSubtitle, 2)
        let transcode = try await client.resolve(request, forceTranscoding: true, initialTime: 11)
        XCTAssertEqual(Self.query(transcode.url)["subtitles"], "none")
        XCTAssertEqual(transcode.externalSubtitles, direct.externalSubtitles)
        XCTAssertEqual(transcode.preferredExternalSubtitle, 2)
    }

    // Translates Flutter's embedded-transcode and codec-none subtitle routes.
    func testHLSBurnsOnlySupportedSelectedEmbeddedSubtitles() async throws {
        let cases: [([String: Any], String)] = [
            (["codec": "pgs", "selected": true], "burn"),
            (["codec": "ass", "selected": true], "burn"),
            (["codec": "none", "selected": true], "none"),
            (["codec": "pgs", "selected": false], "none"),
            (["codec": "srt", "selected": true, "key": "/library/streams/93"], "none"),
            (["codec": "pgs", "selected": true, "embeddedInVideo": true], "none")
        ]
        for (extra, expected) in cases {
            let subtitle = extra.merging(["streamType": 3, "id": 93]) { original, _ in original }
            let data = try Self.metadata(subtitle)
            let client = streamClient { request in
                let url = try XCTUnwrap(request.url)
                if url.path.hasSuffix("/library/metadata/42") { return data }
                XCTAssertEqual(request.httpMethod, "GET")
                XCTAssertEqual(Self.query(url)["subtitles"], expected)
                return Data()
            }

            let direct = try await client.resolve(makeRequest(), forceTranscoding: false)
            XCTAssertEqual(direct.method, "DirectPlay")
            XCTAssertNil(Self.query(direct.url)["subtitles"])
            let hls = try await client.resolve(makeRequest(), forceTranscoding: true)
            XCTAssertEqual(Self.query(hls.url)["subtitles"], expected)
            XCTAssertEqual(hls.preferredExternalSubtitle, extra["key"] != nil ? 93 : nil)
        }
    }

    func testSidecarUsesAuthenticatedPlexRouteAndConvertsPartTimeToMediaTime() async throws {
        let client = PlexSubtitleClient(baseURL: baseURL, deviceID: "fixture", token: "token+here", transport: { request in
            let url = try XCTUnwrap(request.url)
            XCTAssertEqual(url.absoluteString, "https://plex.example/plex/library/streams/92?format=vtt")
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Plex-Token"), "token+here")
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Plex-Client-Identifier"), "fixture")
            return Data("""
            WEBVTT

            NOTE a non-caption block
            00:01.000 --> 00:02.000
            Ignore

            cue-id
            00:01.500 --> 00:03.000 align:start
            <i>French &amp; English</i>

            00:00:02.100 --> 00:00:03.500
            Next line
            """.utf8)
        })
        let cues = try await client.load(.init(path: "/library/streams/92?format=vtt&X-Plex-Token=stale", format: .webvtt),
                                         partOffset: 10)
        XCTAssertNil(cues.text(at: 11.49))
        XCTAssertEqual(cues.text(at: 11.5), "French & English")
        XCTAssertEqual(cues.text(at: 12.1), "French & English\nNext line")
        XCTAssertEqual(cues.text(at: 13), "Next line")
        XCTAssertNil(cues.text(at: 13.5))
    }

    func testSRTCueTimesAcceptWindowsLineEndingsAndRejectInvalidIntervals() throws {
        let data = Data("1\r\n00:00:01,500 --> 00:00:03,200\r\nFirst\r\nSecond\r\n\r\n2\r\n00:00:03,800 --> 00:00:03,800\r\nInvalid\r\n".utf8)
        let cues = try PlaybackSubtitleCues.plexSidecar(data, format: .subrip, offset: 0)
        XCTAssertEqual(cues.text(at: 1.5), "First\nSecond")
        XCTAssertNil(cues.text(at: 3.2))
        XCTAssertNil(cues.text(at: 3.8))
    }

    private let baseURL = URL(string: "https://plex.example/plex")!

    private func streamClient(_ transport: @escaping PlexStreamClient.Transport) -> PlexStreamClient {
        PlexStreamClient(baseURL: baseURL, deviceID: "fixture", token: "token+here", transport: transport)
    }

    private func makeRequest() -> PlaybackRequest {
        PlaybackRequest(title: "Fixture", itemID: "42", serverURL: baseURL, userID: "viewer", authorization: "",
                        accessToken: "token+here", usesJellyfinEDL: false, mediaSourceID: "17", serverKind: .plex)
    }

    private static func metadata(_ stream: [String: Any]) throws -> Data {
        let part: [String: Any] = ["key": "/library/parts/2/part.mp4", "duration": 12000, "Stream": [stream]]
        let media: [String: Any] = ["id": 17, "Part": [part]]
        let item: [String: Any] = ["ratingKey": "42", "title": "Fixture", "Media": [media]]
        return try JSONSerialization.data(withJSONObject: ["MediaContainer": ["Metadata": [item]]])
    }

    private static func query(_ url: URL) -> [String: String] {
        Dictionary(uniqueKeysWithValues: (URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? [])
            .map { ($0.name, $0.value ?? "") })
    }
}
