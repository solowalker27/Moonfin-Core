import AVFoundation
import Foundation
import XCTest
@testable import MoonfinNative

@MainActor
final class PlexEpisodeBrowserTests: XCTestCase {
    // packages/server_plex/test/plex_items_api_test.dart and lib/ui/screens/playback/episode_browser.dart
    func testAuthorizedPlexEpisodeScopeBindsCurrentProfileServerAndExactSeries() async throws {
        let url = try XCTUnwrap(URL(string: "https://media.example.invalid/plex"))
        let viewer = profile(at: url)
        let request = try playback(originalEpisode(), account: viewer)
        let scope = try XCTUnwrap(PlaybackEpisodeBrowserRequest(playback: request, session: viewer))
        XCTAssertEqual(scope.context.seriesID, "70")
        XCTAssertEqual(scope.context.seasonID, "71")
        XCTAssertEqual(scope.currentID, "81")
        let next = MediaItem(id: "92", name: "Station Echo", type: "Episode", seriesID: scope.context.seriesID, seasonID: "72")
        XCTAssertFalse(scope.permitsTrackCarry(to: try playback(next, account: viewer)))
        XCTAssertNil(PlaybackEpisodeBrowserRequest(playback: request, session: profile(at: url, user: "other-viewer")))
        XCTAssertNil(PlaybackEpisodeBrowserRequest(playback: request, session: profile(at: url, token: "other-token")))
        XCTAssertNil(PlaybackEpisodeBrowserRequest(playback: request, session: profile(at: url, token: "")))
        XCTAssertNil(PlaybackEpisodeBrowserRequest(playback: request, session: profile(at: url, device: "other-device")))
        XCTAssertNil(PlaybackEpisodeBrowserRequest(playback: request, session: profile(at: url.appending(path: "other-server"))))
    }

    func testStrictPlexEpisodeSwitchReleasesOldTimelineAndUsesFreshPartAndItsDefaultSubtitle() async throws {
        let address = try fixture("MOONFIN_PLEX_EPISODE_BROWSER_FIXTURE_URL")
        let viewer = profile(at: address)
        let originalRequest = try playback(originalEpisode(), account: viewer, resumeTicks: 20_000_000)
        let original = NativePlayerSession(request: originalRequest)
        defer { original.stop() }
        await original.start()
        try await wait("The current Plex part never played.") {
            original.subtitleText == "Captions from First Signal" && original.navigationPosition >= 2 && audioLanguage(in: original) == "en"
        }
        let originalReporterID = try XCTUnwrap(original.resolvedPlaySessionID)
        XCTAssertEqual(original.selectedExternalSubtitle, 2)
        let originalPlayerItem = try XCTUnwrap(original.player.currentItem)

        let scope = try XCTUnwrap(PlaybackEpisodeBrowserRequest(playback: originalRequest, session: viewer))
        let browser = PlaybackEpisodeBrowser(request: scope, policy: KidsModePolicy(enabled: false), isCurrent: { true })
        browser.open(scope, policy: KidsModePolicy(enabled: false))
        defer { browser.close() }
        try await wait("Plex did not return the eligible seasons and current episode.") {
            browser.seasons.map(\.id) == ["71", "72"] && browser.episodes?.map(\.id) == ["81"]
        }
        browser.selectSeason("72")
        try await wait("Plex did not return the authorized destination season.") {
            browser.episodes?.map(\.id) == ["93", "92"]
        }
        do {
            _ = try await browser.confirmEpisode("93")
            XCTFail("A Plex episode denied by the authorized detail call was selectable.")
        } catch {
            XCTAssertTrue(original.player.currentItem === originalPlayerItem)
        }
        let beforePick = try await receipt(at: address)
        XCTAssertTrue(beforePick.events.contains { $0.kind == "deny" && $0.item == "93" })
        XCTAssertFalse(beforePick.events.contains { $0.kind == "stopped" || $0.item == "94" || $0.item == "95" })

        let choice = try await browser.confirmEpisode("92")
        let episode = choice.episodes[choice.index]
        XCTAssertEqual(episode.id, "92")
        XCTAssertEqual(episode.userData?.positionTicks, 70_000_000)
        XCTAssertEqual(episode.seasonContextID, "72")
        await original.stopAndWaitForReporting()

        let replacement = NativePlayerSession(request: try playback(episode, account: viewer,
                                                                      resumeTicks: episode.userData?.positionTicks ?? 0))
        defer { replacement.stop() }
        await replacement.start()
        try await wait("Plex did not play its new part with the incoming Spanish default.") {
            replacement.subtitleText == "Captions from Station Echo" && replacement.navigationPosition >= 7
                && audioLanguage(in: replacement) == "ja"
        }
        let newItem = try XCTUnwrap(replacement.player.currentItem)
        let newAsset = try XCTUnwrap(newItem.asset as? AVURLAsset)
        XCTAssertEqual(newAsset.url.path(), "/plex/library/parts/921/clip.mp4")
        XCTAssertEqual(replacement.selectedExternalSubtitle, 4)
        let replacementReporterID = try XCTUnwrap(replacement.resolvedPlaySessionID)
        XCTAssertNotEqual(replacementReporterID, originalReporterID)
        try await waitForTimeline(at: address) { $0.kind == "playing" && $0.item == "92" }

        let completed = try await receipt(at: address)
        let preflight = try XCTUnwrap(completed.events.firstIndex { $0.kind == "preflight" && $0.item == "92" })
        let stop = try XCTUnwrap(completed.events.firstIndex { $0.kind == "stopped" && $0.item == "81" })
        let resolve = try XCTUnwrap(completed.events.firstIndex { $0.kind == "resolve" && $0.item == "92" })
        let start = try XCTUnwrap(completed.events.first { $0.kind == "playing" && $0.item == "92" })
        XCTAssertLessThan(preflight, stop)
        XCTAssertLessThan(stop, resolve)
        XCTAssertEqual(completed.events[preflight].oldStopped, false)
        XCTAssertEqual(completed.events[stop].session, originalReporterID)
        XCTAssertEqual(completed.events[resolve].oldStopped, true)
        XCTAssertEqual(start.session, replacementReporterID)
        XCTAssertEqual(Double(start.time ?? 0), 7_000, accuracy: 100)
        XCTAssertEqual(Set(completed.events.filter { $0.kind == "part" }.compactMap(\.item)), ["810", "921"])
        XCTAssertEqual(completed.events.filter { $0.kind == "caption" }.compactMap(\.item), ["801", "902"])
        XCTAssertFalse(completed.events.contains { $0.kind == "unavailable-part" })
        await replacement.stopAndWaitForReporting()
    }

    func testStockPlexPlaysRealPartsFromDifferentAuthorizedSeasons() async throws {
        let address = try fixture("MOONFIN_STOCK_PLEX_EPISODE_BROWSER_URL")
        let viewer = profile(at: address, token: "stock-plex-synthetic-viewer")
        let catalog = MediaServer(session: viewer)
        let libraries = try await catalog.page(.libraries).items
        let library = try XCTUnwrap(libraries.first { $0.name == "Moonfin Plex Episode Fixture" })
        let titles = try await catalog.page(.items(parentID: library.id, startIndex: 0, sort: .title, filter: .all)).items
        let show = try XCTUnwrap(titles.first { $0.name == "Moonfin Plex Episode Fixture" && $0.type == "Series" })
        let seasons = try await catalog.page(.seasons(show.id)).items
        let firstSeason = try XCTUnwrap(seasons.first { $0.indexNumber == 1 })
        let secondSeason = try XCTUnwrap(seasons.first { $0.indexNumber == 2 })
        let firstSeasonRows = try await catalog.page(.episodes(seriesID: show.id, seasonID: firstSeason.id)).items
        let first = try XCTUnwrap(firstSeasonRows.first { $0.indexNumber == 1 })
        let originalRequest = try playback(first, account: viewer)
        let original = NativePlayerSession(request: originalRequest)
        defer { original.stop() }
        await original.start()
        try await wait("The first real Plex episode did not start.") {
            original.player.currentItem?.status == .readyToPlay && original.navigationPosition > 0.1
        }
        let originalAsset = try XCTUnwrap(original.player.currentItem?.asset as? AVURLAsset)

        let scope = try XCTUnwrap(PlaybackEpisodeBrowserRequest(playback: originalRequest, session: viewer))
        let browser = PlaybackEpisodeBrowser(request: scope, policy: KidsModePolicy(enabled: false), isCurrent: { true })
        browser.open(scope, policy: KidsModePolicy(enabled: false))
        defer { browser.close() }
        try await wait("The browser did not load the real Plex season list.") {
            browser.seasons.contains { $0.id == secondSeason.id } && browser.episodes?.contains { $0.id == first.id } == true
        }
        browser.selectSeason(secondSeason.id)
        try await wait("The second stock Plex season did not load.") { browser.episodes?.isEmpty == false }
        let second = try XCTUnwrap(browser.episodes?.first { $0.indexNumber == 1 })
        XCTAssertEqual(second.seriesID, show.id)
        XCTAssertEqual(second.seasonID, secondSeason.id)
        let selection = try await browser.confirmEpisode(second.id)
        let authorized = selection.episodes[selection.index]
        let bookmark = try XCTUnwrap(authorized.userData?.positionTicks)
        XCTAssertEqual(Double(bookmark) / 10_000_000, 65, accuracy: 2)
        await original.stopAndWaitForReporting()
        let next = NativePlayerSession(request: try playback(authorized, account: viewer, resumeTicks: bookmark))
        defer { next.stop() }
        await next.start()
        let expectedPosition = Double(bookmark) / 10_000_000
        try await wait("The second stock Plex episode did not use its saved source position.") {
            next.player.currentItem?.status == .readyToPlay && next.navigationPosition > expectedPosition + 0.1
        }
        XCTAssertLessThan(next.navigationPosition, expectedPosition + 5)
        let newAsset = try XCTUnwrap(next.player.currentItem?.asset as? AVURLAsset)
        XCTAssertNotEqual(newAsset.url.path(), originalAsset.url.path())
        XCTAssertEqual(newAsset.url.host(), address.host())
        await next.stopAndWaitForReporting()
    }

    private func audioLanguage(in session: NativePlayerSession) -> String? {
        session.audioTracks.first { $0.id == session.selectedAudioTrack }?.languageTag
            .flatMap { Locale.Language(identifier: $0).languageCode?.identifier }
    }

    private func profile(at url: URL, user: String = "viewer", token: String = "plex-episode-viewer-token",
                         device: String = "plex-episode-browser") -> ServerSession {
        ServerSession(baseURL: url, serverName: "Plex Episodes", kind: .plex, userID: user, userName: user,
                      token: token, deviceID: device)
    }

    private func originalEpisode() -> MediaItem {
        var item = MediaItem(id: "81", name: "First Signal", type: "Episode")
        item.seriesID = "70"
        item.seasonID = "71"
        return item
    }

    private func playback(_ item: MediaItem, account: ServerSession, resumeTicks: Int64 = 0) throws -> PlaybackRequest {
        PlaybackRequest(title: item.name, itemID: item.id, serverURL: account.baseURL, userID: account.userID,
                        authorization: account.authorization, accessToken: account.token, usesJellyfinEDL: false,
                        resumeTicks: resumeTicks, mediaSourceID: item.preferredMediaSourceID, runtimeTicks: item.runtimeTicks,
                        isEpisode: true, deviceID: account.deviceID, serverKind: .plex, accountID: account.accountID,
                        episodeContext: try XCTUnwrap(PlaybackEpisodeContext(item: item)))
    }

    private func fixture(_ name: String) throws -> URL {
        guard let value = ProcessInfo.processInfo.environment[name], let url = URL(string: value), url.host() == "127.0.0.1" else {
            throw XCTSkip("Run the disposable loopback Plex episode fixture.")
        }
        return url
    }

    private func wait(_ message: String, until condition: () -> Bool) async throws {
        let limit = ContinuousClock.now + .seconds(12)
        repeat {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(75))
        } while ContinuousClock.now < limit
        throw PlaybackFailure(message)
    }

    private func waitForTimeline(at address: URL, with predicate: (Receipt.Event) -> Bool) async throws {
        let limit = ContinuousClock.now + .seconds(8)
        repeat {
            if try await receipt(at: address).events.contains(where: predicate) { return }
            try await Task.sleep(for: .milliseconds(100))
        } while ContinuousClock.now < limit
        throw PlaybackFailure("Plex did not report the requested timeline event.")
    }

    private func receipt(at address: URL) async throws -> Receipt {
        let (data, response) = try await URLSession.shared.data(from: address.appending(path: "fixture/state"))
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        return try JSONDecoder().decode(Receipt.self, from: data)
    }

    private struct Receipt: Decodable {
        struct Event: Decodable {
            let kind: String
            let item: String?
            let session: String?
            let time: Int?
            let oldStopped: Bool?
        }
        let events: [Event]
    }
}
