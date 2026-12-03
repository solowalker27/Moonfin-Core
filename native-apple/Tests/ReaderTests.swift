import Foundation
import XCTest
import zlib
@testable import MoonfinNative

final class ReaderTests: XCTestCase {
    // test/data/services/book_reader_service_test.dart
    func testFileNamesDoNotTreatHashesAsURIFragments() {
        XCTAssertEqual(ReaderFormat.identify(fileName: "/Comics/Series #12.CBZ", mimeType: "application/octet-stream"), .comic)
        XCTAssertEqual(ReaderFormat.identify(fileName: #"D:\Books\A Book.epub"#, mimeType: nil), .epub)
        XCTAssertEqual(ReaderFormat.identify(fileName: "download", mimeType: "application/epub+zip; charset=utf-8"), .epub)
        XCTAssertNil(ReaderFormat.identify(fileName: "paper.pdf", mimeType: "application/pdf"))
    }

    // test/book_document_epub_images_test.dart
    func testEPUBUsesSpineOrderAndResolvesNestedLocalIllustrations() throws {
        let bytes = zip([
            .text("OEBPS/text/part-2.xhtml", "<html><body><p>Second chapter</p></body></html>"),
            .text("META-INF/container.xml", """
              <?xml version="1.0"?>
              <container xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
                <rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles>
              </container>
              """),
            .text("OEBPS/content.opf", """
              <opf:package xmlns:opf="http://www.idpf.org/2007/opf">
                <opf:manifest>
                  <opf:item id="second" href="text/part-2.xhtml" media-type="application/xhtml+xml"/>
                  <opf:item id="first" href="text/part-1.xhtml" media-type="application/xhtml+xml"/>
                  <opf:item id="image" href="images/Plate%20%231.png" media-type="image/png"/>
                </opf:manifest>
                <opf:spine page-progression-direction="rtl">
                  <opf:itemref idref="first"/>
                  <opf:itemref idref="second"/>
                </opf:spine>
              </opf:package>
              """),
            .text("OEBPS/text/part-1.xhtml", "<html><body><p>First chapter</p><img src='../images/Plate%20%231.png'/></body></html>"),
            .init(path: "OEBPS/images/Plate #1.png", contents: Data([0x89, 0x50, 0x4E, 0x47]))
        ])

        let book = try ReaderPublication(data: bytes)
        XCTAssertEqual(book.format, .epub)
        XCTAssertEqual(book.sections.map(\.path), ["OEBPS/text/part-1.xhtml", "OEBPS/text/part-2.xhtml"])
        XCTAssertTrue(book.rightToLeft)
        let resource = try XCTUnwrap(ReaderPublication.resolve("../images/Plate%20%231.png#illustration",
                                                               relativeTo: book.sections[0].path))
        XCTAssertEqual(resource, "OEBPS/images/Plate #1.png")
        XCTAssertEqual(try book.data(for: resource), Data([0x89, 0x50, 0x4E, 0x47]))
    }

    func testReaderCannotResolveExternalResourcesOrEscapePublicationRoot() {
        for href in ["https://example.invalid/cover.png", "//example.invalid/a", "file:///etc/passwd",
                     "javascript:alert(1)", "../../../private", "%2e%2e/%2e%2e/private", "images%5csecret"] {
            XCTAssertNil(ReaderPublication.resolve(href, relativeTo: "OEBPS/chapter.xhtml"), href)
        }
    }

    func testEPUBDoesNotAcceptAnExternalXMLDocumentType() {
        let bytes = zip([
            .text("META-INF/container.xml", """
              <!DOCTYPE container SYSTEM "https://example.invalid/book.dtd">
              <container><rootfiles><rootfile full-path="content.opf"/></rootfiles></container>
              """),
            .text("content.opf", "<package/>")
        ])
        XCTAssertThrowsError(try ReaderPublication(data: bytes))
    }

    // Comic archives use numeric order and exclude metadata/thumbnails.
    func testComicPagesHaveNaturalOrderWithoutMacResourceForks() throws {
        let bytes = zip([
            .text("Issue/10.JPG", "third"),
            .text("Issue/2.png", "second"),
            .text("__MACOSX/Issue/._2.png", "ignored"),
            .text("Issue/ComicInfo.xml", "<ComicInfo><Manga>YesAndRightToLeft</Manga></ComicInfo>"),
            .text("Issue/1.webp", "first"),
            .text("Issue/notes.txt", "ignored")
        ])
        let comic = try ReaderPublication(data: bytes)
        XCTAssertEqual(comic.format, .comic)
        XCTAssertEqual(comic.sections.map(\.path), ["Issue/1.webp", "Issue/2.png", "Issue/10.JPG"])
        XCTAssertTrue(comic.rightToLeft)
    }

    func testUnsafeDuplicateAndLinkedZipEntriesAreRejected() {
        for path in ["../cover.png", "/cover.png", "C:\\cover.png", "Book/../cover.png", "Book/./cover.png"] {
            XCTAssertThrowsError(try ReaderArchive(data: zip([.text(path, "data")])), path)
        }
        XCTAssertThrowsError(try ReaderArchive(data: zip([.text("Cover.jpg", "a"), .text("Cover.jpg", "b")])))
        XCTAssertThrowsError(try ReaderArchive(data: zip([
            .init(path: "Cover.jpg", contents: Data("chapter.xhtml".utf8), attributes: 0o120777 << 16)
        ])))
    }

    func testZipLimitsApplyBeforeInflationAndDeflatedContentIsValidated() throws {
        let plaintext = Data("Moonfin compressed page".utf8)
        let deflated = try XCTUnwrap(Data(base64Encoded: "883Pz0vLzFNIzs8tKEotLk5NUShITE8FAA=="))
        let fixture = ZipFixture(path: "page.txt", contents: plaintext, storedBytes: deflated, method: 8)
        let archive = try ReaderArchive(data: zip([fixture]))
        XCTAssertEqual(try archive.contents(at: "page.txt"), plaintext)
        XCTAssertThrowsError(try ReaderArchive(data: zip([fixture]), limits: .init(maximumEntryBytes: 8)))

        let invalidCRC = ZipFixture(path: "page.txt", contents: plaintext, storedBytes: deflated, method: 8, crcOverride: 0)
        let damaged = try ReaderArchive(data: zip([invalidCRC]))
        XCTAssertThrowsError(try damaged.contents(at: "page.txt"))
    }

    func testBookmarkRoundTripsAndDoesNotCrossAccountsOrBooks() throws {
        let suite = "moonfin.reader.tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = ReaderBookmark(section: "OEBPS/chapter 3.xhtml", scrollFraction: 0.37)
        let key = ReaderBookmarkKey(accountID: "account|one", itemID: "book")
        ReaderBookmarkStore(defaults: defaults).save(first, for: key)
        let reopened = ReaderBookmarkStore(defaults: try XCTUnwrap(UserDefaults(suiteName: suite)))
        XCTAssertEqual(reopened.load(for: key), first)
        XCTAssertNil(reopened.load(for: ReaderBookmarkKey(accountID: "account", itemID: "one|book")))
        XCTAssertNil(reopened.load(for: ReaderBookmarkKey(accountID: "account|one", itemID: "other")))
    }
}

private struct ZipFixture {
    let path: String
    let contents: Data
    var storedBytes: Data?
    var method: UInt16 = 0
    var attributes: UInt32 = 0o100644 << 16
    var crcOverride: UInt32?

    static func text(_ path: String, _ text: String) -> Self {
        Self(path: path, contents: Data(text.utf8))
    }
}

private func zip(_ entries: [ZipFixture]) -> Data {
    func header(for entry: ZipFixture) -> Data {
        let actualCRC = entry.contents.withUnsafeBytes { buffer in
            UInt32(crc32(0, buffer.bindMemory(to: Bytef.self).baseAddress, UInt32(buffer.count)))
        }
        var bytes = Data()
        bytes.appendLE(UInt16(0x0800))
        bytes.appendLE(entry.method)
        bytes.appendLE(UInt32(0))
        bytes.appendLE(entry.crcOverride ?? actualCRC)
        bytes.appendLE(UInt32((entry.storedBytes ?? entry.contents).count))
        bytes.appendLE(UInt32(entry.contents.count))
        bytes.appendLE(UInt16(entry.path.utf8.count))
        bytes.appendLE(UInt16(0))
        return bytes
    }

    var files = Data()
    var central = Data()
    for entry in entries {
        let name = Data(entry.path.utf8)
        central.appendLE(UInt32(0x02014b50))
        central.appendLE(UInt16(0x0314))
        central.appendLE(UInt16(20))
        central.append(header(for: entry))
        central.appendLE(UInt16(0))
        central.appendLE(UInt16(0))
        central.appendLE(UInt16(0))
        central.appendLE(entry.attributes)
        central.appendLE(UInt32(files.count))
        central.append(name)
        files.appendLE(UInt32(0x04034b50))
        files.appendLE(UInt16(20))
        files.append(header(for: entry))
        files.append(name)
        files.append(entry.storedBytes ?? entry.contents)
    }
    let centralOffset = files.count
    files.append(central)
    files.appendLE(UInt32(0x06054b50))
    files.appendLE(UInt32(0))
    files.appendLE(UInt16(entries.count))
    files.appendLE(UInt16(entries.count))
    files.appendLE(UInt32(central.count))
    files.appendLE(UInt32(centralOffset))
    files.appendLE(UInt16(0))
    return files
}

private extension Data {
    mutating func appendLE<T: FixedWidthInteger>(_ value: T) {
        var little = value.littleEndian
        Swift.withUnsafeBytes(of: &little) { append(contentsOf: $0) }
    }
}
