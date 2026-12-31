#if os(iOS)
import AVFoundation
import Foundation
import XCTest
@testable import MoonfinNative

@MainActor
final class OfflineDownloadEditionTests: XCTestCase {
    func testSeedStockOriginalsForEpisodeDetailsLocalFirst() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_EDITION_URL"], let url = URL(string: address), url.host() == "127.0.0.1",
              environment["MOONFIN_EDITION_NEXT_EPISODE"] != nil else {
            throw XCTSkip("Run with the disposable stock Episode Details fixture.")
        }
        continueAfterFailure = false
        let user = try XCTUnwrap(environment["MOONFIN_EDITION_USER"])
        let password = try XCTUnwrap(environment["MOONFIN_EDITION_PASSWORD"])
        let current = try XCTUnwrap(environment["MOONFIN_EDITION_DOWNLOADED_ITEM"] ?? environment["MOONFIN_EDITION_ITEM"])
        let sibling = try XCTUnwrap(environment["MOONFIN_EDITION_SAVED_SIBLING"] ?? environment["MOONFIN_EDITION_SAVED_LATER"])
        let caption = try XCTUnwrap(environment["MOONFIN_EDITION_LOCAL_TEXT"].flatMap(Int.init))
        let session = try await MediaServer.signIn(baseURL: url, kind: .jellyfin, username: user,
                                                   password: password, deviceID: "episode-details-local-first-seed")
        XCTAssertEqual(session.userID, environment["MOONFIN_EDITION_OWNER"])
        let server = MediaServer(session: session)
        let library = DownloadLibrary.production
        for identity in [current, sibling] {
            let episode = try await server.item(identity)
            XCTAssertEqual(episode.mediaSources?.count, 1)
            let edition = try XCTUnwrap(episode.mediaSources?.first)
            XCTAssertEqual(edition.id, identity)
            XCTAssertEqual(edition.container, "mp4")
            XCTAssertEqual(episode.type, "Episode")
            let request = try server.downloadRequest(for: identity, mediaSourceID: edition.id)
            library.download(itemID: identity, title: episode.name, accountID: session.accountID, request: request,
                             runtimeTicks: edition.runtimeTicks ?? episode.runtimeTicks, mediaType: episode.type,
                             seriesID: episode.seriesID, episodeMetadata: DownloadEpisodeMetadata(episode),
                             mediaSourceID: edition.id, quality: .original, useBackgroundTransfer: false)
            let deadline = ContinuousClock.now + .seconds(30)
            while !library.items(for: session.accountID).contains(where: { $0.itemID == identity }),
                  library.error == nil, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(100))
            }
            let saved = try XCTUnwrap(library.items(for: session.accountID).first { $0.itemID == identity },
                                      library.error ?? "The owner’s exact Episode Original must finish.")
            let playable = try await AVURLAsset(url: library.file(for: saved)).load(.isPlayable)
            XCTAssertTrue(playable)
            XCTAssertEqual(saved.mediaSourceID, identity)
            XCTAssertEqual(saved.episodeMetadata?.seasonID, episode.seasonID)
        }
        await library.restoreOfflineSubtitles(session: session)
        let saved = try XCTUnwrap(library.items(for: session.accountID).first { $0.itemID == current })
        let sidecar = try XCTUnwrap(library.offlineSubtitles(for: saved).first { $0.id == caption }?.localFile)
        let cues = try PlaybackSubtitleCues.readable(Data(contentsOf: sidecar))
        if environment["MOONFIN_EDITION_OFFLINE_SECONDARY"] != nil {
            let source = try await server.item(current)
            let expected = try XCTUnwrap(source.mediaSources?.first?.subtitleStreams?.tracks)
            let cached = library.offlineSubtitles(for: saved)
            XCTAssertEqual(cached.count, 3)
            XCTAssertEqual(Set(cached.map(\.id)), Set(expected.map(\.id)))
            XCTAssertTrue(cached.allSatisfy { $0.localFile?.isFileURL == true })
            for track in expected {
                let local = try XCTUnwrap(cached.first { $0.id == track.id })
                XCTAssertEqual(local.secondaryRestoreMetadata, track.secondaryRestoreMetadata)
                XCTAssertNotNil(local.secondaryRestoreMetadata)
            }
            let decoy = try XCTUnwrap(library.items(for: session.accountID).first { $0.itemID == sibling })
            let siblingSource = try await server.item(sibling)
            let decoyTracks = try XCTUnwrap(siblingSource.mediaSources?.first?.subtitleStreams?.tracks)
            let decoyCaches = library.offlineSubtitles(for: decoy)
            let sameIndexFrench = try XCTUnwrap(decoyCaches.first { $0.id == caption })
            XCTAssertEqual(sameIndexFrench.secondaryRestoreMetadata, cached.first { $0.id == caption }?.secondaryRestoreMetadata)
            let authoredSpanish = try XCTUnwrap(decoyTracks.first { $0.sourceLanguage == "spa" })
            let legacy = try XCTUnwrap(decoyCaches.first { $0.id == authoredSpanish.id })
            XCTAssertNil(legacy.secondaryRestoreMetadata, "The redirected sidecar can only be used manually.")
            let legacyFile = try XCTUnwrap(legacy.localFile)
            XCTAssertEqual(try PlaybackSubtitleCues.readable(Data(contentsOf: legacyFile)).text(at: 13), "Spanish for \(decoy.title)")
            XCTAssertEqual(cues.text(at: 13), "French for \(saved.title)")
        } else {
            XCTAssertEqual(cues.text(at: 13), "Caption for \(saved.title)")
        }
        library.savePosition(130_000_000, for: saved)
        XCTAssertEqual(library.items(for: session.accountID).first { $0.itemID == current }?.resumeTicks, 130_000_000)
    }

    func testSeedStockOriginalForMovieDetailsLocalFirst() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_EDITION_URL"], let url = URL(string: address), url.host() == "127.0.0.1",
              environment["MOONFIN_EDITION_LOCAL_KEY"] != nil else {
            throw XCTSkip("Run with the disposable stock Movie Details fixture.")
        }
        continueAfterFailure = false
        let user = try XCTUnwrap(environment["MOONFIN_EDITION_USER"])
        let password = try XCTUnwrap(environment["MOONFIN_EDITION_PASSWORD"])
        let itemID = try XCTUnwrap(environment["MOONFIN_EDITION_ITEM"])
        let sourceID = try XCTUnwrap(environment["MOONFIN_EDITION_SOURCE"])
        let caption = try XCTUnwrap(environment["MOONFIN_EDITION_LOCAL_TEXT"].flatMap(Int.init))
        let session = try await MediaServer.signIn(baseURL: url, kind: .jellyfin, username: user,
                                                   password: password, deviceID: "movie-details-local-first-seed")
        XCTAssertEqual(session.userID, environment["MOONFIN_EDITION_OWNER"])
        let server = MediaServer(session: session)
        let movie = try await server.item(itemID)
        let edition = try XCTUnwrap(movie.mediaSources?.first { $0.id == sourceID })
        XCTAssertEqual(edition.container, "mp4")
        XCTAssertNotEqual(sourceID, itemID)
        let library = DownloadLibrary.production
        let request = try server.downloadRequest(for: itemID, mediaSourceID: sourceID, downloadFileItemID: sourceID)
        library.download(itemID: itemID, title: movie.name, accountID: session.accountID, request: request,
                         runtimeTicks: edition.runtimeTicks ?? movie.runtimeTicks, mediaType: movie.type,
                         mediaSourceID: sourceID, quality: .original, useBackgroundTransfer: false)
        let deadline = ContinuousClock.now + .seconds(30)
        while library.items(for: session.accountID).isEmpty, library.error == nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(100))
        }
        let copy = try XCTUnwrap(library.items(for: session.accountID).first, library.error ?? "The exact Original must finish.")
        let playable = try await AVURLAsset(url: library.file(for: copy)).load(.isPlayable)
        XCTAssertTrue(playable)
        XCTAssertEqual(copy.itemID, itemID)
        XCTAssertEqual(copy.mediaSourceID, sourceID)
        await library.restoreOfflineSubtitles(session: session)
        let saved = try XCTUnwrap(library.items(for: session.accountID).first)
        let file = try XCTUnwrap(library.offlineSubtitles(for: saved).first { $0.id == caption }?.localFile)
        let cues = try PlaybackSubtitleCues.readable(Data(contentsOf: file))
        XCTAssertEqual(cues.text(at: 3), "Z Alternate caption")
        library.savePosition(30_000_000, for: saved)
        XCTAssertEqual(library.items(for: session.accountID).first?.resumeTicks, 30_000_000)
    }

    // Translated from test/util/download_media_source_test.dart.
    func testJellyfinExplicitAlternateUsesItsOwnItemAndKeepsTheSelectedSource() throws {
        let server = makeServer(.jellyfin)
        var movie = try decode(#"""
        {"Id":"jf1080","Name":"Version Test","Type":"Movie","MediaSources":[
          {"Id":"jf1080","Container":"mp4","Size":55122},
          {"Id":"jf720","Container":"webm","Size":7785066}
        ]}
        """#)
        movie.preferredMediaSourceID = "jf720"
        let edition = OfflineDownloadEdition(item: movie)
        XCTAssertEqual(edition.mediaSourceID, "jf720")
        XCTAssertEqual(edition.fileItemID, "jf720")
        XCTAssertEqual(movie.id, "jf1080")
        XCTAssertEqual(movie.mediaSources?.map(\.id), ["jf1080", "jf720"])

        let request = try original(server, movie, edition)
        XCTAssertEqual(request.url?.path, "/media/Items/jf720/Download")
        XCTAssertEqual(query(in: request), [URLQueryItem(name: "MediaSourceId", value: "jf720")])
        XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.contains("fixture-viewer-token") == true)
        XCTAssertFalse(request.url?.absoluteString.contains("fixture-viewer-token") ?? true)
        XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "*/*")
    }

    func testEmbyUsesItsItemIDWithTheProviderSourceIDAndPreservesTranscoding() throws {
        let server = makeServer(.emby)
        var movie = try decode(#"""
        {"Id":"23","Name":"Version Test","Type":"Movie","MediaSources":[
          {"Id":"mediasource_24","ItemId":24,"Container":"webm","Size":7785066},
          {"Id":"mediasource_23","ItemId":"23","Container":"mp4","Size":55122}
        ]}
        """#)
        let automatic = OfflineDownloadEdition(item: movie)
        XCTAssertEqual(automatic.fileItemID, "24")
        let request = try original(server, movie, automatic)
        XCTAssertEqual(request.url?.path, "/media/Items/24/Download")
        XCTAssertEqual(query(in: request), [URLQueryItem(name: "MediaSourceId", value: "mediasource_24")])

        movie.preferredMediaSourceID = "mediasource_23"
        let primary = OfflineDownloadEdition(item: movie)
        let explicit = try original(server, movie, primary)
        XCTAssertEqual(explicit.url?.path, "/media/Items/23/Download")
        XCTAssertEqual(query(in: explicit), [URLQueryItem(name: "MediaSourceId", value: "mediasource_23")])
        let transcoded = try server.downloadRequest(for: movie.id, mediaSourceID: automatic.mediaSourceID,
                                                   quality: .mobile360p, downloadFileItemID: automatic.fileItemID)
        XCTAssertEqual(transcoded.url?.path, "/media/Videos/23/stream.mp4")
        XCTAssertTrue(query(in: transcoded).contains(URLQueryItem(name: "MediaSourceId", value: "mediasource_24")))
    }

    func testOneSourceAndMissingMetadataKeepTheOriginalCatalogRoute() throws {
        let server = makeServer(.emby)
        var single = try decode(#"""
        {"Id":"23","Name":"Single","Type":"Movie","MediaSources":[{"Id":"mediasource_99","ItemId":"99"}]}
        """#)
        single.preferredMediaSourceID = "mediasource_99"
        let singleEdition = OfflineDownloadEdition(item: single)
        XCTAssertEqual(try original(server, single, singleEdition).url?.path, "/media/Items/23/Download")
        XCTAssertEqual(singleEdition.mediaSourceID, "mediasource_99")
        let bare = try decode(#"{"Id":"bare","Name":"Bare","Type":"Movie"}"#)
        let bareEdition = OfflineDownloadEdition(item: bare)
        XCTAssertEqual(try original(server, bare, bareEdition).url?.path, "/media/Items/bare/Download")
        XCTAssertNil(bareEdition.mediaSourceID)
    }

    func testMissingSelectionUsesTheFirstVersionAndNeverUsesSelectionAsAPath() throws {
        let server = makeServer(.jellyfin)
        var title = try decode(#"""
        {"Id":"primary","Name":"Versions","Type":"Movie","MediaSources":[{"Id":"primary"},{"Id":"alternate"}]}
        """#)
        title.preferredMediaSourceID = "stale"
        let edition = OfflineDownloadEdition(item: title)
        XCTAssertEqual(try original(server, title, edition).url?.path, "/media/Items/primary/Download")
        XCTAssertEqual(edition.mediaSourceID, "primary")
        XCTAssertThrowsError(try server.downloadRequest(for: title.id, mediaSourceID: "alternate", downloadFileItemID: ".."))
    }

    func testRecoveredRetryUsesTheSameAlternateAndKeepsCatalogOwnership() throws {
        let server = makeServer(.emby)
        let account = server.session.accountID
        let folder = FileManager.default.temporaryDirectory.appending(component: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: folder) }
        let background = Transport()
        let retained = DownloadLibrary(folder: folder, background: background)
        let request = try server.downloadRequest(for: "23", mediaSourceID: "mediasource_24", downloadFileItemID: "24")
        retained.download(itemID: "23", title: "Version Test", accountID: account, request: request, runtimeTicks: nil,
                          mediaType: "Movie", mediaSourceID: "mediasource_24", estimatedBytes: 12, downloadFileItemID: "24")
        let attempt = try XCTUnwrap(background.started.first)

        let replacement = Transport()
        let recovered = DownloadLibrary(folder: folder, background: replacement)
        replacement.receive?(.recovered(Set([attempt.id])))
        replacement.receive?(.failed(attempt.id, URLError(.networkConnectionLost)))
        let failure = try XCTUnwrap(recovered.failed(for: account).first)
        XCTAssertEqual(failure.itemID, "23")
        XCTAssertEqual(failure.mediaSourceID, "mediasource_24")
        XCTAssertEqual(failure.estimatedBytes, 12)
        XCTAssertTrue(recovered.failed(for: "other").isEmpty)
        recovered.retry(failure.id, accountID: "other", session: server.session)
        XCTAssertTrue(replacement.started.isEmpty)
        recovered.retry(failure.id, accountID: account, session: server.session)
        let retry = try XCTUnwrap(replacement.started.first)
        XCTAssertEqual(retry.request.url?.path, "/media/Items/24/Download")
        XCTAssertEqual(query(in: retry.request), [URLQueryItem(name: "MediaSourceId", value: "mediasource_24")])
        XCTAssertEqual(recovered.transferIDs(for: account), ["\(account)|23"])
    }

    private func decode(_ json: String) throws -> MediaItem {
        try JSONDecoder().decode(MediaItem.self, from: Data(json.utf8))
    }

    private func original(_ server: MediaServer, _ movie: MediaItem, _ edition: OfflineDownloadEdition) throws -> URLRequest {
        try server.downloadRequest(for: movie.id, mediaSourceID: edition.mediaSourceID, downloadFileItemID: edition.fileItemID)
    }

    private func query(in request: URLRequest) -> [URLQueryItem] {
        request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems } ?? []
    }

    private func makeServer(_ kind: ServerKind) -> MediaServer {
        MediaServer(session: ServerSession(baseURL: URL(string: "https://example.test/media")!, serverName: "Fixture",
                                           kind: kind, userID: "viewer", userName: "Viewer", token: "fixture-viewer-token",
                                           deviceID: "phone"))
    }

    private final class Transport: BackgroundDownloadTransport {
        var receive: ((BackgroundDownloadEvent) -> Void)?
        var started: [(id: UUID, request: URLRequest)] = []
        func connect(receive: @escaping (BackgroundDownloadEvent) -> Void) { self.receive = receive }
        func start(_ request: URLRequest, id: UUID) { started.append((id, request)) }
        func cancel(_ id: UUID) {}
    }
}
#endif
