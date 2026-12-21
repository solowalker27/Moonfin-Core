#if os(iOS)
import Foundation
import XCTest
@testable import MoonfinNative

@MainActor
final class DownloadedFileInfoTests: XCTestCase {
    func testSavedEpisodeOverviewRoundTripsAndLegacyMetadataStillDecodes() throws {
        let previous = Data(#"{"productionYear":2025,"officialRating":"TV-PG"}"#.utf8)
        let legacy = try JSONDecoder().decode(DownloadPresentationMetadata.self, from: previous)
        XCTAssertEqual(legacy.productionYear, 2025)
        XCTAssertEqual(legacy.officialRating, "TV-PG")
        XCTAssertNil(legacy.overview)

        let metadata = try XCTUnwrap(DownloadPresentationMetadata(productionYear: nil, officialRating: nil,
                                                                  overview: "  The saved episode’s own overview.  "))
        let decoded = try JSONDecoder().decode(DownloadPresentationMetadata.self, from: JSONEncoder().encode(metadata))
        XCTAssertEqual(decoded.overview, "The saved episode’s own overview.")
    }

    // test/ui/screens/downloads/downloads_home_test.dart
    func testCompletedRowsShowSavedYearRatingTypeAndYearOnGroupedShows() throws {
        let media = try JSONDecoder().decode(MediaItem.self, from: Data(#"""
          {"Id":"film","Name":"The Movie","Type":"Movie","ProductionYear":2022,"OfficialRating":" PG "}
          """#.utf8))
        let info = try XCTUnwrap(DownloadPresentationMetadata(productionYear: media.productionYear,
                                                              officialRating: media.officialRating))
        let movie = DownloadedMedia(id: "film", title: media.name, fileName: "film.mp4", mediaType: "Movie",
                                    presentationMetadata: info)
        XCTAssertEqual(movie.savedSubtitle(showSeriesName: true), "2022 • PG • Movie")

        let episodes = [
            DownloadedMedia(id: "later", title: "Later", fileName: "later.mp4", mediaType: "Episode", seriesID: "show",
                            episodeMetadata: .init(seriesName: "The Show", season: 1, episode: 2)),
            DownloadedMedia(id: "pilot", title: "Pilot", fileName: "pilot.mp4", mediaType: "Episode", seriesID: "show",
                            episodeMetadata: .init(seriesName: "The Show", season: 1, episode: 1),
                            presentationMetadata: info),
        ]
        let series = try XCTUnwrap(DownloadCatalog(items: episodes).series.first)
        XCTAssertEqual(series.savedSubtitle, "2022 • 2 episodes")
        XCTAssertEqual(DownloadCatalog.Row.series(series).totalBytes(sizesByID: ["later": 20, "pilot": 30]), 50)
        XCTAssertEqual(DownloadCatalog.Row.item(movie).totalBytes(sizesByID: [:]), 0)
    }

    func testOlderFilesAndIncompleteEpisodeNumbersStillShowOfflineInformation() throws {
        let movie = try JSONDecoder().decode(DownloadedMedia.self, from: Data(#"""
            {"id":"old","title":"Old movie","fileName":"old.mp4","mediaType":"Movie"}
            """#.utf8))
        XCTAssertNil(movie.presentationMetadata)
        XCTAssertEqual(movie.savedSubtitle(showSeriesName: true), "Movie")

        let episode = try JSONDecoder().decode(DownloadedMedia.self, from: Data(#"""
            {"id":"old-episode","title":"Old episode","fileName":"episode.mp4","mediaType":"Episode",
             "episodeMetadata":{"seriesName":"The Show","episode":4}}
            """#.utf8))
        XCTAssertEqual(episode.savedSubtitle(showSeriesName: true), "The Show • E4")
        XCTAssertEqual(episode.savedSubtitle(showSeriesName: false), "E4 • Original")

        let converted = DownloadedMedia(
            id: "episode", title: "Special", fileName: "special.mp4", mediaType: "Episode",
            episodeMetadata: .init(seriesName: "The Show", season: 0, episode: nil), quality: .medium720p
        )
        XCTAssertEqual(converted.savedSubtitle(showSeriesName: false), "S0 • Medium (720p)")
        XCTAssertEqual(DownloadCatalog.Series(id: "show", title: "The Show", episodes: [converted]).savedSubtitle,
                       "1 episode")

        let smart = try JSONDecoder().decode(SmartDownloadEpisode.self, from: Data(#"""
            {"Id":"smart","Name":"Pilot","ProductionYear":2019,"OfficialRating":"TV-PG"}
            """#.utf8))
        XCTAssertEqual(smart.presentationMetadata?.productionYear, 2019)
        XCTAssertEqual(smart.presentationMetadata?.officialRating, "TV-PG")
    }

    func testPresentationMetadataSurvivesBackgroundRecoveryAndFailedRetry() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let info = try XCTUnwrap(DownloadPresentationMetadata(productionYear: 2025, officialRating: "PG"))
        let transport = Transport()
        let first = DownloadLibrary(folder: folder, background: transport)
        first.download(itemID: "film", title: "Movie", accountID: "viewer",
                       request: URLRequest(url: URL(string: "https://example.test/Items/film/Download")!),
                       runtimeTicks: nil, mediaType: "Movie", presentationMetadata: info)
        let attempt = try XCTUnwrap(transport.started)

        let restoredTransport = Transport()
        let restored = DownloadLibrary(folder: folder, background: restoredTransport)
        restoredTransport.emit(.recovered([attempt]))
        restoredTransport.emit(.failed(attempt, URLError(.cannotConnectToHost)))
        let failed = try XCTUnwrap(restored.failed(for: "viewer").first)
        XCTAssertEqual(failed.presentationMetadata, info)

        let retried = DownloadLibrary(folder: folder)
        XCTAssertEqual(retried.failed(for: "viewer").first?.presentationMetadata, info)
        let source = folder.appendingPathComponent("incoming.mp4")
        try Data([1, 2, 3]).write(to: source)
        retried.retry(failed.id, accountID: "viewer", session: nil, localSource: source)
        for _ in 0..<100 where !retried.transfers.isEmpty {
            try await Task.sleep(for: .milliseconds(20))
        }

        let reopened = DownloadLibrary(folder: folder)
        let saved = try XCTUnwrap(reopened.items(for: "viewer").first)
        XCTAssertEqual(saved.presentationMetadata, info)
        XCTAssertEqual(saved.savedSubtitle(showSeriesName: true), "2025 • PG • Movie")
        XCTAssertTrue(reopened.failed(for: "viewer").isEmpty)
    }

    private final class Transport: BackgroundDownloadTransport {
        private var receive: ((BackgroundDownloadEvent) -> Void)?
        private(set) var started: UUID?

        func connect(receive: @escaping (BackgroundDownloadEvent) -> Void) { self.receive = receive }
        func start(_ request: URLRequest, id: UUID) { started = id }
        func cancel(_ id: UUID) {}
        func emit(_ event: BackgroundDownloadEvent) { receive?(event) }
    }
}
#endif
