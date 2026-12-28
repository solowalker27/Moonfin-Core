import AVFoundation
import Foundation
import XCTest
#if os(iOS)
import UIKit
#endif
@testable import MoonfinNative

final class LiveStreamingQualityTests: XCTestCase {
    func testEmbyLiveQualityUsesAuthenticatedFreshHLSAndRestoresProfileCapInAutomatic() async throws {
        let trace = Trace()
        let address = URL(string: "https://emby.example/prefix")!
        let client = client(baseURL: address, using: trace)
        let original = try await client.resolve()
        let limited = try await client.resolveLiveQuality(.mbps2, replacing: original)
        let automatic = try await client.resolveLiveQuality(.automatic, replacing: limited)

        XCTAssertEqual([original.method, limited.method, automatic.method], ["DirectStream", "Transcode", "DirectStream"])
        XCTAssertEqual([original.sessionID, limited.sessionID, automatic.sessionID], ["session-1", "session-2", "session-3"])
        XCTAssertEqual([limited.liveStreamID, automatic.liveStreamID], ["tuner-2", "tuner-3"])
        XCTAssertEqual(limited.url.pathExtension, "m3u8")
        XCTAssertNil(URLComponents(url: limited.url, resolvingAgainstBaseURL: false)?.queryItems?
            .first { $0.name.caseInsensitiveCompare("StartTimeTicks") == .orderedSame })

        let plans = await trace.plans
        XCTAssertEqual(plans.map(\.bitrate), [8_000_000, 2_000_000, 8_000_000])
        XCTAssertEqual(plans.dropFirst().map(\.profileBitrate), [2_000_000, 8_000_000])
        XCTAssertEqual(plans.dropFirst().map(\.queryBitrate), ["2000000", "8000000"])
        XCTAssertEqual(plans.dropFirst().map(\.ticks), [0, 0])
        XCTAssertEqual(plans.dropFirst().map(\.queryTicks), ["0", "0"])
        XCTAssertEqual(plans.map(\.directStream), [true, false, true])
        XCTAssertEqual(plans.map(\.videoCopy), [nil, false, nil])
    }

    func testUnsafeLiveReplacementIsRetiredWithNoPlaybackReports() async throws {
        for trace in [Trace(invalidReplacement: true), Trace(directOnlyReplacement: true)] {
            let client = client(baseURL: URL(string: "https://emby.example/prefix")!, using: trace)
            let original = try await client.resolve()
            do {
                _ = try await client.resolveLiveQuality(.mbps2, replacing: original)
                XCTFail("An incompatible response must not replace rolling live HLS.")
            } catch {
                let events = await trace.events
                XCTAssertEqual(events, ["resolve:1", "resolve:2", "close:tuner-2"])
            }
        }
    }

    func testLiveQualityReleasesTheTunerWithoutAnUnscopedEncoderStopWhenSessionIDIsMissing() async throws {
        let trace = Trace(emptySessionReplacement: true)
        let client = client(baseURL: URL(string: "https://emby.example/prefix")!, using: trace)
        let original = try await client.resolve()
        do {
            _ = try await client.resolveLiveQuality(.mbps2, replacing: original)
            XCTFail("The replacement must include a play session identifier.")
        } catch {
            let events = await trace.events
            let stoppedEncoders = await trace.encoderStops
            XCTAssertEqual(events, ["resolve:1", "resolve:2", "close:tuner-2"])
            XCTAssertEqual(stoppedEncoders, [])
        }
    }

    @MainActor
    func testChangingLiveQualityRetiresEachTunerOnceAndPreservesCurrentPlayPauseIntent() async throws {
        let trace = Trace()
        let session = try makeSession(trace)
        defer { session.stop() }
        await session.start()
        try await wait { session.liveTVTimeShift?.isAtLive == true && session.player.rate > 0 }
        XCTAssertEqual(session.streamingQuality, .automatic)
        XCTAssertTrue(session.offersStreamingQuality)
        await session.seekLiveTV(.skip(-35))
        try await wait { (session.liveTVTimeShift?.behindLive ?? 0) > 27 }
        session.player.pause()
        try await wait { session.player.timeControlStatus == .paused }

        try await session.changeStreamingQuality(.mbps2)
        try await wait { session.resolvedPlaySessionID == "session-2" && session.player.currentItem?.status == .readyToPlay }
        XCTAssertEqual(session.streamingQuality, .mbps2)
        XCTAssertEqual(session.player.timeControlStatus, .paused)
        let startsWhilePaused = await trace.pausedStarts
        XCTAssertEqual(startsWhilePaused, [false, true])

        session.player.play()
        try await wait { session.liveTVTimeShift?.isAtLive == true && session.player.rate > 0 }
        try await session.changeStreamingQuality(.automatic)
        try await wait { session.resolvedPlaySessionID == "session-3" && session.liveTVTimeShift?.isAtLive == true && session.player.rate > 0 }
        session.stop()
        try await wait { await trace.events.last == "close:tuner-3" }
        let events = await trace.events
        XCTAssertEqual(events, [
            "resolve:1", "start:session-1", "stop:session-1", "close:tuner-1",
            "resolve:2", "start:session-2", "stop:session-2", "close:tuner-2",
            "resolve:3", "start:session-3", "stop:session-3", "close:tuner-3",
        ])
    }

    @MainActor
    func testRefusedTunerCloseDoesNotOpenAnotherQuality() async throws {
        let trace = Trace(refuseTunerClose: true)
        let session = try makeSession(trace)
        await session.start()
        try await wait { session.player.currentItem?.status == .readyToPlay }
        do {
            try await session.changeStreamingQuality(.mbps2)
            XCTFail("A refused tuner close must prevent replacement.")
        } catch {
            let events = await trace.events
            XCTAssertEqual(events, ["resolve:1", "start:session-1", "stop:session-1", "close-refused:tuner-1"])
        }
        XCTAssertNil(session.player.currentItem)
        XCTAssertEqual(session.streamingQuality, .automatic)
        session.stop()
    }

    @MainActor
    func testClosingWhileQualityResolvesOnlyReleasesTheLateTuner() async throws {
        let trace = Trace(holdReplacement: true)
        let session = try makeSession(trace)
        await session.start()
        try await wait { session.player.currentItem?.status == .readyToPlay }
        let changing = Task { try await session.changeStreamingQuality(.mbps2) }
        try await wait { await trace.events.last == "resolve:2" }
        session.stop()
        await trace.resumeReplacement()
        _ = try? await changing.value
        try await wait { await trace.events.last == "close:tuner-2" }
        let events = await trace.events
        XCTAssertEqual(events, ["resolve:1", "start:session-1", "stop:session-1", "close:tuner-1", "resolve:2", "close:tuner-2"])
        XCTAssertNil(session.player.currentItem)
    }

    @MainActor
    private var stagesJellyfinLiveQuality: Bool {
        #if os(iOS)
        UIDevice.current.userInterfaceIdiom == .phone
        #else
        true
        #endif
    }

    @MainActor
    func testRefusedJellyfinQualityStopPreservesThePausedOriginalItem() async throws {
        guard stagesJellyfinLiveQuality else { throw XCTSkip("Run the retained-tuner transaction on iPhone or Apple TV.") }
        let trace = Trace(sharesTuner: true, refusesFirstStop: true)
        let session = try makeSession(trace, kind: .jellyfin)
        defer { session.stop() }
        await session.start()
        try await wait { session.player.timeControlStatus == .playing }
        session.player.pause()
        try await wait { session.player.timeControlStatus == .paused }
        let original = try XCTUnwrap(session.player.currentItem)
        let position = session.navigationPosition

        do {
            try await session.changeStreamingQuality(.mbps2)
            XCTFail("A refused Stop must leave Jellyfin Live TV at its original quality.")
        } catch is PlaybackFailure { }
        try await wait { await trace.encoderStops == ["session-2"] }
        XCTAssertEqual(session.resolvedPlaySessionID, "session-1")
        XCTAssertEqual(session.streamingQuality, .automatic)
        XCTAssertTrue(session.player.currentItem === original)
        XCTAssertEqual(session.player.timeControlStatus, .paused)
        XCTAssertEqual(session.navigationPosition, position, accuracy: 0.25)
        let retained = await trace.events
        XCTAssertEqual(retained, ["resolve:1", "start:session-1", "resolve:2", "manifest:session-2",
                                  "stop-refused:session-1", "close:tuner-shared"])

        session.stop()
        try await wait { await trace.events.filter { $0 == "close:tuner-shared" }.count == 2 }
        let stopped = await trace.events
        XCTAssertEqual(Array(stopped.suffix(2)), ["stop:session-1", "close:tuner-shared"])
    }

    @MainActor
    func testStoppingStagedJellyfinQualityReleasesTheSharedTunerReferencesOnce() async throws {
        guard stagesJellyfinLiveQuality else { throw XCTSkip("Run the retained-tuner transaction on iPhone or Apple TV.") }
        let trace = Trace(holdReplacement: true, sharesTuner: true)
        let session = try makeSession(trace, kind: .jellyfin)
        await session.start()
        try await wait { session.player.currentItem?.status == .readyToPlay && session.player.rate > 0 }
        let playingItem = try XCTUnwrap(session.player.currentItem)
        let changing = Task { try await session.changeStreamingQuality(.mbps2) }
        try await wait { await trace.events.last == "resolve:2" }
        let awaitingReplacement = await trace.events
        XCTAssertEqual(awaitingReplacement, ["resolve:1", "start:session-1", "resolve:2"])
        XCTAssertTrue(session.player.currentItem === playingItem)

        session.stop()
        try await wait { await trace.events.last == "close:tuner-shared" }
        await trace.resumeReplacement()
        do {
            try await changing.value
            XCTFail("A late candidate must not replace a closed player.")
        } catch is CancellationError { }
        try await wait { await trace.encoderStops == ["session-2"] }
        let events = await trace.events
        XCTAssertEqual(events, ["resolve:1", "start:session-1", "resolve:2", "stop:session-1",
                                "close:tuner-shared", "close:tuner-shared"])
        XCTAssertNil(session.player.currentItem)
    }

    @MainActor
    func testLiveJellyfinPlaysNewCappedAndAutomaticHLSSessions() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_LIVE_BITRATE_JELLYFIN_URL"],
              let baseURL = URL(string: address), baseURL.host() == "127.0.0.1",
              let userID = environment["MOONFIN_LIVE_BITRATE_JELLYFIN_USER"],
              let token = environment["MOONFIN_LIVE_BITRATE_JELLYFIN_TOKEN"] else {
            throw XCTSkip("Run with the disposable Jellyfin M3U tuner.")
        }
        let account = ServerSession(baseURL: baseURL, serverName: "Disposable Jellyfin", kind: .jellyfin,
                                    userID: userID, userName: "Viewer", token: token, deviceID: "moonfin-live-bitrate")
        let channels = try await LiveTVClient(session: account).channels()
        let channel = try XCTUnwrap(channels.first { $0.name == "Quality Channel" })
        let request = PlaybackRequest(title: channel.name, itemID: channel.id, serverURL: account.baseURL,
                                      userID: account.userID, authorization: account.authorization, accessToken: account.token,
                                      usesJellyfinEDL: false, isLive: true, deviceID: account.deviceID,
                                      maxStreamingBitrate: 8_000_000, serverKind: .jellyfin)
        let recorder = LiveJellyfinTrace()
        let session = NativePlayerSession(request: request, serverFactory: { request, url in
            PlaybackServer(request: request, baseURL: url, transport: { try await recorder.send($0) })
        })
        defer { session.stop() }
        await session.start()
        try await wait(timeout: .seconds(45)) { session.player.timeControlStatus == .playing }
        let first = try XCTUnwrap(session.resolvedPlaySessionID)

        try await session.changeStreamingQuality(.mbps2)
        try await wait(timeout: .seconds(45)) { session.player.timeControlStatus == .playing }
        let limited = try XCTUnwrap(session.resolvedPlaySessionID)
        XCTAssertNotEqual(first, limited)
        XCTAssertEqual(session.streamingQuality, .mbps2)

        session.player.pause()
        try await session.changeStreamingQuality(.automatic)
        try await wait(timeout: .seconds(45)) { session.player.currentItem?.status == .readyToPlay }
        XCTAssertEqual(session.player.timeControlStatus, .paused)
        XCTAssertNotEqual(session.resolvedPlaySessionID, limited)
        session.stop()
        let expected = stagesJellyfinLiveQuality
            ? ["prepare", "start", "prepare", "stop", "close", "start", "prepare", "stop", "close", "start", "stop", "close"]
            : Array(repeating: ["prepare", "start", "stop", "close"], count: 3).flatMap { $0 }
        do {
            try await wait(timeout: .seconds(30)) { await recorder.events.count >= expected.count }
        } catch {
            let observed = await recorder.events
            XCTFail("Jellyfin did not finish the three playback lifecycles. Observed: \(observed)")
        }
        let events = await recorder.events
        XCTAssertEqual(events, expected)
    }

    private actor LiveJellyfinTrace {
        private(set) var events: [String] = []

        func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            let result = try await PlaybackHTTP.data(for: request)
            let path = request.url?.path ?? ""
            if path.hasSuffix("/PlaybackInfo") {
                events.append("prepare")
            } else if path.hasSuffix("/Sessions/Playing") {
                events.append("start")
            } else if path.hasSuffix("/Sessions/Playing/Stopped") {
                events.append("stop")
            } else if path.hasSuffix("/LiveStreams/Close") {
                events.append("close")
            } else {
                return result
            }
            XCTAssertTrue((200..<300).contains(result.1.statusCode))
            return result
        }
    }

    @MainActor
    private func makeSession(_ trace: Trace, kind: ServerKind = .emby) throws -> NativePlayerSession {
        guard let value = ProcessInfo.processInfo.environment["MOONFIN_LIVE_HLS_FIXTURE_URL"],
              let address = URL(string: value), address.host() == "127.0.0.1" else {
            throw XCTSkip("Run with the synthetic rolling HLS fixture.")
        }
        let server = client(baseURL: address, using: trace, kind: kind)
        return NativePlayerSession(request: server.request, serverFactory: { _, _ in server })
    }

    private func client(baseURL: URL, using trace: Trace, kind: ServerKind = .emby) -> PlaybackServer {
        let request = PlaybackRequest(title: "Fixture", itemID: "channel", serverURL: baseURL, userID: "viewer",
                                      authorization: "Emby Token=fixture-token", accessToken: "fixture-token",
                                      usesJellyfinEDL: false, isLive: true, deviceID: "device",
                                      maxStreamingBitrate: 8_000_000, serverKind: kind)
        return PlaybackServer(request: request, baseURL: baseURL, transport: { try await trace.respond(to: $0) })
    }

    @MainActor
    private func wait(timeout: Duration = .seconds(15), until condition: () async -> Bool) async throws {
        let deadline = ContinuousClock.now + timeout
        repeat {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(100))
        } while ContinuousClock.now < deadline
        throw PlaybackFailure("The live bitrate fixture did not reach the expected playback state.")
    }

    private actor Trace {
        struct Plan: Sendable {
            let bitrate: Int?
            let profileBitrate: Int?
            let queryBitrate: String?
            let ticks: Int?
            let queryTicks: String?
            let directStream: Bool?
            let videoCopy: Bool?
        }

        let refuseTunerClose: Bool
        let holdReplacement: Bool
        let invalidReplacement: Bool
        let directOnlyReplacement: Bool
        let emptySessionReplacement: Bool
        let sharesTuner: Bool
        let refusesFirstStop: Bool
        private var held: CheckedContinuation<Void, Never>?
        private(set) var events: [String] = []
        private(set) var plans: [Plan] = []
        private(set) var pausedStarts: [Bool] = []
        private(set) var encoderStops: [String] = []

        init(refuseTunerClose: Bool = false, holdReplacement: Bool = false, invalidReplacement: Bool = false,
             directOnlyReplacement: Bool = false, emptySessionReplacement: Bool = false, sharesTuner: Bool = false,
             refusesFirstStop: Bool = false) {
            self.refuseTunerClose = refuseTunerClose
            self.holdReplacement = holdReplacement
            self.invalidReplacement = invalidReplacement
            self.directOnlyReplacement = directOnlyReplacement
            self.emptySessionReplacement = emptySessionReplacement
            self.sharesTuner = sharesTuner
            self.refusesFirstStop = refusesFirstStop
        }

        func resumeReplacement() {
            held?.resume()
            held = nil
        }

        func respond(to request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            let url = try XCTUnwrap(request.url)
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let payload = try request.httpBody.map { try JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? nil
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Emby Token=fixture-token")
            var data = Data()
            var status = 204
            if url.path.hasSuffix("/channel/PlaybackInfo") {
                XCTAssertEqual(payload?["UserId"] as? String, "viewer")
                XCTAssertEqual(payload?["AutoOpenLiveStream"] as? Bool, true)
                XCTAssertEqual(payload?["EnableDirectPlay"] as? Bool, false)
                let plan = Plan(bitrate: payload?["MaxStreamingBitrate"] as? Int,
                                profileBitrate: (payload?["DeviceProfile"] as? [String: Any])?["MaxStreamingBitrate"] as? Int,
                                queryBitrate: query.first { $0.name == "maxStreamingBitrate" }?.value,
                                ticks: payload?["StartTimeTicks"] as? Int, queryTicks: query.first { $0.name == "startTimeTicks" }?.value,
                                directStream: payload?["EnableDirectStream"] as? Bool, videoCopy: payload?["AllowVideoStreamCopy"] as? Bool)
                plans.append(plan)
                let number = plans.count
                events.append("resolve:\(number)")
                if number == 2, holdReplacement { await withCheckedContinuation { held = $0 } }
                let path = if sharesTuner && number == 2 { "/Videos/channel/master.m3u8" }
                    else if invalidReplacement && number == 2 { "/dvr/fixture.mp4" }
                    else { "/dvr/index.m3u8" }
                let transcode = plan.directStream == false && !(directOnlyReplacement && number == 2)
                let route = transcode ? "TranscodingUrl" : "DirectStreamUrl"
                let sessionID = emptySessionReplacement && number == 2 ? "" : "session-\(number)"
                let tunerID = sharesTuner ? "tuner-shared" : "tuner-\(number)"
                data = try JSONSerialization.data(withJSONObject: [
                    "PlaySessionId": sessionID, "MediaSources": [
                        ["Id": "source", "LiveStreamId": tunerID, route: path + "?StartTimeTicks=900000000"],
                    ],
                ])
                status = 200
            } else if url.path == "/Videos/channel/master.m3u8" {
                let session = try XCTUnwrap(query.first { $0.name == "PlaySessionId" }?.value)
                events.append("manifest:" + session)
                data = Data("#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=2000000\n/dvr/index.m3u8\n".utf8)
                status = 200
            } else if url.path.hasSuffix("/LiveStreams/Close"), let tuner = query.first(where: { $0.name == "LiveStreamId" })?.value {
                if refuseTunerClose {
                    events.append("close-refused:" + tuner)
                    status = 503
                } else {
                    try await Task.sleep(for: .milliseconds(125))
                    events.append("close:" + tuner)
                }
            } else if url.path.hasSuffix("/Videos/ActiveEncodings") {
                encoderStops.append(query.first { $0.name == "playSessionId" }?.value ?? "")
            } else if let session = payload?["PlaySessionId"] as? String {
                if url.path.hasSuffix("/Sessions/Playing") {
                    pausedStarts.append(payload?["IsPaused"] as? Bool == true)
                    events.append("start:" + session)
                } else if url.path.hasSuffix("/Sessions/Playing/Stopped") {
                    XCTAssertNil(payload?["LiveStreamId"])
                    if refusesFirstStop && !events.contains("stop-refused:" + session) {
                        events.append("stop-refused:" + session)
                        status = 409
                    } else {
                        events.append("stop:" + session)
                    }
                }
            }
            return (data, try XCTUnwrap(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)))
        }
    }
}
