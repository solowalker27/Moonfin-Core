#if os(iOS)
import AVFoundation
import Foundation
import XCTest
@testable import MoonfinNative

final class LiveSmartDownloadsTests: XCTestCase {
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
