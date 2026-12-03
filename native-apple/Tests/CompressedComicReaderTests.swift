import Foundation
import ImageIO
import XCTest
@testable import MoonfinNative

final class CompressedComicReaderTests: XCTestCase {
    func testRAR4RAR5AndSevenZipUseComicOrderingAndMetadata() throws {
        for sample in ["rar4", "rar5", "sevenZip"] {
            let data = try fixture(sample)
            XCTAssertTrue(ReaderCompressedComicArchive.recognizes(data.prefix(8)), sample)
            let book = try ReaderPublication(data: data)
            XCTAssertEqual(book.format, .comic, sample)
            XCTAssertEqual(book.sections.map(\.path), ["page2.png", "page10.png"], sample)
            XCTAssertTrue(book.rightToLeft, sample)
            for section in book.sections {
                let bytes = try book.data(for: section.path)
                let source = try XCTUnwrap(CGImageSourceCreateWithData(bytes as CFData, nil), sample)
                let page = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil), sample)
                XCTAssertEqual(page.width, 6, sample)
                XCTAssertEqual(page.height, 9, sample)
            }
        }
    }

    func testMIMETypesAndExtensionsIdentifyCompressedComics() {
        for name in ["Issue.CBR", "Issue.cb7", "Issue.rar", "Issue.7Z"] {
            XCTAssertEqual(ReaderFormat.identify(fileName: name, mimeType: nil), .comic)
        }
        for mime in ["application/x-cbr", "application/vnd.comicbook-rar", "application/x-rar-compressed",
                     "application/vnd.rar", "application/x-cb7", "application/x-7z-compressed; charset=binary"] {
            XCTAssertEqual(ReaderFormat.identify(fileName: nil, mimeType: mime), .comic)
        }
        XCTAssertFalse(ReaderCompressedComicArchive.recognizes(Data([0x50, 0x4b, 0x03, 0x04])))
    }

    func testSevenZipAcceptsRelativeDirectoryMarkersWhileKeepingNestedPageNames() throws {
        let book = try ReaderPublication(data: fixture("nested7z"))
        XCTAssertEqual(book.sections.map(\.path), ["pages/page2.png"])
        XCTAssertNotNil(CGImageSourceCreateWithData(try book.data(for: "pages/page2.png") as CFData, nil))
    }

    func testCompressedComicsRejectUnsafeEntriesAndTruncatedData() throws {
        for sample in ["traversal", "duplicate", "encrypted", "link7z"] {
            let data = try fixture(sample)
            XCTAssertThrowsError(try ReaderCompressedComicArchive(data: data), sample)
        }
        let data = try fixture("sevenZip")
        XCTAssertThrowsError(try ReaderCompressedComicArchive(data: data.dropLast(12)))
        XCTAssertThrowsError(try ReaderPublication(data: data, format: .epub))
    }

    func testCompressedComicsRetainArchiveEntryAndExpandedSizeBudgets() throws {
        for sample in ["rar4", "rar5", "sevenZip"] {
            let data = try fixture(sample)
            let budgets: [ReaderArchive.Limits] = [.init(maximumArchiveBytes: data.count - 1), .init(maximumEntryBytes: 20),
                                                    .init(maximumExpandedBytes: 110), .init(maximumEntries: 2)]
            for limits in budgets {
                XCTAssertThrowsError(try ReaderCompressedComicArchive(data: data, limits: limits), sample) {
                    guard let error = $0 as? ReaderError, case .archiveTooLarge = error else { return XCTFail("\(sample): \($0)") }
                }
            }
        }
    }

    func testComicPagesStayReadableAfterTheOriginalDownloadedFileIsGone() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString).appendingPathExtension("cbr")
        defer { try? FileManager.default.removeItem(at: file) }
        try fixture("rar5").write(to: file)
        let publication = try ReaderPublication(data: Data(contentsOf: file, options: .mappedIfSafe))
        try FileManager.default.removeItem(at: file)
        XCTAssertNotNil(CGImageSourceCreateWithData(try publication.data(for: "page2.png") as CFData, nil))
        XCTAssertThrowsError(try publication.data(for: "../page2.png"))
    }

    private func fixture(_ name: String) throws -> Data {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "compressed-comics", withExtension: "json"))
        let archives = try JSONDecoder().decode([String: Data].self, from: Data(contentsOf: url))
        return try XCTUnwrap(archives[name])
    }
}
