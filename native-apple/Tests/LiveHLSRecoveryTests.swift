import AVFoundation
import Foundation
import XCTest
@testable import MoonfinNative

final class LiveHLSRecoveryTests: XCTestCase {
    func testRecoveryBudgetPacesRetriesAndResetsAfterContinuousPlayback() {
        let timing = LiveTVRecoveryTiming()
        XCTAssertEqual(timing.firstFrame, .seconds(30))
        XCTAssertEqual(timing.midStream, .seconds(8))
        XCTAssertEqual(timing.afterResume, .seconds(15))
        let now = ContinuousClock.now
        var budget = LiveTVRecoveryBudget()
        XCTAssertEqual(budget.begin(at: now, canResume: true, timing: timing), .resumeWindow)
        budget.finished(at: now + .seconds(2))
        XCTAssertEqual(budget.delay(at: now + .seconds(5), timing: timing), .seconds(7))
        XCTAssertEqual(budget.begin(at: now + .seconds(12), canResume: true, timing: timing), .retune)
        budget.finished(at: now + .seconds(15))
        XCTAssertEqual(budget.delay(at: now + .seconds(18), timing: timing), .seconds(17))
        XCTAssertEqual(budget.begin(at: now + .seconds(35), canResume: true, timing: timing), .escalate)
        budget.finished(at: now + .seconds(40))
        XCTAssertEqual(budget.delay(at: now + .seconds(41), timing: timing), .seconds(3))
        XCTAssertEqual(budget.begin(at: now + .seconds(44), canResume: false, timing: timing), .exhausted)
        budget.recordProgress(at: now + .seconds(45), timing: timing)
        budget.recordProgress(at: now + .seconds(65), timing: timing)
        XCTAssertEqual(budget.attempts, 0)
    }

    func testDVRRecoveryUsesProgrammeTimeAndDoesNotSeekToAnExpiredProgramme() throws {
        let range = CMTimeRange(start: CMTime(seconds: 10, preferredTimescale: 1), duration: CMTime(seconds: 80, preferredTimescale: 1))
        let window = try XCTUnwrap(LiveTVSeekWindow(ranges: [range]))
        let programmeTime = Date(timeIntervalSince1970: 1_000)
        let anchor = LiveTVRecoveryPosition(behindLive: 30, programmeDate: programmeTime)
        XCTAssertEqual(anchor.target(in: window, currentTime: 70, currentDate: programmeTime.addingTimeInterval(15)), 55)
        XCTAssertEqual(anchor.target(in: window, currentTime: 70, currentDate: nil), 60)
        XCTAssertNil(anchor.target(in: window, currentTime: 70, currentDate: programmeTime.addingTimeInterval(65)))
        XCTAssertNil(LiveTVRecoveryPosition(behindLive: 90, programmeDate: nil).target(in: window, currentTime: 70, currentDate: nil))
    }

    @MainActor
    func testRetunesStalledHLSAndClosesTheOldTunerBeforeOpeningItsReplacement() async throws {
        let trace = Trace(firstManifest: "stall")
        let session = try makeSession(trace)
        defer { session.stop() }
        await session.start()
        try await wait { session.resolvedPlaySessionID == "session-2" && session.liveTVTimeShift != nil && session.player.rate > 0 }
        session.stop()
        try await wait { await trace.events.contains("close:tuner-2") }
        let events = await trace.events
        XCTAssertEqual(events, ["resolve:1", "start:session-1", "stop:session-1", "close:tuner-1", "resolve:2", "start:session-2",
                                "stop:session-2", "close:tuner-2"])
        XCTAssertNil(session.player.currentItem)
    }

    @MainActor
    func testCloseDuringRetuneReleasesTheLateTunerWithoutStartingIt() async throws {
        let trace = Trace(firstManifest: "stall", holdReplacement: true)
        let session = try makeSession(trace)
        defer { session.stop() }
        await session.start()
        try await wait { await trace.events.contains("resolve:2") }
        session.stop()
        await trace.resumeReplacement()
        try await wait { await trace.events.contains("close:tuner-2") }
        let events = await trace.events
        XCTAssertEqual(events, ["resolve:1", "start:session-1", "stop:session-1", "close:tuner-1", "resolve:2", "close:tuner-2"])
        XCTAssertNil(session.player.currentItem)
    }

    @MainActor
    func testPersistentSegmentFailureExhaustsTheBudgetAndReleasesEveryTuner() async throws {
        let trace = Trace(firstManifest: "stall", replacementStalls: true)
        let session = try makeSession(trace)
        defer { session.stop() }
        await session.start()
        try await wait { session.prompt != nil }
        try await wait { await trace.events.contains("close:tuner-4") }
        let events = await trace.events
        let forced = await trace.forcedResolutions
        XCTAssertEqual(events.filter { $0.hasPrefix("resolve:") }, ["resolve:1", "resolve:2", "resolve:3", "resolve:4"])
        XCTAssertEqual(events.filter { $0.hasPrefix("close:") }, ["close:tuner-1", "close:tuner-2", "close:tuner-3", "close:tuner-4"])
        XCTAssertEqual(forced, [4])
        XCTAssertNil(session.player.currentItem)
    }

    @MainActor
    func testAStalledDVRRetuneRestoresTheRetainedDelayAndViewerPauseDoesNotRetry() async throws {
        let trace = Trace(firstManifest: "dvr")
        let session = try makeSession(trace)
        defer { session.stop() }
        await session.start()
        try await wait { session.liveTVTimeShift?.isAtLive == true && session.player.rate > 0 }
        await session.seekLiveTV(.skip(-35))
        try await wait { (session.liveTVTimeShift?.behindLive ?? 0) > 27 }
        let before = try XCTUnwrap(session.liveTVTimeShift).behindLive
        let original = try XCTUnwrap(session.player.currentItem)
        NotificationCenter.default.post(name: AVPlayerItem.failedToPlayToEndTimeNotification, object: original)
        try await wait { session.resolvedPlaySessionID == "session-2"
            && abs((session.liveTVTimeShift?.behindLive ?? 0) - before) < 5 && session.player.rate > 0 }

        session.player.pause()
        try await wait { session.player.timeControlStatus == .paused }
        NotificationCenter.default.post(name: AVPlayerItem.playbackStalledNotification, object: session.player.currentItem)
        try await Task.sleep(for: .seconds(2))
        XCTAssertEqual(session.resolvedPlaySessionID, "session-2")
        let resolutions = await trace.events.filter { $0.hasPrefix("resolve:") }
        XCTAssertEqual(resolutions, ["resolve:1", "resolve:2"])
    }

    @MainActor
    private func makeSession(_ trace: Trace) throws -> NativePlayerSession {
        guard let value = ProcessInfo.processInfo.environment["MOONFIN_LIVE_HLS_FIXTURE_URL"],
              let address = URL(string: value), address.host() == "127.0.0.1" else {
            throw XCTSkip("Run with the rolling HLS fixture and its stalled endpoint.")
        }
        let request = PlaybackRequest(title: "Live Fixture", itemID: "fixture", serverURL: address, userID: "viewer",
                                      authorization: "", accessToken: "", usesJellyfinEDL: false, isLive: true, serverKind: .jellyfin)
        return NativePlayerSession(request: request, serverFactory: { request, baseURL in
            PlaybackServer(request: request, baseURL: baseURL, transport: { try await trace.respond(to: $0) })
        }, liveRecoveryTiming: LiveTVRecoveryTiming(firstFrame: .seconds(2), midStream: .seconds(1), afterResume: .seconds(2),
                                                   secondGap: .milliseconds(300), thirdGap: .milliseconds(650),
                                                   debounce: .milliseconds(250)))
    }

    @MainActor
    private func wait(until condition: () async -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(15)
        repeat {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(100))
        } while ContinuousClock.now < deadline
        throw PlaybackFailure("The live fixture did not reach the expected recovery state.")
    }

    private actor Trace {
        let firstManifest: String
        let holdReplacement: Bool
        let replacementStalls: Bool
        private var resolutions = 0
        private var held: CheckedContinuation<Void, Never>?
        private(set) var events: [String] = []
        private(set) var forcedResolutions: [Int] = []

        init(firstManifest: String, holdReplacement: Bool = false, replacementStalls: Bool = false) {
            self.firstManifest = firstManifest
            self.holdReplacement = holdReplacement
            self.replacementStalls = replacementStalls
        }

        func resumeReplacement() {
            held?.resume()
            held = nil
        }

        func respond(to request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            let url = try XCTUnwrap(request.url)
            let fields = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            var result = Data()
            if url.path.hasSuffix("/PlaybackInfo") {
                resolutions += 1
                let number = resolutions
                events.append("resolve:\(number)")
                if let body = request.httpBody, let plan = try JSONSerialization.jsonObject(with: body) as? [String: Any],
                   plan["EnableDirectStream"] as? Bool == false { forcedResolutions.append(number) }
                if number == 2, holdReplacement { await withCheckedContinuation { held = $0 } }
                let route = number == 1 ? firstManifest : (replacementStalls ? "stall" : "dvr")
                result = Data("""
                {"PlaySessionId":"session-\(number)","MediaSources":[{"Id":"hls","LiveStreamId":"tuner-\(number)","TranscodingUrl":"/\(route)/index.m3u8"}]}
                """.utf8)
            } else if let body = request.httpBody, let report = try JSONSerialization.jsonObject(with: body) as? [String: Any],
                      let session = report["PlaySessionId"] as? String {
                if url.path.hasSuffix("/Sessions/Playing") { events.append("start:\(session)") }
                if url.path.hasSuffix("/Sessions/Playing/Stopped") { events.append("stop:\(session)") }
            } else if url.path.hasSuffix("/LiveStreams/Close"), let tuner = fields.first(where: { $0.name == "LiveStreamId" })?.value {
                events.append("close:\(tuner)")
            }
            return (result, try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)))
        }
    }
}
