import AVFoundation
import Foundation
import XCTest
@testable import MoonfinNative

final class LivePlexPlaybackTests: XCTestCase {
    @MainActor
    func testPlexLibraryDirectPlaybackAndTimeline() async throws {
        let (server, fixture) = try await movie()
        let search = try await server.page(.search("Moonfin Plex Fixture"))
        XCTAssertTrue(search.items.contains { $0.id == fixture.id })
        _ = try await server.send(server.request(for: .played(fixture.id, enabled: false)))
        let baseline = try await server.item(fixture.id)
        XCTAssertEqual(baseline.userData?.positionTicks ?? 0, 0)

        var playback = request(for: fixture, on: server)
        playback.resumeTicks = 650_000_000
        let player = NativePlayerSession(request: playback)
        defer { player.stop() }
        await player.start()
        try await waitForPlayback(player, in: 64.5..<80)
        let asset = try XCTUnwrap(player.player.currentItem?.asset as? AVURLAsset)
        XCTAssertTrue(asset.url.path.hasPrefix("/library/parts/"))
        player.stop()

        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(10)
        while clock.now < deadline {
            let recorded = try await server.item(fixture.id).userData?.positionTicks ?? 0
            if (645_000_000..<800_000_000).contains(recorded) { return }
            try await Task.sleep(for: .milliseconds(200))
        }
        XCTFail("Plex did not persist the playback position submitted via its timeline API.")
    }

    @MainActor
    func testPlexUniversalHLSStartsPlayback() async throws {
        let (server, fixture) = try await movie()
        var playback = request(for: fixture, on: server)
        playback.maxStreamingBitrate = 500_000
        let player = NativePlayerSession(request: playback)
        defer { player.stop() }
        await player.start(transcode: true)
        try await waitForPlayback(player, in: 0.15..<15)
        let asset = try XCTUnwrap(player.player.currentItem?.asset as? AVURLAsset)
        XCTAssertEqual(asset.url.path, "/video/:/transcode/universal/start.m3u8")
    }

    #if os(iOS)
    @MainActor
    func testPlexOriginalFileDownloadFollowsPolicyAndPlaysLocally() async throws {
        let (server, fixture) = try await movie()
        let client = PlexDownloadClient(server: server)
        let allowed = try await client.isAllowed()
        if !allowed {
            do {
                _ = try await client.request(itemID: fixture.id, mediaSourceID: nil)
                XCTFail("The Plex download ignored the profile’s server policy.")
            } catch PlexDownloadFailure.notAllowed {
                throw XCTSkip("The disposable Plex fixture does not advertise allowSync.")
            }
            return
        }
        try await openDownloadedPlexFile(server: server, fixture: fixture)
    }

    @MainActor
    func testPermittedLoopbackPlexProfileDownloadsAndPlaysTheSelectedVersion() async throws {
        guard let input = ProcessInfo.processInfo.environment["MOONFIN_PLEX_DOWNLOAD_FIXTURE_URL"],
              let url = URL(string: input), url.host() == "127.0.0.1" else {
            throw XCTSkip("Run with the opt-in Plex original-file contract fixture.")
        }
        let session = ServerSession(baseURL: url, serverName: "Plex Download Fixture", kind: .plex,
                                    userID: "fixture", userName: "Viewer", token: "fixture-plex-download", deviceID: "phone")
        let server = MediaServer(session: session)
        let fixture = try await server.item("77")
        var selected = fixture
        selected.preferredMediaSourceID = "2"
        try await openDownloadedPlexFile(server: server, fixture: selected)
    }

    @MainActor
    private func openDownloadedPlexFile(server: MediaServer, fixture: MediaItem) async throws {
        let client = PlexDownloadClient(server: server)
        let edition = fixture.preferredMediaSourceID ?? fixture.mediaSources?.first?.id
        let prepared = try await client.request(itemID: fixture.id, mediaSourceID: edition)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let library = DownloadLibrary(folder: folder)
        library.download(itemID: fixture.id, title: fixture.name, accountID: server.session.accountID,
                         request: prepared.request, runtimeTicks: fixture.runtimeTicks, mediaType: fixture.type,
                         mediaSourceID: edition, useBackgroundTransfer: false, estimatedBytes: prepared.estimatedBytes)
        for _ in 0..<150 where !library.transfers.isEmpty {
            try await Task.sleep(for: .milliseconds(100))
        }
        let saved = try XCTUnwrap(library.items(for: server.session.accountID).first)
        let local = PlaybackRequest(title: saved.title, itemID: fixture.id, serverURL: nil,
                                    userID: "", authorization: "", accessToken: "", usesJellyfinEDL: false,
                                    runtimeTicks: saved.runtimeTicks, localURL: library.file(for: saved))
        let player = NativePlayerSession(request: local)
        defer { player.stop() }
        await player.start()
        try await waitForPlayback(player, in: 0.15..<6)
    }
    #endif

    private func movie() async throws -> (MediaServer, MediaItem) {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_LIVE_PLEX_URL"] else {
            throw XCTSkip("Set MOONFIN_LIVE_PLEX_URL to the disposable Plex fixture server.")
        }
        let url = try XCTUnwrap(URL(string: address))
        guard url.host() == "127.0.0.1" || url.host() == "localhost" else {
            throw PlaybackFailure("The Plex integration fixture must run on loopback.")
        }
        let server = MediaServer(session: ServerSession(
            baseURL: url, serverName: "Moonfin Plex Fixture", kind: .plex, userID: "local-fixture",
            userName: "Local Fixture", token: "", deviceID: "moonfin-plex-integration-\(UUID())"
        ))
        let libraries = try await server.page(.libraries)
        let library = try XCTUnwrap(libraries.items.first { $0.name == "Moonfin Plex Fixtures" })
        let listing = try await server.page(.items(parentID: library.id, startIndex: 0, sort: .title, filter: .all))
        let fixture = try XCTUnwrap(listing.items.first { $0.name == "Moonfin Plex Fixture" })
        return (server, try await server.item(fixture.id))
    }

    private func request(for media: MediaItem, on server: MediaServer) -> PlaybackRequest {
        PlaybackRequest(
            title: media.name, itemID: media.id, serverURL: server.session.baseURL,
            userID: server.session.userID, authorization: server.session.authorization,
            accessToken: server.session.token, usesJellyfinEDL: false, runtimeTicks: media.runtimeTicks,
            deviceID: server.session.deviceID, serverKind: .plex
        )
    }

    @MainActor
    private func waitForPlayback(_ player: NativePlayerSession, in range: Range<Double>) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(20)
        while clock.now < deadline {
            if let prompt = player.prompt { throw PlaybackFailure(prompt.message) }
            let time = player.player.currentTime().seconds
            if player.player.currentItem?.status == .readyToPlay, range.contains(time) { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw PlaybackFailure("Plex playback did not advance at the expected position.")
    }
}
