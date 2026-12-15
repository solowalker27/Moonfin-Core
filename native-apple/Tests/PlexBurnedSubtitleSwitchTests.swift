import AVFoundation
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

    func testPremierePlexHLSAppliesOneAudioOnlyPartWriteAndUsesTheVerifiedEncoder() async throws {
        for mode in [HLSAudioFixture.Mode.applied, .alreadySelected, .lostReceipt] {
            let fixture = HLSAudioFixture(mode)
            let client = makeHLSAudioClient(fixture)
            let request = hlsAudioRequest()
            let stream: PlaybackServer.Stream
            do {
                stream = try await client.resolve(request, forceTranscoding: true, initialTime: 12)
            } catch {
                let calls = await fixture.calls
                return XCTFail("The encoder could not be prepared after \(calls.map(\.path)): \(error.localizedDescription)")
            }
            XCTAssertEqual(stream.method, "Transcode")
            XCTAssertEqual(stream.sourceID, "17")
            XCTAssertEqual(stream.plexPart?.id, 102)
            XCTAssertEqual(stream.partOffset, 0)
            XCTAssertEqual(stream.preferredExternalSubtitle, 6)
            XCTAssertTrue(stream.usesPlexPreplaySubtitle)
            XCTAssertNil(stream.preferredPlexAudio, "The encoder supplies the selected audio in HLS.")
            XCTAssertEqual(stream.url.path, "/plex/video/:/transcode/universal/start.m3u8")
            let query = Self.query(stream.url)
            XCTAssertEqual(query["mediaIndex"], "1")
            XCTAssertEqual(query["partIndex"], "0")
            XCTAssertEqual(query["subtitles"], "none")
            XCTAssertNil(query["audioStreamID"])
            XCTAssertNil(query["subtitleStreamID"])
            let calls = await fixture.calls
            let writes = calls.filter { $0.method == "PUT" }
            XCTAssertEqual(writes.count, mode == .alreadySelected ? 0 : 1)
            if let write = writes.first {
                XCTAssertEqual(write.path, "/plex/library/parts/102")
                XCTAssertEqual(write.query, ["audioStreamID": "82", "allParts": "0"])
            }
            XCTAssertEqual(calls.map(\.method), mode == .alreadySelected ? ["GET", "GET"] : ["GET", "PUT", "GET", "GET"])
            XCTAssertEqual(calls.last?.query["session"], query["session"])
            XCTAssertTrue(calls.allSatisfy(\.authenticated))
        }
    }

    func testPremierePlexHLSChecksAnUncertainPreferenceWithoutRepeatingTheWrite() async throws {
        let fixture = HLSAudioFixture(.unconfirmed)
        let client = makeHLSAudioClient(fixture)
        let request = hlsAudioRequest()
        do {
            _ = try await client.resolve(request, forceTranscoding: true)
            XCTFail("HLS must wait for the saved Plex audio readback.")
        } catch is PlaybackFailure { }
        let uncertain = await fixture.calls
        XCTAssertEqual(uncertain.map(\.method), ["GET", "PUT", "GET"])
        XCTAssertFalse(uncertain.contains { $0.path.hasSuffix("/decision") })
        let resumed = try await client.resolve(request, forceTranscoding: true)
        XCTAssertEqual(resumed.method, "Transcode")
        let confirmed = await fixture.calls
        XCTAssertEqual(confirmed.map(\.method), ["GET", "PUT", "GET", "GET", "GET"])
        XCTAssertEqual(confirmed.filter { $0.method == "PUT" }.count, 1)
    }

    func testPremierePlexHLSKeepsConcurrentAttemptsFromWritingTheSameFileTwice() async throws {
        let fixture = HLSAudioFixture(.applied)
        let started = AsyncStream<Void>.makeStream()
        let release = AsyncStream<Void>.makeStream()
        defer {
            started.continuation.finish()
            release.continuation.finish()
        }
        let client = PlexStreamClient(baseURL: baseURL, deviceID: "moonfin-plex-test", token: "fixture-token", transport: { request in
            if request.httpMethod == "PUT" {
                started.continuation.yield(())
                _ = await release.stream.first { _ in true }
            }
            return try await fixture.send(request)
        })
        let request = hlsAudioRequest()
        let first = Task {
            defer { started.continuation.finish() }
            return try await client.resolve(request, forceTranscoding: true)
        }
        guard await started.stream.first(where: { _ in true }) != nil else {
            _ = try await first.value
            return XCTFail("The first request must reach its authorized preference write.")
        }
        do {
            _ = try await client.resolve(request, forceTranscoding: true)
            XCTFail("A competing request must wait for the active audio preference change.")
        } catch is PlaybackFailure { }
        let inFlight = await fixture.calls
        XCTAssertEqual(inFlight.map(\.method), ["GET"])
        release.continuation.yield(())
        let completed = try await first.value
        XCTAssertEqual(completed.method, "Transcode")
        let total = await fixture.calls
        XCTAssertEqual(total.filter { $0.method == "PUT" }.count, 1)
        XCTAssertEqual(total.filter { $0.path.hasSuffix("/decision") }.count, 1)
    }

    func testPremierePlexHLSRejectsChangedCaptionsAndStopsAnIncorrectEncoder() async throws {
        for mode in [HLSAudioFixture.Mode.changedCaption, .wrongDecision, .wrongPart] {
            let fixture = HLSAudioFixture(mode)
            let client = makeHLSAudioClient(fixture)
            do {
                _ = try await client.resolve(hlsAudioRequest(), forceTranscoding: true)
                XCTFail("An unverified caption preference, encoder audio or media part cannot start HLS.")
            } catch let failure as PlaybackFailure {
                XCTAssertFalse(failure.message.contains("Chromecast"))
                if mode == .wrongPart { XCTAssertTrue(failure.message.contains("encoder for this file")) }
            }
            let calls = await fixture.calls
            XCTAssertEqual(calls.filter { $0.method == "PUT" }.count, 1)
            let decisions = calls.filter { $0.path.hasSuffix("/decision") }
            let stops = calls.filter { $0.path.hasSuffix("/stop") }
            XCTAssertEqual(decisions.count, mode == .changedCaption ? 0 : 1)
            XCTAssertEqual(stops.count, decisions.count)
            if let stop = stops.first {
                XCTAssertEqual(stop.query["session"], decisions.first?.query["session"])
                XCTAssertEqual(stop.query["X-Plex-Session-Identifier"], stop.query["session"])
            }
        }
    }

    func testCappedPlexAudioSwitchVerifiesOneFileWriteAndPinsTheNewEncoderToTheOldTimeline() async throws {
        for mode in [HLSAudioFixture.Mode.applied, .lostReceipt, .alreadySelected] {
            let fixture = HLSAudioFixture(mode, capped: true)
            let client = makeHLSAudioClient(fixture)
            let request = cappedAudioRequest()
            let original = try await client.resolve(request, forceTranscoding: true)
            XCTAssertEqual(original.verifiedPlexNextUpBitrate, 4_000_000)
            XCTAssertEqual(original.plexPart?.selectedAudioID, 81)
            XCTAssertEqual(original.preferredExternalSubtitle, 3)
            let chosen = try XCTUnwrap(original.plexPart?.preplayAudio?.choices.first { $0.id == 82 })
            if mode == .alreadySelected { await fixture.selectAudioBeforeSwitch() }
            let replacement = try await client.replacingCappedAudio(chosen, in: original, playback: request)
            XCTAssertEqual(replacement.verifiedPlexNextUpBitrate, 4_000_000)
            XCTAssertEqual(replacement.plexPart?.id, original.plexPart?.id)
            XCTAssertEqual(replacement.sourceID, original.sourceID)
            XCTAssertEqual(replacement.plexPart?.selectedAudioID, 82)
            XCTAssertEqual(replacement.preferredExternalSubtitle, original.preferredExternalSubtitle)
            XCTAssertEqual(replacement.sessionID, original.sessionID)
            XCTAssertNotEqual(replacement.encoderSessionID, original.sessionID)
            let query = Self.query(replacement.url)
            XCTAssertEqual(query["session"], replacement.encoderSessionID)
            XCTAssertEqual(query["maxVideoBitrate"], "4000")
            XCTAssertEqual(query["mediaIndex"], "1")
            XCTAssertEqual(query["partIndex"], "0")
            XCTAssertEqual(query["subtitles"], "none")
            let calls = await fixture.calls
            let writes = calls.filter { $0.method == "PUT" }
            XCTAssertEqual(writes.count, mode == .alreadySelected ? 0 : 1)
            XCTAssertEqual(calls.map(\.method), mode == .alreadySelected ? ["GET", "GET", "GET", "GET"]
                           : ["GET", "GET", "GET", "PUT", "GET", "GET"])
            XCTAssertFalse(calls.contains { $0.path.hasSuffix("/stop") })
            XCTAssertTrue(calls.allSatisfy(\.authenticated))
        }
    }

    func testCappedPlexAudioRefusesStaleScopeAndReleasesOnlyAnIncorrectCandidateEncoder() async throws {
        for mode in [HLSAudioFixture.Mode.unconfirmed, .changedCaption, .wrongDecision, .wrongPart] {
            let fixture = HLSAudioFixture(mode, capped: true)
            let client = makeHLSAudioClient(fixture)
            let request = cappedAudioRequest()
            let original = try await client.resolve(request, forceTranscoding: true)
            let chosen = try XCTUnwrap(original.plexPart?.preplayAudio?.choices.first { $0.id == 82 })
            var wrongDevice = request
            wrongDevice.deviceID = "unrelated-device"
            do {
                _ = try await client.replacingCappedAudio(chosen, in: original, playback: wrongDevice)
                XCTFail("An unrelated device may not change the active file.")
            } catch is PlaybackFailure { }
            let scopeCalls = await fixture.calls
            XCTAssertEqual(scopeCalls.map(\.method), ["GET", "GET"])
            do {
                _ = try await client.replacingCappedAudio(chosen, in: original, playback: request)
                XCTFail("An unconfirmed part, track, or caption cannot replace the active encoder.")
            } catch let failure as PlaybackFailure {
                XCTAssertEqual(failure.message, "Plex couldn’t verify the selected audio for this file.")
            }
            let calls = await fixture.calls
            XCTAssertEqual(calls.filter { $0.method == "PUT" }.count, 1)
            let decisions = calls.filter { $0.path.hasSuffix("/decision") }
            let stops = calls.filter { $0.path.hasSuffix("/stop") }
            let attemptedEncoder = mode == .wrongDecision || mode == .wrongPart
            XCTAssertEqual(decisions.count, attemptedEncoder ? 2 : 1)
            XCTAssertEqual(stops.count, attemptedEncoder ? 1 : 0)
            if let stop = stops.first {
                XCTAssertEqual(stop.query["session"], decisions.last?.query["session"])
                XCTAssertNotEqual(stop.query["session"], original.sessionID)
            }
        }
    }

    func testCappedPlexNextUpPersistsOneUniqueAudioMatchOnlyAfterScopedReadback() async throws {
        for mode in [HLSAudioFixture.Mode.applied, .lostReceipt, .alreadySelected] {
            let fixture = HLSAudioFixture(mode, capped: true, nextUp: true)
            if mode == .alreadySelected { await fixture.selectAudioBeforeSwitch() }
            let client = makeHLSAudioClient(fixture)
            let request = try cappedAudioNextUpRequest(language: "ja")
            let successor = try await client.resolve(request, forceTranscoding: true)
            XCTAssertEqual(successor.method, "Transcode")
            XCTAssertEqual(successor.sourceID, "17")
            XCTAssertEqual(successor.plexPart?.id, 102)
            XCTAssertEqual(successor.plexPart?.selectedAudioID, 82)
            XCTAssertEqual(successor.preferredExternalSubtitle, 3)
            XCTAssertEqual(successor.verifiedPlexNextUpBitrate, 4_000_000)
            let calls = await fixture.calls
            let written = calls.filter { $0.method == "PUT" }
            XCTAssertEqual(written.count, mode == .alreadySelected ? 0 : 1)
            if let update = written.first {
                XCTAssertEqual(update.path, "/plex/library/parts/102")
                XCTAssertEqual(update.query, ["audioStreamID": "82", "allParts": "0"])
            }
            XCTAssertEqual(calls.map(\.method), mode == .alreadySelected ? ["GET", "GET"] : ["GET", "PUT", "GET", "GET"])
            XCTAssertEqual(Self.query(successor.url)["session"], calls.last?.query["session"])
            XCTAssertTrue(calls.allSatisfy(\.authenticated))
        }
    }

    func testCappedPlexNextUpKeepsTheSavedDefaultForAmbiguousAudioOrNoExplicitChoice() async throws {
        for language in ["es", "fr", nil] {
            let fixture = HLSAudioFixture(.applied, capped: true, nextUp: true)
            let client = makeHLSAudioClient(fixture)
            let successor = try await client.resolve(cappedAudioNextUpRequest(language: language), forceTranscoding: true)
            XCTAssertEqual(successor.plexPart?.selectedAudioID, 81)
            XCTAssertEqual(successor.preferredExternalSubtitle, 3)
            let calls = await fixture.calls
            XCTAssertEqual(calls.map(\.method), ["GET", "GET"])
        }
    }

    func testCappedPlexNextUpRefusesChangedFileScopeAndUnverifiedTrack() async throws {
        for mode in [HLSAudioFixture.Mode.applied, .refusedPreference, .unconfirmed, .changedCaption, .wrongDecision, .wrongPart] {
            let fixture = HLSAudioFixture(mode, capped: true, nextUp: true)
            let client = makeHLSAudioClient(fixture)
            var request = try cappedAudioNextUpRequest(language: "ja")
            if mode == .applied {
                request.requiredPlexNextUpFile = PlexDirectEpisodeFile(sourceID: "17", partID: 102,
                                                                      key: "/library/parts/102/changed.mp4")
            }
            do {
                _ = try await client.resolve(request, forceTranscoding: true)
                XCTFail("A changed file, caption or audio encoder must not open the successor.")
            } catch is PlaybackFailure { }
            let calls = await fixture.calls
            let decisions = calls.filter { $0.path.hasSuffix("/decision") }
            let stops = calls.filter { $0.path.hasSuffix("/stop") }
            let attemptsEncoder = mode == .wrongDecision || mode == .wrongPart
            XCTAssertEqual(calls.filter { $0.method == "PUT" }.count, mode == .applied ? 0 : 1)
            XCTAssertEqual(decisions.count, attemptsEncoder ? 1 : 0)
            XCTAssertEqual(stops.count, decisions.count)
            if mode == .refusedPreference { XCTAssertEqual(calls.map(\.method), ["GET", "PUT", "GET"]) }
            if let stop = stops.first { XCTAssertEqual(stop.query["session"], decisions.first?.query["session"]) }
        }

        let staleFixture = HLSAudioFixture(.applied, capped: true, nextUp: true)
        let client = makeHLSAudioClient(staleFixture)
        var stale = try cappedAudioNextUpRequest(language: "ja")
        stale.deviceID = "other-device"
        do {
            _ = try await client.resolve(stale, forceTranscoding: true)
            XCTFail("A different device scope must not authorize a carried preference.")
        } catch is PlaybackFailure { }
        let staleCalls = await staleFixture.calls
        XCTAssertTrue(staleCalls.isEmpty)

        let denied = HLSAudioFixture(.scopeDenied, capped: true, nextUp: true)
        do {
            _ = try await makeHLSAudioClient(denied).resolve(cappedAudioNextUpRequest(language: "ja"), forceTranscoding: true)
            XCTFail("Revoked access to the successor cannot be used to save an audio preference.")
        } catch MediaServerError.http(403) { }
        let deniedCalls = await denied.calls
        XCTAssertEqual(deniedCalls.map(\.method), ["GET"])
    }

    func testCappedPlexNextUpOffVerifiesTheSavedSRTIsLocalAndOnlyWritesExplicitAudio() async throws {
        for audioLanguage in [nil, "ja"] {
            let fixture = HLSAudioFixture(.applied, capped: true, nextUp: true, subtitleDecision: "ignore")
            let client = makeHLSAudioClient(fixture)
            var request = try cappedAudioNextUpRequest(language: audioLanguage)
            request.requiredPlexNextUpSubtitleOff = true
            let successor = try await client.resolve(request, forceTranscoding: true)
            XCTAssertTrue(successor.allowsCappedPlexSubtitleOff)
            XCTAssertEqual(successor.preferredExternalSubtitle, 3)
            XCTAssertEqual(successor.plexPart?.selectedAudioID, audioLanguage == nil ? 81 : 82)
            XCTAssertEqual(successor.verifiedPlexNextUpBitrate, 4_000_000)
            let calls = await fixture.calls
            XCTAssertEqual(calls.map(\.method), audioLanguage == nil ? ["GET", "GET"] : ["GET", "PUT", "GET", "GET"])
            let writes = calls.filter { $0.method == "PUT" }
            if let write = writes.first {
                XCTAssertEqual(write.query, ["audioStreamID": "82", "allParts": "0"])
            }
            XCTAssertEqual(calls.last?.query["subtitles"], "none")
            XCTAssertEqual(Self.query(successor.url)["subtitles"], "none")
        }
    }

    func testCappedPlexNextUpOffRejectsServerCaptionDeliveryForACompatibleSidecar() async throws {
        for delivery in ["copy", "burn"] {
            let fixture = HLSAudioFixture(.applied, capped: true, nextUp: true, subtitleDecision: delivery)
            let client = makeHLSAudioClient(fixture)
            var request = try cappedAudioNextUpRequest(language: nil)
            request.requiredPlexNextUpSubtitleOff = true
            do {
                _ = try await client.resolve(request, forceTranscoding: true)
                XCTFail("An encoder delivering subtitles cannot honor the local Off choice.")
            } catch is PlaybackFailure { }
            let calls = await fixture.calls
            XCTAssertEqual(calls.map(\.method), ["GET", "GET", "GET"])
            let decision = try XCTUnwrap(calls.first { $0.path.hasSuffix("/decision") })
            let stopped = try XCTUnwrap(calls.first { $0.path.hasSuffix("/stop") })
            XCTAssertEqual(decision.query["session"], stopped.query["session"])
        }
    }

    func testCappedPlexNextUpOffLeavesAnIncompatibleSavedSubtitleToTheOrdinaryEncoderPolicy() async throws {
        let fixture = HLSAudioFixture(.applied, capped: true, nextUp: true, subtitleDecision: "burn", compatibleSidecar: false)
        let client = makeHLSAudioClient(fixture)
        var request = try cappedAudioNextUpRequest(language: nil)
        request.requiredPlexNextUpSubtitleOff = true
        let successor = try await client.resolve(request, forceTranscoding: true)
        XCTAssertFalse(successor.allowsCappedPlexSubtitleOff)
        XCTAssertNil(successor.preferredExternalSubtitle)
        XCTAssertEqual(successor.selectedBurnedSubtitleID, 71)
        let calls = await fixture.calls
        XCTAssertEqual(calls.map(\.method), ["GET", "GET"])
        XCTAssertEqual(calls.last?.query["subtitles"], "burn")
    }

    func testCappedPlexNextUpLocallyMatchesTheFullNamedSRTWithoutWritingSubtitlePreferences() async throws {
        for audioLanguage in [nil, "ja"] {
            let fixture = HLSAudioFixture(.applied, capped: true, nextUp: true, subtitleDecision: "ignore", namedSidecar: .unique)
            let client = makeHLSAudioClient(fixture)
            var request = try cappedAudioNextUpRequest(language: audioLanguage)
            request.requiredPlexNextUpSidecar = try XCTUnwrap(PlaybackEpisodeTrackIdentity(language: "ja", title: "Japanese"))
            let successor = try await client.resolve(request, forceTranscoding: true)
            XCTAssertEqual(successor.nextUpPlexExternalSubtitle?.plexSource?.path, "/library/streams/120")
            XCTAssertEqual(successor.preferredExternalSubtitle, 3)
            XCTAssertEqual(successor.plexPart?.selectedAudioID, audioLanguage == nil ? 81 : 82)
            XCTAssertTrue(successor.allowsCappedPlexSubtitleOff)
            XCTAssertEqual(successor.verifiedPlexNextUpBitrate, 4_000_000)
            let calls = await fixture.calls
            XCTAssertEqual(calls.map(\.method), audioLanguage == nil ? ["GET", "GET"] : ["GET", "PUT", "GET", "GET"])
            let writes = calls.filter { $0.method == "PUT" }
            if let write = writes.first {
                XCTAssertEqual(write.query, ["audioStreamID": "82", "allParts": "0"])
            }
            XCTAssertTrue(calls.allSatisfy(\.authenticated))
            XCTAssertEqual(Self.query(successor.url)["subtitles"], "none")
            XCTAssertNil(Self.query(successor.url)["subtitleStreamID"])
        }
    }

    func testCappedPlexNextUpNamedSRTKeepsTheSavedCaptionWhenItsLocalDeliveryIsUnproven() async throws {
        for (sidecar, decision) in [(HLSAudioFixture.NamedSidecar.ambiguous, "ignore"), (.forcedOnly, "ignore"),
                                    (.remote, "ignore"), (.unique, "burn"), (.unique, "copy")] {
            let fixture = HLSAudioFixture(.applied, capped: true, nextUp: true, subtitleDecision: decision, namedSidecar: sidecar)
            let client = makeHLSAudioClient(fixture)
            var request = try cappedAudioNextUpRequest(language: nil)
            request.requiredPlexNextUpSidecar = try XCTUnwrap(PlaybackEpisodeTrackIdentity(language: "ja", title: "Japanese"))
            let successor = try await client.resolve(request, forceTranscoding: true)
            XCTAssertNil(successor.nextUpPlexExternalSubtitle)
            XCTAssertEqual(successor.preferredExternalSubtitle, 3)
            let calls = await fixture.calls
            XCTAssertEqual(calls.map(\.method), ["GET", "GET"])
            XCTAssertTrue(calls.allSatisfy(\.authenticated))
        }
    }

    func testCappedPlexNextUpNamedSRTRequiresTheExactAuthorizedScopeBeforeReadingMetadata() async throws {
        let fixture = HLSAudioFixture(.applied, capped: true, nextUp: true, subtitleDecision: "ignore", namedSidecar: .unique)
        var request = try cappedAudioNextUpRequest(language: nil)
        request.requiredPlexNextUpSidecar = try XCTUnwrap(PlaybackEpisodeTrackIdentity(language: "ja", title: "Japanese"))
        request.deviceID = "different-device"
        do {
            _ = try await makeHLSAudioClient(fixture).resolve(request, forceTranscoding: true)
            XCTFail("Carried viewing preferences are scoped to the authorized Plex playback device.")
        } catch is PlaybackFailure { }
        let calls = await fixture.calls
        XCTAssertTrue(calls.isEmpty)
    }

    func testCappedPlexNextUpEmbeddedWritesOnlyChangedScopedTracksAndRequiresTheExactBurn() async throws {
        let scenarios: [(HLSAudioFixture.EmbeddedMode, String?, [String: String]?)] = [
            (.chosen, nil, ["subtitleStreamID": "130", "allParts": "0"]),
            (.chosen, "ja", ["subtitleStreamID": "130", "audioStreamID": "82", "allParts": "0"]),
            (.lostReceipt, "ja", ["subtitleStreamID": "130", "audioStreamID": "82", "allParts": "0"]),
            (.alreadySelected, nil, nil)
        ]
        let french = try XCTUnwrap(PlaybackEpisodeTrackIdentity(language: "fr", title: "French"))
        for (mode, audioLanguage, expectedWrite) in scenarios {
            let fixture = HLSAudioFixture(.applied, capped: true, nextUp: true, subtitleDecision: "ignore",
                                          cappedEmbedded: mode)
            var request = try cappedAudioNextUpRequest(language: audioLanguage)
            request.requiredPlexNextUpEmbedded = french
            let stream = try await makeHLSAudioClient(fixture).resolve(request, forceTranscoding: true)
            XCTAssertEqual(stream.verifiedPlexNextUpBitrate, 4_000_000)
            XCTAssertEqual(stream.verifiedCappedPlexEmbeddedSubtitle, french)
            XCTAssertEqual(stream.selectedBurnedSubtitleID, 130)
            XCTAssertEqual(stream.plexPart?.selectedAudioID, audioLanguage == nil ? 81 : 82)
            XCTAssertNil(stream.preferredExternalSubtitle)
            XCTAssertEqual(Self.query(stream.url)["subtitles"], "burn")
            let calls = await fixture.calls
            XCTAssertEqual(calls.map(\.method), expectedWrite == nil ? ["GET", "GET"] : ["GET", "PUT", "GET", "GET"])
            XCTAssertEqual(calls.filter { $0.method == "PUT" }.first?.query, expectedWrite)
            XCTAssertTrue(calls.allSatisfy(\.authenticated))
        }
    }

    func testCappedPlexNextUpEmbeddedPreservesTheSavedSRTForAmbiguityAndForcedOnly() async throws {
        for mode in [HLSAudioFixture.EmbeddedMode.ambiguous, .forcedOnly] {
            let fixture = HLSAudioFixture(.applied, capped: true, nextUp: true, subtitleDecision: "ignore",
                                          cappedEmbedded: mode)
            var request = try cappedAudioNextUpRequest(language: nil)
            request.requiredPlexNextUpEmbedded = try XCTUnwrap(PlaybackEpisodeTrackIdentity(language: "fr", title: "French"))
            let stream = try await makeHLSAudioClient(fixture).resolve(request, forceTranscoding: true)
            XCTAssertEqual(stream.preferredExternalSubtitle, 3)
            XCTAssertNil(stream.verifiedCappedPlexEmbeddedSubtitle)
            XCTAssertNil(stream.selectedBurnedSubtitleID)
            let calls = await fixture.calls
            XCTAssertEqual(calls.map(\.method), ["GET", "GET"])
            XCTAssertEqual(calls.last?.query["subtitles"], "none")
        }
    }

    func testCappedPlexNextUpEmbeddedReadbackRefusalAndWrongBurnCannotOpenTheSuccessor() async throws {
        for mode in [HLSAudioFixture.EmbeddedMode.refused, .wrongBurn] {
            let fixture = HLSAudioFixture(.applied, capped: true, nextUp: true, subtitleDecision: "ignore",
                                          cappedEmbedded: mode)
            var request = try cappedAudioNextUpRequest(language: nil)
            request.requiredPlexNextUpEmbedded = try XCTUnwrap(PlaybackEpisodeTrackIdentity(language: "fr", title: "French"))
            do {
                _ = try await makeHLSAudioClient(fixture).resolve(request, forceTranscoding: true)
                XCTFail("An unconfirmed saved choice or mismatched burn must never create playable successor state.")
            } catch is PlaybackFailure { }
            let calls = await fixture.calls
            XCTAssertEqual(calls.filter { $0.method == "PUT" }.map(\.query), [["subtitleStreamID": "130", "allParts": "0"]])
            XCTAssertTrue(calls.allSatisfy(\.authenticated))
            if mode == .refused {
                XCTAssertEqual(calls.map(\.method), ["GET", "PUT", "GET"])
                let savedID = await fixture.savedEmbeddedID
                XCTAssertNil(savedID)
            } else {
                XCTAssertEqual(calls.map(\.method), ["GET", "PUT", "GET", "GET", "GET"])
                let decision = try XCTUnwrap(calls.first { $0.path.hasSuffix("/decision") })
                XCTAssertEqual(calls.last?.query["session"], decision.query["session"])
                XCTAssertTrue(calls.last?.path.hasSuffix("/stop") == true)
            }
        }
    }

    private func cappedAudioNextUpRequest(language: String?) throws -> PlaybackRequest {
        var request = cappedAudioRequest()
        request.accountID = "fixture-account"
        request.episodeContext = PlaybackEpisodeContext(item: MediaItem(id: "42", name: "Episode", type: "Episode", seriesID: "series"))
        request.requiredPlexNextUpFile = try XCTUnwrap(PlexDirectEpisodeFile(sourceID: "17", partID: 102,
                                                                          key: "/library/parts/102/file.mp4"))
        request.requiredPlexNextUpAudio = PlaybackEpisodeTrackIdentity(language: language, title: "Japanese")
        return request
    }

    private func cappedAudioRequest() -> PlaybackRequest {
        PlaybackRequest(title: "Fixture", itemID: "42", serverURL: baseURL, userID: "viewer", authorization: "",
                        accessToken: "fixture-token", usesJellyfinEDL: false, mediaSourceID: "17", isEpisode: true,
                        deviceID: "moonfin-plex-test", maxStreamingBitrate: 4_000_000, serverKind: .plex)
    }

    private func makeHLSAudioClient(_ fixture: HLSAudioFixture) -> PlexStreamClient {
        PlexStreamClient(baseURL: baseURL, deviceID: "moonfin-plex-test", token: "fixture-token",
                         transport: { try await fixture.send($0) })
    }

    private func hlsAudioRequest() -> PlaybackRequest {
        var request = preplayRequest(.track(94))
        request.trackSelection?.audioIndex = 82
        request.trackSelection?.plexAudioChoice = .init(id: 82, title: "Alternate Japanese", language: "ja")
        return request
    }

    func testPremiereMapsExactSingleFilePlexAudioAndOmitsAmbiguousLanguages() throws {
        let item = try XCTUnwrap(PlexCatalog.decodePage(Self.preplayMetadata(), endpoint: .detail("42")).items.first)
        XCTAssertNil(item.mediaSources?.first?.plexPreplayAudio)
        let available = try XCTUnwrap(item.mediaSources?.last?.plexPreplayAudio)
        XCTAssertEqual(available.partID, 102)
        XCTAssertEqual(available.choices.map(\.id), [81, 82])
        XCTAssertEqual(available.choices.map(\.language), ["en", "ja"])
        XCTAssertEqual(item.mediaSources?.last?.plexPreplayCaptions?.choices.map(\.id), [94])
    }

    func testPremiereVerifiesTheExactAudioPartAndCaptionWithoutPlanningHLSOrWritingPreferences() async throws {
        let fixture = PreplayFixture()
        let client = makePreplayClient(fixture)
        var request = preplayRequest(.track(94))
        request.trackSelection?.audioIndex = 82
        request.trackSelection?.plexAudioChoice = .init(id: 82, title: "Alternate Japanese", language: "ja")
        let original = try await client.resolve(request, forceTranscoding: false, initialTime: 12)
        XCTAssertEqual(original.sourceID, "17")
        XCTAssertEqual(original.plexPart?.id, 102)
        XCTAssertEqual(original.partOffset, 0)
        XCTAssertEqual(original.usesPlexPreplaySubtitle, true)
        XCTAssertEqual(original.preferredExternalSubtitle, 6)
        XCTAssertEqual(original.preferredPlexAudio?.id, 82)
        XCTAssertEqual(original.method, "DirectPlay")
        XCTAssertEqual(original.url.path, "/plex/library/parts/102/file.mp4")
        XCTAssertNil(Self.query(original.url)["audioStreamID"])
        XCTAssertNil(Self.query(original.url)["subtitleStreamID"])

        for (stale, forced) in [(false, true), (true, false)] {
            var invalid = request
            if stale { invalid.trackSelection?.plexAudioChoice = .init(id: 82, title: "Changed track", language: "en") }
            do {
                _ = try await client.resolve(invalid, forceTranscoding: forced)
                XCTFail("A stale or HLS audio draft cannot be ignored.")
            } catch is PlaybackFailure { }
        }
        let reads = await fixture.calls
        XCTAssertEqual(reads.map(\.path), Array(repeating: "/plex/library/metadata/42", count: 3))
        XCTAssertTrue(reads.allSatisfy { $0.method == "GET" && $0.authenticated })
    }

    @MainActor
    func testPremierePlexStartsTheActualJapaneseAudioWithLocalCaptionAtOriginalResumeTime() async throws {
        let env = ProcessInfo.processInfo.environment
        guard env["MOONFIN_PLEX_PREPLAY_AUDIO"] == "1",
              let address = env["MOONFIN_PLEX_HOME_ACTIVITY_URL"].flatMap(URL.init(string:)),
              address.host == "127.0.0.1" else { throw XCTSkip("Run with the signed Plex pre-play audio fixture.") }
        var choice = PlaybackTrackSelection()
        choice.changeSource(to: "421")
        choice.plexPartID = 420
        choice.audioIndex = 62
        choice.plexAudioChoice = .init(id: 62, title: "Alternate Japanese", language: "ja")
        choice.subtitles = .track(94)
        let request = PlaybackRequest(title: "Fixture", itemID: "41", serverURL: address, userID: "plex-activity-viewer",
                                       authorization: "", accessToken: "plex-home-activity-viewer-token", usesJellyfinEDL: false,
                                       resumeTicks: 170_000_000, mediaSourceID: "421", deviceID: "plex-home-activity",
                                       serverKind: .plex, trackSelection: choice)
        let playback = NativePlayerSession(request: request, startsPaused: true)
        defer { playback.stop() }
        await playback.start()
        if let prompt = playback.prompt { throw PlaybackFailure(prompt.message) }
        let item = try XCTUnwrap(playback.player.currentItem)
        let group = try await item.asset.loadMediaSelectionGroup(for: .audible)
        let audio = try XCTUnwrap(group)
        XCTAssertEqual(item.currentMediaSelection.selectedMediaOption(in: audio)?.extendedLanguageTag, "ja")
        XCTAssertEqual(playback.selectedExternalSubtitle, 7)
        let start = playback.player.currentTime().seconds
        XCTAssertEqual(start, 17, accuracy: 0.3)
        playback.player.play()
        let deadline = ContinuousClock.now + .seconds(8)
        while playback.player.currentTime().seconds < start + 0.2 && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertGreaterThanOrEqual(playback.player.currentTime().seconds, start + 0.2)
        XCTAssertEqual(item.currentMediaSelection.selectedMediaOption(in: audio)?.extendedLanguageTag, "ja")
        XCTAssertEqual(playback.selectedExternalSubtitle, 7)

        await playback.stopAndWaitForReporting()
        await playback.start(transcode: true)
        guard case .playback(let message, false) = playback.prompt else {
            return XCTFail("The explicit audio choice must leave a recoverable Direct Play error.")
        }
        XCTAssertTrue(message.contains("Automatic audio"))
        XCTAssertNil(playback.player.currentItem)
    }

    @MainActor
    func testPremierePlexMKVRequiresExplicitTranscodingBeforeSelectingAnEmbeddedSubRip() async throws {
        let metadata = Self.mkvPreplayMetadata()
        let item = try XCTUnwrap(PlexCatalog.decodePage(metadata, endpoint: .detail("42")).items.first)
        let source = try XCTUnwrap(item.mediaSources?.last)
        let choices = try XCTUnwrap(source.plexPreplayCaptions)
        XCTAssertEqual(choices.partID, 102)
        XCTAssertEqual(Set(choices.choices.map(\.id)), [72, 75, 94], "Allow embedded SubRip, PGS and the existing sidecar.")
        XCTAssertNil(source.plexPreplayAudio, "This edition has no verified local audio selection.")
        let desired = try XCTUnwrap(choices.choices.first { $0.id == 72 }, "Premiere should offer the MKV SubRip caption.")
        XCTAssertNil(desired.embeddedIdentity, "The original MKV has no verified local legible option.")

        for bitrate in [nil, 8_000_000] as [Int?] {
            let fixture = HLSCaptionFixture(.applied, explicitAudio: false, metadata: metadata)
            let client = makeHLSCaptionClient(fixture)
            var request = preplayRequest(.track(desired.id))
            request.maxStreamingBitrate = bitrate
            request.trackSelection?.plexEmbeddedSubtitle = desired
            let player = NativePlayerSession(request: request, startsPaused: true, serverFactory: { request, base in
                PlaybackServer(request: request, baseURL: base, plexTransport: { try await fixture.send($0) })
            })
            if bitrate == nil {
                await player.start()
                defer { player.stop() }
                guard case .playback(let message, true) = player.prompt else {
                    return XCTFail("Plex must offer an explicit transcoding action for the selected SubRip caption.")
                }
                XCTAssertTrue(message.localizedCaseInsensitiveContains("transcoding"))
                XCTAssertNil(player.player.currentItem)
            }
            let preflight = await fixture.calls
            XCTAssertTrue(preflight.allSatisfy { $0.method == "GET" && $0.path.hasSuffix("/metadata/42") },
                          "An attempted Direct Play must leave the saved caption and audio unchanged.")

            let stream = try await client.resolve(request, forceTranscoding: bitrate == nil, initialTime: 12)
            XCTAssertEqual(stream.method, "Transcode")
            XCTAssertEqual(stream.sourceID, "17")
            XCTAssertEqual(stream.plexPart?.id, 102)
            XCTAssertEqual(stream.selectedBurnedSubtitleID, 72)
            XCTAssertEqual(stream.partOffset, 0)
            XCTAssertNil(stream.preferredPlexEmbeddedSubtitle)
            let calls = await fixture.calls
            let confirmed = Array(calls.dropFirst(preflight.count))
            XCTAssertEqual(confirmed.map(\.method), ["GET", "PUT", "GET", "GET"])
            XCTAssertEqual(confirmed[1].path, "/plex/library/parts/102")
            XCTAssertEqual(confirmed[1].query, ["allParts": "0", "subtitleStreamID": "72"])
            XCTAssertEqual(confirmed.last?.query["subtitles"], "burn")
        }
    }

    @MainActor
    func testPremierePlexPGSUsesExactSinglePartBurnInAndPreservesSavedAudio() async throws {
        let subrip = String(decoding: Self.mkvPreplayMetadata(), as: UTF8.self)
        for codec in ["pgs", "pgssub", "hdmv_pgs_subtitle"] {
            let pgs = subrip.replacingOccurrences(of: "\"codec\":\"subrip\"", with: "\"codec\":\"\(codec)\"")
            let metadata = Data(pgs.utf8)
            let item = try XCTUnwrap(PlexCatalog.decodePage(metadata, endpoint: .detail("42")).items.first)
            let original = try XCTUnwrap(item.mediaSources?.last?.plexPreplayCaptions)
            let desired = try XCTUnwrap(original.choices.first { $0.id == 72 }, "Premiere should offer embedded \(codec) in MKV.")
            XCTAssertNil(desired.embeddedIdentity)
            var request = preplayRequest(.track(desired.id))
            request.trackSelection?.plexEmbeddedSubtitle = desired
            let fixture = HLSCaptionFixture(.applied, explicitAudio: false, metadata: metadata)
            let client = makeHLSCaptionClient(fixture)
            let player = NativePlayerSession(request: request, startsPaused: true, serverFactory: { request, base in
                PlaybackServer(request: request, baseURL: base, plexTransport: { try await fixture.send($0) })
            })
            await player.start()
            guard case .playback(_, true) = player.prompt else {
                return XCTFail("The PGS choice must offer explicit Plex Transcoding when attempted as Direct Play.")
            }
            XCTAssertNil(player.player.currentItem)
            await player.stopAndWaitForReporting()
            let preflight = await fixture.calls
            XCTAssertEqual(preflight.map(\.method), ["GET"])
            XCTAssertTrue(preflight.allSatisfy { $0.path.hasSuffix("/metadata/42") && $0.authenticated })

            let stream = try await client.resolve(request, forceTranscoding: true, initialTime: 7)
            XCTAssertEqual(stream.method, "Transcode")
            XCTAssertEqual(stream.plexPart?.id, 102)
            XCTAssertEqual(stream.plexPart?.selectedAudioID, 81)
            XCTAssertEqual(stream.selectedBurnedSubtitleID, 72)
            XCTAssertNil(stream.preferredPlexEmbeddedSubtitle)
            let calls = await fixture.calls
            XCTAssertEqual(calls.map(\.method), ["GET", "GET", "PUT", "GET", "GET"])
            XCTAssertEqual(calls[2].path, "/plex/library/parts/102")
            XCTAssertEqual(calls[2].query, ["allParts": "0", "subtitleStreamID": "72"])
            XCTAssertEqual(calls.last?.query["subtitles"], "burn")
            XCTAssertTrue(calls.allSatisfy(\.authenticated))
        }
    }

    func testPremierePlexRejectsAStaleOrSplitSubRipChoiceBeforeWriting() async throws {
        let metadata = Self.mkvPreplayMetadata()
        let item = try XCTUnwrap(PlexCatalog.decodePage(metadata, endpoint: .detail("42")).items.first)
        let desired = try XCTUnwrap(item.mediaSources?.last?.plexPreplayCaptions?.choices.first { $0.id == 72 })
        var request = preplayRequest(.track(desired.id))
        request.trackSelection?.plexEmbeddedSubtitle = desired

        let current = String(decoding: metadata, as: UTF8.self)
        let split = current.replacingOccurrences(of: "{\"id\":102,\"key\"", with:
            "{\"id\":103,\"key\":\"/library/parts/103/first.mkv\",\"duration\":12000},{\"id\":102,\"key\"")
        let bitmap = current.replacingOccurrences(of: "\"codec\":\"subrip\"", with: "\"codec\":\"pgssub\"")
        for changed in [split, bitmap] {
            let fresh = Data(changed.utf8)
            let catalog = try XCTUnwrap(PlexCatalog.decodePage(fresh, endpoint: .detail("42")).items.first)
            XCTAssertFalse(catalog.mediaSources?.last?.plexPreplayCaptions?.choices.contains(desired) == true)
            let fixture = PreplayFixture(metadata: fresh)
            do {
                _ = try await makePreplayClient(fixture).resolve(request, forceTranscoding: true)
                XCTFail("A changed or split part must not reuse the pre-play choice.")
            } catch is PlaybackFailure { }
            let calls = await fixture.calls
            XCTAssertEqual(calls.map(\.method), ["GET"])
            XCTAssertTrue(calls.allSatisfy { $0.path.hasSuffix("/metadata/42") })
        }
    }

    func testPremierePlexHLSBurnsTheExactEmbeddedCaptionAndPreservesOrSetsTheRequestedAudio() async throws {
        for explicitAudio in [false, true] {
            let fixture = HLSCaptionFixture(.applied, explicitAudio: explicitAudio)
            let client = makeHLSCaptionClient(fixture)
            let request = try hlsCaptionRequest(explicitAudio: explicitAudio)
            let stream: PlaybackServer.Stream
            do {
                stream = try await client.resolve(request, forceTranscoding: true, initialTime: 12)
            } catch {
                let calls = await fixture.calls
                return XCTFail("The Plex HLS caption could not be prepared after \(calls.map(\.path)): \(error.localizedDescription)")
            }
            XCTAssertEqual(stream.method, "Transcode")
            XCTAssertEqual(stream.sourceID, "17")
            XCTAssertEqual(stream.partOffset, 0)
            XCTAssertEqual(stream.plexPart?.id, 102)
            XCTAssertEqual(stream.selectedBurnedSubtitleID, 72)
            XCTAssertNil(stream.preferredExternalSubtitle)
            XCTAssertNil(stream.preferredPlexAudio)
            XCTAssertNil(stream.preferredPlexEmbeddedSubtitle)
            XCTAssertFalse(stream.usesPlexPreplaySubtitle, "The exact encoder supplied this caption.")
            let query = Self.query(stream.url)
            XCTAssertEqual(query["mediaIndex"], "1")
            XCTAssertEqual(query["partIndex"], "0")
            XCTAssertEqual(query["subtitles"], "burn")
            XCTAssertNil(query["audioStreamID"])
            XCTAssertNil(query["subtitleStreamID"])
            let calls = await fixture.calls
            XCTAssertEqual(calls.map(\.method), ["GET", "PUT", "GET", "GET"])
            XCTAssertEqual(calls[1].path, "/plex/library/parts/102")
            XCTAssertEqual(calls[1].query["allParts"], "0")
            XCTAssertEqual(calls[1].query["subtitleStreamID"], "72")
            XCTAssertEqual(calls[1].query["audioStreamID"], explicitAudio ? "82" : nil)
            XCTAssertEqual(calls.last?.query["session"], query["session"])
            XCTAssertTrue(calls.allSatisfy(\.authenticated))
        }
    }

    func testPremierePlexHLSVerifiesALostCaptionReceiptWithoutRepeatingTheUpdate() async throws {
        let fixture = HLSCaptionFixture(.unconfirmed, explicitAudio: true)
        let client = makeHLSCaptionClient(fixture)
        let request = try hlsCaptionRequest(explicitAudio: true)
        do {
            _ = try await client.resolve(request, forceTranscoding: true)
            XCTFail("An uncertain preference readback cannot prepare HLS.")
        } catch is PlaybackFailure { }
        let unconfirmed = await fixture.calls
        XCTAssertEqual(unconfirmed.map(\.method), ["GET", "PUT", "GET"])
        let verified = try await client.resolve(request, forceTranscoding: true)
        XCTAssertEqual(verified.selectedBurnedSubtitleID, 72)
        let confirmed = await fixture.calls
        XCTAssertEqual(confirmed.map(\.method), ["GET", "PUT", "GET", "GET", "GET"])
        XCTAssertEqual(confirmed.filter { $0.method == "PUT" }.count, 1)
    }

    func testPremierePlexHLSRejectsUnexpectedAudioOrAnEncoderWithoutVerifiedBurnIn() async throws {
        for mode in [HLSCaptionFixture.Mode.changedSavedAudio, .wrongEncoderAudio, .wrongCaption, .copiedVideo] {
            let fixture = HLSCaptionFixture(mode, explicitAudio: false)
            let client = makeHLSCaptionClient(fixture)
            do {
                _ = try await client.resolve(hlsCaptionRequest(explicitAudio: false), forceTranscoding: true)
                XCTFail("Unverified audio preservation or encoded captions cannot reach the player.")
            } catch is PlaybackFailure { }
            let calls = await fixture.calls
            XCTAssertEqual(calls.filter { $0.method == "PUT" }.count, 1)
            let decisions = calls.filter { $0.path.hasSuffix("/decision") }
            let stops = calls.filter { $0.path.hasSuffix("/stop") }
            XCTAssertEqual(decisions.count, mode == .changedSavedAudio ? 0 : 1)
            XCTAssertEqual(stops.count, decisions.count)
            if let stop = stops.first { XCTAssertEqual(stop.query["session"], decisions.first?.query["session"]) }
        }
    }

    private func hlsCaptionRequest(explicitAudio: Bool) throws -> PlaybackRequest {
        let item = try XCTUnwrap(PlexCatalog.decodePage(Self.embeddedPreplayMetadata(), endpoint: .detail("42")).items.first)
        let caption = try XCTUnwrap(item.mediaSources?.last?.plexPreplayCaptions?.choices.first { $0.id == 72 })
        var request = preplayRequest(.track(72))
        request.trackSelection?.plexEmbeddedSubtitle = caption
        if explicitAudio {
            request.trackSelection?.audioIndex = 82
            request.trackSelection?.plexAudioChoice = .init(id: 82, title: "Alternate Japanese", language: "ja")
        }
        return request
    }

    private func makeHLSCaptionClient(_ fixture: HLSCaptionFixture) -> PlexStreamClient {
        PlexStreamClient(baseURL: baseURL, deviceID: "moonfin-plex-test", token: "fixture-token",
                         transport: { try await fixture.send($0) })
    }

    func testPremiereMapsOnlyUnambiguousEmbeddedTextAlongsideExistingPlexSidecars() throws {
        let original = try XCTUnwrap(PlexCatalog.decodePage(Self.embeddedPreplayMetadata(), endpoint: .detail("42")).items.first)
        let first = try XCTUnwrap(original.mediaSources?.first?.plexPreplayCaptions)
        XCTAssertEqual(first.choices.map(\.id), [73])
        let selected = try XCTUnwrap(original.mediaSources?.last?.plexPreplayCaptions)
        XCTAssertEqual(selected.partID, 102)
        XCTAssertEqual(Set(selected.choices.map(\.id)), [71, 72, 94])
        XCTAssertNil(selected.choices.first(where: { $0.id == 94 })?.embeddedIdentity)
        XCTAssertEqual(selected.choices.first(where: { $0.id == 72 })?.embeddedIdentity?.language, "fr")
    }

    func testPremierePlexEmbeddedCaptionAndAudioUseTheExactOriginalWithoutAPreferenceWrite() async throws {
        let metadata = Self.embeddedPreplayMetadata()
        let fixture = PreplayFixture(metadata: metadata)
        let client = makePreplayClient(fixture)
        let original = try XCTUnwrap(PlexCatalog.decodePage(metadata, endpoint: .detail("42")).items.first)
        let desired = try XCTUnwrap(original.mediaSources?.last?.plexPreplayCaptions?.choices.first { $0.id == 72 })
        var request = preplayRequest(.track(72))
        request.trackSelection?.plexEmbeddedSubtitle = desired
        request.trackSelection?.audioIndex = 82
        request.trackSelection?.plexAudioChoice = .init(id: 82, title: "Alternate Japanese", language: "ja")
        let planned = try await client.resolve(request, forceTranscoding: false, initialTime: 12)
        XCTAssertEqual(planned.method, "DirectPlay")
        XCTAssertEqual(planned.plexPart?.id, 102)
        XCTAssertEqual(planned.partOffset, 0)
        XCTAssertEqual(planned.preferredPlexEmbeddedSubtitle, desired)
        XCTAssertNil(planned.preferredExternalSubtitle)
        XCTAssertEqual(planned.preferredPlexAudio?.id, 82)
        XCTAssertTrue(planned.usesPlexPreplaySubtitle)

        for (stale, forceHLS) in [(false, true), (true, false)] {
            var checked = request
            if stale { checked.trackSelection?.plexEmbeddedSubtitle = nil }
            do {
                _ = try await client.resolve(checked, forceTranscoding: forceHLS)
                XCTFail("The embedded choice must not silently switch formats or open HLS.")
            } catch is PlaybackFailure { }
        }
        let calls = await fixture.calls
        XCTAssertEqual(calls.map(\.path), Array(repeating: "/plex/library/metadata/42", count: 3))
        XCTAssertTrue(calls.allSatisfy { $0.method == "GET" && $0.authenticated })
    }

    func testPremiereMapsOnlyUniqueAuthorizedLocalCaptionIDsForEachPlexEdition() throws {
        let item = try XCTUnwrap(PlexCatalog.decodePage(Self.preplayMetadata(), endpoint: .detail("42")).items.first)
        XCTAssertEqual(item.mediaSources?.first?.plexPreplayCaptions?.partID, 100)
        XCTAssertEqual(item.mediaSources?.first?.plexPreplayCaptions?.choices.map(\.id), [73])
        let alternate = try XCTUnwrap(item.mediaSources?.last?.plexPreplayCaptions)
        XCTAssertEqual(alternate.partID, 102)
        XCTAssertEqual(alternate.choices.map(\.id), [94])
        XCTAssertEqual(alternate.choices.map(\.title), ["Alternate French"])
    }

    func testPremiereLocalPlexSubtitleAndOffDoNotMutateTheSavedSelection() async throws {
        for mode: PlaybackSubtitleChoice in [.track(94), .off] {
            let fixture = PreplayFixture()
            let client = makePreplayClient(fixture)
            let request = preplayRequest(mode)
            let direct = try await client.resolve(request, forceTranscoding: false, initialTime: 12)
            XCTAssertEqual(direct.sourceID, "17")
            XCTAssertEqual(direct.plexPart?.id, 102)
            XCTAssertEqual(direct.partOffset, 0)
            XCTAssertEqual(direct.method, "DirectPlay")
            XCTAssertEqual(direct.preferredExternalSubtitle, mode == .off ? nil : 6)
            XCTAssertTrue(direct.usesPlexPreplaySubtitle)
            XCTAssertEqual(Self.query(direct.url)["X-Plex-Token"], "fixture-token")
            XCTAssertTrue(direct.plexPart?.subtitles.contains { $0.selected && $0.serverID == 71 } == true)

            let hls = try await client.resolve(request, forceTranscoding: true, initialTime: 12)
            XCTAssertEqual(hls.preferredExternalSubtitle, direct.preferredExternalSubtitle)
            XCTAssertNil(hls.selectedBurnedSubtitleID)
            XCTAssertEqual(Self.query(hls.url)["subtitles"], "none")
            XCTAssertNil(Self.query(hls.url)["subtitleStreamID"])
            XCTAssertEqual(Self.query(hls.url)["mediaIndex"], "1")
            let requests = await fixture.calls
            XCTAssertTrue(requests.allSatisfy { $0.method == "GET" && $0.authenticated })
        }
    }

    func testPremiereRejectsAnotherPlexPartOrABurnedReplacementWithoutChangingPreferences() async throws {
        for (part, id, burned) in [(100, 94, false), (102, 73, false), (102, 95, false), (102, 94, true)] {
            let fixture = PreplayFixture(burned: burned)
            do {
                _ = try await makePreplayClient(fixture).resolve(preplayRequest(.track(id), partID: part),
                                                                 forceTranscoding: burned)
                XCTFail("A stale file, wrong caption or unexpected burn cannot play as the chosen local subtitle.")
            } catch is PlaybackFailure { }
            let calls = await fixture.calls
            XCTAssertTrue(calls.allSatisfy { $0.method == "GET" && $0.authenticated })
            XCTAssertEqual(calls.filter { $0.path.hasSuffix("/stop") }.count, burned ? 1 : 0)
        }
    }

    @MainActor
    func testPremierePlexOffClearsTheRealNativeEmbeddedSubtitleGroup() async throws {
        let env = ProcessInfo.processInfo.environment
        guard env["MOONFIN_PLEX_PREPLAY_CAPTIONS"] == "1",
              let address = env["MOONFIN_PLEX_HOME_ACTIVITY_URL"].flatMap(URL.init(string:)),
              address.host == "127.0.0.1" else { throw XCTSkip("Run with the signed Plex pre-play caption fixture.") }
        var choice = PlaybackTrackSelection()
        choice.changeSource(to: "421")
        choice.plexPartID = 420
        choice.subtitles = .off
        let request = PlaybackRequest(title: "Fixture", itemID: "41", serverURL: address, userID: "plex-activity-viewer",
                                       authorization: "", accessToken: "plex-home-activity-viewer-token", usesJellyfinEDL: false,
                                       resumeTicks: 170_000_000, mediaSourceID: "421", deviceID: "plex-home-activity",
                                       serverKind: .plex, trackSelection: choice)
        let playback = NativePlayerSession(request: request, startsPaused: true)
        defer { playback.stop() }
        await playback.start()
        if let prompt = playback.prompt { throw PlaybackFailure(prompt.message) }
        let item = try XCTUnwrap(playback.player.currentItem)
        let group = try await item.asset.loadMediaSelectionGroup(for: .legible)
        let captions = try XCTUnwrap(group)
        XCTAssertFalse(captions.options.isEmpty)
        XCTAssertNil(item.currentMediaSelection.selectedMediaOption(in: captions))
        XCTAssertNil(playback.selectedExternalSubtitle)
        let start = playback.player.currentTime().seconds
        playback.player.play()
        let deadline = ContinuousClock.now + .seconds(6)
        while playback.player.currentTime().seconds < start + 0.2 && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertGreaterThanOrEqual(playback.player.currentTime().seconds, start + 0.2)
        XCTAssertNil(item.currentMediaSelection.selectedMediaOption(in: captions))
    }

    private func makePreplayClient(_ fixture: PreplayFixture) -> PlexStreamClient {
        PlexStreamClient(baseURL: baseURL, deviceID: "moonfin-plex-test", token: "fixture-token", transport: { try await fixture.send($0) })
    }

    private func preplayRequest(_ subtitles: PlaybackSubtitleChoice, partID: Int = 102) -> PlaybackRequest {
        var selection = PlaybackTrackSelection()
        selection.changeSource(to: "17")
        selection.plexPartID = partID
        selection.subtitles = subtitles
        return PlaybackRequest(title: "Fixture", itemID: "42", serverURL: baseURL, userID: "viewer", authorization: "",
                               accessToken: "fixture-token", usesJellyfinEDL: false, mediaSourceID: "17",
                               deviceID: "moonfin-plex-test", serverKind: .plex, trackSelection: selection)
    }

    private static func preplayMetadata() -> Data {
        Data("""
        {"MediaContainer":{"Metadata":[{"ratingKey":"42","type":"movie","title":"Fixture","Media":[
          {"id":16,"Part":[{"id":100,"key":"/library/parts/100/file.mp4","Stream":[
            {"streamType":2,"index":1,"id":75,"languageCode":"eng","displayTitle":"Primary English"},
            {"streamType":2,"index":2,"id":76,"languageCode":"en","displayTitle":"English Commentary"},
            {"streamType":3,"index":2,"id":73,"key":"/library/streams/73.srt","codec":"srt","displayTitle":"Standard"}]}]},
          {"id":17,"Part":[{"id":102,"key":"/library/parts/102/file.mp4","Stream":[
            {"streamType":2,"index":1,"id":81,"languageCode":"eng","displayTitle":"Alternate English"},
            {"streamType":2,"index":2,"id":82,"languageCode":"jpn","displayTitle":"Alternate Japanese"},
            {"streamType":2,"index":4,"id":83,"languageCode":"spa","displayTitle":"Spanish"},
            {"streamType":2,"index":5,"id":84,"languageCode":"es","displayTitle":"Spanish Commentary"},
            {"streamType":3,"index":3,"id":71,"codec":"srt","displayTitle":"Saved embedded","selected":true},
            {"streamType":3,"index":6,"id":94,"key":"/library/streams/94","codec":"srt","displayTitle":"Alternate French"},
            {"streamType":3,"index":7,"id":95,"key":"/library/streams/99","codec":"srt","displayTitle":"Mismatched"},
            {"streamType":3,"index":8,"id":96,"key":"/library/streams/96","codec":"srt","displayTitle":"Ambiguous index"},
            {"streamType":3,"index":8,"id":97,"key":"/library/streams/97","codec":"srt","displayTitle":"Ambiguous index"}]}]}
        ]}]}}
        """.utf8)
    }

    private actor HLSCaptionFixture {
        enum Mode { case applied, unconfirmed, changedSavedAudio, wrongEncoderAudio, wrongCaption, copiedVideo }
        private let mode: Mode
        private let explicitAudio: Bool
        private let metadata: Data
        private var savedAudio = 81
        private var savedCaption = 71
        private var needsReadback = false
        private(set) var calls: [Fixture.Call] = []

        init(_ mode: Mode, explicitAudio: Bool, metadata: Data = PlexBurnedSubtitleSwitchTests.embeddedPreplayMetadata()) {
            self.mode = mode
            self.explicitAudio = explicitAudio
            self.metadata = metadata
        }

        func send(_ request: URLRequest) throws -> Data {
            let url = try XCTUnwrap(request.url)
            let method = try XCTUnwrap(request.httpMethod)
            let query = PlexBurnedSubtitleSwitchTests.query(url)
            calls.append(.init(path: url.path, method: method, query: query,
                               authenticated: request.value(forHTTPHeaderField: "X-Plex-Token") == "fixture-token"
                                   && request.value(forHTTPHeaderField: "X-Plex-Client-Identifier") == "moonfin-plex-test"))
            XCTAssertNil(request.httpBody)
            if url.path.hasSuffix("/metadata/42") {
                XCTAssertEqual(method, "GET")
                if needsReadback {
                    needsReadback = false
                    throw URLError(.networkConnectionLost)
                }
                let original = String(decoding: metadata, as: UTF8.self)
                let metadata = original.replacingOccurrences(of: ",\"selected\":true", with: "")
                    .replacingOccurrences(of: "\"id\":\(savedAudio),", with: "\"id\":\(savedAudio),\"selected\":true,")
                    .replacingOccurrences(of: "\"id\":\(savedCaption),", with: "\"id\":\(savedCaption),\"selected\":true,")
                return Data(metadata.utf8)
            }
            if method == "PUT" {
                XCTAssertEqual(url.path, "/plex/library/parts/102")
                XCTAssertFalse(savedCaption == 72, "An applied preference must not be written twice.")
                var expected = ["subtitleStreamID": "72", "allParts": "0"]
                if explicitAudio { expected["audioStreamID"] = "82" }
                XCTAssertEqual(query, expected)
                savedCaption = 72
                if explicitAudio || mode == .changedSavedAudio { savedAudio = 82 }
                if mode == .unconfirmed {
                    needsReadback = true
                    throw URLError(.networkConnectionLost)
                }
                return Data()
            }
            if url.path.hasSuffix("/stop") { return Data() }
            XCTAssertTrue(url.path.hasSuffix("/decision"))
            XCTAssertEqual(savedCaption, 72)
            let video: [String: Any] = ["id": "80", "streamType": 1, "decision": mode == .copiedVideo ? "copy" : "transcode"]
            let audio: [String: Any] = ["id": mode == .wrongEncoderAudio ? "82" : String(savedAudio), "streamType": 2,
                                       "selected": true, "decision": "copy"]
            let caption: [String: Any] = ["id": mode == .wrongCaption ? "71" : "72", "streamType": 3, "decision": "burn"]
            let part: [String: Any] = ["id": "102", "decision": "transcode", "Stream": [video, audio, caption]]
            let media: [String: Any] = ["id": "17", "Part": [part]]
            let item: [String: Any] = ["ratingKey": "42", "Media": [media]]
            return try JSONSerialization.data(withJSONObject: ["MediaContainer": ["Metadata": [item]]])
        }
    }

    private actor HLSAudioFixture {
        enum Mode { case applied, alreadySelected, lostReceipt, unconfirmed, changedCaption, wrongDecision, wrongPart, scopeDenied, refusedPreference }
        private let mode: Mode
        private let capped: Bool
        private let nextUp: Bool
        private let subtitleDecision: String?
        enum NamedSidecar { case unique, ambiguous, forcedOnly, remote }
        enum EmbeddedMode { case chosen, ambiguous, forcedOnly, alreadySelected, lostReceipt, refused, wrongBurn }

        private let compatibleSidecar: Bool
        private let namedSidecar: NamedSidecar?
        private let cappedEmbedded: EmbeddedMode?
        private(set) var savedEmbeddedID: Int?
        private var selectionApplied: Bool
        private var missesReadback: Bool
        private(set) var calls: [Fixture.Call] = []

        init(_ mode: Mode, capped: Bool = false, nextUp: Bool = false, subtitleDecision: String? = nil,
             compatibleSidecar: Bool = true, namedSidecar: NamedSidecar? = nil, cappedEmbedded: EmbeddedMode? = nil) {
            self.mode = mode
            self.capped = capped
            self.nextUp = nextUp
            self.subtitleDecision = subtitleDecision
            self.compatibleSidecar = compatibleSidecar
            self.namedSidecar = namedSidecar
            self.cappedEmbedded = cappedEmbedded
            savedEmbeddedID = cappedEmbedded == .alreadySelected ? 130 : nil
            selectionApplied = mode == .alreadySelected && !capped
            missesReadback = mode == .unconfirmed
        }

        func selectAudioBeforeSwitch() { selectionApplied = true }

        func send(_ request: URLRequest) throws -> Data {
            let url = try XCTUnwrap(request.url)
            let method = try XCTUnwrap(request.httpMethod)
            let query = PlexBurnedSubtitleSwitchTests.query(url)
            calls.append(.init(path: url.path, method: method, query: query,
                               authenticated: request.value(forHTTPHeaderField: "X-Plex-Token") == "fixture-token"
                                   && request.value(forHTTPHeaderField: "X-Plex-Client-Identifier") == "moonfin-plex-test"))
            XCTAssertNil(request.httpBody)
            if url.path.hasSuffix("/metadata/42") {
                XCTAssertEqual(method, "GET")
                if mode == .scopeDenied { throw MediaServerError.http(403) }
                if selectionApplied && missesReadback {
                    missesReadback = false
                    throw URLError(.networkConnectionLost)
                }
                var original = String(decoding: PlexBurnedSubtitleSwitchTests.preplayMetadata(), as: UTF8.self)
                if capped && compatibleSidecar {
                    original = original.replacingOccurrences(of: "\"id\":71,\"codec\"",
                                                              with: "\"id\":71,\"key\":\"/library/streams/71\",\"codec\"")
                }
                if nextUp {
                    original = original.replacingOccurrences(of: "\"type\":\"movie\"",
                                                              with: "\"type\":\"episode\",\"grandparentRatingKey\":\"series\"")
                }
                if let namedSidecar {
                    let named = "{\"streamType\":3,\"index\":13,\"id\":120,\"key\":\"/library/streams/120\",\"codec\":\"srt\",\"languageCode\":\"jpn\",\"displayTitle\":\"Japanese\"}"
                    var candidates = ["""
                    {"streamType":3,"index":12,"id":119,"key":"/library/streams/119","codec":"srt","languageCode":"jpn","displayTitle":"Japanese","forced":true}
                    """]
                    switch namedSidecar {
                    case .unique: candidates.append(named)
                    case .ambiguous:
                        candidates += [named, named.replacingOccurrences(of: "120", with: "121")
                            .replacingOccurrences(of: "\"index\":13", with: "\"index\":14")]
                    case .forcedOnly: break
                    case .remote:
                        candidates.append(named.replacingOccurrences(of: "/library/streams/120", with: "https://other.example/library/streams/120"))
                    }
                    original = original.replacingOccurrences(of: "{\"streamType\":3,\"index\":3,\"id\":71",
                        with: candidates.joined(separator: ",") + ",{\"streamType\":3,\"index\":3,\"id\":71")
                }
                let savedAudio = selectionApplied ? 82 : 81
                let active = original.replacingOccurrences(of: "\"id\":\(savedAudio),\"languageCode\"",
                    with: "\"id\":\(savedAudio),\"selected\":true,\"languageCode\"")
                let data = mode == .changedCaption && selectionApplied
                    ? active.replacingOccurrences(of: "\"id\":71", with: "\"id\":72") : active
                let body = Data(data.utf8)
                XCTAssertNoThrow(try JSONSerialization.jsonObject(with: body))
                return try cappedEmbedded.map { try addingEmbeddedTracks($0, to: body) } ?? body
            }
            if method == "PUT", let cappedEmbedded {
                XCTAssertEqual(url.path, "/plex/library/parts/102")
                XCTAssertEqual(query["subtitleStreamID"], "130")
                XCTAssertEqual(query["allParts"], "0")
                XCTAssertNil(savedEmbeddedID, "There may be only one embedded preference write.")
                if cappedEmbedded == .refused { throw MediaServerError.http(503) }
                savedEmbeddedID = 130
                if query["audioStreamID"] == "82" { selectionApplied = true }
                if cappedEmbedded == .lostReceipt { throw URLError(.networkConnectionLost) }
                return Data()
            }
            if method == "PUT" {
                XCTAssertEqual(url.path, "/plex/library/parts/102")
                XCTAssertEqual(query, ["audioStreamID": "82", "allParts": "0"])
                XCTAssertFalse(selectionApplied, "A verified or already requested audio setting must never be written again.")
                if mode == .refusedPreference { throw MediaServerError.http(503) }
                selectionApplied = true
                if mode == .lostReceipt || mode == .unconfirmed { throw URLError(.networkConnectionLost) }
                return Data()
            }
            if url.path.hasSuffix("/stop") { return Data() }
            XCTAssertTrue(url.path.hasSuffix("/decision"))
            if !capped { XCTAssertTrue(selectionApplied) }
            let audio: [String: Any] = ["id": !selectionApplied || mode == .wrongDecision ? "81" : "82",
                                       "streamType": 2, "selected": true, "decision": "copy"]
            var streams = [audio]
            if capped { streams.append(["streamType": 1, "bitrate": 2400, "decision": "transcode"]) }
            if let savedEmbeddedID {
                streams.append(["id": cappedEmbedded == .wrongBurn ? 131 : savedEmbeddedID,
                                "streamType": 3, "selected": true, "decision": "burn"])
            } else if let subtitleDecision {
                streams.append(["id": 71, "streamType": 3, "selected": true, "decision": subtitleDecision])
            }
            let part: [String: Any] = ["id": selectionApplied && mode == .wrongPart ? "103" : "102",
                                       "decision": "transcode", "selected": true, "Stream": streams]
            let media: [String: Any] = ["id": "17", "protocol": "hls", "Part": [part]]
            let item: [String: Any] = ["ratingKey": "42", "Media": [media]]
            let session = try XCTUnwrap(query["session"])
            return try JSONSerialization.data(withJSONObject: ["MediaContainer": ["Metadata": [item], "resourceSession": session]])
        }

        private func addingEmbeddedTracks(_ mode: EmbeddedMode, to data: Data) throws -> Data {
            var root = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            var container = try XCTUnwrap(root["MediaContainer"] as? [String: Any])
            var rows = try XCTUnwrap(container["Metadata"] as? [[String: Any]])
            var media = try XCTUnwrap(rows[0]["Media"] as? [[String: Any]])
            var parts = try XCTUnwrap(media[1]["Part"] as? [[String: Any]])
            var streams = try XCTUnwrap(parts[0]["Stream"] as? [[String: Any]])
            if savedEmbeddedID != nil {
                let previous = try XCTUnwrap(streams.firstIndex { $0["id"] as? Int == 71 })
                streams[previous]["selected"] = false
            }
            streams.append(["streamType": 3, "index": 20, "id": 129, "codec": "mov_text",
                            "languageCode": "fra", "displayTitle": "French Forced", "forced": true])
            if mode != .forcedOnly {
                streams.append(["streamType": 3, "index": 21, "id": 130, "codec": "mov_text",
                                "languageCode": "fra", "displayTitle": "French", "selected": savedEmbeddedID == 130])
            }
            if mode == .ambiguous {
                streams.append(["streamType": 3, "index": 22, "id": 131, "codec": "mov_text",
                                "languageCode": "fra", "displayTitle": "French"])
            }
            parts[0]["Stream"] = streams
            media[1]["Part"] = parts
            rows[0]["Media"] = media
            container["Metadata"] = rows
            root["MediaContainer"] = container
            return try JSONSerialization.data(withJSONObject: root)
        }
    }

    private static func mkvPreplayMetadata() -> Data {
        let original = String(decoding: embeddedPreplayMetadata(), as: UTF8.self)
        return Data(original
            .replacingOccurrences(of: "/library/parts/102/file.mp4", with: "/library/parts/102/file.mkv")
            .replacingOccurrences(of: "\"id\":72,\"index\":4,\"codec\":\"mov_text\"", with:
                "\"id\":72,\"index\":4,\"codec\":\"subrip\"").utf8)
    }

    private static func embeddedPreplayMetadata() -> Data {
        let original = String(decoding: preplayMetadata(), as: UTF8.self)
        let alternate = original.replacingOccurrences(of: "\"id\":71,\"codec\":\"srt\",\"displayTitle\":\"Saved embedded\",\"selected\":true}",
            with: """
            "id":71,"codec":"mov_text","languageCode":"eng","displayTitle":"Embedded English","selected":true},
            {"streamType":3,"id":72,"index":4,"codec":"mov_text","languageCode":"fra","displayTitle":"Embedded French"},
            {"streamType":3,"id":75,"index":5,"codec":"pgssub","languageCode":"fra","displayTitle":"Bitmap French"}
            """)
        let both = alternate.replacingOccurrences(of: "\"id\":73,\"key\":\"/library/streams/73.srt\",\"codec\":\"srt\",\"displayTitle\":\"Standard\"}",
            with: """
            "id":73,"key":"/library/streams/73.srt","codec":"srt","displayTitle":"Standard"},
            {"streamType":3,"id":77,"index":3,"codec":"mov_text","languageCode":"eng","displayTitle":"Duplicate English A"},
            {"streamType":3,"id":78,"index":4,"codec":"tx3g","languageCode":"en","displayTitle":"Duplicate English B"}
            """)
        return Data(both.utf8)
    }

    private actor PreplayFixture {
        let burned: Bool
        let metadata: Data
        private(set) var calls: [Fixture.Call] = []

        init(burned: Bool = false, metadata: Data = PlexBurnedSubtitleSwitchTests.preplayMetadata()) {
            self.burned = burned
            self.metadata = metadata
        }

        func send(_ request: URLRequest) throws -> Data {
            let url = try XCTUnwrap(request.url)
            calls.append(.init(path: url.path, method: request.httpMethod ?? "", query: PlexBurnedSubtitleSwitchTests.query(url),
                               authenticated: request.value(forHTTPHeaderField: "X-Plex-Token") == "fixture-token"))
            if url.path.hasSuffix("/metadata/42") { return metadata }
            if url.path.hasSuffix("/stop") { return Data() }
            XCTAssertTrue(url.path.hasSuffix("/decision"))
            let streams: [[String: Any]] = burned ? [["id": "71", "streamType": 3, "decision": "burn"]] : []
            let part: [String: Any] = ["id": "102", "decision": "transcode", "Stream": streams]
            return try JSONSerialization.data(withJSONObject: ["MediaContainer": ["Metadata": [["Media": [["Part": [part]]]]]]])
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
