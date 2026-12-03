import Foundation
import XCTest
@testable import MoonfinNative

final class ShellTests: XCTestCase {
    // test/auth/server_repository_idn_test.dart
    func testUnicodeServerUsesPunycodeForTransport() throws {
        let url = try ServerAddress.parse(" http://bücher.de:8096/jellyfin/ ")
        XCTAssertEqual(url.absoluteString, "http://xn--bcher-kva.de:8096/jellyfin")
    }

    func testServerAddressDefaultsToHTTPSAndRejectsCredentialsAndQueries() throws {
        XCTAssertEqual(try ServerAddress.parse("media.example.org").scheme, "https")
        for invalid in ["ftp://media.example.org", "https://user:pass@example.org", "https://example.org?token=one"] {
            XCTAssertThrowsError(try ServerAddress.parse(invalid))
        }
    }

    // test/ui/widgets/quick_connect_code_dialog_test.dart and
    // test/ui/screens/auth/login_quick_connect_test.dart
    func testQuickConnectAcceptsOnlySixASCIIDigits() {
        XCTAssertEqual(QuickConnectCode.normalized(" 123456\n"), "123456")
        XCTAssertNil(QuickConnectCode.normalized("12345"))
        XCTAssertNil(QuickConnectCode.normalized("1234567"))
        XCTAssertNil(QuickConnectCode.normalized("١٢٣٤٥٦"))
    }

    #if os(iOS)
    // test/offline/download_catalog_test.dart
    func testDownloadCatalogIncludesOnlyPlayableFilesOnDisk() {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        XCTAssertNoThrow(try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true))
        XCTAssertNoThrow(try Data([0x1]).write(to: folder.appendingPathComponent("movie.mp4")))
        XCTAssertNoThrow(try Data().write(to: folder.appendingPathComponent("empty.mp4")))
        let records = ["movie.mp4", "empty.mp4", "missing.mp4", "../escaped.mp4"].map {
            DownloadedMedia(id: $0, title: $0, fileName: $0)
        }
        XCTAssertEqual(DownloadedMedia.available(records, in: folder).map(\.id), ["movie.mp4"])
    }
    #endif
}
