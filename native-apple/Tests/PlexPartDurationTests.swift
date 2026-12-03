import AVFoundation
import XCTest
@testable import MoonfinNative

final class PlexPartDurationTests: XCTestCase {
    func testUnanalyzedPlexMovieReadsOnlyMissingPartDurationsFromAVFoundation() async throws {
        let video = try XCTUnwrap(Bundle.main.url(forResource: "Demo", withExtension: "mp4"))
        let root = FileManager.default.temporaryDirectory.appending(component: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let files = root.appending(path: "library/parts", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: files, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: video, to: files.appending(component: "second.mp4"))
        // The already-analyzed first part is absent on disk, so opening it would fail the test.
        let payload = Self.metadata(first: "{\"key\":\"/library/parts/first.mp4\",\"duration\":20000}",
                                    second: "{\"key\":\"/library/parts/second.mp4\"}")
        let client = PlexStreamClient(baseURL: root, deviceID: "fixture", token: "", transport: { _ in payload })
        let stream = try await client.resolve(Self.request(root), forceTranscoding: false, initialTime: 25)
        XCTAssertEqual(stream.url.lastPathComponent, "second.mp4")
        XCTAssertEqual(stream.partOffset, 20)
        XCTAssertEqual(stream.runtime, 38)
    }

    func testACompletelyUnanalyzedSplitMovieCanResumeAfterBothDurationsAreRead() async throws {
        let base = try XCTUnwrap(URL(string: "https://plex.example.net/proxy"))
        let fixture = Self.metadata(first: "{\"key\":\"/library/parts/first.mp4\"}",
                                    second: "{\"key\":\"/library/parts/second.mp4\"}")
        let client = PlexStreamClient(baseURL: base, deviceID: "fixture", token: "fixture-token",
            transport: { _ in fixture }, durationProbe: { part in
                XCTAssertEqual(part.host(), "plex.example.net")
                XCTAssertTrue(part.path.hasPrefix("/proxy/library/parts/"))
                return part.lastPathComponent == "first.mp4" ? 18 : 20
            }
        )
        let stream = try await client.resolve(Self.request(base), forceTranscoding: false, initialTime: 20)
        XCTAssertEqual(stream.url.path, "/proxy/library/parts/second.mp4")
        XCTAssertEqual(stream.partOffset, 18)
        XCTAssertEqual(stream.runtime, 38)
    }

    func testInvalidPartURLIsRejectedBeforeAnyAssetMetadataProbe() async throws {
        let base = try XCTUnwrap(URL(string: "https://plex.example.net"))
        let fixture = Self.metadata(first: "{\"key\":\"/library/parts/first.mp4\"}",
                                    second: "{\"key\":\"//different.example.net/private.mp4\"}")
        let client = PlexStreamClient(baseURL: base, deviceID: "fixture", token: "fixture-token",
            transport: { _ in fixture }, durationProbe: { _ in
                XCTFail("Validate the part URLs before probing any asset")
                return 18
            }
        )
        do {
            _ = try await client.resolve(Self.request(base), forceTranscoding: false)
            XCTFail("An off-origin part must not be opened")
        } catch {
            XCTAssertTrue(error is MediaServerError)
        }
    }

    func testIndefiniteAssetDurationFailsBeforeASplitMovieStarts() async throws {
        let base = try XCTUnwrap(URL(string: "https://plex.example.net"))
        let fixture = Self.metadata(first: "{\"key\":\"/library/parts/first.mp4\"}",
                                    second: "{\"key\":\"/library/parts/second.mp4\",\"duration\":20000}")
        let client = PlexStreamClient(baseURL: base, deviceID: "fixture", token: "fixture-token",
            transport: { _ in fixture }, durationProbe: { _ in .infinity }
        )
        do {
            _ = try await client.resolve(Self.request(base), forceTranscoding: false)
            XCTFail("A split movie needs finite durations for all parts")
        } catch {
            XCTAssertTrue(error is PlaybackFailure)
        }
    }

    private static func request(_ base: URL) -> PlaybackRequest {
        PlaybackRequest(title: "Split movie", itemID: "23070", serverURL: base, userID: "viewer", authorization: "",
                        accessToken: "", usesJellyfinEDL: false, deviceID: "fixture", serverKind: .plex)
    }

    private static func metadata(first: String, second: String) -> Data {
        Data("""
        {"MediaContainer":{"Metadata":[{"ratingKey":"23070","Media":[
          {"id":31042,"Part":[\(first),\(second)]}
        ]}]}}
        """.utf8)
    }
}
