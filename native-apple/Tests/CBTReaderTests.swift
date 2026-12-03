import Foundation
import XCTest
@testable import MoonfinNative

final class CBTReaderTests: XCTestCase {
    // Flutter routes CBT through its tar decoder and presents regular images.
    func testCBTUsesTheComicReaderWithItsExistingPageOrderAndComicInfo() throws {
        let tar = makeTar([
            .directory("./pages/"),
            Member("page10.png", prefix: "pages", bytes: Data([10])),
            Member("page2.jpg", prefix: "pages", bytes: Data([2])),
            Member("README.txt", bytes: Data("skip this".utf8)),
            Member("ComicInfo.xml", bytes: Data("<ComicInfo><Manga>YesAndRightToLeft</Manga></ComicInfo>".utf8))
        ])
        XCTAssertEqual(ReaderFormat.identify(fileName: "Issue.CBT", mimeType: nil), .comic)
        XCTAssertEqual(ReaderFormat.identify(fileName: nil, mimeType: "application/x-tar"), .comic)
        XCTAssertTrue(ReaderArchive.hasTarHeader(tar.prefix(512)))
        let comic = try ReaderPublication(data: tar)
        XCTAssertEqual(comic.format, .comic)
        XCTAssertEqual(comic.sections.map(\.path), ["pages/page2.jpg", "pages/page10.png"])
        XCTAssertEqual(try comic.data(for: comic.sections[0].path), Data([2]))
        XCTAssertTrue(comic.rightToLeft)
    }

    func testCBTRejectsTraversalDuplicatesAndNonRegularEntries() {
        for items in [[Member("../page.png")], [Member("/tmp/page.png")], [Member("safe\\page.png")],
                      [Member("page.png", type: 50)], [Member("page.png", type: 49)], [Member("page.png", type: 51)],
                      [Member("page.png"), Member("./page.png")]] {
            XCTAssertThrowsError(try ReaderArchive(data: makeTar(items)))
        }
    }

    func testCBTRejectsBadChecksumsTruncationAndEntryLimits() {
        let archive = makeTar([Member("page1.png", bytes: Data(repeating: 9, count: 600))])
        var badChecksum = archive
        badChecksum[0] = 0x70 + 1
        XCTAssertThrowsError(try ReaderArchive(data: badChecksum))
        XCTAssertThrowsError(try ReaderArchive(data: archive.prefix(700)))
        XCTAssertThrowsError(try ReaderArchive(data: archive, limits: .init(maximumEntryBytes: 599)))
        XCTAssertThrowsError(try ReaderArchive(data: archive, limits: .init(maximumExpandedBytes: 599)))
        XCTAssertThrowsError(try ReaderArchive(data: archive, limits: .init(maximumEntries: 0)))
    }

    func testCBTResolvesPAXAndGNUPathsButValidatesTheEffectiveNameAndSize() throws {
        let longName = "pages/" + String(repeating: "illustration-", count: 12) + ".png"
        let pax = Member("PaxHeaders/page", type: 120, bytes: paxRecord("path=\(longName)"))
        let gnu = Member("././@LongLink", type: 76, bytes: Data((longName + "\0").utf8), gnu: true)
        let file = Member("short.png", bytes: Data([1]))
        for header in [pax, gnu] {
            let archive = try ReaderArchive(data: makeTar([header, file]))
            XCTAssertEqual(archive.paths, [longName])
            XCTAssertEqual(try archive.contents(at: longName), Data([1]))
        }
        let escaping = Member("PaxHeaders/page", type: 120, bytes: paxRecord("path=../escape.png"))
        let sizeOverride = Member("PaxHeaders/page", type: 120, bytes: paxRecord("size=1024"))
        let sparse = Member("PaxHeaders/page", type: 120, bytes: paxRecord("GNU.sparse.size=1024"))
        for header in [escaping, sizeOverride, sparse] {
            XCTAssertThrowsError(try ReaderArchive(data: makeTar([header, file])))
        }
    }

    private struct Member {
        let name: String
        let type: UInt8
        let prefix: String
        let bytes: Data
        let gnu: Bool

        init(_ name: String, type: UInt8 = 48, prefix: String = "", bytes: Data = Data([0]), gnu: Bool = false) {
            self.name = name
            self.type = type
            self.prefix = prefix
            self.bytes = bytes
            self.gnu = gnu
        }

        static func directory(_ path: String) -> Member { Member(path, type: 53, bytes: Data()) }
    }

    private func makeTar(_ members: [Member]) -> Data {
        var archive = Data()
        for member in members {
            var header = Data(count: 512)
            func add(_ field: String, at index: Int) {
                let bytes = field.utf8
                header.replaceSubrange(index..<(index + bytes.count), with: bytes)
            }
            add(member.name, at: 0)
            add(String(format: "%011o", member.bytes.count), at: 124)
            add("        ", at: 148)
            header[156] = member.type
            add(member.gnu ? "ustar  \0" : "ustar\u{0}00", at: 257)
            add(member.prefix, at: 345)
            let checksum = header.reduce(0) { $0 + Int($1) }
            add(String(format: "%06o", checksum) + "\0 ", at: 148)
            archive.append(header)
            archive.append(member.bytes)
            let padding = (512 - member.bytes.count % 512) % 512
            archive.append(Data(count: padding))
        }
        archive.append(Data(count: 1024))
        return archive
    }

    private func paxRecord(_ value: String) -> Data {
        var length = value.utf8.count + 3
        while true {
            let data = Data("\(length) \(value)\n".utf8)
            if length == data.count { return data }
            length = data.count
        }
    }
}
