#if os(iOS) || os(tvOS)
import AVFoundation
import XCTest
@testable import MoonfinNative

@MainActor
final class CertificateProgressivePlaybackTests: XCTestCase {
    func testRangeResponseMustMatchRequestedBytes() throws {
        let url = try XCTUnwrap(URL(string: "https://media.example.com/movie.mp4"))
        func response(_ code: Int, _ range: String, type: String = "video/mp4",
                      encoding: String = "identity") throws -> HTTPURLResponse {
            try XCTUnwrap(HTTPURLResponse(url: url, statusCode: code, httpVersion: "HTTP/1.1", headerFields: [
                "Content-Range": range, "Content-Type": type, "Content-Encoding": encoding
            ]))
        }

        let partial = try CertificateProgressiveResource.RangeResponse(response(206, "bytes 256-319/400"),
                                                                         requested: 256...319)
        XCTAssertEqual(partial.length, 400)
        XCTAssertEqual(partial.count, 64)
        XCTAssertEqual(partial.contentType, "public.mpeg-4")

        let final = try CertificateProgressiveResource.RangeResponse(response(206, "bytes 384-399/400"),
                                                                       requested: 384...447)
        XCTAssertEqual(final.count, 16)
        for wrongRange in ["bytes 0-63/400", "bytes 256-350/400", "bytes 256-319/*", "bytes 256-319/319",
                           "bytes 256-319/400, bytes 322-330/400"] {
            XCTAssertThrowsError(try CertificateProgressiveResource.RangeResponse(response(206, wrongRange),
                                                                                    requested: 256...319))
        }
        XCTAssertThrowsError(try CertificateProgressiveResource.RangeResponse(response(200, "bytes 256-319/400"),
                                                                                requested: 256...319))
        XCTAssertThrowsError(try CertificateProgressiveResource.RangeResponse(
            response(206, "bytes 256-319/400", type: "application/vnd.apple.mpegurl"), requested: 256...319))
        XCTAssertThrowsError(try CertificateProgressiveResource.RangeResponse(
            response(206, "bytes 256-319/400", encoding: "gzip"), requested: 256...319))
    }

    func testOnlyNonLiveProgressiveStreamsUseCertificateRouting() throws {
        let origin = try XCTUnwrap(URL(string: "https://media.example.com:8443/jellyfin"))
        func eligible(_ value: String, method: String, isLive: Bool = false) throws -> Bool {
            let url = try XCTUnwrap(URL(string: value))
            return CertificateProgressivePlayback.isEligible(url: url, method: method, isLive: isLive, serverURL: origin)
        }
        XCTAssertTrue(try eligible("https://media.example.com:8443/jellyfin/Videos/123/stream?static=true", method: "DirectPlay"))
        XCTAssertTrue(try eligible("https://media.example.com:8443/library/movie.mp4", method: "DirectStream"))
        XCTAssertFalse(try eligible("https://media.example.com:8443/playlist.m3u8", method: "DirectStream"))
        XCTAssertFalse(try eligible("https://media.example.com:8443/movie.mp4", method: "Transcode"))
        XCTAssertFalse(try eligible("https://media.example.com:8443/movie.mp4", method: "DirectPlay", isLive: true))
        XCTAssertFalse(try eligible("https://media.example.com:8444/movie.mp4", method: "DirectPlay"))
        XCTAssertFalse(try eligible("https://other.example.com:8443/movie.mp4", method: "DirectPlay"))
        XCTAssertFalse(try eligible("http://media.example.com:8443/movie.mp4", method: "DirectPlay"))
    }

    func testCertificateProgressiveDirectPlaybackAdvancesAndSeeks() async throws {
        let fixture = try Fixture()
        try fixture.install()
        defer { try? fixture.remove() }
        let protectedURL = fixture.origin.appending(path: "MediaDemo.mp4")
        let item = try XCTUnwrap(CertificateProgressivePlayback(url: protectedURL, method: "DirectPlay",
                                                                isLive: false, serverURL: fixture.origin))
        let player = AVPlayer(playerItem: item.item)
        defer {
            player.pause()
            player.replaceCurrentItem(with: nil)
        }
        player.play()
        try await waitForAdvance(player, to: 0.2)
        let seeked = await player.seek(to: CMTime(seconds: 12, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        XCTAssertTrue(seeked)
        try await waitForAdvance(player, to: 12.2)
        withExtendedLifetime(item) { }
    }

    func testNativeJellyfinSessionResolvesAndPlaysEditedProtectedMedia() async throws {
        let fixture = try Fixture()
        try fixture.install()
        defer { try? fixture.remove() }
        let server = try await MediaServer.signIn(baseURL: fixture.origin, kind: .jellyfin,
            username: "synthetic-viewer", password: "", deviceID: "cert-tests")
        let request = PlaybackRequest(title: "Certificate Fixture", itemID: "11111111111111111111111111111111",
            serverURL: server.baseURL, userID: server.userID, authorization: server.authorization,
            accessToken: server.token, usesJellyfinEDL: true, serverKind: .jellyfin)
        let playback = NativePlayerSession(request: request)
        defer { playback.stop() }

        await playback.start()
        XCTAssertNil(playback.prompt)
        let item = try XCTUnwrap(playback.player.currentItem)
        let asset = try XCTUnwrap(item.asset as? AVURLAsset)
        XCTAssertEqual(asset.url.scheme, "moonfin-media")
        XCTAssertFalse(asset.url.absoluteString.contains(server.token))
        XCTAssertFalse(playback.player.allowsExternalPlayback)
        try await waitForAdvance(playback.player, to: 2.2)
        XCTAssertTrue(playback.player.isMuted)
        playback.stop()
        XCTAssertTrue(playback.player.allowsExternalPlayback)
    }

    func testProtectedRangeTransportRejectsRedirectsMissingRangesAndRemovedIdentity() async throws {
        let fixture = try Fixture()
        try fixture.install()
        defer { try? fixture.remove() }

        func resource(_ name: String) throws -> CertificateProgressiveResource {
            try XCTUnwrap(CertificateProgressiveResource(url: fixture.origin.appending(path: name)))
        }
        let valid = try resource("MediaDemo.mp4")
        let first = try await valid.read(0...255)
        XCTAssertEqual(first.data.count, 256)
        XCTAssertGreaterThan(first.range.length, 256)
        XCTAssertEqual(first.data[4..<8], Data("ftyp".utf8))

        for badPath in ["MediaRedirect.mp4", "MediaIgnoredRange.mp4", "MediaIncorrectRange.mp4"] {
            do {
                _ = try await resource(badPath).read(0...255)
                XCTFail("Accepted invalid response from \(badPath).")
            } catch let error as URLError {
                XCTAssertEqual(error.code, .badServerResponse)
            }
        }

        try fixture.remove()
        XCTAssertNil(try CertificateProgressiveResource(url: fixture.origin.appending(path: "MediaDemo.mp4")))
        do {
            _ = try await valid.read(256...511)
            XCTFail("A removed identity must reject later range requests from the same playback item.")
        } catch let error as URLError {
            XCTAssertEqual(error.code, .clientCertificateRequired)
        }
    }

    func testCancellingProtectedRangeStopsWaitingForItsBody() async throws {
        let fixture = try Fixture()
        try fixture.install()
        defer { try? fixture.remove() }
        let resource = try XCTUnwrap(CertificateProgressiveResource(url: fixture.origin.appending(path: "MediaSlow.mp4")))
        let pending = Task { try await resource.read(0...255) }
        try await Task.sleep(for: .milliseconds(250))
        let cancellationTime = ContinuousClock.now
        pending.cancel()
        do {
            _ = try await pending.value
            XCTFail("The cancelled request returned the slow response body.")
        } catch is CancellationError {
        } catch let error as URLError {
            XCTAssertEqual(error.code, .cancelled)
        }
        XCTAssertLessThan(cancellationTime.duration(to: .now), .seconds(2))
    }

    func testProgressiveTransportUsesPlatformServerTrust() async throws {
        let fixture = try Fixture()
        let untrusted = try XCTUnwrap(ServerClientCertificateOrigin(fixture.untrusted))
        try ServerClientCertificateStore.shared.install(fixture.p12, password: "only-a-disposable-fixture", for: untrusted)
        defer { try? ServerClientCertificateStore.shared.remove(for: untrusted) }
        let resource = try XCTUnwrap(CertificateProgressiveResource(url: fixture.untrusted.appending(path: "MediaDemo.mp4")))
        do {
            _ = try await resource.read(0...255)
            XCTFail("The client identity should never grant trust to a server with an untrusted certificate.")
        } catch let error as URLError {
            XCTAssertTrue([.serverCertificateUntrusted, .serverCertificateHasUnknownRoot].contains(error.code))
        }
    }

    private func waitForAdvance(_ player: AVPlayer, to time: Double) async throws {
        for _ in 0..<120 {
            if player.currentTime().seconds > time { return }
            if let error = player.currentItem?.error { throw error }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTFail("Progressive playback never advanced beyond \(time) seconds.")
    }

    private struct Fixture {
        let origin: URL
        let untrusted: URL
        let destination: ServerClientCertificateOrigin
        let p12: Data

        init() throws {
            let environment = ProcessInfo.processInfo.environment
            guard environment["MOONFIN_MTLS_PROGRESSIVE"] == "1", let required = environment["MOONFIN_MTLS_REQUIRED"],
                  let untrusted = environment["MOONFIN_MTLS_UNTRUSTED"],
                  let bundle = environment["MOONFIN_MTLS_BUNDLE"] else {
                throw XCTSkip("Run the progressive mode of the disposable client certificate fixture.")
            }
            origin = try XCTUnwrap(URL(string: required))
            self.untrusted = try XCTUnwrap(URL(string: untrusted))
            destination = try XCTUnwrap(ServerClientCertificateOrigin(origin))
            p12 = try Data(contentsOf: URL(fileURLWithPath: bundle))
        }

        func install() throws {
            try ServerClientCertificateStore.shared.install(p12, password: "only-a-disposable-fixture", for: destination)
        }

        func remove() throws {
            try ServerClientCertificateStore.shared.remove(for: destination)
        }
    }
}
#endif
