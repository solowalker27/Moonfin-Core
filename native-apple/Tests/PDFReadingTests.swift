#if os(iOS)
import PDFKit
import UIKit
import XCTest
@testable import MoonfinNative

final class PDFReadingTests: XCTestCase {
    // lib/ui/screens/playback/book_reader_screen.dart restores and clamps
    // the selected PDF page if the file changes between reading sessions.
    func testPDFPageRestoresFromTheSharedOfflineBookmarkAndClampsToFile() throws {
        let suite = "moonfin.test.pdf.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = ReaderBookmarkStore(defaults: defaults)
        let key = ReaderBookmarkKey(accountID: "jellyfin-profile", itemID: "short-book")

        var first = PDFPageState(pageCount: 12, bookmark: nil)
        XCTAssertEqual(first.index, 0)
        XCTAssertTrue(first.select(10))
        store.save(first.bookmark, for: key)
        let saved = store.load(for: key)
        XCTAssertEqual(PDFPageState(pageCount: 12, bookmark: saved).index, 10)
        XCTAssertEqual(PDFPageState(pageCount: 6, bookmark: saved).index, 5)
        XCTAssertEqual(PDFPageState(pageCount: 12,
            bookmark: ReaderBookmark(section: "chapter.xhtml", scrollFraction: 0.4)).index, 0)
    }

    func testPDFPageNavigationStopsAtTheDocumentBounds() {
        var state = PDFPageState(pageCount: 3, bookmark: nil)
        XCTAssertFalse(state.select(-1))
        XCTAssertTrue(state.select(3))
        XCTAssertEqual(state.index, 2)
        XCTAssertFalse(state.select(Int.max))
        XCTAssertTrue(state.select(1))
        XCTAssertEqual(state.index, 1)
    }

    @MainActor func testPDFOutlineUsesNestedLabelsAndValidInternalDestinations() throws {
        let data = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 240, height: 300)).pdfData { context in
            for _ in 0..<3 { context.beginPage() }
        }
        let document = try XCTUnwrap(PDFDocument(data: data))
        let root = PDFOutline()
        let opening = PDFOutline()
        opening.label = "Opening"
        opening.destination = PDFDestination(page: try XCTUnwrap(document.page(at: 0)), at: .zero)
        let second = PDFOutline()
        second.label = "Second Part"
        second.destination = PDFDestination(page: try XCTUnwrap(document.page(at: 2)), at: .zero)
        let nonPageAction = PDFOutline()
        nonPageAction.label = "Web link"
        nonPageAction.action = PDFActionURL(url: URL(string: "https://example.invalid/")!)
        opening.insertChild(second, at: 0)
        root.insertChild(opening, at: 0)
        root.insertChild(nonPageAction, at: 1)
        document.outlineRoot = root
        XCTAssertEqual(PDFOutlineEntry.entries(in: document), [
            PDFOutlineEntry(title: "Opening", page: 0, depth: 0),
            PDFOutlineEntry(title: "Second Part", page: 2, depth: 1),
        ])
    }

    func testPDFHeaderIdentifiesGenericDownloadedFiles() {
        XCTAssertTrue(PDFPageState.hasPDFHeader(Data("%PDF-1.7".utf8)))
        XCTAssertFalse(PDFPageState.hasPDFHeader(Data("PK\u{3}\u{4}".utf8)))
        XCTAssertFalse(PDFPageState.hasPDFHeader(Data("%PD".utf8)))
    }
}
#endif
