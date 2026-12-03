#if os(iOS)
import Foundation
import XCTest
@testable import MoonfinNative

@MainActor
final class DownloadQualityTests: XCTestCase {
    // Flutter's DownloadQuality model and the selected-version transcoded URL.
    func testMobilePresetRequestsAnAuthenticatedMP4FromTheSelectedVersion() throws {
        for kind in [ServerKind.jellyfin, .emby] {
            let session = ServerSession(baseURL: URL(string: "https://example.test/media")!, serverName: "Home",
                                        kind: kind, userID: "viewer", userName: "Viewer", token: "current-token", deviceID: "phone")
            let server = MediaServer(session: session)
            let request = try server.downloadRequest(for: "episode", mediaSourceID: "cut + extras", quality: .mobile360p)
            let url = try XCTUnwrap(request.url)
            XCTAssertEqual(url.path, "/media/Videos/episode/stream.mp4")
            let values = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
            let query = Dictionary(uniqueKeysWithValues: values.compactMap { item in item.value.map { (item.name, $0) } })
            XCTAssertEqual(query["Static"], "false")
            XCTAssertEqual(query["MediaSourceId"], "cut + extras")
            XCTAssertEqual(query["VideoCodec"], "h264")
            XCTAssertEqual(query["AudioCodec"], "aac")
            XCTAssertEqual(query["VideoBitRate"], "500000")
            XCTAssertEqual(query["AudioBitRate"], "64000")
            XCTAssertEqual(query["MaxWidth"], "640")
            XCTAssertEqual(query["AudioChannels"], "2")
            XCTAssertEqual(query["DeviceId"], "phone")
            XCTAssertNotNil(query["PlaySessionId"].flatMap(UUID.init(uuidString:)))
            XCTAssertFalse(url.absoluteString.contains("current-token"))
            XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.contains("current-token") == true)
        }
    }

    func testOriginalStillUsesTheVersionedFileDownloadRoute() throws {
        let session = ServerSession(baseURL: URL(string: "https://example.test/media")!, serverName: "Home",
                                    kind: .jellyfin, userID: "viewer", userName: "Viewer", token: "current", deviceID: "phone")
        let request = try MediaServer(session: session).downloadRequest(for: "episode", mediaSourceID: "cut", quality: .original)
        XCTAssertEqual(request.url?.path, "/media/Items/episode/Download")
        XCTAssertEqual(URLComponents(url: try XCTUnwrap(request.url), resolvingAgainstBaseURL: false)?.queryItems,
                       [URLQueryItem(name: "MediaSourceId", value: "cut")])
        XCTAssertTrue(OfflineDownloadQuality.canTranscode(kind: .jellyfin, type: "Episode"))
        XCTAssertFalse(OfflineDownloadQuality.canTranscode(kind: .emby, type: "Book"))
        XCTAssertFalse(OfflineDownloadQuality.canTranscode(kind: .plex, type: "Movie"))
    }

    func testARecordedPresetSurvivesAFileFailureAndRelaunch() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let library = DownloadLibrary(folder: folder)
        defer { try? FileManager.default.removeItem(at: folder) }
        let absent = folder.appendingPathComponent("missing.mp4")
        library.download(itemID: "film", title: "Film", accountID: "home", request: URLRequest(url: absent),
                         runtimeTicks: 900_000_000, mediaType: "Movie", mediaSourceID: "cut", quality: .medium720p)
        for _ in 0..<50 where !library.transfers.isEmpty { try await Task.sleep(for: .milliseconds(20)) }

        let reopened = DownloadLibrary(folder: folder)
        let failure = try XCTUnwrap(reopened.failed(for: "home").first)
        XCTAssertEqual(failure.mediaSourceID, "cut")
        XCTAssertEqual(failure.quality, .medium720p)
        let fixture = folder.appendingPathComponent("fixture.mp4")
        try (Data([0, 0, 0, 16]) + Data("ftypisom0000".utf8)).write(to: fixture)
        reopened.retry(failure.id, accountID: "home", session: nil, localSource: fixture)
        for _ in 0..<50 where !reopened.transfers.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(reopened.items(for: "home").first?.quality, .medium720p)
    }
}
#endif
