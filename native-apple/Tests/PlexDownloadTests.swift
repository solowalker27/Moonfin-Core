#if os(iOS)
import Foundation
import XCTest
@testable import MoonfinNative

final class PlexDownloadTests: XCTestCase {
    // packages/server_plex/test/plex_items_api_test.dart and Plex direct download policy.
    func testRequestsTheSelectedOriginalOnlyWhenTheAccountCanDownload() async throws {
        let client = PlexDownloadClient(server: server()) { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Plex-Token"), "private")
            switch request.url?.path {
            case "/plex": return Data(#"{"MediaContainer":{"allowSync":true}}"#.utf8)
            case "/plex/library/metadata/77":
                return Data(#"""
                {"MediaContainer":{"Metadata":[{"ratingKey":"77","Media":[
                  {"id":1,"Part":[{"key":"/library/parts/1/12345/file.mkv","size":123}]},
                  {"id":2,"Part":[{"key":"/library/parts/2/12345/file.mp4?X-Plex-Token=foreign","size":987}]}
                ]}]}}
                """#.utf8)
            default:
                XCTFail("Unexpected call to \(request.url?.path ?? "unknown")")
                throw URLError(.unsupportedURL)
            }
        }

        let transfer = try await client.request(itemID: "77", mediaSourceID: "2")
        XCTAssertEqual(transfer.estimatedBytes, 987)
        let request = transfer.request
        XCTAssertEqual(request.url?.path, "/plex/library/parts/2/12345/file.mp4")
        let query = request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems }
        XCTAssertEqual(query, [URLQueryItem(name: "download", value: "1")])
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-Plex-Token"), "private")
    }

    func testDeniedPolicyDoesNotFetchItemMetadata() async throws {
        let client = PlexDownloadClient(server: server()) { request in
            XCTAssertEqual(request.url?.path, "/plex")
            return Data(#"{"MediaContainer":{"allowSync":false}}"#.utf8)
        }
        let allowed = try await client.isAllowed()
        XCTAssertFalse(allowed)
        do {
            _ = try await client.request(itemID: "77", mediaSourceID: nil)
            XCTFail("A Plex profile without the download capability started a download")
        } catch PlexDownloadFailure.notAllowed {
        }
    }

    func testRejectsForeignRoutesAndDoesNotSilentlyDownloadOnePartOfAMultipartTitle() async throws {
        for parts in [
            #"[{"key":"https://other.test/library/parts/1/file.mp4"}]"#,
            #"[{"key":"/:/session/foreign"}]"#,
            #"[{"key":"/library/parts/1/file.mp4","duration":1000},{"key":"/library/parts/2/file.mp4","duration":1000}]"#
        ] {
            let client = PlexDownloadClient(server: server()) { request in
                if request.url?.path == "/plex" {
                    return Data(#"{"MediaContainer":{"allowSync":1}}"#.utf8)
                }
                return Data(#"{"MediaContainer":{"Metadata":[{"ratingKey":"77","Media":[{"id":1,"Part":#(parts)}]}]}}"#.utf8)
            }
            do {
                _ = try await client.request(itemID: "77", mediaSourceID: nil)
                XCTFail("An unexpected source was presented as a complete download")
            } catch is PlexDownloadFailure {
            }
        }
    }

    private func server() -> MediaServer {
        MediaServer(session: ServerSession(baseURL: URL(string: "https://media.example.test/plex")!, serverName: "Home",
                                           kind: .plex, userID: "profile", userName: "Profile", token: "private", deviceID: "phone"))
    }
}
#endif
