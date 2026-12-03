#if os(iOS)
import Foundation
import XCTest
@testable import MoonfinNative

@MainActor
final class DownloadedBookTests: XCTestCase {
    // Flutter's offline download catalog keeps reading entries distinct from playback.
    func testDownloadedBookKeepsItsFormatAndBookmarkIdentity() throws {
        let saved = DownloadedMedia(id: "account|item", title: "Novel", fileName: "uuid.epub", accountID: "account",
                                    itemID: "item", mediaType: "Book")
        XCTAssertTrue(saved.isBook)
        XCTAssertEqual(saved.readerBookmarkKey(accountID: "fallback"),
                       ReaderBookmarkKey(accountID: "account", itemID: "item"))

        let legacy = DownloadedMedia(id: "legacy", title: "Issue", fileName: "uuid.cbz", mediaType: "Book")
        XCTAssertEqual(legacy.readerBookmarkKey(accountID: "fallback"),
                       ReaderBookmarkKey(accountID: "fallback", itemID: "legacy"))
    }

    func testVideoProgressRefreshSkipsBooksAndRetainsReadingState() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let entries = [
            DownloadedMedia(id: "account|item", title: "Novel", fileName: "uuid.epub", accountID: "account",
                            itemID: "item", mediaType: "Book"),
            DownloadedMedia(id: "account|movie", title: "Film", fileName: "uuid.mp4", accountID: "account",
                            itemID: "movie", mediaType: "Movie")
        ]
        for record in entries {
            try Data([1]).write(to: folder.appendingPathComponent(record.fileName))
        }
        try JSONEncoder().encode(entries).write(to: folder.appendingPathComponent("index.json"))
        let library = DownloadLibrary(folder: folder)
        var fetched: [String] = []
        await library.refreshOfflinePlaybackProgress(accountID: "account") { item in
            fetched.append(item)
            return nil
        }
        XCTAssertEqual(fetched, ["movie"])
        XCTAssertEqual(library.items(for: "account").map(\.id), ["account|item", "account|movie"])
    }
}
#endif
