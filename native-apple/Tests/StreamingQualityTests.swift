import Foundation
import XCTest
@testable import MoonfinNative

final class StreamingQualityTests: XCTestCase {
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
