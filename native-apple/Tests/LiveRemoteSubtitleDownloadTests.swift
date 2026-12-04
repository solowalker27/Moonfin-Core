import AVFoundation
import Foundation
import XCTest
@testable import MoonfinNative

final class LiveRemoteSubtitleDownloadTests: XCTestCase {
    @MainActor
    func testStockJellyfinPublishesAndActivatesTheDownloadedSubtitleWithoutReplacingTheEditedItem() async throws {
        let env = ProcessInfo.processInfo.environment
        guard env["MOONFIN_LIVE_JELLYFIN_REMOTE_SUBTITLES"] == "1",
              let rawAddress = env["MOONFIN_LIVE_JELLYFIN_URL"], let address = URL(string: rawAddress),
              address.host() == "127.0.0.1",
              let user = env["MOONFIN_LIVE_JELLYFIN_USER"], let password = env["MOONFIN_LIVE_JELLYFIN_PASSWORD"] else {
            throw XCTSkip("Run with a disposable Jellyfin instance and the local subtitle test provider.")
        }
        let account = try await MediaServer.signIn(baseURL: address, kind: .jellyfin, username: user, password: password,
                                                   deviceID: "moonfin-live-subtitle-\(UUID())")
        let server = MediaServer(session: account)
        let results = try await server.page(.search("Moonfin EDL Fixture"))
        let movieID = try XCTUnwrap(results.items.first(where: { $0.name == "Moonfin EDL Fixture" })?.id)
        let movie = try await server.item(movieID)
        let source = try XCTUnwrap(movie.mediaSources?.first?.id)
        let player = NativePlayerSession(request: PlaybackRequest(
            title: movie.name, itemID: movie.id, serverURL: address, userID: account.userID,
            authorization: account.authorization, accessToken: account.token, usesJellyfinEDL: true,
            mediaSourceID: source, runtimeTicks: movie.runtimeTicks, deviceID: account.deviceID,
            serverKind: .jellyfin, accountID: account.accountID
        ))
        defer { player.stop() }
        await player.start()
        XCTAssertGreaterThanOrEqual(player.navigationPosition, 3.99)
        let playingItem = try XCTUnwrap(player.player.currentItem)
        let target = try XCTUnwrap(player.remoteSubtitleTarget)
        let client = try XCTUnwrap(player.remoteSubtitleClient(for: target))
        let originalSecondary = try XCTUnwrap(player.externalSubtitleTracks.first {
            $0.serverPath?.hasSuffix(".fr.srt") == true
        })
        player.selectSecondaryExternalSubtitle(originalSecondary.id)
        let subtitles = try await client.search(language: "eng")
        let result = try XCTUnwrap(subtitles.first { $0.provider == "Moonfin Subtitle Fixture" })
        XCTAssertEqual(result.language, "eng")
        let downloaded = try await client.download(result) { player.remoteSubtitleTarget == target }
        let track = try XCTUnwrap(downloaded)
        XCTAssertTrue(track.track.serverPath?.hasSuffix(".eng.srt") == true)
        XCTAssertTrue(player.selectDownloadedSubtitle(track, for: target))
        let currentSecondary = try XCTUnwrap(player.externalSubtitleTracks.first {
            $0.serverPath == originalSecondary.serverPath
        })
        XCTAssertNotEqual(currentSecondary.id, originalSecondary.id)
        XCTAssertEqual(player.selectedSecondaryExternalSubtitle, currentSecondary.id)
        let deadline = ContinuousClock.now + .seconds(12)
        while player.subtitleText != "Subtitle from stock Jellyfin" && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertEqual(player.subtitleText, "Subtitle from stock Jellyfin")
        XCTAssertTrue(player.player.currentItem === playingItem)
        XCTAssertEqual(player.remoteSubtitleTarget, target)
        XCTAssertGreaterThanOrEqual(player.navigationPosition, 4)
    }
}
