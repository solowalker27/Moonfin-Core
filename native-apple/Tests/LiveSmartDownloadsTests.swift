#if os(iOS)
import AVFoundation
import Foundation
import XCTest
@testable import MoonfinNative

final class LiveSmartDownloadsTests: XCTestCase {
    @MainActor
    func testSeedStockMobileAudioViewer() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_MOBILE_AUDIO_URL"], let origin = URL(string: address), origin.host == "127.0.0.1",
              let owner = environment["MOONFIN_MOBILE_AUDIO_OWNER"] else {
            throw XCTSkip("Seed only the disposable stock Mobile audio viewer.")
        }
        continueAfterFailure = false
        let defaults = UserDefaults.standard
        let accounts = Accounts(demo: false, defaults: defaults)
        let user = try XCTUnwrap(environment["MOONFIN_MOBILE_AUDIO_USER"])
        let password = try XCTUnwrap(environment["MOONFIN_MOBILE_AUDIO_PASSWORD"])
        let session = try await MediaServer.signIn(baseURL: origin, kind: .jellyfin, username: user, password: password,
                                                   deviceID: accounts.deviceID)
        XCTAssertEqual(session.userID, owner)
        let styles = NativeDetailStylePreferences(data: Data())
        defaults.set(styles.data, forKey: NativeDetailStylePreferences.storageKey)
        try AccountKeychain().save([session])
        defaults.set(true, forKey: "finishedWelcome")
        defaults.set(false, forKey: "alwaysAuthenticateSavedProfiles")
        defaults.set(AccountStartupBehavior.lastUsed.rawValue, forKey: "startupAccountBehavior")
        defaults.set(session.accountID, forKey: "activeAccount")
    }

    @MainActor
    func testSeedStockEpisodeBatchViewers() async throws {
        let environment = ProcessInfo.processInfo.environment
        let prefix = "MOONFIN_EPISODE_BATCH_"
        guard let origin = environment[prefix + "URL"].flatMap(URL.init(string:)), origin.host == "127.0.0.1",
              let owner = environment[prefix + "OWNER"], let peer = environment[prefix + "PEER"] else {
            throw XCTSkip("Seed only the disposable Jellyfin Series and Season download fixture.")
        }
        continueAfterFailure = false
        let defaults = UserDefaults.standard
        let accounts = Accounts(demo: false, defaults: defaults)
        var sessions: [ServerSession] = []
        for (role, expected) in [("OWNER", owner), ("PEER", peer)] {
            let name = try XCTUnwrap(environment[prefix + role + "_NAME"])
            let password = try XCTUnwrap(environment[prefix + role + "_PASSWORD"])
            let session = try await MediaServer.signIn(baseURL: origin, kind: .jellyfin, username: name,
                                                       password: password, deviceID: accounts.deviceID)
            XCTAssertEqual(session.userID, expected)
            XCTAssertEqual(session.userName, name)
            sessions.append(session)
        }
        XCTAssertNotEqual(sessions[0].accountID, sessions[1].accountID)
        try AccountKeychain().save(sessions)
        defaults.set(true, forKey: "finishedWelcome")
        defaults.set(false, forKey: "alwaysAuthenticateSavedProfiles")
        defaults.set(AccountStartupBehavior.lastUsed.rawValue, forKey: "startupAccountBehavior")
        defaults.set(sessions[0].accountID, forKey: "activeAccount")
    }

    @MainActor
    func testSeedStockSavedShowsWithPlayableOriginals() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_SAVED_SHOW_URL"],
              let url = URL(string: address), url.host() == "127.0.0.1" else {
            throw XCTSkip("Run the disposable stock Saved Shows fixture.")
        }
        continueAfterFailure = false

        func signIn(user: String, password: String, device: String) async throws -> ServerSession {
            try await MediaServer.signIn(baseURL: url, kind: .jellyfin, username: try XCTUnwrap(environment[user]),
                                         password: try XCTUnwrap(environment[password]), deviceID: device)
        }

        let owner = try await signIn(user: "MOONFIN_SAVED_SHOW_USER", password: "MOONFIN_SAVED_SHOW_PASSWORD",
                                     device: "saved-show-owner")
        let foreign = try await signIn(user: "MOONFIN_SAVED_SHOW_OTHER_USER", password: "MOONFIN_SAVED_SHOW_OTHER_PASSWORD",
                                       device: "saved-show-other")
        XCTAssertEqual(owner.userID, environment["MOONFIN_SAVED_SHOW_OWNER"])
        XCTAssertEqual(foreign.userID, environment["MOONFIN_SAVED_SHOW_OTHER_ID"])
        XCTAssertNotEqual(owner.accountID, foreign.accountID)
        let payload = try XCTUnwrap(environment["MOONFIN_SAVED_SHOW_EPISODES"])
        let episodes = try JSONDecoder().decode([String: String].self, from: Data(payload.utf8))
        let library = DownloadLibrary.production
        let deletingSeason = environment["MOONFIN_SAVED_SHOW_DELETION_KEY"] != nil
        let asksWatched = environment["MOONFIN_SAVED_SHOW_ASK_KEY"] != nil
        let timedWatched = environment["MOONFIN_SAVED_SHOW_TIMED_KEY"] != nil
        let queueingSeason = environment["MOONFIN_SAVED_SHOW_QUEUE_KEY"] != nil
        let playingNextUnwatched = environment["MOONFIN_SAVED_SHOW_UNWATCHED_KEY"] != nil
        let bookmarkKey = deletingSeason ? "first" : (queueingSeason ? "secondStart" : "secondResume")
        let bookmarks: [String: Int64] = if timedWatched {
            [:]
        } else if asksWatched {
            ["first": 240_000_000, "secondStart": 548_000_000, "special": 548_000_000, "solo": 548_000_000]
        } else {
            playingNextUnwatched ? ["special": 180_000_000, "first": 320_000_000] : [bookmarkKey: 240_000_000]
        }

        var fixtureEpisodes = [("special", 0, 1), ("first", 1, 1), ("secondStart", 2, 1),
                               ("secondResume", 2, 2), ("foreign", 2, 3), ("solo", 1, 1)]
        if timedWatched {
            fixtureEpisodes += [("before", 3, 1), ("kept", 3, 2), ("pending", 3, 3), ("active", 3, 4), ("stale", 3, 5)]
        }
        for (key, season, episode) in fixtureEpisodes {
            let id = try XCTUnwrap(episodes[key])
            let profile = key == "foreign" ? foreign : owner
            let server = MediaServer(session: profile)
            let media = try await server.item(id)
            let source = try XCTUnwrap(media.mediaSources?.first?.id)
            let series = environment[key == "solo" ? "MOONFIN_SAVED_SHOW_SOLO" : "MOONFIN_SAVED_SHOW_GROUP"]
            XCTAssertEqual(media.seriesID, series)
            XCTAssertEqual(media.parentIndexNumber, season)
            XCTAssertEqual(media.indexNumber, episode)
            let request = try server.downloadRequest(for: id, mediaSourceID: source)
            library.download(itemID: id, title: media.name, accountID: profile.accountID, request: request,
                             runtimeTicks: media.runtimeTicks, mediaType: media.type, seriesID: media.seriesID,
                             automatic: (asksWatched || timedWatched) && key == "secondResume",
                             automaticKind: (asksWatched || timedWatched) && key == "secondResume" ? .followedSeries : nil,
                             episodeMetadata: DownloadEpisodeMetadata(media), mediaSourceID: source, useBackgroundTransfer: false,
                             presentationMetadata: DownloadPresentationMetadata(productionYear: media.productionYear,
                                                                                officialRating: media.officialRating,
                                                                                overview: media.overview))
            let deadline = ContinuousClock.now + .seconds(15)
            while library.items(for: profile.accountID).first(where: { $0.itemID == id }) == nil,
                  library.error == nil, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(100))
            }
            let saved = try XCTUnwrap(library.items(for: profile.accountID).first { $0.itemID == id },
                                      library.error ?? "The exact stock Original did not finish.")
            let playable = try await AVURLAsset(url: library.file(for: saved)).load(.isPlayable)
            XCTAssertTrue(playable)
            XCTAssertEqual(saved.mediaSourceID, source)
            if asksWatched {
                let local = library.file(for: saved)
                let runtime = try XCTUnwrap(media.runtimeTicks)
                let completed = library.manualDownloadCompletion(itemID: id, accountID: owner.accountID, file: local, ticks: runtime)
                XCTAssertEqual(completed?.itemID, key == "secondResume" || key == "foreign" ? nil : id)
                XCTAssertNil(library.manualDownloadCompletion(itemID: id, accountID: owner.accountID, file: local, ticks: runtime * 89 / 100))
            }
            if timedWatched, key == "kept" { library.setKept(true, for: saved) }
            if let bookmark = bookmarks[key] { library.savePosition(bookmark, for: saved) }
        }
        if timedWatched {
            let oldData = try JSONEncoder().encode([owner.accountID])
            var policy = ManualDownloadRemovalPreferences(data: oldData)
            XCTAssertEqual(policy.rule(for: owner.accountID).mode, .ask)
            XCTAssertEqual(policy.rule(for: foreign.accountID).mode, .never)
            let enabled = try XCTUnwrap(environment["MOONFIN_SAVED_SHOW_TIMED_ENABLED"])
            let since = try Date.ISO8601FormatStyle(includingFractionalSeconds: false).parse(enabled)
            policy.setRule(.afterWeek, for: owner.accountID, now: since)
            policy.setSeriesKept(true, seriesID: try XCTUnwrap(environment["MOONFIN_SAVED_SHOW_SOLO"]), for: owner.accountID)
            XCTAssertEqual(policy.rule(for: owner.accountID).enabledAt, since)
            try policy.data.write(to: library.folder.appendingPathComponent("timed-watched-fixture-preferences.json"),
                                  options: .atomic)
        }
        XCTAssertEqual(library.items(for: owner.accountID).count, timedWatched ? 10 : 5)
        XCTAssertEqual(library.items(for: foreign.accountID).count, 1)
        if deletingSeason || asksWatched || timedWatched {
            for profile in [owner, foreign] {
                await library.restoreOfflineSubtitles(session: profile)
                XCTAssertTrue(library.items(for: profile.accountID).allSatisfy { library.offlineSubtitles(for: $0).count == 1 })
            }
        }
        await library.refreshOfflinePlaybackProgress(session: owner, includeSynced: false)
        for (key, bookmark) in bookmarks {
            let resumedID = try XCTUnwrap(episodes[key])
            let resumed = try XCTUnwrap(library.items(for: owner.accountID).first { $0.itemID == resumedID })
            XCTAssertEqual(resumed.resumeTicks, bookmark)
            let stockBookmark = try await OfflineResumeReader(server: MediaServer(session: owner)).bookmark(for: resumedID)
            XCTAssertEqual(stockBookmark?.ticks, bookmark)
            XCTAssertEqual(stockBookmark?.completed, false)
        }
    }

    @MainActor
    func testRealJellyfinFillsSubscriptionAndReplacesACompletedDownload() async throws {
        let (server, series, episodes) = try await fixture()
        let session = server.session
        let first = try XCTUnwrap(episodes.first { $0.season == 1 && $0.number == 1 })
        let second = try XCTUnwrap(episodes.first { $0.season == 1 && $0.number == 2 })
        XCTAssertNotEqual(first.id, second.id)

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let systemTransfers = BackgroundDownloadSession(identifier: "org.moonfin.native.test.\(UUID())")
        let library = DownloadLibrary(folder: folder, background: systemTransfers)
        XCTAssertTrue(library.configureSmartDownloads(
            seriesID: series.id, title: series.name, accountID: session.accountID, keepReady: 1,
            removeWatched: true, clearSkipped: false
        ))
        await library.refreshSmartDownloads(session: session)

        XCTAssertEqual(library.transferIDs(for: session.accountID), ["\(session.accountID)|\(first.id)"])
        let saved = try await waitForDownload(first.id, library: library, session: session, series: series)
        XCTAssertEqual(saved.automaticallyDownloaded, true)
        XCTAssertEqual(library.items(for: session.accountID).map(\.itemID), [first.id])
        let oldFile = library.file(for: saved)
        let playable = try await AVURLAsset(url: oldFile).load(.isPlayable)
        XCTAssertTrue(playable)

        library.setSmartDownloadPlayback(itemID: first.id, accountID: session.accountID)
        await library.refreshSmartDownloads(session: session, recentlyFinishedItemID: first.id)
        XCTAssertTrue(FileManager.default.fileExists(atPath: oldFile.path))

        library.setSmartDownloadPlayback(itemID: nil, accountID: session.accountID)
        await library.refreshSmartDownloads(session: session)
        _ = try await waitForDownload(second.id, library: library, session: session, series: series)
        XCTAssertEqual(library.items(for: session.accountID).map(\.itemID), [second.id])
        XCTAssertFalse(FileManager.default.fileExists(atPath: oldFile.path))
    }

    @MainActor
    func testRealJellyfinCompletionImportsWithoutEditingServerProgress() async throws {
        let (server, _, episodes) = try await fixture(requireDisposableServer: true)
        let session = server.session
        let episode = try XCTUnwrap(episodes.first { $0.season == 1 && $0.number == 2 })
        let markWatched = try server.request(for: .played(episode.id, enabled: true))
        let reset = try server.request(for: .played(episode.id, enabled: false))
        do {
            _ = try await server.send(markWatched)
            let reader = OfflineResumeReader(server: server)
            let seeded = try await reader.bookmark(for: episode.id)
            let remoteCompletion = try XCTUnwrap(seeded)
            XCTAssertTrue(remoteCompletion.completed)
            let playedAt = try XCTUnwrap(remoteCompletion.updatedAt)

            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: folder) }
            let recorded = DownloadedMedia(
                id: "\(session.accountID)|\(episode.id)", title: episode.title, fileName: "offline.mp4",
                accountID: session.accountID, itemID: episode.id, positionTicks: 25_000_000,
                bookmarkUpdatedAt: playedAt.addingTimeInterval(-60)
            )
            try Data([0x01]).write(to: folder.appendingPathComponent(recorded.fileName))
            try JSONEncoder().encode([recorded]).write(to: folder.appendingPathComponent("index.json"))
            let library = DownloadLibrary(folder: folder)
            await library.refreshOfflinePlaybackProgress(session: session)

            let saved = try XCTUnwrap(library.items(for: session.accountID).first)
            XCTAssertEqual(saved.bookmarkCompleted, true)
            XCTAssertEqual(saved.bookmarkUpdatedAt, playedAt)
            XCTAssertEqual(saved.resumeTicks, 0)
            let remoteAfterImport = try await reader.bookmark(for: episode.id)
            XCTAssertEqual(remoteAfterImport, remoteCompletion)
        } catch {
            _ = try? await server.send(reset)
            throw error
        }
        _ = try await server.send(reset)
    }

    @MainActor
    func testRealJellyfinAcceptsOfflineResumeAndCompletionFromAReopenedLibrary() async throws {
        let (server, _, episodes) = try await fixture(requireDisposableServer: true)
        let session = server.session
        let episode = try XCTUnwrap(episodes.first { $0.season == 1 && $0.number == 2 })
        let reset = try server.request(for: .played(episode.id, enabled: false))
        let reader = OfflineResumeReader(server: server)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let recorded = DownloadedMedia(
            id: "\(session.accountID)|\(episode.id)", title: episode.title, fileName: "offline.mp4",
            accountID: session.accountID, itemID: episode.id, runtimeTicks: episode.runtimeTicks, mediaType: "Episode"
        )
        try Data([1]).write(to: folder.appendingPathComponent(recorded.fileName))
        try JSONEncoder().encode([recorded]).write(to: folder.appendingPathComponent("index.json"))
        do {
            _ = try await server.send(reset)
            let ticks: Int64 = 80_000_000
            DownloadLibrary(folder: folder).savePosition(ticks, for: recorded)
            let reopened = DownloadLibrary(folder: folder)
            XCTAssertEqual(reopened.items(for: session.accountID).first?.bookmarkPendingSync, true)
            await reopened.refreshOfflinePlaybackProgress(session: session, includeSynced: false)
            let partial = try await reader.bookmark(for: episode.id)
            XCTAssertEqual(partial?.ticks, ticks)
            XCTAssertEqual(partial?.completed, false)

            reopened.finishOfflinePlayback(for: recorded)
            await reopened.refreshOfflinePlaybackProgress(session: session, includeSynced: false)
            let completed = try await reader.bookmark(for: episode.id)
            XCTAssertEqual(completed?.completed, true)
            XCTAssertEqual(reopened.items(for: session.accountID).first?.bookmarkPendingSync, false)
        } catch {
            _ = try? await server.send(reset)
            throw error
        }
        _ = try await server.send(reset)
    }

    @MainActor
    func testRealJellyfinCreatesAPlayableMP4DownloadFromTheMobilePreset() async throws {
        let (server, _, episodes) = try await fixture(requireDisposableServer: true)
        let episode = try XCTUnwrap(episodes.first { $0.season == 1 && $0.number == 1 })
        let sourceID = try await server.item(episode.id).mediaSources?.first?.id
        let url = try server.downloadRequest(for: episode.id, mediaSourceID: sourceID, quality: .mobile360p)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let library = DownloadLibrary(folder: folder,
                                      background: BackgroundDownloadSession(identifier: "org.moonfin.native.test.\(UUID())"))
        library.download(itemID: episode.id, title: episode.title, accountID: server.session.accountID, request: url,
                         runtimeTicks: episode.runtimeTicks, mediaType: "Episode", mediaSourceID: sourceID, quality: .mobile360p)
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(45)
        while clock.now < deadline, !library.transfers.isEmpty, library.error == nil {
            try await Task.sleep(for: .milliseconds(100))
        }
        let saved = try XCTUnwrap(library.items(for: server.session.accountID).first, library.error ?? "The transfer did not finish.")
        XCTAssertEqual(saved.quality, .mobile360p)
        let asset = AVURLAsset(url: library.file(for: saved))
        let playable = try await asset.load(.isPlayable)
        XCTAssertTrue(playable)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        let track = try XCTUnwrap(tracks.first)
        let description = try await track.load(.formatDescriptions).first
        XCTAssertEqual(description.map(CMFormatDescriptionGetMediaSubType), kCMVideoCodecType_H264)
        let size = try await track.load(.naturalSize)
        XCTAssertLessThanOrEqual(size.width, 640)
    }

    @MainActor
    func testRealJellyfinSmartDefaultMobileAppliesToANewTransferFromAnExistingSubscription() async throws {
        let (server, series, episodes) = try await fixture(requireDisposableServer: true)
        let session = server.session
        let first = try XCTUnwrap(episodes.first { $0.season == 1 && $0.number == 1 })
        let second = try XCTUnwrap(episodes.first { $0.season == 1 && $0.number == 2 })
        _ = try await server.send(server.request(for: .played(first.id, enabled: false)))
        _ = try await server.send(server.request(for: .played(second.id, enabled: false)))
        let folder = FileManager.default.temporaryDirectory.appending(component: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: folder) }
        let previous = DownloadLibrary(folder: folder)
        XCTAssertTrue(previous.configureSmartDownloads(seriesID: series.id, title: series.name, accountID: session.accountID,
                                                       keepReady: 1, removeWatched: false, clearSkipped: false))
        var preference = OfflineDownloadQuality.mobile360p
        let background = RecordingTransport()
        let library = DownloadLibrary(folder: folder, background: background, smartDownloadQuality: { preference })
        XCTAssertEqual(library.smartSubscription(seriesID: series.id, accountID: session.accountID)?.keepReady, 1)
        await library.refreshSmartDownloads(session: session)
        XCTAssertTrue(background.requests.isEmpty, "A transcoded Smart Download must stay in the foreground transport")
        let saved = try await waitForDownload(first.id, library: library, session: session, series: series, timeout: .seconds(45))
        XCTAssertEqual(saved.quality, .mobile360p)
        XCTAssertEqual(saved.automaticallyDownloaded, true)
        XCTAssertEqual(saved.accountID, session.accountID)
        let asset = AVURLAsset(url: library.file(for: saved))
        let playable = try await asset.load(.isPlayable)
        XCTAssertTrue(playable)
        let video = try await asset.loadTracks(withMediaType: .video)
        let track = try XCTUnwrap(video.first)
        let description = try await track.load(.formatDescriptions).first
        XCTAssertEqual(description.map(CMFormatDescriptionGetMediaSubType), kCMVideoCodecType_H264)
        let size = try await track.load(.naturalSize)
        XCTAssertLessThanOrEqual(size.width, 640)

        preference = .original
        await library.refreshSmartDownloads(session: session, recentlyFinishedItemID: first.id)
        XCTAssertEqual(background.requests.map { $0.url?.path }, ["/Items/\(second.id)/Download"])
        XCTAssertEqual(library.items(for: session.accountID).first?.quality, .mobile360p)
        library.cancel("\(session.accountID)|\(second.id)", for: session.accountID)
    }

    @MainActor
    func testRewatchOnlyOffersACompletedSeriesAndStartsFromItsFirstEpisode() async throws {
        let (server, series, episodes) = try await fixture(requireDisposableServer: true)
        let first = try XCTUnwrap(episodes.first { $0.season == 1 && $0.number == 1 })
        let second = try XCTUnwrap(episodes.first { $0.season == 1 && $0.number == 2 })
        let unplayFirst = try server.request(for: .played(first.id, enabled: false))
        let unplaySecond = try server.request(for: .played(second.id, enabled: false))
        var options = RewatchOptions()
        options.movies = false
        options.collections = false
        let rewatch = RewatchClient(server: server)
        do {
            _ = try await server.send(unplaySecond)
            _ = try await server.send(server.request(for: .played(first.id, enabled: true)))
            let unfinished = await rewatch.items(options)
            XCTAssertFalse(unfinished.contains { $0.seriesID == series.id })

            _ = try await server.send(server.request(for: .played(second.id, enabled: true)))
            let finished = await rewatch.items(options)
            XCTAssertEqual(finished.first(where: { $0.seriesID == series.id })?.id, first.id)
        } catch {
            _ = try? await server.send(unplayFirst)
            _ = try? await server.send(unplaySecond)
            throw error
        }
        _ = try await server.send(unplayFirst)
        _ = try await server.send(unplaySecond)
    }

    private func fixture(requireDisposableServer: Bool = false) async throws -> (MediaServer, MediaItem, [SmartDownloadEpisode]) {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_LIVE_JELLYFIN_URL"],
              let seriesName = environment["MOONFIN_LIVE_SMART_SERIES"] else {
            throw XCTSkip("Set MOONFIN_LIVE_SMART_SERIES and the live Jellyfin credentials to run this test.")
        }
        let url = try XCTUnwrap(URL(string: address))
        let user = try XCTUnwrap(environment["MOONFIN_LIVE_JELLYFIN_USER"])
        if requireDisposableServer {
            guard url.scheme == "http", url.host == "127.0.0.1", url.user == nil, url.password == nil,
                  user == "moonfin-test", ["Moonfin Smart Fixture", "Smart Fixture Show"].contains(seriesName) else {
                throw XCTSkip("Playback seeding requires the generated loopback Jellyfin fixture and account.")
            }
        }
        let session = try await MediaServer.signIn(
            baseURL: url, kind: .jellyfin, username: user,
            password: try XCTUnwrap(environment["MOONFIN_LIVE_JELLYFIN_PASSWORD"]),
            deviceID: "smart-download-fixture-\(UUID())"
        )
        let server = MediaServer(session: session)
        let results = try await server.page(.search(seriesName))
        let series = try XCTUnwrap(results.items.first { $0.type == "Series" && $0.name == seriesName })
        let episodes = try await SmartDownloadClient(server: server).episodes(for: series.id)
        return (server, series, episodes)
    }

    @MainActor
    private func waitForDownload(
        _ itemID: String, library: DownloadLibrary, session: ServerSession, series: MediaItem,
        timeout: Duration = .seconds(20)
    ) async throws -> DownloadedMedia {
        let clock = ContinuousClock()
        let deadline = clock.now + timeout
        while clock.now < deadline {
            if let file = library.items(for: session.accountID).first(where: { $0.itemID == itemID }) {
                return file
            }
            if let error = library.smartError(seriesID: series.id, accountID: session.accountID) {
                throw DownloadFailure(description: error)
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw DownloadFailure(description: "Moonfin did not complete the fixture episode download.")
    }

    @MainActor
    private final class RecordingTransport: BackgroundDownloadTransport {
        private(set) var requests: [URLRequest] = []
        func connect(receive: @escaping (BackgroundDownloadEvent) -> Void) {}
        func start(_ request: URLRequest, id: UUID) { requests.append(request) }
        func cancel(_ id: UUID) {}
    }

    private struct DownloadFailure: LocalizedError {
        let description: String
        var errorDescription: String? { description }
    }
}
#endif
