import Foundation
import XCTest
@testable import MoonfinNative

final class ReaderSavedPlacesTests: XCTestCase {
    // Flutter's reader saves one bookmark per chapter or page and presents
    // entries in reading order in the Contents hub.
    func testOneBookmarkPerSectionAndReadingOrderSurviveAnotherStoreInstance() throws {
        let suite = "moonfin.test.reader.saved.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = ReaderSavedPlaceStore(defaults: defaults)
        let key = ReaderBookmarkKey(accountID: "profile", itemID: "epub")
        let second = ReaderSavedPlace(section: "two.xhtml", title: "Second Chapter", index: 1, offset: 0.53)
        let first = ReaderSavedPlace(section: "one.xhtml", title: "First Chapter", index: 0, offset: 0.36)
        XCTAssertTrue(store.add(second, for: key))
        XCTAssertTrue(store.add(first, for: key))
        XCTAssertFalse(store.add(ReaderSavedPlace(section: "two.xhtml", title: "Second Chapter", index: 1, offset: 0.91), for: key))
        XCTAssertEqual(ReaderSavedPlaceStore(defaults: defaults).load(for: key), [first, second])
    }

    func testRemovingAPlaceLeavesOtherBooksAccountsAndAutomaticResumeIntact() throws {
        let suite = "moonfin.test.reader.saved.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = ReaderSavedPlaceStore(defaults: defaults)
        let resume = ReaderBookmarkStore(defaults: defaults)
        let first = ReaderBookmarkKey(accountID: "first", itemID: "book")
        let second = ReaderBookmarkKey(accountID: "second", itemID: "book")
        let otherBook = ReaderBookmarkKey(accountID: "first", itemID: "another")
        let place = ReaderSavedPlace(section: "pdf-page:1", title: "Page 2", index: 1, offset: 0)
        let resumePlace = ReaderBookmark(section: "pdf-page:2", scrollFraction: 0)
        resume.save(resumePlace, for: first)
        for key in [first, second, otherBook] { XCTAssertTrue(store.add(place, for: key)) }
        store.remove(section: place.section, for: first)
        XCTAssertTrue(store.load(for: first).isEmpty)
        XCTAssertEqual(store.load(for: second), [place])
        XCTAssertEqual(store.load(for: otherBook), [place])
        XCTAssertEqual(resume.load(for: first), resumePlace)
    }
}
