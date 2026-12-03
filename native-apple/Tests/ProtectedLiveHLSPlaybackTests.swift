import AVFoundation
import XCTest
@testable import MoonfinNative

@MainActor
final class ProtectedLiveHLSPlaybackTests: XCTestCase {
    func testRollingPlaylistKeepsItsSequenceAndDatesWhileRejectingUnsupportedModes() throws {
        let upstream = try XCTUnwrap(URL(string: "https://live.example.com:8443/tuner/index.m3u8"))
        let rolling = """
        #EXTM3U
        #EXT-X-TARGETDURATION:2
        #EXT-X-MEDIA-SEQUENCE:412
        #EXT-X-DISCONTINUITY-SEQUENCE:7
        #EXT-X-PROGRAM-DATE-TIME:2026-12-03T18:00:00.000Z
        #EXTINF:2.000,
        v412.ts?api_key=secret
        """
        let rewritten = try ProtectedHLSPlaylist.rewrite(Data(rolling.utf8), relativeTo: upstream) { target in
            XCTAssertEqual(target.host, upstream.host)
            XCTAssertNil(target.query())
            return "/opaque/v412.ts"
        }
        let output = String(decoding: rewritten, as: UTF8.self)
        XCTAssertTrue(output.contains("#EXT-X-MEDIA-SEQUENCE:412"))
        XCTAssertTrue(output.contains("#EXT-X-DISCONTINUITY-SEQUENCE:7"))
        XCTAssertTrue(output.contains("#EXT-X-PROGRAM-DATE-TIME:2026-12-03T18:00:00.000Z"))
        XCTAssertTrue(output.contains("#EXTINF:2.000,\n/opaque/v412.ts"))
        XCTAssertFalse(output.contains("#EXT-X-ENDLIST"))

        for unsupported in ["#EXT-X-SERVER-CONTROL:CAN-BLOCK-RELOAD=YES", "#EXT-X-PART-INF:PART-TARGET=0.5",
                            "#EXT-X-PART:DURATION=0.5,URI=\"part.ts\"", "#EXT-X-PRELOAD-HINT:TYPE=PART,URI=\"part.ts\"",
                            "#EXT-X-KEY:METHOD=AES-128,URI=\"local-key\""] {
            XCTAssertThrowsError(try ProtectedHLSPlaylist.rewrite(Data("#EXTM3U\n\(unsupported)\n".utf8), relativeTo: upstream) { _ in
                XCTFail("Unsupported stream references must never be published.")
                return "/unused"
            }, unsupported)
        }
    }

    func testRollingMediaRoutesRetainAdvertisedSegmentsAndDiscardExpiredOnes() async throws {
        let master = try XCTUnwrap(URL(string: "https://live.example.com:8443/master.m3u8"))
        let variant = try XCTUnwrap(URL(string: "variant.m3u8", relativeTo: master)?.absoluteURL)
        let routes = ProtectedHLSRoutes(prefix: "/opaque/", masterPath: "/opaque/master.m3u8", url: master, isLive: true)
        let instant = ContinuousClock.now
        let masterBytes = Data("#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=120000\nvariant.m3u8\n".utf8)
        let initial = Data("#EXTM3U\n#EXT-X-TARGETDURATION:150\n#EXTINF:150,\nold.ts\n#EXTINF:150,\nshared.ts\n".utf8)
        let rolling = Data("#EXTM3U\n#EXT-X-TARGETDURATION:150\n#EXTINF:150,\nshared.ts\n#EXTINF:150,\nnew.ts\n".utf8)
        func mediaPaths(_ playlist: Data) -> [String] {
            String(decoding: playlist, as: UTF8.self).split(whereSeparator: \.isNewline)
                .filter { !$0.hasPrefix("#") }.map(String.init)
        }
        let masterPaths = mediaPaths(try await routes.rewrite(masterBytes, from: master, now: instant))
        let before = mediaPaths(try await routes.rewrite(initial, from: variant, now: instant))
        let oldPath = try XCTUnwrap(before.first)
        let sharedPath = try XCTUnwrap(before.last)
        let later = mediaPaths(try await routes.rewrite(rolling, from: variant, now: instant + .seconds(200)))
        XCTAssertEqual(later.first, sharedPath)
        let withinWindow = await routes.url(for: oldPath)
        XCTAssertNotNil(withinWindow)
        let latest = mediaPaths(try await routes.rewrite(rolling, from: variant, now: instant + .seconds(460)))
        XCTAssertEqual(latest, later)
        let expired = await routes.url(for: oldPath)
        XCTAssertNil(expired)
        let playlist = try XCTUnwrap(masterPaths.first)
        let dormantVariant = await routes.url(for: playlist)
        XCTAssertEqual(dormantVariant, variant)
    }

    func testRollingProtectedHLSKeepsDVRWhilePausedAndReleasesItsTunerOnce() async throws {
        let fixture = try Fixture()
        try fixture.install()
        defer { try? fixture.remove() }
        let server = try await MediaServer.signIn(baseURL: fixture.origin, kind: .jellyfin,
            username: "synthetic-viewer", password: "", deviceID: "live-hls-cert-tests")
        let request = PlaybackRequest(title: "Protected Channel", itemID: "channel", serverURL: server.baseURL,
            userID: server.userID, authorization: server.authorization, accessToken: server.token,
            usesJellyfinEDL: false, isLive: true, deviceID: server.deviceID, serverKind: .jellyfin)
        let playback = NativePlayerSession(request: request)
        defer { playback.stop() }
        await playback.start()

        let item = try XCTUnwrap(playback.player.currentItem)
        let asset = try XCTUnwrap(item.asset as? AVURLAsset)
        XCTAssertEqual(asset.url.scheme, "http")
        XCTAssertEqual(asset.url.host, "127.0.0.1")
        XCTAssertNil(asset.url.query())
        XCTAssertFalse(asset.url.absoluteString.contains(server.token))
        XCTAssertTrue(item.canUseNetworkResourcesForLiveStreamingWhilePaused)
        try await wait(in: playback) { playback.liveTVTimeShift != nil && playback.player.rate > 0 }
        let initial = try XCTUnwrap(playback.liveTVTimeShift)
        XCTAssertGreaterThanOrEqual(initial.window.edge - initial.window.start, 60)

        await playback.seekLiveTV(.live)
        try await wait(in: playback) { playback.liveTVTimeShift?.isAtLive == true }
        await playback.seekLiveTV(.skip(-25))
        try await wait(in: playback) { (playback.liveTVTimeShift?.behindLive ?? 0) >= 20 }
        playback.togglePlayback()
        XCTAssertEqual(playback.player.rate, 0)
        let pausedAt = playback.player.currentTime().seconds
        let initialEdge = try XCTUnwrap(playback.liveTVTimeShift).window.edge
        try await wait(in: playback) { (playback.liveTVTimeShift?.window.edge ?? 0) > initialEdge + 1 }
        XCTAssertEqual(playback.player.rate, 0)
        await playback.seekLiveTV(.skip(-5))
        XCTAssertLessThan(playback.player.currentTime().seconds, pausedAt - 3)
        XCTAssertEqual(playback.player.rate, 0)
        await playback.seekLiveTV(.live)
        try await wait(in: playback) { playback.liveTVTimeShift?.isAtLive == true && playback.player.rate > 0 }

        playback.stop()
        playback.stop()
        XCTAssertNil(playback.liveTVTimeShift)
        _ = try await fixture.finishedLifecycle(authorization: server.authorization)
        try await Task.sleep(for: .milliseconds(2300))
        let lifecycle = try await fixture.finishedLifecycle(authorization: server.authorization)
        XCTAssertEqual(lifecycle.opened, 1)
        XCTAssertGreaterThanOrEqual(lifecycle.playlists, 2)
        XCTAssertGreaterThan(lifecycle.segments, 0)
        XCTAssertGreaterThan(lifecycle.latestSequence, 0)
        XCTAssertEqual(lifecycle.events, ["started", "stopped", "closed"])
        XCTAssertEqual(lifecycle.lateFetches, 0)
    }

    private func wait(in playback: NativePlayerSession, until condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(15)
        while ContinuousClock.now < deadline {
            if let prompt = playback.prompt { throw PlaybackFailure(prompt.message) }
            if condition() { return }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw PlaybackFailure("The protected live player did not reach the expected DVR state.")
    }

    private struct Lifecycle: Decodable {
        let opened: Int
        let playlists: Int
        let segments: Int
        let latestSequence: Int
        let events: [String]
        let lateFetches: Int
    }

    private struct Fixture {
        let origin: URL
        let destination: ServerClientCertificateOrigin
        let p12: Data

        init() throws {
            let env = ProcessInfo.processInfo.environment
            guard env["MOONFIN_MTLS_LIVE_HLS"] == "1", let origin = env["MOONFIN_MTLS_REQUIRED"],
                  let bundle = env["MOONFIN_MTLS_BUNDLE"] else {
                throw XCTSkip("Run the disposable certificate fixture in rolling Live TV mode.")
            }
            self.origin = try XCTUnwrap(URL(string: origin))
            destination = try XCTUnwrap(ServerClientCertificateOrigin(self.origin))
            p12 = try Data(contentsOf: URL(fileURLWithPath: bundle))
        }

        func install() throws {
            try ServerClientCertificateStore.shared.install(p12, password: "only-a-disposable-fixture", for: destination)
        }

        func remove() throws {
            try ServerClientCertificateStore.shared.remove(for: destination)
        }

        func finishedLifecycle(authorization: String) async throws -> Lifecycle {
            var request = URLRequest(url: origin.appending(path: "fixture/live"), cachePolicy: .reloadIgnoringLocalCacheData)
            request.setValue(authorization, forHTTPHeaderField: "Authorization")
            let deadline = ContinuousClock.now + .seconds(8)
            while ContinuousClock.now < deadline {
                let data = try await MediaServer.sendRequest(request)
                let state = try JSONDecoder().decode(Lifecycle.self, from: data)
                if state.events.last == "closed" { return state }
                try await Task.sleep(for: .milliseconds(100))
            }
            throw PlaybackFailure("The fixture did not receive the authenticated tuner closure.")
        }
    }
}
