import Foundation
import XCTest
@testable import MoonfinNative

final class StreamingQualityTests: XCTestCase {
    func testJellyfinBitmapSelectionAndOffRequireTheExactSourceAndFreshSession() async throws {
        let base = URL(string: "https://fixture.invalid/jellyfin")!
        let request = PlaybackRequest(title: "PGS Fixture", itemID: "movie", serverURL: base, userID: "viewer",
                                      authorization: "MediaBrowser Token=fixture", accessToken: "fixture",
                                      usesJellyfinEDL: true, mediaSourceID: "version", deviceID: "device", serverKind: .jellyfin)
        let tracks = [
            ["Type": "Subtitle", "Index": 4, "Codec": "pgssub", "IsExternal": false, "Title": "Exact PGS"],
            ["Type": "Subtitle", "Index": 5, "Codec": "pgssub", "IsExternal": true, "Title": "External decoy"],
            ["Type": "Subtitle", "Index": 6, "Codec": "dvdsub", "IsExternal": false, "Title": "Other bitmap"],
            ["Type": "Subtitle", "Index": 9, "Codec": "pgssub", "IsExternal": false],
            ["Type": "Subtitle", "Index": 9, "Codec": "subrip", "IsExternal": true],
        ]
        let server = PlaybackServer(request: request, baseURL: base) { call in
            XCTAssertEqual(call.url?.path, "/jellyfin/Items/movie/PlaybackInfo")
            XCTAssertEqual(call.value(forHTTPHeaderField: "Authorization"), request.authorization)
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(call.httpBody)) as? [String: Any])
            XCTAssertEqual(body["MediaSourceId"] as? String, "version")
            let selected = body["SubtitleStreamIndex"] as? Int
            var source: [String: Any] = ["Id": "version", "RunTimeTicks": 480_000_000, "MediaStreams": tracks]
            let session: String
            switch selected {
            case 4:
                let capped = body["MaxStreamingBitrate"] as? Int == 12_000_000
                XCTAssertEqual(body["StartTimeTicks"] as? Int, capped ? 159_000_000 : 142_500_000)
                XCTAssertEqual(body["AlwaysBurnInSubtitleWhenTranscoding"] as? Bool, true)
                let profile = try XCTUnwrap(body["DeviceProfile"] as? [String: Any])
                let renditions = try XCTUnwrap(profile["TranscodingProfiles"] as? [[String: Any]])
                XCTAssertEqual(renditions.prefix(2).compactMap { $0["Container"] as? String }, ["mp4", "ts"])
                XCTAssertEqual(renditions.first?["VideoCodec"] as? String, "h264")
                source["TranscodingUrl"] = "/jellyfin/Videos/movie/master.m3u8?MediaSourceId=version&SubtitleStreamIndex=4&SubtitleMethod=Encode"
                session = capped ? "capped-burn" : "burn"
            case -1:
                XCTAssertEqual(body["StartTimeTicks"] as? Int, 176_000_000)
                XCTAssertNil(body["AlwaysBurnInSubtitleWhenTranscoding"])
                source["TranscodingUrl"] = "/jellyfin/Videos/movie/master.m3u8?MediaSourceId=version&SubtitleMethod=Encode"
                session = "off"
            default:
                XCTAssertNil(selected)
                source["SupportsDirectPlay"] = true
                session = "first"
            }
            let response = try XCTUnwrap(HTTPURLResponse(url: XCTUnwrap(call.url), statusCode: 200, httpVersion: nil, headerFields: nil))
            return (try JSONSerialization.data(withJSONObject: ["PlaySessionId": session, "MediaSources": [source]]), response)
        }
        let original = try await server.resolve()
        XCTAssertEqual(original.burnedSubtitleTracks.map(\.id), [4])
        XCTAssertNil(original.selectedBurnedSubtitleID)

        do {
            _ = try await server.replacingJellyfinBitmapSubtitle(5, in: original, position: 14.25, quality: .automatic)
            XCTFail("The external PGS decoy must not be planned.")
        } catch {}

        let burned = try await server.replacingJellyfinBitmapSubtitle(4, in: original, position: 14.25, quality: .automatic)
        XCTAssertEqual(burned.method, "Transcode")
        XCTAssertEqual(burned.sourceID, original.sourceID)
        XCTAssertEqual(burned.sessionID, "burn")
        XCTAssertEqual(burned.selectedBurnedSubtitleID, 4)
        XCTAssertFalse(burned.url.absoluteString.contains("StartTimeTicks"))
        let limited = try await server.resolveQuality(.mbps12, replacing: burned, position: 15.9)
        XCTAssertEqual(limited.sessionID, "capped-burn")
        XCTAssertEqual(limited.sourceID, original.sourceID)
        XCTAssertEqual(limited.selectedBurnedSubtitleID, 4)
        let off = try await server.replacingJellyfinBitmapSubtitle(nil, in: limited, position: 17.6, quality: .automatic)
        XCTAssertEqual(off.sourceID, original.sourceID)
        XCTAssertEqual(off.sessionID, "off")
        XCTAssertNil(off.selectedBurnedSubtitleID)
        XCTAssertTrue(off.url.absoluteString.contains("SubtitleStreamIndex=-1"))
        XCTAssertFalse(off.url.absoluteString.contains("SubtitleMethod="))
    }

    func testJellyfinShowsAnAutomaticallyBurnedEmbeddedTrackAsSelected() async throws {
        let base = URL(string: "https://fixture.invalid")!
        let request = PlaybackRequest(title: "PGS Fixture", itemID: "movie", serverURL: base, userID: "viewer",
                                      authorization: "MediaBrowser Token=fixture", accessToken: "fixture",
                                      usesJellyfinEDL: true, mediaSourceID: "version", deviceID: "device", serverKind: .jellyfin)
        let server = PlaybackServer(request: request, baseURL: base) { call in
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(call.httpBody)) as? [String: Any])
            let isOff = body["SubtitleStreamIndex"] as? Int == -1
            let streams: [[String: Any]] = [
                ["Type": "Subtitle", "Index": 4, "Codec": "PGSSUB", "IsExternal": false,
                 "Title": "Commentary signs", "DisplayTitle": "English - PGSSUB"],
            ]
            let query = isOff ? "&SubtitleMethod=Encode" : "&SubtitleStreamIndex=4&SubtitleMethod=Encode"
            let source: [String: Any] = [
                "Id": "version", "RunTimeTicks": 480_000_000, "MediaStreams": streams,
                "TranscodingUrl": "/Videos/movie/master.m3u8?MediaSourceId=version" + query,
            ]
            let result: [String: Any] = ["PlaySessionId": isOff ? "off" : "auto", "MediaSources": [source]]
            let response = try XCTUnwrap(HTTPURLResponse(url: XCTUnwrap(call.url), statusCode: 200, httpVersion: nil, headerFields: nil))
            return (try JSONSerialization.data(withJSONObject: result), response)
        }
        let original = try await server.resolve()
        XCTAssertEqual(original.burnedSubtitleTracks.first?.title, "Commentary signs")
        XCTAssertEqual(original.selectedBurnedSubtitleID, 4)
        let cleared = try await server.replacingJellyfinBitmapSubtitle(nil, in: original, position: 12, quality: .automatic)
        XCTAssertNil(cleared.selectedBurnedSubtitleID)
    }

    func testRejectedJellyfinSubtitleStopDoesNotReleaseTheExistingEncoder() async throws {
        let base = URL(string: "https://fixture.invalid")!
        let request = PlaybackRequest(title: "PGS Fixture", itemID: "movie", serverURL: base, userID: "viewer",
                                      authorization: "MediaBrowser Token=fixture", accessToken: "fixture",
                                      usesJellyfinEDL: true, mediaSourceID: "version", deviceID: "device", serverKind: .jellyfin)
        let server = PlaybackServer(request: request, baseURL: base) { call in
            XCTAssertEqual(call.httpMethod, "POST")
            XCTAssertEqual(call.url?.path, "/Sessions/Playing/Stopped")
            let object = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(call.httpBody)) as? [String: Any])
            XCTAssertEqual(object["PlaySessionId"] as? String, "active")
            XCTAssertEqual(object["PositionTicks"] as? Int, 143_000_000)
            return (Data(), try XCTUnwrap(HTTPURLResponse(url: XCTUnwrap(call.url), statusCode: 403, httpVersion: nil, headerFields: nil)))
        }
        let stream = PlaybackServer.Stream(url: base, sourceID: "version", sessionID: "active", liveStreamID: nil,
                                           runtime: 45, method: "Transcode", usesServerEncoder: true)
        let accepted = await server.report(.stop, stream: stream, seconds: 14.3, paused: true, muted: false,
                                           requiresAcceptedJellyfinStop: true)
        XCTAssertFalse(accepted)
    }

    func testChoicesMatchTheFlutterPlayerBitrateMenu() {
        XCTAssertEqual(StreamingQuality.allCases.map(\.bitrate), [nil, 40_000_000, 20_000_000, 12_000_000, 8_000_000, 4_000_000, 2_000_000])
    }

    func testAuthenticatedEmbyQualitySwitchKeepsTheExactVersionAndSourceTimeline() async throws {
        let fixture = Fixture()
        let server = client(using: fixture)
        let original = try await server.resolve()
        let limited = try await server.resolveQuality(.mbps12, replacing: original, position: 5.5)
        XCTAssertEqual(limited.method, "Transcode")
        XCTAssertEqual(limited.sourceID, "selected-version")
        XCTAssertEqual(limited.sessionID, "new-encoder")
        XCTAssertEqual(limited.url.pathExtension, "m3u8")
        let stream = URLComponents(url: limited.url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        XCTAssertNil(stream.first { $0.name.caseInsensitiveCompare("StartTimeTicks") == .orderedSame })
        XCTAssertEqual(stream.first { $0.name == "api_key" }?.value, "fixture-token")

        let automatic = try await server.resolveQuality(.automatic, replacing: limited, position: 6.25)
        XCTAssertEqual(automatic.method, "DirectPlay")
        XCTAssertEqual(automatic.sessionID, "automatic-session")
        let calls = await fixture.calls
        XCTAssertEqual(calls.dropFirst().map(\.version), ["selected-version", "selected-version"])
        XCTAssertEqual(calls.dropFirst().map(\.position), [55_000_000, 62_500_000])
        XCTAssertEqual(calls.dropFirst().map(\.queryPosition), ["55000000", "62500000"])
        XCTAssertEqual(calls.dropFirst().map(\.bitrate), [12_000_000, nil])
        XCTAssertEqual(calls.dropFirst().map(\.queryBitrate), ["12000000", nil])
        XCTAssertEqual(calls.dropFirst().map(\.profileBitrate), [12_000_000, 120_000_000])
        XCTAssertEqual(calls.dropFirst().map(\.directPlay), [false, true])
        XCTAssertEqual(calls.dropFirst().map(\.directStream), [false, true])
        XCTAssertTrue(calls.allSatisfy(\.authenticated))
    }

    func testEmbyRejectsAQualityPlanThatReusesTheActiveSession() async throws {
        let fixture = Fixture(limitedSession: "old-session")
        let server = client(using: fixture)
        let original = try await server.resolve()
        do {
            _ = try await server.resolveQuality(.mbps12, replacing: original, position: 5)
            XCTFail("The current encoder session cannot be replaced safely with the same provider identifier.")
        } catch {
            let calls = await fixture.calls
            XCTAssertEqual(calls.count, 2)
        }
    }

    func testEmbyRejectsTheWrongVersionAndProgressiveTranscodeFallback() async throws {
        for fixture in [Fixture(limitedVersion: "different-version"), Fixture(limitedPath: "stream.mp4")] {
            let server = client(using: fixture)
            let original = try await server.resolve()
            do {
                _ = try await server.resolveQuality(.mbps12, replacing: original, position: 5)
                XCTFail("The quality change did not preserve the selected version and full source timeline.")
            } catch {
                let calls = await fixture.calls
                XCTAssertEqual(calls.filter { $0.version == "selected-version" }.count, 2)
            }
        }
    }

    private func client(using fixture: Fixture) -> PlaybackServer {
        let baseURL = URL(string: "https://emby.example/emby")!
        let request = PlaybackRequest(title: "Fixture", itemID: "movie", serverURL: baseURL, userID: "viewer",
                                      authorization: "MediaBrowser Token=fixture-token", accessToken: "fixture-token",
                                      usesJellyfinEDL: false, mediaSourceID: "selected-version", deviceID: "device", serverKind: .emby)
        return PlaybackServer(request: request, baseURL: baseURL, transport: { try await fixture.send($0) })
    }

    private actor Fixture {
        struct Call: Sendable {
            let version: String?
            let position: Int64?
            let queryPosition: String?
            let bitrate: Int?
            let queryBitrate: String?
            let profileBitrate: Int?
            let directPlay: Bool?
            let directStream: Bool?
            let authenticated: Bool
        }

        let limitedSession: String
        let limitedVersion: String
        let limitedPath: String
        private(set) var calls: [Call] = []

        init(limitedSession: String = "new-encoder", limitedVersion: String = "selected-version", limitedPath: String = "main.m3u8") {
            self.limitedSession = limitedSession
            self.limitedVersion = limitedVersion
            self.limitedPath = limitedPath
        }

        func send(_ request: URLRequest) throws -> (Data, HTTPURLResponse) {
            let url = try XCTUnwrap(request.url)
            var result = Data()
            if request.httpMethod == "POST" {
                XCTAssertEqual(url.path, "/emby/Items/movie/PlaybackInfo")
                let body = try XCTUnwrap(request.httpBody)
                let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
                let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
                let bitrate = fields["MaxStreamingBitrate"] as? Int
                calls.append(.init(version: fields["MediaSourceId"] as? String, position: fields["StartTimeTicks"] as? Int64,
                                   queryPosition: query.first { $0.name == "startTimeTicks" }?.value,
                                   bitrate: bitrate, queryBitrate: query.first { $0.name == "maxStreamingBitrate" }?.value,
                                   profileBitrate: (fields["DeviceProfile"] as? [String: Any])?["MaxStreamingBitrate"] as? Int,
                                   directPlay: fields["EnableDirectPlay"] as? Bool, directStream: fields["EnableDirectStream"] as? Bool,
                                   authenticated: request.value(forHTTPHeaderField: "Authorization") == "MediaBrowser Token=fixture-token"))
                var source: [String: Any] = ["Id": bitrate == nil ? "selected-version" : limitedVersion, "SupportsDirectPlay": true]
                if bitrate != nil {
                    source["TranscodingUrl"] = "/Videos/movie/\(limitedPath)?StartTimeTicks=55000000"
                }
                let session = bitrate != nil ? limitedSession : (calls.count == 1 ? "old-session" : "automatic-session")
                result = try JSONSerialization.data(withJSONObject: ["MediaSources": [source], "PlaySessionId": session])
            }
            return (result, try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)))
        }
    }
}
