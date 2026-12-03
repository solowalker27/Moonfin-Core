import Foundation
import XCTest
@testable import MoonfinNative

final class PlexBurnedSubtitleSwitchTests: XCTestCase {
    func testPlexUsesActualStreamIDAndRetainsSelectedVersionPartAndLogicalSession() async throws {
        let fixture = Fixture()
        let client = makeClient(fixture)
        let request = makeRequest()
        let original = try await client.resolve(request, forceTranscoding: true, initialTime: 12)
        XCTAssertEqual(original.burnedSubtitleTracks.map(\.id), [71, 92])
        XCTAssertEqual(original.selectedBurnedSubtitleID, 71)

        let french = try await client.replacingBurnedSubtitle(92, in: original, playback: request)
        XCTAssertEqual(french.selectedBurnedSubtitleID, 92)
        XCTAssertEqual(french.sourceID, "17")
        XCTAssertEqual(french.partIndex, 1)
        XCTAssertEqual(french.partOffset, 10)
        XCTAssertEqual(french.sessionID, original.sessionID)
        XCTAssertNotEqual(Self.query(french.url)["session"], Self.query(original.url)["session"])
        XCTAssertEqual(Self.query(french.url)["mediaIndex"], "1")
        XCTAssertEqual(Self.query(french.url)["partIndex"], "1")
        XCTAssertEqual(Self.query(french.url)["subtitles"], "burn")

        let off = try await client.replacingBurnedSubtitle(nil, in: french, playback: request)
        XCTAssertNil(off.selectedBurnedSubtitleID)
        XCTAssertEqual(off.sessionID, original.sessionID)
        XCTAssertEqual(Self.query(off.url)["subtitles"], "none")
        let calls = await fixture.calls
        XCTAssertEqual(calls.filter { $0.method == "PUT" }.map(\.path), ["/plex/library/parts/102", "/plex/library/parts/102"])
        XCTAssertEqual(calls.filter { $0.method == "PUT" }.map { $0.query }, [
            ["subtitleStreamID": "92", "allParts": "0"], ["subtitleStreamID": "0", "allParts": "0"]
        ])
        XCTAssertTrue(calls.filter { $0.method == "PUT" }.allSatisfy { $0.authenticated })
        XCTAssertFalse(calls.contains { $0.path.hasSuffix("/stop") })
        await client.release(original, isAudio: false)
        let ended = await fixture.calls.last
        XCTAssertEqual(ended?.query["session"], Self.query(original.url)["session"])
    }

    func testPlexRejectsAnUnavailableTrackAndDoesNotMutateTheProvider() async throws {
        let fixture = Fixture()
        let client = makeClient(fixture)
        let request = makeRequest()
        let original = try await client.resolve(request, forceTranscoding: true, initialTime: 12)
        do {
            _ = try await client.replacingBurnedSubtitle(99, in: original, playback: request)
            XCTFail("Plex received a stream identifier from a different media part.")
        } catch {
            let calls = await fixture.calls
            XCTAssertFalse(calls.contains { $0.method == "PUT" })
        }
    }

    func testFailedPlexDecisionRestoresSelectionAndReleasesOnlyTheCandidateEncoder() async throws {
        try await assertPreviousSelectionRestored(after: .reject)
    }

    func testPlexDecisionThatBurnsAnotherTrackDoesNotReplaceTheActiveEncoder() async throws {
        try await assertPreviousSelectionRestored(after: .wrongTrack)
    }

    private func assertPreviousSelectionRestored(after failure: Fixture.Failure) async throws {
        let fixture = Fixture(failure: failure)
        let client = makeClient(fixture)
        let request = makeRequest()
        let original = try await client.resolve(request, forceTranscoding: true, initialTime: 12)
        do {
            _ = try await client.replacingBurnedSubtitle(92, in: original, playback: request)
            XCTFail("A failed replacement decision was accepted.")
        } catch {
            let calls = await fixture.calls
            XCTAssertEqual(calls.filter { $0.method == "PUT" }.map { $0.query["subtitleStreamID"] }, ["92", "71"])
            let stopped = try XCTUnwrap(calls.first { $0.path.hasSuffix("/stop") })
            let decisions = calls.filter { $0.path.hasSuffix("/decision") }
            XCTAssertEqual(stopped.query["session"], decisions.last?.query["session"])
            XCTAssertNotEqual(stopped.query["session"], Self.query(original.url)["session"])
        }
    }

    private let baseURL = URL(string: "https://plex.example/plex")!

    private func makeClient(_ fixture: Fixture) -> PlexStreamClient {
        PlexStreamClient(baseURL: baseURL, deviceID: "moonfin-plex-test", token: "fixture-token", transport: { try await fixture.send($0) })
    }

    private func makeRequest() -> PlaybackRequest {
        PlaybackRequest(title: "Fixture", itemID: "42", serverURL: baseURL, userID: "viewer", authorization: "",
                        accessToken: "fixture-token", usesJellyfinEDL: false, mediaSourceID: "17", serverKind: .plex)
    }

    private static func query(_ url: URL) -> [String: String] {
        Dictionary(uniqueKeysWithValues: (URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? [])
            .compactMap { item in item.value.map { (item.name, $0) } })
    }

    private actor Fixture {
        enum Failure { case reject, wrongTrack }

        struct Call: Sendable {
            let path: String
            let method: String
            let query: [String: String]
            let authenticated: Bool
        }

        let failure: Failure?
        private(set) var calls: [Call] = []

        init(failure: Failure? = nil) { self.failure = failure }

        func send(_ request: URLRequest) throws -> Data {
            let url = try XCTUnwrap(request.url)
            calls.append(.init(path: url.path, method: request.httpMethod ?? "", query: PlexBurnedSubtitleSwitchTests.query(url),
                               authenticated: request.value(forHTTPHeaderField: "X-Plex-Token") == "fixture-token"))
            if url.path.hasSuffix("/metadata/42") {
                return Data("""
                {"MediaContainer":{"Metadata":[{"ratingKey":"42","title":"Fixture","Media":[
                  {"id":16,"Part":[{"id":100,"key":"/library/parts/100/file.mp4","duration":24000}]},
                  {"id":17,"Part":[{"id":101,"key":"/library/parts/101/file.mp4","duration":10000,"Stream":[
                    {"streamType":3,"index":9,"id":99,"codec":"srt","displayTitle":"Other part"}]},
                    {"id":102,"key":"/library/parts/102/file.mp4","duration":14000,"Stream":[
                      {"streamType":3,"index":3,"id":71,"codec":"srt","displayTitle":"English","selected":true},
                      {"streamType":3,"index":4,"id":92,"codec":"srt","displayTitle":"French"},
                      {"streamType":3,"index":5,"id":93,"codec":"none","displayTitle":"Unsupported"},
                      {"streamType":3,"index":6,"id":94,"codec":"srt","key":"/library/streams/94"}]}]}
                ]}]}}
                """.utf8)
            }
            if url.path.hasSuffix("/decision"), let mutation = calls.last(where: { $0.method == "PUT" }) {
                if failure == .reject { throw PlaybackFailure("The fixture did not permit the replacement encoder.") }
                let id = failure == .wrongTrack ? 71 : mutation.query["subtitleStreamID"].flatMap(Int.init) ?? 0
                let streams: [[String: Any]] = id > 0 ? [["id": String(id), "streamType": 3, "decision": "burn"]] : []
                let part: [String: Any] = ["id": "102", "decision": "transcode", "Stream": streams]
                return try JSONSerialization.data(withJSONObject: ["MediaContainer": ["Metadata": [["Media": [["Part": [part]]]]]]])
            }
            return Data()
        }
    }
}
