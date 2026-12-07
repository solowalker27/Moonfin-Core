#if os(iOS)
import Foundation
import XCTest
@testable import MoonfinNative

@MainActor
final class SmartDownloadQualityTests: XCTestCase {
    // lib/preference/user_preferences.dart and test/offline/auto_download_service_test.dart.
    func testDefaultIsOriginalAndEachFlutterPresetCanBeRestored() {
        XCTAssertEqual(OfflineDownloadQuality.smartDefault(nil), .original)
        XCTAssertEqual(OfflineDownloadQuality.smartDefault("retiredPreset"), .original)
        XCTAssertEqual(OfflineDownloadQuality.allCases.map(\.rawValue),
                       ["original", "high1080p", "medium720p", "low480p", "mobile360p"])
        for preset in OfflineDownloadQuality.allCases {
            XCTAssertEqual(OfflineDownloadQuality.smartDefault(preset.rawValue), preset)
        }
    }

    func testFutureSmartEpisodesUseTheSelectedPresetAndStorageEstimateForTheOwningProvider() throws {
        let episode = try decode(#"""
        {"Id":"episode","Name":"Episode","RunTimeTicks":180000000,"MediaSources":[
          {"Id":"edition","Size":7654321,"RunTimeTicks":90000000}
        ]}
        """#)
        for kind in [ServerKind.jellyfin, .emby] {
            let client = SmartDownloadClient(server: makeServer(kind))
            let original = try client.prepareDownload(episode, quality: .original)
            XCTAssertEqual(original.request.url?.path, "/server/Items/episode/Download")
            XCTAssertNil(original.request.url?.query)
            XCTAssertEqual(original.estimatedBytes, 7_654_321)
            XCTAssertTrue(original.useBackgroundTransfer)

            let mobile = try client.prepareDownload(episode, quality: .mobile360p)
            let url = try XCTUnwrap(mobile.request.url)
            XCTAssertEqual(url.path, "/server/Videos/episode/stream.mp4")
            let query = Dictionary(uniqueKeysWithValues: try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
                .map { ($0.name, $0.value ?? "") })
            XCTAssertEqual(query["MediaSourceId"], "edition")
            XCTAssertEqual(query["MaxWidth"], "640")
            XCTAssertEqual(query["VideoBitRate"], "500000")
            XCTAssertEqual(query["AudioBitRate"], "64000")
            XCTAssertFalse(url.absoluteString.contains("fixture-token"))
            XCTAssertTrue(mobile.request.value(forHTTPHeaderField: "Authorization")?.contains("fixture-token") == true)
            XCTAssertEqual(mobile.mediaSourceID, "edition")
            XCTAssertEqual(mobile.quality, .mobile360p)
            XCTAssertEqual(mobile.estimatedBytes, 1_307_070)
            XCTAssertFalse(mobile.useBackgroundTransfer)
        }
    }

    func testSourceRuntimeAndUnknownEstimateFallbackMatchOriginalPolicy() throws {
        let client = SmartDownloadClient(server: makeServer(.jellyfin))
        let sourceRuntime = try decode(#"""
        {"Id":"episode","Name":"Episode","MediaSources":[{"Size":91000,"RunTimeTicks":90000000}]}
        """#)
        XCTAssertEqual(try client.prepareDownload(sourceRuntime, quality: .mobile360p).estimatedBytes, 653_535)
        let sizeOnly = try decode(#"{"Id":"episode","Name":"Episode","MediaSources":[{"Size":91000}]}"#)
        XCTAssertEqual(try client.prepareDownload(sizeOnly, quality: .mobile360p).estimatedBytes, 91_000)
        let unknown = try decode(#"{"Id":"episode","Name":"Episode"}"#)
        XCTAssertNil(try client.prepareDownload(unknown, quality: .mobile360p).estimatedBytes)
    }

    func testUnsupportedProviderCannotPrepareAutomaticTranscode() throws {
        let client = SmartDownloadClient(server: makeServer(.plex))
        let episode = try decode(#"{"Id":"77","Name":"Episode","RunTimeTicks":180000000}"#)
        XCTAssertThrowsError(try client.prepareDownload(episode, quality: .mobile360p))
    }

    private func makeServer(_ kind: ServerKind) -> MediaServer {
        MediaServer(session: ServerSession(baseURL: URL(string: "https://example.test/server")!, serverName: "Fixture",
                                           kind: kind, userID: "viewer", userName: "Viewer", token: "fixture-token", deviceID: "phone"))
    }

    private func decode(_ episode: String) throws -> SmartDownloadEpisode {
        try JSONDecoder().decode(SmartDownloadEpisode.self, from: Data(episode.utf8))
    }
}
#endif
