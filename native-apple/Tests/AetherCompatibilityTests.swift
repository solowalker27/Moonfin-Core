import AVFoundation
import AetherEngine
import CryptoKit
import Foundation
import SwiftUI
import UIKit
import XCTest
@testable import MoonfinNative

final class AetherCompatibilityTests: XCTestCase {
    func testCompatibilityFallbackIsScopedToEarlyAVKitFailureOnOrdinaryDirectVideo() {
        func allows(method: String = "DirectPlay", isAudio: Bool = false, isLive: Bool = false,
                    hasEDL: Bool = false, synchronized: Bool = false, airPlayActive: Bool = false,
                    multipart: Bool = false, playedFirstFrame: Bool = false,
                    hasUnsupportedFormatError: Bool = true) -> Bool {
            AetherCompatibilityPolicy.isEligible(method: method, isAudio: isAudio, isLive: isLive,
                hasEDL: hasEDL, synchronized: synchronized, airPlayActive: airPlayActive, multipart: multipart,
                playedFirstFrame: playedFirstFrame, hasUnsupportedFormatError: hasUnsupportedFormatError)
        }

        XCTAssertTrue(allows())
        XCTAssertFalse(allows(method: "Transcode"))
        XCTAssertFalse(allows(isAudio: true))
        XCTAssertFalse(allows(isLive: true))
        XCTAssertFalse(allows(hasEDL: true))
        XCTAssertFalse(allows(synchronized: true))
        XCTAssertFalse(allows(airPlayActive: true))
        XCTAssertFalse(allows(multipart: true))
        XCTAssertFalse(allows(playedFirstFrame: true))
        XCTAssertFalse(allows(hasUnsupportedFormatError: false))
    }

    private let ordinaryID = "11111111111111111111111111111111"
    private let editedID = "22222222222222222222222222222222"
    private let selectedSourceID = "33333333333333333333333333333333"
    private let editedSession = "fixture-edited-native"

    // lib/playback/local_first_media_stream_resolver.dart resolves the already saved exact edition locally.
    @MainActor
    func testSeedStockDownloadedMatroskaOriginal() async throws {
        try await seedStockDownloadedOriginal(fileExtension: "mkv")
    }

    @MainActor
    func testSeedStockDownloadedM2TSOriginal() async throws {
        try await seedStockDownloadedOriginal(fileExtension: "m2ts")
    }

    @MainActor
    private func seedStockDownloadedOriginal(fileExtension expectedExtension: String) async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_LOCAL_AETHER_URL"], let url = URL(string: address), url.host() == "127.0.0.1" else {
            throw XCTSkip("Run the authorized offline Original fixture with the optional Aether project.")
        }
        continueAfterFailure = false
        let account = try await MediaServer.signIn(
            baseURL: url, kind: .jellyfin, username: try XCTUnwrap(environment["MOONFIN_LOCAL_AETHER_USER"]),
            password: try XCTUnwrap(environment["MOONFIN_LOCAL_AETHER_PASSWORD"]), deviceID: "offline-aether-seed"
        )
        XCTAssertEqual(account.userID, environment["MOONFIN_LOCAL_AETHER_OWNER"])
        let itemID = try XCTUnwrap(environment["MOONFIN_LOCAL_AETHER_ITEM"])
        let sourceID = try XCTUnwrap(environment["MOONFIN_LOCAL_AETHER_SOURCE"])
        XCTAssertNotEqual(itemID, sourceID)
        let server = MediaServer(session: account)
        let media = try await server.item(itemID)
        XCTAssertTrue(media.mediaSources?.contains { $0.id == sourceID } == true)
        let library = DownloadLibrary.production
        let request = try server.downloadRequest(for: itemID, mediaSourceID: sourceID, downloadFileItemID: sourceID)
        library.download(itemID: itemID, title: media.name, accountID: account.accountID, request: request,
                         runtimeTicks: media.runtimeTicks, mediaType: media.type, mediaSourceID: sourceID,
                         quality: .original, useBackgroundTransfer: false)
        let deadline = ContinuousClock.now + .seconds(30)
        while library.items(for: account.accountID).isEmpty, library.error == nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(100))
        }
        let downloaded = try XCTUnwrap(library.items(for: account.accountID).first,
                                      library.error ?? "The ordinary viewer's exact Original must download.")
        XCTAssertEqual(downloaded.itemID, itemID)
        XCTAssertEqual(downloaded.mediaSourceID, sourceID)
        XCTAssertEqual(downloaded.quality ?? .original, .original)
        let file = library.file(for: downloaded)
        XCTAssertEqual(file.pathExtension, expectedExtension)
        if expectedExtension == "m2ts" {
            let digest = SHA256.hash(data: try Data(contentsOf: file)).map { String(format: "%02x", $0) }.joined()
            XCTAssertEqual(digest, try XCTUnwrap(environment["MOONFIN_LOCAL_AETHER_M2TS_SHA"]))
            let nativePlayable = try? await AVURLAsset(url: file).load(.isPlayable)
            XCTAssertNotEqual(nativePlayable, true, "AVKit must decline the exact authored local M2TS on this device.")
            try await verifyExactM2TSDecoderAudio(file)
            let stockTrack = try XCTUnwrap(environment["MOONFIN_LOCAL_AETHER_M2TS_PGS"].flatMap(Int.init))
            await library.restoreOfflineSubtitles(session: account)
            let repaired = try XCTUnwrap(library.items(for: account.accountID).first)
            let track = try XCTUnwrap(library.offlineSubtitles(for: repaired).first { $0.id == stockTrack },
                                      "The exact saved M2TS must recover its stock-extracted embedded PGS.")
            XCTAssertTrue(track.isExtractedEmbeddedPGS)
            let subtitle = try XCTUnwrap(track.localFile)
            XCTAssertTrue(try Data(contentsOf: subtitle).starts(with: Data("PG".utf8)))
        }
        if let textID = environment["MOONFIN_LOCAL_AETHER_TEXT"].flatMap(Int.init) {
            let bitmap = try XCTUnwrap(environment["MOONFIN_LOCAL_AETHER_PGS"].flatMap(Int.init))
            let flagged = try XCTUnwrap(environment["MOONFIN_LOCAL_AETHER_PGS_DEFAULT"].flatMap(Int.init))
            // Exercise the ordinary repair entry point. Jellyfin extracts both exact embedded streams.
            await library.restoreOfflineSubtitles(session: account)
            let repaired = try XCTUnwrap(library.items(for: account.accountID).first)
            let tracks = library.offlineSubtitles(for: repaired)
            XCTAssertEqual(Set(tracks.map(\.id)), [bitmap, flagged, textID])
            XCTAssertEqual(tracks.filter(\.isExtractedEmbeddedPGS).count, 2)
            XCTAssertEqual(tracks.first { $0.id == flagged }?.embeddedPGSMetadata?.isDefault, true)
            XCTAssertEqual(tracks.first { $0.id == bitmap }?.embeddedPGSMetadata?.isDefault, false)
            let text = try XCTUnwrap(tracks.first { $0.id == textID }?.localFile)
            XCTAssertEqual(try PlaybackSubtitleCues.readable(Data(contentsOf: text)).text(at: 3), "Z Alternate caption")
        }
        library.savePosition(40_000_000, for: downloaded)
        await library.refreshOfflinePlaybackProgress(session: account, includeSynced: false)
        XCTAssertEqual(library.items(for: account.accountID).first?.resumeTicks, 40_000_000)
    }

    @MainActor
    private func verifyExactM2TSDecoderAudio(_ file: URL) async throws {
        let playback = try AetherCompatibilityPlayback()
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previousWindow = scene.windows.first(where: \.isKeyWindow)
        let surface = UIWindow(windowScene: scene)
        surface.rootViewController = UIHostingController(rootView: AetherPlayerSurface(engine: playback.engine))
        surface.makeKeyAndVisible()
        defer {
            playback.engine.stop()
            surface.isHidden = true
            previousWindow?.makeKey()
        }
        try await playback.open(url: file, position: 4)
        try await wait("The pinned existing engine must decode the unmodified M2TS at its nonzero source offset.") {
            playback.sample()
            return playback.hasFirstFrame && playback.isPlaying && playback.position > 4.35
        }
        let tracks = playback.engine.audioTracks
        let languages = Set(tracks.compactMap { $0.language.map(SecondarySubtitleRules.canonicalLanguage) })
        XCTAssertEqual(languages, ["jpn", "eng"])
        let audio = try XCTUnwrap(tracks.first { $0.id == playback.engine.activeAudioTrackIndex })
        XCTAssertEqual(audio.language.map(SecondarySubtitleRules.canonicalLanguage), "jpn")
        print("The pinned decoder played the actual saved M2TS from Resume with its Japanese AC-3 stream active.")
    }

    @MainActor
    func testDownloadedMatroskaCompatibilityRequiresTheExactStillOwnedOriginalFile() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let outside = folder.appending(path: "outside.mkv")
        let library = folder.appending(path: "Downloads", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let data = Data([0x1A, 0x45, 0xDF, 0xA3])
        try data.write(to: outside)
        let original = library.appending(path: "saved.mkv")
        try data.write(to: original)
        try FileManager.default.createSymbolicLink(at: library.appending(path: "link.mkv"), withDestinationURL: outside)
        try data.write(to: library.appending(path: "saved.mp4"))
        let saved = DownloadedMedia(id: "entry", title: "Saved", fileName: "saved.mkv", accountID: "viewer",
                                    itemID: "item", mediaType: "Movie", mediaSourceID: "edition")
        var current: DownloadedMedia? = saved
        let access = try XCTUnwrap(DownloadedMatroskaPlayback(saved, accountID: "viewer", folder: library) { current })
        let request = PlaybackRequest(title: "Saved", itemID: "item", serverURL: nil, userID: "viewer", authorization: "",
                                      accessToken: "", usesJellyfinEDL: false, mediaSourceID: "edition", localURL: original,
                                      serverKind: .jellyfin, accountID: "viewer")
        XCTAssertTrue(access.permits(request, url: original))

        var different = request
        different.accountID = "another-viewer"
        XCTAssertFalse(access.permits(different, url: original))
        different = request
        different.mediaSourceID = "another-edition"
        XCTAssertFalse(access.permits(different, url: original))
        different = request
        different.serverKind = .emby
        XCTAssertFalse(access.permits(different, url: original))
        XCTAssertFalse(access.permits(request, url: outside))

        current = nil
        XCTAssertFalse(access.permits(request, url: original))
        current = saved
        current?.mediaSourceID = "another-edition"
        XCTAssertFalse(access.permits(request, url: original))
        current = saved
        current?.accountID = "another-viewer"
        XCTAssertFalse(access.permits(request, url: original))
        current = saved
        current?.quality = .medium720p
        XCTAssertFalse(access.permits(request, url: original))
        let transcode = try XCTUnwrap(current)
        XCTAssertNil(DownloadedMatroskaPlayback(transcode, accountID: "viewer", folder: library) { transcode })
        current = saved
        try FileManager.default.removeItem(at: original)
        XCTAssertFalse(access.permits(request, url: original))

        for fileName in ["../outside.mkv", "saved.mp4", "link.mkv"] {
            let invalid = DownloadedMedia(id: "entry", title: "Saved", fileName: fileName, accountID: "viewer",
                                          itemID: "item", mediaType: "Movie", mediaSourceID: "edition")
            XCTAssertNil(DownloadedMatroskaPlayback(invalid, accountID: "viewer", folder: library) { invalid })
        }
    }

    func testDownloadedPGSDefaultRespectsFlaggedTracksAndReadableForcedLanguage() {
        func track(_ id: Int, language: String?, isDefault: Bool = false, isForced: Bool = false) -> PlaybackSubtitleTrack {
            PlaybackSubtitleTrack(id: id, title: "Caption",
                                  embeddedPGSMetadata: .init(language: language, isDefault: isDefault, isForced: isForced))
        }
        let foreign = track(2, language: "fra", isForced: true)
        let alternate = track(3, language: "jpn")
        let defaultTrack = track(4, language: "deu", isDefault: true)
        let readable = track(5, language: "ger", isForced: true)
        let unknown = track(6, language: "und", isForced: true)
        XCTAssertEqual(AetherCompatibilityPlayback.initialEmbeddedPGS([foreign, alternate, defaultTrack], audioLanguage: "ger"), 4)
        XCTAssertNil(AetherCompatibilityPlayback.initialEmbeddedPGS([foreign, alternate], audioLanguage: "deu"))
        XCTAssertEqual(AetherCompatibilityPlayback.initialEmbeddedPGS([foreign, readable], audioLanguage: "deu"), 5)
        XCTAssertEqual(AetherCompatibilityPlayback.initialEmbeddedPGS([foreign, unknown], audioLanguage: "deu"), 6)
    }

    @MainActor
    func testMatroskaMovesToCompatibilityPlaybackWithTheSameAuthenticatedSession() async throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_AETHER_COMPATIBILITY_FIXTURE_URL"],
              let url = URL(string: address), url.host() == "127.0.0.1" else {
            throw XCTSkip("Run with the authenticated loopback Matroska fixture.")
        }

        let server = ServerSession(baseURL: url, serverName: "Compatibility Fixture", kind: .jellyfin, userID: "viewer",
                                   userName: "Viewer", token: "synthetic-aether-token", deviceID: "moonfin-aether-test")
        let request = PlaybackRequest(title: "Fixture Matroska", itemID: ordinaryID, serverURL: url, userID: server.userID,
                                      authorization: server.authorization, accessToken: server.token, usesJellyfinEDL: true,
                                      runtimeTicks: 180_000_000, deviceID: server.deviceID, serverKind: .jellyfin)
        let player = NativePlayerSession(request: request, videoSpeedSelection: PlaybackVideoSpeedSelection())
        defer { player.stop() }
        await player.start()
        try await wait("AVKit did not reject the authenticated Matroska video.") { player.canUseCompatibilityPlayback }
        XCTAssertEqual(player.resolvedPlaySessionID, "fixture-play-session")

        let before = try await reports(at: url, item: ordinaryID)
        XCTAssertEqual(before.matroskaProfiles, [true])
        XCTAssertEqual(before.editChecks, [selectedSourceID])
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previousWindow = scene.windows.first(where: \.isKeyWindow)
        let surface = UIWindow(windowScene: scene)
        surface.rootViewController = UIHostingController(rootView: AetherCompatibilityVideoSurface(session: player))
        surface.makeKeyAndVisible()
        defer {
            surface.isHidden = true
            previousWindow?.makeKey()
        }
        try await player.startCompatibilityPlayback()
        try await wait("Aether did not decode and advance the Matroska video.") {
            player.compatibilityHasFirstFrame && player.navigationPosition > 0.25
        }
        XCTAssertEqual(player.resolvedPlaySessionID, "fixture-play-session")
        XCTAssertGreaterThan(player.navigationDuration ?? 0, 0)
        XCTAssertTrue(player.compatibilityIsPlaying)

        player.setCompatibilityPlaying(false)
        try await wait("Aether did not pause.") { player.compatibilityIsPaused && !player.compatibilityIsPlaying }
        await player.seekFromNavigation(to: 5)
        try await wait("Aether did not seek to the source timestamp.") {
            player.compatibilityIsPaused && abs(player.navigationPosition - 5) < 0.75
        }
        let held = player.navigationPosition
        player.setVideoPlaybackSpeed(.oneAndAHalf)
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertTrue(player.compatibilityIsPaused)
        XCTAssertEqual(player.navigationPosition, held, accuracy: 0.2)
        player.setCompatibilityPlaying(true)
        try await wait("Aether did not resume after changing its paused rate.") {
            !player.compatibilityIsPaused && player.navigationPosition > held + 0.2
        }
        let observation = player.navigationPosition
        try await Task.sleep(for: .seconds(1))
        let movement = player.navigationPosition - observation
        XCTAssertGreaterThan(movement, 1.1)
        XCTAssertLessThan(movement, 1.95)
        XCTAssertEqual(player.videoPlaybackSpeed, .oneAndAHalf)
        let stoppedAt = player.navigationPosition
        player.stop()

        let reports = try await waitForReports(at: url, item: ordinaryID)
        XCTAssertGreaterThan(reports.mediaFetches, before.mediaFetches)
        XCTAssertEqual(reports.events.filter { $0.event == "start" }.count, 1)
        XCTAssertEqual(reports.events.filter { $0.event == "stop" }.count, 1)
        XCTAssertTrue(reports.events.allSatisfy {
            $0.session == "fixture-play-session" && $0.source == selectedSourceID && $0.method == "DirectPlay"
        })
        XCTAssertTrue(reports.events.contains { $0.event == "progress" && $0.paused })
        XCTAssertEqual(Double(reports.events.last?.ticks ?? 0), stoppedAt * 10_000_000, accuracy: 2_000_000)
    }

    @MainActor
    func testSelectedVersionWithActualEditsRenegotiatesAVKitAndKeepsTheCutAndMute() async throws {
        guard let address = ProcessInfo.processInfo.environment["MOONFIN_AETHER_COMPATIBILITY_FIXTURE_URL"],
              let url = URL(string: address), url.host() == "127.0.0.1" else {
            throw XCTSkip("Run with the authenticated loopback Matroska fixture.")
        }

        let server = ServerSession(baseURL: url, serverName: "Compatibility Fixture", kind: .jellyfin, userID: "viewer",
                                   userName: "Viewer", token: "synthetic-aether-token", deviceID: "moonfin-aether-test")
        let request = PlaybackRequest(title: "Edited Matroska", itemID: editedID, serverURL: url, userID: server.userID,
                                      authorization: server.authorization, accessToken: server.token, usesJellyfinEDL: true,
                                      runtimeTicks: 180_000_000, deviceID: server.deviceID, serverKind: .jellyfin)
        let player = NativePlayerSession(request: request)
        defer { player.stop() }
        await player.start()
        try await wait("The edited video did not start in AVKit.") { player.player.currentItem?.status == .readyToPlay }
        XCTAssertFalse(player.canUseCompatibilityPlayback)
        XCTAssertEqual(player.resolvedPlaySessionID, editedSession)

        player.player.pause()
        await player.seekFromNavigation(to: 1.5)
        XCTAssertGreaterThanOrEqual(player.navigationPosition, 1.99)
        await player.seekFromNavigation(to: 4.5)
        XCTAssertTrue(player.player.isMuted)
        player.stop()

        let reports = try await waitForReports(at: url, item: editedID)
        XCTAssertEqual(reports.matroskaProfiles, [true, false])
        XCTAssertEqual(reports.requestedSources, ["", selectedSourceID])
        XCTAssertEqual(reports.editChecks, [selectedSourceID])
        XCTAssertEqual(reports.mediaFetches, 0)
        XCTAssertTrue(reports.events.allSatisfy {
            $0.session == editedSession && $0.source == selectedSourceID && $0.method == "Transcode"
        })
    }

    @MainActor
    func testLiveJellyfinNegotiatesAndKeepsMatroskaPlaybackProgress() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["MOONFIN_LIVE_AETHER_MATROSKA"] == "1",
              let address = environment["MOONFIN_LIVE_JELLYFIN_URL"], let url = URL(string: address),
              url.host() == "127.0.0.1" else {
            throw XCTSkip("Run with the disposable Jellyfin server and Matroska fixture.")
        }
        let username = try XCTUnwrap(environment["MOONFIN_LIVE_JELLYFIN_USER"])
        let password = try XCTUnwrap(environment["MOONFIN_LIVE_JELLYFIN_PASSWORD"])
        let account = try await MediaServer.signIn(baseURL: url, kind: .jellyfin, username: username,
                                                   password: password, deviceID: "moonfin-live-aether-\(UUID())")
        let server = MediaServer(session: account)
        let title = "Moonfin Matroska Fixture"
        let matches = try await server.page(.search(title)).items
        let item = try XCTUnwrap(matches.first { $0.name == title })
        let request = PlaybackRequest(title: title, itemID: item.id, serverURL: url, userID: account.userID,
                                      authorization: account.authorization, accessToken: account.token,
                                      usesJellyfinEDL: true, runtimeTicks: item.runtimeTicks, deviceID: account.deviceID,
                                      serverKind: .jellyfin)
        let player = NativePlayerSession(request: request)
        defer { player.stop() }
        await player.start()
        try await wait("Live Jellyfin did not negotiate an eligible direct Matroska stream.") { player.canUseCompatibilityPlayback }
        let playSession = try XCTUnwrap(player.resolvedPlaySessionID)
        XCTAssertFalse(playSession.isEmpty)

        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previousWindow = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: AetherCompatibilityVideoSurface(session: player))
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            previousWindow?.makeKey()
        }
        try await player.startCompatibilityPlayback()
        try await wait("Aether did not decode the live Jellyfin stream.") {
            player.compatibilityHasFirstFrame && player.navigationPosition > 0.25
        }
        XCTAssertEqual(player.resolvedPlaySessionID, playSession)
        player.setCompatibilityPlaying(false)
        await player.seekFromNavigation(to: 6)
        try await wait("Aether did not pause at the selected source position.") {
            player.compatibilityIsPaused && abs(player.navigationPosition - 6) < 0.75
        }
        player.stop()

        let deadline = ContinuousClock.now + .seconds(10)
        while ContinuousClock.now < deadline {
            if let position = try await server.item(item.id).userData?.positionTicks, (52_500_000...67_500_000).contains(position) {
                return
            }
            try await Task.sleep(for: .milliseconds(200))
        }
        XCTFail("Live Jellyfin did not persist the source position after compatibility playback stopped.")
    }

    @MainActor
    private func wait(_ message: String, until condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(12)
        repeat {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(100))
        } while ContinuousClock.now < deadline
        XCTFail(message)
        throw PlaybackFailure(message)
    }

    private func waitForReports(at baseURL: URL, item: String) async throws -> Reports {
        let deadline = ContinuousClock.now + .seconds(8)
        repeat {
            let snapshot = try await reports(at: baseURL, item: item)
            if snapshot.events.last?.event == "stop" { return snapshot }
            try await Task.sleep(for: .milliseconds(100))
        } while ContinuousClock.now < deadline
        throw PlaybackFailure("The original provider session did not receive Stop.")
    }

    private func reports(at baseURL: URL, item: String) async throws -> Reports {
        let endpoint = baseURL.appending(path: "fixture/state").appending(queryItems: [URLQueryItem(name: "item", value: item)])
        let (data, _) = try await URLSession.shared.data(from: endpoint)
        return try JSONDecoder().decode(Reports.self, from: data)
    }

    private struct Reports: Decodable {
        struct Event: Decodable {
            let event: String
            let session: String
            let source: String
            let method: String
            let ticks: Int64
            let paused: Bool
        }

        let mediaFetches: Int
        let matroskaProfiles: [Bool]
        let requestedSources: [String]
        let editChecks: [String]
        let events: [Event]
    }
}
