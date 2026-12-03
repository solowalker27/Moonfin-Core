import XCTest
@testable import MoonfinNative

final class ComicReadingLayoutTests: XCTestCase {
    // lib/ui/screens/playback/book_reader_screen.dart selects spreads only in wide landscape.
    func testTwoPageLayoutAdaptsToWideLandscape() {
        XCTAssertFalse(ComicReadingLayout.twoPage.usesSpreads(width: 600, height: 380))
        XCTAssertFalse(ComicReadingLayout.twoPage.usesSpreads(width: 820, height: 1180))
        XCTAssertTrue(ComicReadingLayout.twoPage.usesSpreads(width: 700, height: 380))
        XCTAssertFalse(ComicReadingLayout.single.usesSpreads(width: 1180, height: 820))
        XCTAssertFalse(ComicReadingLayout.continuous.usesSpreads(width: 1180, height: 820))
    }

    func testSpreadContainsTheCurrentPageInBothReadingDirections() {
        let layout = ComicPageSequence(pageCount: 5, usesSpreads: true)
        XCTAssertEqual(layout.visiblePages(at: 1, rightToLeft: false), [0, 1])
        XCTAssertEqual(layout.visiblePages(at: 1, rightToLeft: true), [1, 0])
        XCTAssertEqual(layout.visiblePages(at: 2, rightToLeft: false), [2, 3])
        XCTAssertEqual(layout.visiblePages(at: 4, rightToLeft: true), [4])
        XCTAssertEqual(layout.visiblePages(at: 5, rightToLeft: false), [])
    }

    func testNavigationAdvancesBySpreadsAndStopsAtTheOddLastPage() {
        let layout = ComicPageSequence(pageCount: 5, usesSpreads: true)
        XCTAssertEqual(layout.page(after: 1, moving: 1), 2)
        XCTAssertEqual(layout.page(after: 3, moving: 1), 4)
        XCTAssertEqual(layout.page(after: 4, moving: -1), 2)
        XCTAssertNil(layout.page(after: 4, moving: 1))
        XCTAssertNil(layout.page(after: 1, moving: -1))
    }

    func testSingleAndContinuousNavigationKeepExactPageSelection() {
        let layout = ComicPageSequence(pageCount: 7, usesSpreads: false)
        XCTAssertEqual(layout.visiblePages(at: 3, rightToLeft: true), [3])
        XCTAssertEqual(layout.page(after: 3, moving: 1), 4)
        XCTAssertEqual(layout.page(after: 3, moving: -1), 2)
        XCTAssertNil(layout.page(after: 0, moving: -1))
        XCTAssertNil(ComicPageSequence(pageCount: 0, usesSpreads: true).page(after: 0, moving: 1))
    }
}
