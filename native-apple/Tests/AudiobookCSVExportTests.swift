import Foundation
import XCTest
@testable import MoonfinNative
#if os(iOS)
import CoreTransferable
import UniformTypeIdentifiers
#endif

final class AudiobookCSVExportTests: XCTestCase {
    func testCombinedCSVUsesFlutterColumnsOrderingAndContentRules() {
        let chapters = [
            PlaybackChapter(title: "Prologue", start: 0),
            PlaybackChapter(title: "Middle", start: 62.456),
        ]
        let bookmarks = [
            AudiobookBookmark(positionMs: 62_456, label: "Keep going", createdAt: .distantPast),
            AudiobookBookmark(positionMs: 0, label: "Start", createdAt: .distantPast),
        ]
        let notes = [
            AudiobookNote(id: "end", positionMs: 3_662_987, body: "End", updatedAt: .distantPast),
            AudiobookNote(id: "middle", positionMs: 62_456, body: "Thought", updatedAt: .distantPast),
        ]
        let export = AudiobookCSVExport(scope: .all, title: "The Train", chapters: chapters, bookmarks: bookmarks, notes: notes)
        XCTAssertEqual(String(decoding: export.data, as: UTF8.self), [
            "Timestamp,Type,Content",
            "0:00,Chapter,",
            "0:00,Bookmark,",
            "1:02,Chapter,",
            "1:02,Bookmark,",
            "1:02,Note,Thought",
            "1:01:02,Note,End",
            "",
        ].joined(separator: "\n"))
    }

    func testFilteredExportsEscapeQuotesCommasAndBothKindsOfLineBreaks() {
        let bookmark = AudiobookBookmark(positionMs: 500, label: "Marker", createdAt: .distantPast)
        let notes = [
            AudiobookNote(id: "quotes", positionMs: 1_000, body: "A, \"quoted\" note\nsecond line\rthird line", updatedAt: .distantPast),
            AudiobookNote(id: "formula", positionMs: 2_000, body: "  =1+2", updatedAt: .distantPast),
            AudiobookNote(id: "normal", positionMs: 3_000, body: "A line of prose", updatedAt: .distantPast),
        ]
        let bookmarks = AudiobookCSVExport(scope: .bookmarks, title: "Book", chapters: [], bookmarks: [bookmark], notes: notes)
        let onlyNotes = AudiobookCSVExport(scope: .notes, title: "Book", chapters: [], bookmarks: [bookmark], notes: notes)
        XCTAssertEqual(String(decoding: bookmarks.data, as: UTF8.self), "Timestamp,Type,Content\n0:00,Bookmark,\n")
        XCTAssertEqual(String(decoding: onlyNotes.data, as: UTF8.self),
            "Timestamp,Type,Content\n0:01,Note,\"A, \"\"quoted\"\" note\nsecond line\rthird line\"\n0:02,Note,'  =1+2\n0:03,Note,A line of prose\n")
    }

    func testNamesUseFlutterScopeTimestampAndSafeTitle() {
        let timestamp = Date(timeIntervalSince1970: 0)
        let utc = TimeZone(secondsFromGMT: 0)!
        let named = AudiobookCSVExport(scope: .notes, title: "The Train: Part-2/3?", chapters: [], bookmarks: [], notes: [],
                                       timestamp: timestamp, timeZone: utc)
        XCTAssertEqual(named.filename, "The_Train_Part-23_notes_1970-01-01T00-00-00.csv")
        let unsafe = AudiobookCSVExport(scope: .bookmarks, title: "/.../", chapters: [], bookmarks: [], notes: [],
                                        timestamp: timestamp, timeZone: utc)
        XCTAssertEqual(unsafe.filename, "audiobook_bookmarks_1970-01-01T00-00-00.csv")
        XCTAssertEqual(unsafe.data, Data("Timestamp,Type,Content\n".utf8))
    }

    #if os(iOS)
    func testTransferableExportsNativeCSVFileBytes() async throws {
        let export = AudiobookCSVExport(scope: .all, title: "Book", chapters: [], bookmarks: [], notes: [])
        let data = try await export.exported(as: .commaSeparatedText)
        XCTAssertEqual(data, export.data)
    }
    #endif
}
