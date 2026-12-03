#if os(iOS)
import Foundation
import XCTest
@testable import MoonfinNative

@MainActor
final class OfflineSubtitleTests: XCTestCase {
    private let captions = Data(#"{"TrackEvents":[{"StartPositionTicks":10000000,"EndPositionTicks":40000000,"Text":"Offline caption"}]}"#.utf8)

    // test/offline/download_subtitle_repair_test.dart
    func testRepairsMissingCaptionsAndKeepsSavedFilesAcrossLaunches() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let movie = DownloadedMedia(id: "home|movie", title: "Film", fileName: "movie.mp4", accountID: "home",
                                    itemID: "movie", mediaType: "Movie")
        try Data([1]).write(to: folder.appendingPathComponent(movie.fileName))
        try JSONEncoder().encode([movie]).write(to: folder.appendingPathComponent("index.json"))
        let library = DownloadLibrary(folder: folder)
        await library.restoreOfflineSubtitles(accountID: "home") { item, stored in
            XCTAssertEqual(item.id, movie.id)
            XCTAssertTrue(stored.isEmpty)
            return [OfflineSubtitleDownload(id: 2, title: "English", data: self.captions)]
        }
        await library.restoreOfflineSubtitles(accountID: "home") { _, _ in
            XCTFail("Checked the same download twice during one run")
            return []
        }
        let reopened = DownloadLibrary(folder: folder)
        let item = try XCTUnwrap(reopened.items(for: "home").first)
        let previouslyStored = try XCTUnwrap(reopened.offlineSubtitles(for: item).first?.localFile)
        await reopened.restoreOfflineSubtitles(accountID: "home") { _, stored in
            XCTAssertEqual(stored, Set([2]))
            return [
                OfflineSubtitleDownload(id: 2, title: "Replacement", data: Data([0])),
                OfflineSubtitleDownload(id: 4, title: "Spanish", data: self.captions)
            ]
        }
        let repaired = try XCTUnwrap(reopened.items(for: "home").first)
        XCTAssertEqual(reopened.offlineSubtitles(for: repaired).map(\.title), ["English", "Spanish"])
        XCTAssertEqual(try Data(contentsOf: previouslyStored), captions)
        reopened.remove(repaired)
        XCTAssertFalse(FileManager.default.fileExists(atPath: previouslyStored.path))
    }

    func testSelectedMediaVersionSuppliesOnlyItsTextSidecars() throws {
        let response = Data(#"""
        {"Id":"movie","Name":"Film","Type":"Movie","MediaSources":[
          {"Id":"cut","MediaStreams":[
            {"Type":"Subtitle","IsExternal":true,"Index":2,"Codec":"subrip","DisplayTitle":"English"},
            {"Type":"Subtitle","IsExternal":true,"Index":3,"Codec":"pgssub"}]},
          {"Id":"extended","MediaStreams":[
            {"Type":"Subtitle","IsExternal":true,"Index":4,"Codec":"webvtt","DisplayTitle":"French"},
            {"Type":"Subtitle","IsExternal":false,"Index":5,"Codec":"subrip"}]}
        ]}
        """#.utf8)
        let movie = try JSONDecoder().decode(MediaItem.self, from: response)
        XCTAssertEqual(OfflineSubtitleSource(movie: movie, sourceID: "extended")?.tracks.map(\.id), [4])
        XCTAssertEqual(OfflineSubtitleSource(movie: movie, sourceID: nil)?.tracks.map(\.id), [2])
        XCTAssertNil(OfflineSubtitleSource(movie: movie, sourceID: "removed"))
    }
}
#endif
