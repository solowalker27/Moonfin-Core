import AVFoundation
import XCTest
@testable import MoonfinNative

final class PlexMultipartTests: XCTestCase {
    // packages/server_plex/test/plex_playback_api_test.dart
    func testPlexResolvesTheSelectedPartAndKeepsTheWholeMovieDuration() async throws {
        let fixture = Self.payload(partDuration: 90_023)
        let catalog = try PlexCatalog.decodePlayback(fixture, preferredID: "31042")
        XCTAssertEqual(catalog.parts.map(\.key), ["/library/parts/first.mp4", "/library/parts/second.mp4"])
        XCTAssertEqual(catalog.parts.map(\.offset), [0, 90.023])
        XCTAssertEqual(catalog.runtime, 180.046)

        let base = try XCTUnwrap(URL(string: "https://plex.example.net/proxy"))
        let client = PlexStreamClient(baseURL: base, deviceID: "fixture", token: "", transport: { request in
            let url = try XCTUnwrap(request.url)
            if url.path.hasSuffix("/decision") {
                let query = Self.parameters(url)
                XCTAssertEqual(query["path"], "/library/metadata/23070")
                XCTAssertEqual(query["mediaIndex"], "0")
                XCTAssertEqual(query["partIndex"], "1")
                return Data("{}".utf8)
            }
            XCTAssertEqual(url.path, "/proxy/library/metadata/23070")
            return fixture
        })
        let request = Self.playbackRequest(base, resume: 120.023)
        let direct = try await client.resolve(request, forceTranscoding: false)
        XCTAssertEqual(direct.url.path, "/proxy/library/parts/second.mp4")
        XCTAssertEqual(direct.partIndex, 1)
        XCTAssertEqual(direct.partOffset, 90.023)
        XCTAssertEqual(direct.runtime, 180.046)
        let transcode = try await client.resolve(request, forceTranscoding: true)
        XCTAssertEqual(transcode.url.path, "/proxy/video/:/transcode/universal/start.m3u8")
        XCTAssertEqual(Self.parameters(transcode.url)["partIndex"], "1")
        XCTAssertEqual(transcode.partOffset, 90.023)
    }

    func testTranscodedPartsUseDistinctEncoderIdentitiesOnDecisionStartAndStop() async throws {
        let base = try XCTUnwrap(URL(string: "https://plex.example.net"))
        let fixture = Self.payload(partDuration: 90_023)
        let log = TimelineLog()
        let client = PlexStreamClient(baseURL: base, deviceID: "fixture", token: "", transport: { request in
            let url = try XCTUnwrap(request.url)
            if url.path.hasPrefix("/library/metadata/") { return fixture }
            var event = Self.parameters(url)
            event["route"] = url.lastPathComponent
            await log.record(event)
            return Data("{}".utf8)
        })
        let request = Self.playbackRequest(base, resume: 0)
        let first = try await client.resolve(request, forceTranscoding: true)
        let media = try XCTUnwrap(first.plexMedia)
        let movieSession = try XCTUnwrap(first.sessionID)
        let second = try await client.resolvePart(1, of: media, playback: request, logicalSessionID: movieSession, transcode: true)
        let firstEncoder = try XCTUnwrap(first.encoderSessionID)
        let secondEncoder = try XCTUnwrap(second.encoderSessionID)
        XCTAssertNotEqual(firstEncoder, secondEncoder)
        XCTAssertNotEqual(firstEncoder, movieSession)
        XCTAssertEqual(second.sessionID, movieSession)
        for (stream, identifier) in [(first, firstEncoder), (second, secondEncoder)] {
            let start = Self.parameters(stream.url)
            XCTAssertEqual(start["session"], identifier)
            XCTAssertEqual(start["X-Plex-Session-Identifier"], identifier)
        }

        await client.release(first, isAudio: false)
        await client.report(.progress, playback: request, stream: second, seconds: 120.023, paused: false)
        await client.release(second, isAudio: false)

        let events = await log.events
        for route in ["decision", "stop"] {
            let matching = events.filter { $0["route"] == route }
            XCTAssertEqual(matching.compactMap { $0["session"] }, [firstEncoder, secondEncoder])
            XCTAssertEqual(matching.compactMap { $0["X-Plex-Session-Identifier"] }, [firstEncoder, secondEncoder])
        }
        let timeline = try XCTUnwrap(events.first { $0["route"] == "timeline" })
        XCTAssertEqual(timeline["X-Plex-Session-Identifier"], movieSession)
        XCTAssertEqual(timeline["time"], "120023")
        XCTAssertEqual(timeline["duration"], "180046")
    }

    @MainActor
    func testNativePlayerAdvancesSplitFilesAndReportsOneLogicalSession() async throws {
        let file = try XCTUnwrap(Bundle.main.url(forResource: "Demo", withExtension: "mp4"))
        let directory = FileManager.default.temporaryDirectory.appending(component: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let parts = directory.appending(path: "library/parts", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: parts, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: file, to: parts.appending(component: "first.mp4"))
        try FileManager.default.copyItem(at: file, to: parts.appending(component: "second.mp4"))
        let log = TimelineLog()
        let fixture = Self.payload(partDuration: 18_000)
        let request = Self.playbackRequest(directory, resume: 17.6)
        let makeServer: (PlaybackRequest, URL) -> PlaybackServer = { request, base in
            PlaybackServer(request: request, baseURL: base, plexTransport: { request in
                let url = try XCTUnwrap(request.url)
                if url.path.hasSuffix("/:/timeline") {
                    await log.record(Self.parameters(url))
                    return Data()
                }
                XCTAssertTrue(url.path.hasSuffix("/library/metadata/23070"))
                return fixture
            })
        }
        let playback = NativePlayerSession(request: request, serverFactory: makeServer)
        defer { playback.stop() }
        await playback.start()
        XCTAssertGreaterThanOrEqual(playback.navigationPosition, 17.55)
        let clock = ContinuousClock()
        let transitionDeadline = clock.now + .seconds(8)
        while clock.now < transitionDeadline, playback.navigationPosition < 18.2, playback.prompt == nil {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertNil(playback.prompt)
        XCTAssertEqual((playback.player.currentItem?.asset as? AVURLAsset)?.url.lastPathComponent, "second.mp4")
        XCTAssertGreaterThanOrEqual(playback.navigationPosition, 18.2)
        XCTAssertFalse(playback.isFinished, "The first file must not finish the logical movie.")
        playback.stop()
        let stopDeadline = clock.now + .seconds(3)
        while clock.now < stopDeadline, await log.events.last?["state"] != "stopped" {
            try await Task.sleep(for: .milliseconds(50))
        }
        let events = await log.events
        XCTAssertEqual(events.first?["state"], "playing")
        XCTAssertEqual(events.filter { $0["state"] == "stopped" }.count, 1)
        XCTAssertEqual(Set(events.compactMap { $0["X-Plex-Session-Identifier"] }).count, 1)
        XCTAssertEqual(Set(events.compactMap { $0["ratingKey"] }), ["23070"])
        XCTAssertEqual(Set(events.compactMap { $0["duration"] }), ["36000"])
        let finalTime = try XCTUnwrap(events.last?["time"].flatMap(Int.init))
        XCTAssertGreaterThanOrEqual(finalTime, 18_200)

        let resumed = NativePlayerSession(request: Self.playbackRequest(directory, resume: 20), serverFactory: makeServer)
        defer { resumed.stop() }
        await resumed.start()
        XCTAssertEqual((resumed.player.currentItem?.asset as? AVURLAsset)?.url.lastPathComponent, "second.mp4")
        XCTAssertEqual(resumed.player.currentTime().seconds, 2, accuracy: 0.4)
        XCTAssertEqual(resumed.navigationPosition, 20, accuracy: 0.4)
    }

    private static func playbackRequest(_ base: URL, resume: Double) -> PlaybackRequest {
        PlaybackRequest(title: "Split movie", itemID: "23070", serverURL: base, userID: "viewer", authorization: "",
                        accessToken: "", usesJellyfinEDL: false, resumeTicks: Int64((resume * 10_000_000).rounded()),
                        mediaSourceID: "31042", deviceID: "fixture", serverKind: .plex)
    }

    private static func payload(partDuration: Int) -> Data {
        Data("""
        {"MediaContainer":{"Metadata":[{"ratingKey":"23070","duration":\(partDuration * 2),"Media":[
          {"id":31042,"duration":\(partDuration * 2),"Part":[
            {"key":"/library/parts/first.mp4","duration":\(partDuration)},
            {"key":"/library/parts/second.mp4","duration":\(partDuration)}]}
        ]}]}}
        """.utf8)
    }

    private static func parameters(_ url: URL) -> [String: String] {
        Dictionary((URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []).compactMap { item in
            item.value.map { (item.name, $0) }
        }, uniquingKeysWith: { first, _ in first })
    }

    private actor TimelineLog {
        private(set) var events: [[String: String]] = []
        func record(_ event: [String: String]) { events.append(event) }
    }
}
