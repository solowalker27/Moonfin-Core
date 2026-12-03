import Foundation
import XCTest
@testable import MoonfinNative

final class ReaderHighlightTests: XCTestCase {
    // Flutter collapses selection whitespace, limits the displayed snippet,
    // and suppresses duplicate text only within the same chapter.
    func testHighlightNormalizesSelectionAndLimitsUnicodeSafely() {
        XCTAssertEqual(ReaderHighlight.snippet(from: "\n Chapter\tone  quote \u{00A0}"), "Chapter one quote")
        XCTAssertNil(ReaderHighlight.snippet(from: " \t\n"))
        let family = "👨‍👩‍👧‍👦"
        let long = String(repeating: family, count: 300)
        let snippet = ReaderHighlight.snippet(from: long)
        XCTAssertEqual(snippet?.count, 281)
        XCTAssertEqual(snippet?.dropLast(), String(repeating: family, count: 280)[...])
        XCTAssertEqual(snippet?.last, "…")
    }

    func testHighlightsAreNewestFirstAndScopedToTheBookAndChapter() throws {
        let suite = "moonfin.test.reader.highlights.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = ReaderHighlightStore(defaults: defaults)
        let key = ReaderBookmarkKey(accountID: "private", itemID: "book")
        let otherProfile = ReaderBookmarkKey(accountID: "another", itemID: "book")

        XCTAssertTrue(store.add(selection: "A quote", chapter: "one.xhtml", for: key))
        XCTAssertFalse(store.add(selection: " A\nquote ", chapter: "one.xhtml", for: key))
        XCTAssertTrue(store.add(selection: "A quote", chapter: "two.xhtml", for: key))
        XCTAssertFalse(store.add(selection: "  ", chapter: "two.xhtml", for: key))
        XCTAssertEqual(store.load(for: key).map(\.chapter), ["two.xhtml", "one.xhtml"])
        XCTAssertTrue(store.load(for: otherProfile).isEmpty)
        let entry = try XCTUnwrap(store.load(for: key).first)
        store.remove(id: entry.id, for: key)
        XCTAssertEqual(ReaderHighlightStore(defaults: defaults).load(for: key).map(\.chapter), ["one.xhtml"])
    }
}
