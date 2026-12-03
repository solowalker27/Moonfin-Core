import AVFoundation
import XCTest
@testable import MoonfinNative

@MainActor
final class ProtectedHLSPlaybackTests: XCTestCase {
    func testPlaylistRewritesEveryMediaReferenceWithoutChangingItsTimeline() throws {
        let upstream = try XCTUnwrap(URL(string: "https://media.example.com:8443/jellyfin/Videos/abc/main.m3u8?api_key=secret"))
        let manifest = """
        #EXTM3U
        #EXT-X-VERSION:7
        #EXT-X-TARGETDURATION:6
        #EXT-X-MEDIA-SEQUENCE:17
        #EXT-X-PLAYLIST-TYPE:VOD
        #EXT-X-MAP:URI="init.mp4?api_key=secret",BYTERANGE="100@0"
        #EXTINF:6.000,First
        #EXT-X-BYTERANGE:500@100
        segment.mp4?api_key=secret&PlaySessionId=session
        #EXT-X-DISCONTINUITY
        #EXTINF:5.500,Second
        #EXT-X-BYTERANGE:450
        segment.mp4?api_key=secret&PlaySessionId=session
        #EXT-X-ENDLIST
        """
        var resolved: [URL] = []
        let rewritten = try ProtectedHLSPlaylist.rewrite(Data(manifest.utf8), relativeTo: upstream) { url in
            resolved.append(url)
            return url.lastPathComponent == "init.mp4" ? "/capability/assetA.mp4" : "/capability/assetB.mp4"
        }
        let output = String(decoding: rewritten, as: UTF8.self)
        XCTAssertTrue(output.contains("#EXT-X-MAP:URI=\"/capability/assetA.mp4\",BYTERANGE=\"100@0\""))
        XCTAssertTrue(output.contains("#EXT-X-BYTERANGE:450\n/capability/assetB.mp4"))
        XCTAssertTrue(output.contains("#EXT-X-DISCONTINUITY\n#EXTINF:5.500,Second"))
        XCTAssertTrue(output.contains("#EXT-X-MEDIA-SEQUENCE:17"))
        XCTAssertFalse(output.contains("secret"))
        XCTAssertFalse(output.contains("media.example.com"))
        XCTAssertEqual(resolved.count, 3)
        XCTAssertEqual(resolved[0].path, "/jellyfin/Videos/abc/init.mp4")
        XCTAssertEqual(resolved[1], resolved[2])
        XCTAssertEqual(resolved[1].query(), "PlaySessionId=session")
    }

    func testVariantAudioSubtitlesAndTrickplayReferencesAreScoped() throws {
        let upstream = try XCTUnwrap(URL(string: "https://media.example.com/jellyfin/master.m3u8"))
        let manifest = """
        #EXTM3U
        #EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="a",NAME="English, AAC",URI="audio/index.m3u8?ApiKey=secret"
        #EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID="s",NAME="English",URI="subtitles.m3u8?Token=secret"
        #EXT-X-IMAGE-STREAM-INF:BANDWIDTH=200,URI="images/tiles.m3u8"
        #EXT-X-STREAM-INF:BANDWIDTH=1000000,AUDIO="a",SUBTITLES="s"
        video/main.m3u8?X-Emby-Token=secret
        """
        var resolved: [URL] = []
        let output = try String(decoding: ProtectedHLSPlaylist.rewrite(Data(manifest.utf8), relativeTo: upstream) { url in
            resolved.append(url)
            return "/capability/\(resolved.count).m3u8"
        }, as: UTF8.self)
        XCTAssertEqual(resolved.map(\.path), ["/jellyfin/audio/index.m3u8", "/jellyfin/subtitles.m3u8",
                                               "/jellyfin/images/tiles.m3u8", "/jellyfin/video/main.m3u8"])
        XCTAssertTrue(resolved.allSatisfy { $0.query() == nil })
        XCTAssertTrue(output.contains("NAME=\"English, AAC\",URI=\"/capability/1.m3u8\""))
        XCTAssertTrue(output.contains("\n/capability/4.m3u8"))
    }

    func testManifestRejectsOtherOriginsAndExecutableExternalReferences() throws {
        let upstream = try XCTUnwrap(URL(string: "https://media.example.com:8443/index.m3u8"))
        for line in ["https://cdn.example.com/file.ts", "//media.example.com:8444/file.ts", "http://media.example.com:8443/file.ts",
                     "https://user:secret@media.example.com:8443/file.ts", "{$Variable}/file.ts", "data:text/plain,bytes",
                     "#EXT-X-MAP:URI=\"https://cdn.example.com/init.mp4\"", "#EXT-X-DEFINE:NAME=\"STREAM\",VALUE=\"evil\"",
                     "#EXT-X-DATERANGE:ID=\"ad\",X-ASSET-LIST=\"https://cdn.example.com/ads.json\"",
                     "#EXT-X-CONTENT-STEERING:SERVER-URI=\"https://cdn.example.com/steering.json\"",
                     "#EXT-X-KEY:METHOD=SAMPLE-AES,URI=\"skd://key\""] {
            XCTAssertThrowsError(try ProtectedHLSPlaylist.rewrite(Data("#EXTM3U\n\(line)\n".utf8), relativeTo: upstream) { _ in
                XCTFail("Rejected resource was exposed to the local playlist: \(line)")
                return "/unused"
            }, line)
        }
    }

    func testLoopbackOnlyAcceptsOriginFormMediaRequestsAndSingleByteRanges() throws {
        let local = "127.0.0.1:12345"
        func request(_ lines: String) throws -> ProtectedHLSLocalRequest {
            try ProtectedHLSLocalRequest(Data((lines + "\r\n\r\n").utf8), localAuthority: local)
        }
        let valid = try request("GET /opaque/asset.m4s HTTP/1.1\r\nHost: \(local)\r\nRange: bytes=22-44")
        XCTAssertEqual(valid.path, "/opaque/asset.m4s")
        XCTAssertEqual(valid.range, "bytes=22-44")
        XCTAssertFalse(valid.isHead)
        for invalid in ["CONNECT /opaque HTTP/1.1\r\nHost: \(local)",
                        "GET https://elsewhere.example.com/file HTTP/1.1\r\nHost: \(local)",
                        "GET /opaque?upstream=elsewhere HTTP/1.1\r\nHost: \(local)",
                        "GET /opaque HTTP/1.1\r\nHost: elsewhere.example.com",
                        "GET /opaque HTTP/1.1\r\nHost: \(local)\r\nRange: bytes=1-2,4-5",
                        "GET /opaque HTTP/1.1\r\nHost: \(local)\r\nRange: bytes=5-2",
                        "GET /opaque HTTP/1.1\r\nHost: \(local)\r\nTransfer-Encoding: chunked"] {
            XCTAssertThrowsError(try request(invalid), invalid)
        }
    }

    func testSignedJellyfinHLSPlaysSeeksAndKeepsEDLBehindClientCertificate() async throws {
        let fixture = try Fixture()
        try fixture.install()
        defer { try? fixture.remove() }
        let server = try await MediaServer.signIn(baseURL: fixture.origin, kind: .jellyfin,
            username: "synthetic-viewer", password: "", deviceID: "hls-cert-tests")
        let request = PlaybackRequest(title: "Protected HLS", itemID: "11111111111111111111111111111111",
            serverURL: server.baseURL, userID: server.userID, authorization: server.authorization,
            accessToken: server.token, usesJellyfinEDL: true, serverKind: .jellyfin)
        let playback = NativePlayerSession(request: request)
        defer { playback.stop() }
        await playback.start(transcode: true)
        XCTAssertNil(playback.prompt)
        let playerItem = try XCTUnwrap(playback.player.currentItem)
        let asset = try XCTUnwrap(playerItem.asset as? AVURLAsset)
        XCTAssertEqual(asset.url.host, "127.0.0.1")
        XCTAssertNil(asset.url.query())
        XCTAssertFalse(asset.url.absoluteString.contains(server.token))
        XCTAssertFalse(playback.player.allowsExternalPlayback)
        try await advances(playback.player, beyond: 2.2)
        XCTAssertTrue(playback.player.isMuted)
        await seek(playback.player, to: 12)
        try await advances(playback.player, beyond: 12.5)
        XCTAssertFalse(playback.player.isMuted)
    }

    func testPlainHTTPFixturePlaysAndSeeksWithAVFoundation() async throws {
        let fixture = try Fixture()
        let source = fixture.plain.appending(path: "Videos/11111111111111111111111111111111/master.m3u8")
        let player = AVPlayer(url: source)
        defer {
            player.pause()
            player.replaceCurrentItem(with: nil)
        }
        player.play()
        try await advances(player, beyond: 0.4)
        await seek(player, to: 11)
        try await advances(player, beyond: 11.4)
    }

    func testSingleFileFragmentedHLSPlaysThroughInitializationAndMediaByteRanges() async throws {
        let fixture = try Fixture()
        try fixture.install()
        defer { try? fixture.remove() }
        let server = try await MediaServer.signIn(baseURL: fixture.origin, kind: .jellyfin,
            username: "synthetic-viewer", password: "", deviceID: "hls-range-tests")
        let itemID = "11111111111111111111111111111111"
        let request = PlaybackRequest(title: "Protected fMP4 HLS", itemID: itemID, serverURL: server.baseURL,
            userID: server.userID, authorization: server.authorization, accessToken: server.token,
            usesJellyfinEDL: false, serverKind: .jellyfin)
        let source = fixture.origin.appending(path: "Videos/\(itemID)/fragmented.m3u8")
        let candidate = try await ProtectedHLSPlayback.prepare(url: source, request: request)
        let bridge = try XCTUnwrap(candidate)
        let player = AVPlayer(playerItem: bridge.item)
        defer {
            player.pause()
            player.replaceCurrentItem(with: nil)
            bridge.close()
        }
        player.play()
        try await advances(player, beyond: 0.4)
        await seek(player, to: 11)
        try await advances(player, beyond: 11.4)
    }

    func testScopedListenerOnlyPublishesOpaqueRoutesAndClosesWithPlayback() async throws {
        let fixture = try Fixture()
        try fixture.install()
        defer { try? fixture.remove() }
        let server = try await MediaServer.signIn(baseURL: fixture.origin, kind: .jellyfin,
            username: "synthetic-viewer", password: "", deviceID: "hls-route-tests")
        let itemID = "11111111111111111111111111111111"
        let request = PlaybackRequest(title: "Protected HLS", itemID: itemID, serverURL: server.baseURL,
            userID: server.userID, authorization: server.authorization, accessToken: server.token,
            usesJellyfinEDL: false, serverKind: .jellyfin)
        let master = fixture.origin.appending(path: "Videos/\(itemID)/master.m3u8")
        let candidate = try await ProtectedHLSPlayback.prepare(url: master, request: request)
        let bridge = try XCTUnwrap(candidate)
        defer { bridge.close() }
        let asset = try XCTUnwrap(bridge.item.asset as? AVURLAsset)
        let local = asset.url
        let ephemeral = URLSession(configuration: .ephemeral)
        defer { ephemeral.invalidateAndCancel() }

        let (playlist, response) = try await ephemeral.data(from: local)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        let text = String(decoding: playlist, as: UTF8.self)
        XCTAssertFalse(text.contains(fixture.origin.absoluteString))
        XCTAssertFalse(text.contains(server.token))
        let variantPath = try XCTUnwrap(text.split(whereSeparator: \.isNewline).first { !$0.hasPrefix("#") })
        let variant = try XCTUnwrap(URL(string: String(variantPath), relativeTo: local)?.absoluteURL)
        let (variantBytes, _) = try await ephemeral.data(from: variant)
        let segmentPath = try XCTUnwrap(String(decoding: variantBytes, as: UTF8.self).split(whereSeparator: \.isNewline)
            .first { !$0.hasPrefix("#") })
        let segment = try XCTUnwrap(URL(string: String(segmentPath), relativeTo: local)?.absoluteURL)
        var range = URLRequest(url: segment)
        range.setValue("bytes=0-187", forHTTPHeaderField: "Range")
        let (media, partial) = try await ephemeral.data(for: range)
        XCTAssertEqual((partial as? HTTPURLResponse)?.statusCode, 206)
        XCTAssertEqual(media.count, 188)
        XCTAssertEqual(media.first, 0x47)
        let (complete, _) = try await ephemeral.data(from: segment)
        let (control, _) = try await ephemeral.data(from: fixture.plain.appending(path: "Videos/\(itemID)/segment00.ts"))
        XCTAssertEqual(complete, control)

        let guessed = try XCTUnwrap(URL(string: "/unknown/master.m3u8", relativeTo: local)?.absoluteURL)
        let (_, rejected) = try await ephemeral.data(from: guessed)
        XCTAssertEqual((rejected as? HTTPURLResponse)?.statusCode, 404)

        let redirect = fixture.origin.appending(path: "Videos/\(itemID)/redirect.m3u8")
        let redirectCandidate = try await ProtectedHLSPlayback.prepare(url: redirect, request: request)
        let redirectBridge = try XCTUnwrap(redirectCandidate)
        defer { redirectBridge.close() }
        let redirectAsset = try XCTUnwrap(redirectBridge.item.asset as? AVURLAsset)
        do {
            _ = try await ephemeral.data(for: URLRequest(url: redirectAsset.url, timeoutInterval: 2))
            XCTFail("An upstream redirect must not be published or fetched by the HLS listener.")
        } catch { }

        try fixture.remove()
        do {
            _ = try await ephemeral.data(for: URLRequest(url: local, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 2))
            XCTFail("The listener must not fetch another playlist after the identity is removed.")
        } catch { }
        bridge.close()
    }

    func testClosingPlaybackCancelsAnActiveUpstreamSegment() async throws {
        let fixture = try Fixture()
        try fixture.install()
        defer { try? fixture.remove() }
        let server = try await MediaServer.signIn(baseURL: fixture.origin, kind: .jellyfin,
            username: "synthetic-viewer", password: "", deviceID: "hls-cancellation-tests")
        let itemID = "11111111111111111111111111111111"
        let request = PlaybackRequest(title: "Protected HLS", itemID: itemID, serverURL: server.baseURL,
            userID: server.userID, authorization: server.authorization, accessToken: server.token,
            usesJellyfinEDL: false, serverKind: .jellyfin)
        let candidate = try await ProtectedHLSPlayback.prepare(url: fixture.origin.appending(path: "Videos/\(itemID)/slow.m3u8"),
                                                               request: request)
        let bridge = try XCTUnwrap(candidate)
        defer { bridge.close() }
        let asset = try XCTUnwrap(bridge.item.asset as? AVURLAsset)
        let ephemeral = URLSession(configuration: .ephemeral)
        defer { ephemeral.invalidateAndCancel() }
        let (playlist, _) = try await ephemeral.data(from: asset.url)
        let path = try XCTUnwrap(String(decoding: playlist, as: UTF8.self).split(whereSeparator: \.isNewline)
            .first { !$0.hasPrefix("#") })
        let segment = try XCTUnwrap(URL(string: String(path), relativeTo: asset.url)?.absoluteURL)
        let (bytes, response) = try await ephemeral.bytes(for: URLRequest(url: segment, timeoutInterval: 6))
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        var iterator = bytes.makeAsyncIterator()
        for _ in 0..<65536 {
            guard try await iterator.next() != nil else { return XCTFail("The fixture did not deliver its first chunk.") }
        }
        let cancelledAt = ContinuousClock.now
        bridge.close()
        do {
            let byte = try await iterator.next()
            XCTAssertNil(byte)
        } catch { }
        XCTAssertLessThan(cancelledAt.duration(to: .now), .seconds(2))
    }

    private func advances(_ player: AVPlayer, beyond target: Double) async throws {
        for _ in 0..<200 {
            if player.currentTime().seconds > target { return }
            if let error = player.currentItem?.error { throw error }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTFail("HLS stopped at \(player.currentTime().seconds) seconds while waiting for \(target). Item status \(player.currentItem?.status.rawValue ?? -1), transport \(player.timeControlStatus.rawValue), rate \(player.rate).")
    }

    private func seek(_ player: AVPlayer, to seconds: Double) async {
        let completion = expectation(description: "HLS seek completion")
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) { landed in
            XCTAssertTrue(landed)
            completion.fulfill()
        }
        await fulfillment(of: [completion], timeout: 6)
    }

    private struct Fixture {
        let origin: URL
        let plain: URL
        let certificateOrigin: ServerClientCertificateOrigin
        let p12: Data

        init() throws {
            let env = ProcessInfo.processInfo.environment
            guard env["MOONFIN_MTLS_HLS"] == "1", let origin = env["MOONFIN_MTLS_REQUIRED"], let plain = env["MOONFIN_MTLS_PLAIN"],
                  let bundle = env["MOONFIN_MTLS_BUNDLE"] else {
                throw XCTSkip("Run the disposable certificate fixture in HLS mode.")
            }
            self.origin = try XCTUnwrap(URL(string: origin))
            self.plain = try XCTUnwrap(URL(string: plain))
            certificateOrigin = try XCTUnwrap(ServerClientCertificateOrigin(self.origin))
            p12 = try Data(contentsOf: URL(fileURLWithPath: bundle))
        }

        func install() throws {
            try ServerClientCertificateStore.shared.install(p12, password: "only-a-disposable-fixture", for: certificateOrigin)
        }

        func remove() throws {
            try ServerClientCertificateStore.shared.remove(for: certificateOrigin)
        }
    }
}
