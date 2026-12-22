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

    func testJellyfinRepairAddsOnlyKnownExtractableEmbeddedTextFromTheSavedEdition() throws {
        let response = Data(#"""
        {"Id":"movie","Name":"Film","Type":"Movie","MediaSources":[
          {"Id":"primary","MediaStreams":[
            {"Type":"Subtitle","IsExternal":false,"SupportsExternalStream":true,"Index":1,"Codec":"subrip"}]},
          {"Id":"alternate","MediaStreams":[
            {"Type":"Subtitle","IsExternal":true,"Index":2,"Codec":"webvtt"},
            {"Type":"Subtitle","IsExternal":false,"Index":3,"Codec":"subrip"},
            {"Type":"Subtitle","IsExternal":false,"SupportsExternalStream":true,"Index":4,"Codec":"mov_text"},
            {"Type":"Subtitle","IsExternal":false,"SupportsExternalStream":true,"IsTextSubtitleStream":true,"Index":5,"Codec":"pgssub"}]}
        ]}
        """#.utf8)
        let movie = try JSONDecoder().decode(MediaItem.self, from: response)
        XCTAssertEqual(movie.mediaSources?.last?.subtitleStreams?.tracks.map(\.id), [2])
        XCTAssertEqual(OfflineSubtitleSource(movie: movie, sourceID: "alternate")?.tracks.map(\.id), [2])
        XCTAssertEqual(OfflineSubtitleSource(movie: movie, sourceID: "alternate",
                                               includeExtractableEmbeddedText: true)?.tracks.map(\.id), [2, 4])
        XCTAssertEqual(OfflineSubtitleSource(movie: movie, sourceID: nil,
                                               includeExtractableEmbeddedText: true)?.tracks.map(\.id), [])
        XCTAssertNil(OfflineSubtitleSource(movie: movie, sourceID: "removed", includeExtractableEmbeddedText: true))
    }

    func testFailedRepairCanRetryWithoutRewritingAPreservedSidecar() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let kept = OfflineSubtitleRecord(id: 2, title: "Existing text")
        var movie = DownloadedMedia(id: "viewer|movie", title: "Film", fileName: "movie.mp4", accountID: "viewer",
                                    itemID: "movie", mediaType: "Movie")
        movie.mediaSourceID = "exact"
        movie.offlineCaptions = [kept]
        let keptFile = try XCTUnwrap(kept.file(in: folder, beside: movie))
        try captions.write(to: keptFile)
        try Data([1]).write(to: folder.appendingPathComponent(movie.fileName))
        try JSONEncoder().encode([movie]).write(to: folder.appendingPathComponent("index.json"))
        let library = DownloadLibrary(folder: folder)
        await library.restoreOfflineSubtitles(accountID: "another viewer") { _, _ in
            XCTFail("The other viewer must not check this file.")
            return []
        }
        await library.restoreOfflineSubtitles(accountID: "viewer") { _, stored in
            XCTAssertEqual(stored, [2])
            throw URLError(.networkConnectionLost)
        }
        await library.restoreOfflineSubtitles(accountID: "viewer") { item, stored in
            XCTAssertEqual(item.mediaSourceID, "exact")
            XCTAssertEqual(stored, [2])
            return [OfflineSubtitleDownload(id: 4, title: "Recovered text", data: self.captions)]
        }
        let repaired = try XCTUnwrap(library.items(for: "viewer").first)
        XCTAssertEqual(library.offlineSubtitles(for: repaired).map(\.id), [2, 4])
        XCTAssertEqual(try Data(contentsOf: keptFile), captions)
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

    func testExternalPGSRequiresAnExactSavedEditionAndStaysOutOfOnlineTextTracks() throws {
        let response = Data(#"""
        {"Id":"movie","Name":"Film","Type":"Movie","MediaSources":[
          {"Id":"primary","MediaStreams":[
            {"Type":"Subtitle","IsExternal":true,"Index":1,"Codec":"PGSSUB","Language":"ger"}]},
          {"Id":"alternate","MediaStreams":[
            {"Type":"Subtitle","IsExternal":true,"Index":1,"Codec":"pgssub","Language":"eng"},
            {"Type":"Subtitle","IsExternal":false,"Index":2,"Codec":"pgssub","SupportsExternalStream":true,"IsDefault":true,"Language":"jpn"},
            {"Type":"Subtitle","IsExternal":true,"Index":4,"Codec":"subrip","Language":"fre"}]}
        ]}
        """#.utf8)
        let movie = try JSONDecoder().decode(MediaItem.self, from: response)
        let selected = try XCTUnwrap(OfflineSubtitleSource(movie: movie, sourceID: "alternate", includeExternalPGS: true))
        XCTAssertEqual(selected.tracks.map(\.id), [4, 1])
        XCTAssertEqual(selected.tracks.last?.savedFormat, .pgs)
        XCTAssertEqual(selected.tracks.last?.sourceLanguage, "eng")
        XCTAssertEqual(selected.tracks.last?.supportsSecondary, false)
        XCTAssertEqual(movie.mediaSources?.last?.subtitleStreams?.tracks.map(\.id), [4])
        XCTAssertEqual(OfflineSubtitleSource(movie: movie, sourceID: nil, includeExternalPGS: true)?.tracks.map(\.id), [])
        XCTAssertNil(OfflineSubtitleSource(movie: movie, sourceID: "missing", includeExternalPGS: true))
        let repaired = try XCTUnwrap(OfflineSubtitleSource(movie: movie, sourceID: "alternate",
                                                           includeExternalPGS: true, includeEmbeddedPGS: true))
        XCTAssertEqual(repaired.tracks.map(\.id), [4, 1, 2])
        XCTAssertTrue(repaired.tracks.last?.isExtractedEmbeddedPGS == true)
        XCTAssertEqual(repaired.tracks.last?.embeddedPGSMetadata,
                       .init(language: "jpn", isDefault: true, isForced: false))
        XCTAssertFalse(repaired.tracks[1].isExtractedEmbeddedPGS)
        XCTAssertTrue(try XCTUnwrap(OfflineSubtitleSource(movie: movie, sourceID: nil,
                                                          includeEmbeddedPGS: true)).tracks.isEmpty)
    }
}
#endif
