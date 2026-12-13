import Foundation
import XCTest
@testable import MoonfinNative
#if os(iOS)
import AVFoundation
#endif

final class PlaybackTests: XCTestCase {
    // Ported from test/playback/edl_playback_policy_test.dart.
    func testEditarrExportAcceptsBOMCommentsMixedLineEndingsAndActionNames() throws {
        let policy = try EdlPlaybackPolicy.parse(
            "\u{feff}## Editarr Simple EDL\r\n"
                + "  ; note\n"
                + " // note\r"
                + "\t+0.5\t1.5e0\t0 trailing words\n"
                + ".5 1. MUTE\n"
                + "2 3 2\n3 4 Scene\n4 5 3\n5 6 CuT\n6 7 commercial\n"
                + "-2 0.25 1\n"
        )

        XCTAssertTrue(policy.hasActions)
        XCTAssertTrue(policy.shouldMute(at: 0))
        XCTAssertFalse(policy.shouldMute(at: 0.25))
        XCTAssertEqual(policy.skipTarget(at: 0.5), 1.5)
        XCTAssertTrue(policy.shouldMute(at: 0.999))
        XCTAssertFalse(policy.shouldMute(at: 1))
        XCTAssertNil(policy.skipTarget(at: 3))
        XCTAssertEqual(policy.skipTarget(at: 4), 7)
    }

    func testCutsAndMutesMergeUnorderedOverlappingAndAdjacentRanges() throws {
        let policy = try EdlPlaybackPolicy.parse(
            "20 25 commercial\n5 10 cut\n15 20 3\n9 16 0\n26 30 cut\n2 3 mute\n1 2.5 1\n3 4 1"
        )

        XCTAssertNil(policy.skipTarget(at: 4.999))
        XCTAssertEqual(policy.skipTarget(at: 5), 25)
        XCTAssertEqual(policy.skipTarget(at: 13), 25)
        XCTAssertNil(policy.skipTarget(at: 25))
        XCTAssertEqual(policy.skipTarget(at: 26), 30)
        XCTAssertFalse(policy.shouldMute(at: 0.999))
        XCTAssertTrue(policy.shouldMute(at: 1))
        XCTAssertTrue(policy.shouldMute(at: 2.5))
        XCTAssertTrue(policy.shouldMute(at: 3))
        XCTAssertFalse(policy.shouldMute(at: 4))
        XCTAssertEqual(policy.muteRanges, [1..<4])
    }

    func testEmptyExportsAndSceneMarkersHaveNoPlaybackActions() throws {
        for input in ["", "# no edits\n\n", "0 1 2\n1 2 scene"] {
            let policy = try EdlPlaybackPolicy.parse(input)
            XCTAssertFalse(policy.hasActions)
            XCTAssertNil(policy.skipTarget(at: 0))
            XCTAssertFalse(policy.shouldMute(at: 0))
        }
    }

    func testMalformedLaterRowsRejectTheEntireExportAndIdentifyTheLine() {
        let invalid = [
            "0 1", "0,5 1 mute", "1 1 cut", "2 1 cut", "/ 0 1 3", "0 1 skip",
            "0 1 4", "NaN 1 cut", "0 Infinity mute", "0 1e99 cut"
        ]

        for row in invalid {
            XCTAssertThrowsError(try EdlPlaybackPolicy.parse("# export\r\n0 1 1\r" + row)) {
                XCTAssertTrue($0.localizedDescription.contains("line 3"), row)
            }
        }
    }

    // Behavioral port of startup, observed cuts, explicit seeks and final cut
    // coverage from test/playback/playback_manager_edl_test.dart.
    func testResumeAndObservedCutsUseTheOriginalMediaTimeline() throws {
        let policy = try EdlPlaybackPolicy.parse("42 47 cut\n47 49 mute")
        let timeline = PlaybackTimeline(policy: policy, offset: 30, duration: 120)

        let resume = timeline.resolve(mediaTime: 40)
        XCTAssertEqual(resume.playerTime, 10)
        XCTAssertFalse(resume.isMuted)

        let observedCut = timeline.resolve(playerTime: 12)
        XCTAssertEqual(observedCut.mediaTime, 47)
        XCTAssertEqual(observedCut.playerTime, 17)
        XCTAssertTrue(observedCut.isMuted)

        XCTAssertFalse(timeline.resolve(playerTime: 19).isMuted)
    }

    func testPartTimelineKeepsTheExactPlayerSampleUnlessTheEditMovesIt() throws {
        let localSample = 0.200112
        let offset: Double = 20
        let unedited = PlaybackTimeline(policy: nil, offset: offset, duration: 44).resolve(playerTime: localSample)
        XCTAssertEqual(unedited.mediaTime, offset + localSample)
        XCTAssertEqual(unedited.playerTime, localSample)
        XCTAssertFalse(unedited.isMuted)

        let policy = try EdlPlaybackPolicy.parse("20.1 20.3 mute\n22 23 cut")
        let timeline = PlaybackTimeline(policy: policy, offset: offset, duration: 44)
        let muted = timeline.resolve(playerTime: localSample)
        XCTAssertTrue(muted.isMuted)
        XCTAssertEqual(muted.playerTime, localSample)

        let skip = timeline.resolve(playerTime: 2.25)
        XCTAssertEqual(skip.mediaTime, 23)
        XCTAssertEqual(skip.playerTime, 3)
        XCTAssertFalse(skip.isMuted)
        XCTAssertTrue(timeline.resolve(playerTime: 24).isFinished)
    }

    func testARequestedPositionInsideACutCanLandInAMute() throws {
        let policy = try EdlPlaybackPolicy.parse("0 4 cut\n4 8 commercial\n8 10 mute")
        let timeline = PlaybackTimeline(policy: policy)

        let start = timeline.resolve(mediaTime: 0)
        XCTAssertEqual(start.playerTime, 8)
        XCTAssertTrue(start.isMuted)

        let seek = timeline.resolve(mediaTime: 6)
        XCTAssertEqual(seek.playerTime, 8)
        XCTAssertTrue(seek.isMuted)
        XCTAssertFalse(timeline.resolve(mediaTime: 12).isMuted)
    }

    func testFinalCutCompletesAtTheRuntime() throws {
        let policy = try EdlPlaybackPolicy.parse("80 125 cut")
        let finish = PlaybackTimeline(policy: policy, duration: 120).resolve(mediaTime: 90)

        XCTAssertEqual(finish.mediaTime, 120)
        XCTAssertTrue(finish.isFinished)
    }

    func testFractionalCutEndDoesNotRoundDownIntoTheCut() throws {
        let policy = try EdlPlaybackPolicy.parse("0 4.000123 cut\n8 10.000123 cut")
        let timeline = PlaybackTimeline(policy: policy)

        XCTAssertEqual(timeline.resolve(mediaTime: 0).playerTime, 4.000123)
        XCTAssertEqual(timeline.resolve(mediaTime: 9).playerTime, 10.000123)
    }

    // Ported from test/playback/jellyfin_edl_service_test.dart.
    func testEDLExportUsesBasePathActiveAuthorizationAndSelectedVersion() async throws {
        let service = service(response: "0 1 mute\n2 3 cut".data(using: .utf8)!) { request in
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.url?.path, "/jellyfin/Plugins/Edl/ByItem/" + self.itemID)
            let url = try XCTUnwrap(request.url)
            XCTAssertEqual(
                URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
                [URLQueryItem(name: "mediaSourceId", value: self.versionID)]
            )
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), self.authorization)
        }

        let policy = try await service.load(itemID: itemID, mediaSourceID: versionID)
        XCTAssertTrue(try XCTUnwrap(policy).shouldMute(at: 0))
        XCTAssertEqual(policy?.skipTarget(at: 2), 3)
    }

    func testAnAbsentExportReturnsNoPolicyAndOmitsAnUnspecifiedVersion() async throws {
        let service = service(status: 404) { request in
            XCTAssertNil(request.url?.query)
        }
        let policy = try await service.load(itemID: itemID, mediaSourceID: nil)
        XCTAssertNil(policy)
    }

    func testSameOriginRedirectPreservesTheSelectedVersionAndAuthorization() throws {
        let originalURL = server.appending(path: "Plugins/Edl/ByItem").appending(component: itemID)
            .appending(queryItems: [URLQueryItem(name: "mediaSourceId", value: versionID)])
        var original = URLRequest(url: originalURL)
        original.setValue(authorization, forHTTPHeaderField: "Authorization")

        let destination = URL(string: "https://example.test/canonical/jellyfin/Plugins/Edl/ByItem/" + itemID)!
        let redirect = try XCTUnwrap(PlaybackHTTP.redirectedRequest(from: original, to: URLRequest(url: destination)))
        XCTAssertEqual(redirect.url?.path, destination.path)
        XCTAssertEqual(redirect.url?.query, originalURL.query)
        XCTAssertEqual(redirect.value(forHTTPHeaderField: "Authorization"), authorization)

        let differentOrigin = URLRequest(url: URL(string: "https://another.example.test/edl")!)
        XCTAssertNil(PlaybackHTTP.redirectedRequest(from: original, to: differentOrigin))
    }

    func testDynamicMediaSourceDoesNotFallBackToTheDefaultExport() async throws {
        let service = service { _ in XCTFail("Should leave plugin untouched for a dynamic source") }
        let policy = try await service.load(itemID: itemID, mediaSourceID: "dynamic-stream")
        XCTAssertNil(policy)
    }

    func testInvalidExportRetainsPluginDiagnosticsAndStatus() async throws {
        let diagnostics = Data(#"{"Diagnostics":[{"LineNumber":3,"Message":"Unsupported action"}]}"#.utf8)

        do {
            _ = try await service(status: 422, response: diagnostics)
                .load(itemID: itemID, mediaSourceID: versionID)
            XCTFail("Expected an invalid-export error")
        } catch let error as JellyfinEdlError {
            XCTAssertEqual(error.statusCode, 422)
            XCTAssertTrue(error.localizedDescription.contains("Line 3"))
            XCTAssertTrue(error.localizedDescription.contains("Unsupported action"))
        }
    }

    func testServerErrorIsDistinctFromMissingExport() async throws {
        do {
            _ = try await service(status: 500).load(itemID: itemID, mediaSourceID: nil)
            XCTFail("Expected a server error")
        } catch let error as JellyfinEdlError {
            XCTAssertEqual(error.statusCode, 500)
        }
    }

    func testBOMExportsAreDecodedAcrossUTF16AndUTF32ByteOrders() async throws {
        let encodings: [String.Encoding] = [
            .utf16LittleEndian, .utf16BigEndian, .utf32LittleEndian, .utf32BigEndian
        ]

        for encoding in encodings {
            let data = try XCTUnwrap("\u{feff}# 🎬\n0 1 mute".data(using: encoding))
            let policy = try await service(response: data).load(itemID: itemID, mediaSourceID: versionID)
            XCTAssertTrue(try XCTUnwrap(policy).shouldMute(at: 0))
            XCTAssertFalse(try XCTUnwrap(policy).shouldMute(at: 1))
        }
    }

    func testOversizedExportIsRejected() async throws {
        do {
            _ = try await service(response: Data(repeating: 35, count: 1_048_577))
                .load(itemID: itemID, mediaSourceID: nil)
            XCTFail("Expected an oversized-export error")
        } catch let error as JellyfinEdlError {
            XCTAssertTrue(error.localizedDescription.contains("1 MiB"))
        }
    }

    private let server = URL(string: "https://example.test/jellyfin")!
    private let itemID = "00112233445566778899aabbccddeeff"
    private let versionID = "ffeeddcc-bbaa-9988-7766-554433221100"
    private let authorization = #"MediaBrowser Client="Moonfin", Token="current-user-token""#

    private func service(
        status: Int = 200,
        response: Data = Data(),
        inspect: @escaping (URLRequest) throws -> Void = { _ in }
    ) -> JellyfinEdlService {
        JellyfinEdlService(serverURL: server, authorization: authorization) { request in
            try inspect(request)
            let url = try XCTUnwrap(request.url)
            let http = try XCTUnwrap(HTTPURLResponse(
                url: url, statusCode: status, httpVersion: nil, headerFields: nil
            ))
            return (response, http)
        }
    }
}

#if os(iOS)
final class NativePlayerTests: XCTestCase {
    // Player-level translations of startup cuts, mute and failure choices
    // from test/playback/playback_manager_edl_test.dart using bundled media.
    @MainActor
    func testStartupSeeksPastACutAndAppliesTheNextMute() async throws {
        let session = try NativePlayerSession(request: demoRequest(), editLoader: { _, _ in
            try EdlPlaybackPolicy.parse("0 4 cut\n4 8 mute")
        })
        defer { session.stop() }

        await session.start()

        XCTAssertNil(session.prompt)
        XCTAssertNotNil(session.player.currentItem)
        XCTAssertTrue(session.player.isMuted)
        XCTAssertEqual(session.player.currentTime().seconds, 4, accuracy: 0.5)
    }

    @MainActor
    func testStartupInsideTheFinalCutFinishesWithoutOpeningMedia() async throws {
        var request = try demoRequest()
        request.resumeTicks = 160_000_000
        request.runtimeTicks = 180_000_000
        let session = NativePlayerSession(request: request, editLoader: { _, _ in
            try EdlPlaybackPolicy.parse("15 22 cut")
        })
        defer { session.stop() }

        await session.start()

        XCTAssertTrue(session.isFinished)
        XCTAssertNil(session.player.currentItem)
    }

    @MainActor
    func testPlaybackWaitsForExplicitApprovalWhenEditLookupFails() async throws {
        let session = try NativePlayerSession(request: demoRequest(), editLoader: { _, _ in
            throw PlaybackFailure("Edit service unavailable")
        })
        defer { session.stop() }

        await session.start()

        XCTAssertEqual(session.prompt, .edit("Edit service unavailable"))
        XCTAssertNil(session.player.currentItem)

        await session.playWithoutEdits()

        XCTAssertNil(session.prompt)
        XCTAssertNotNil(session.player.currentItem)
        XCTAssertFalse(session.player.isMuted)
    }

    @MainActor
    func testLocalFileStartsAtSavedPositionAndReportsItOnClose() async throws {
        var request = try demoRequest()
        request.resumeTicks = 30_000_000
        var reported: [Int64] = []
        let session = NativePlayerSession(request: request, onPosition: { reported.append($0) })

        await session.start()
        defer { session.stop() }

        XCTAssertNil(session.prompt)
        XCTAssertEqual(session.player.currentTime().seconds, 3, accuracy: 0.5)
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(reported.first), request.resumeTicks)

        session.stop()

        XCTAssertGreaterThanOrEqual(reported.count, 2)
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(reported.last), request.resumeTicks)
    }

    private func demoRequest() throws -> PlaybackRequest {
        let url = try XCTUnwrap(Bundle.main.url(forResource: "Demo", withExtension: "mp4"))
        return PlaybackRequest(
            title: "Demo", itemID: "demo-edl", serverURL: nil, userID: "", authorization: "",
            accessToken: "", usesJellyfinEDL: true, localURL: url
        )
    }
}
#endif
