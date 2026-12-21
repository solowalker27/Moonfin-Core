import AVFoundation
import XCTest
@testable import MoonfinNative

final class LiveHLSRewindTests: XCTestCase {
    @MainActor
    func testNativePlayerRewindsWithinLiveHLSAndReturnsToLiveFromPause() async throws {
        let session = try fixture(window: "dvr", isLive: true)
        defer { session.stop() }
        await session.start()
        try await wait(in: session) { session.liveTVTimeShift != nil }
        let starting = try XCTUnwrap(session.liveTVTimeShift)
        XCTAssertGreaterThanOrEqual(starting.window.edge - starting.window.start, 60)

        await session.seekLiveTV(.live)
        try await wait(in: session) { session.liveTVTimeShift?.isAtLive == true && session.player.rate > 0 }
        await session.seekLiveTV(.skip(-25))
        try await wait(in: session) { (session.liveTVTimeShift?.behindLive ?? 0) >= 20 }
        XCTAssertGreaterThan(session.player.rate, 0)

        session.player.pause()
        let beforeSeek = session.player.currentTime().seconds
        await session.seekLiveTV(.skip(-5))
        XCTAssertEqual(session.player.rate, 0)
        XCTAssertLessThan(session.player.currentTime().seconds, beforeSeek - 3)

        await session.seekLiveTV(.live)
        try await wait(in: session) { session.liveTVTimeShift?.isAtLive == true && session.player.rate > 0 }
        session.stop()
        XCTAssertNil(session.liveTVTimeShift)
    }

    @MainActor
    func testShortLiveHLSAndOrdinaryPlaybackDoNotExposeTimeShiftControls() async throws {
        for (window, isLive) in [("short", true), ("dvr", false)] {
            let session = try fixture(window: window, isLive: isLive)
            defer { session.stop() }
            await session.start()
            try await wait(in: session) {
                session.player.currentItem?.status == .readyToPlay && session.player.currentTime().seconds > 0
            }
            XCTAssertNil(session.liveTVTimeShift)
        }
    }

    @MainActor
    func testStockJellyfinGrowsASeekWindowOnTheSameTunerAndReturnsToLiveFromPause() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_STOCK_LIVE_REWIND_URL"],
              let url = URL(string: address), url.host() == "127.0.0.1",
              let item = environment["MOONFIN_STOCK_LIVE_REWIND_ITEM"],
              let user = environment["MOONFIN_STOCK_LIVE_REWIND_USER"],
              let token = environment["MOONFIN_STOCK_LIVE_REWIND_TOKEN"] else {
            throw XCTSkip("Run the disposable stock Jellyfin live rewind fixture.")
        }

        let account = ServerSession(baseURL: url, serverName: "Stock Jellyfin", kind: .jellyfin, userID: user,
                                    userName: "DVR Viewer", token: token, deviceID: "moonfin-stock-rewind-iphone")
        let request = PlaybackRequest(title: "Synthetic DVR Channel", itemID: item, serverURL: url, userID: user,
                                      authorization: account.authorization, accessToken: token, usesJellyfinEDL: false,
                                      isLive: true, deviceID: account.deviceID, serverKind: .jellyfin, accountID: account.accountID)
        let session = NativePlayerSession(request: request)
        defer { session.stop() }
        await session.start()
        try await wait(in: session) { session.player.currentItem?.status == .readyToPlay && session.player.rate > 0 }
        XCTAssertNil(session.liveTVTimeShift)
        let original = try XCTUnwrap(session.player.currentItem)
        let playbackSession = try XCTUnwrap(session.resolvedPlaySessionID)

        try await wait(in: session, timeout: .seconds(90)) { session.liveTVTimeShift != nil }
        let retained = try XCTUnwrap(session.liveTVTimeShift)
        XCTAssertGreaterThanOrEqual(retained.window.edge - retained.window.start, 60)
        session.player.pause()
        let before = session.player.currentTime().seconds
        await session.seekLiveTV(.skip(-20))
        XCTAssertLessThan(session.player.currentTime().seconds, before - 19)
        XCTAssertEqual(session.player.rate, 0)

        await session.seekLiveTV(.live)
        try await wait(in: session) { session.liveTVTimeShift?.isAtLive == true && session.player.rate > 0 }
        XCTAssertTrue(session.player.currentItem === original)
        XCTAssertEqual(session.resolvedPlaySessionID, playbackSession)
        await session.stopAndWaitForReporting()
        XCTAssertNil(session.liveTVTimeShift)
    }

    @MainActor
    private func fixture(window: String, isLive: Bool) throws -> NativePlayerSession {
        guard let input = ProcessInfo.processInfo.environment["MOONFIN_LIVE_HLS_FIXTURE_URL"],
              let address = URL(string: input), address.host() == "127.0.0.1" else {
            throw XCTSkip("Run with the opt-in loopback HLS time-shift fixture.")
        }
        let request = PlaybackRequest(title: "Live Fixture", itemID: "fixture", serverURL: address, userID: "fixture",
                                      authorization: "", accessToken: "", usesJellyfinEDL: false,
                                      isLive: isLive, serverKind: .jellyfin)
        return NativePlayerSession(request: request, serverFactory: { request, baseURL in
            PlaybackServer(request: request, baseURL: baseURL, transport: { request in
                let url = try XCTUnwrap(request.url)
                let response: Data
                if url.path.hasSuffix("/PlaybackInfo") {
                    response = Data("""
                    {"PlaySessionId":"fixture","MediaSources":[{"Id":"hls","TranscodingUrl":"/\(window)/index.m3u8"}]}
                    """.utf8)
                } else {
                    response = Data()
                }
                return (response, try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)))
            })
        })
    }

    @MainActor
    private func wait(in session: NativePlayerSession, timeout: Duration = .seconds(15),
                      until condition: () -> Bool) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now + timeout
        while clock.now < deadline {
            if let prompt = session.prompt { throw PlaybackFailure(prompt.message) }
            if condition() { return }
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTFail("The HLS player did not reach the expected time-shift state.")
    }
}
