import Foundation
import XCTest
@testable import MoonfinNative

final class LiveTVSeriesRecordingTests: XCTestCase {
    func testEpisodeModeMatchesFlutterIncludingPrecedenceAndMissingValues() {
        let cases: [([String: Any], SeriesRecordingEpisodes)] = [
            ([:], .all),
            (["RecordNewOnly": false, "SkipEpisodesInLibrary": false], .all),
            (["RecordNewOnly": false, "SkipEpisodesInLibrary": true], .notRecorded),
            (["RecordNewOnly": true, "SkipEpisodesInLibrary": false], .newOnly),
            (["RecordNewOnly": true, "SkipEpisodesInLibrary": true], .newOnly)
        ]
        for (payload, expected) in cases {
            XCTAssertEqual(SeriesRecordingEpisodes(fields: payload), expected)
        }
    }

    func testCreationUsesBothEpisodeFlagsAndKeepsProviderDefaults() throws {
        for provider: ServerKind in [.jellyfin, .emby] {
            let client = fixtureClient(provider)
            let defaults: [String: Any] = ["ProgramId": "old", "PrePaddingSeconds": 75, "RecordNewOnly": true,
                                             "SkipEpisodesInLibrary": true, "Days": ["Monday"]]
            for (mode, newOnly, skip): (SeriesRecordingEpisodes, Bool, Bool) in [
                (.all, false, false), (.notRecorded, false, true), (.newOnly, true, true)
            ] {
                let request = try client.recordingRequest(programID: "program", defaults: defaults, seriesEpisodes: mode)
                XCTAssertEqual(request.url?.path, "/prefix/LiveTv/SeriesTimers")
                XCTAssertEqual(request.httpMethod, "POST")
                let fields = try body(request)
                XCTAssertEqual(fields["ProgramId"] as? String, "program")
                XCTAssertEqual(fields["RecordNewOnly"] as? Bool, newOnly)
                XCTAssertEqual(fields["SkipEpisodesInLibrary"] as? Bool, skip)
                XCTAssertEqual(fields["PrePaddingSeconds"] as? Int, 75)
                XCTAssertEqual(fields["Days"] as? [String], ["Monday"])
            }
            let single = try client.recordingRequest(programID: "program", defaults: defaults, seriesEpisodes: nil)
            XCTAssertEqual(single.url?.path, "/prefix/LiveTv/Timers")
            XCTAssertEqual(try body(single)["RecordNewOnly"] as? Bool, true)
            XCTAssertEqual(try body(single)["SkipEpisodesInLibrary"] as? Bool, true)
        }
    }

    func testUpdateMergesOnlyUserChangesIntoFreshCompleteRule() throws {
        for provider: ServerKind in [.jellyfin, .emby] {
            let client = fixtureClient(provider)
            let initial: [String: Any] = [
                "Id": "rule", "Name": "Series", "RecordNewOnly": false, "SkipEpisodesInLibrary": true,
                "ChannelId": "channel", "ExternalChannelId": "tuner-channel", "ChannelIds": ["emby-channel"],
                "RecordAnyChannel": false, "PrePaddingSeconds": 75, "PostPaddingSeconds": 120, "KeepUpTo": 5,
                "KeepUntil": "UntilDeleted", "IsPrePaddingRequired": true, "Days": ["Monday"],
                "ProviderExtension": ["Nested": ["preserve"]]
            ]
            let original = SeriesRecordingSettings(fields: initial, provider: provider)
            var draft = original
            draft.episodes = .newOnly
            draft.keepUpTo = 10
            draft.prePaddingSeconds = 60
            if provider == .jellyfin { draft.recordAnyChannel = true }

            var fresh = initial
            fresh["PostPaddingSeconds"] = 180
            fresh["Days"] = ["Tuesday", "Wednesday"]
            let readRequest = try client.seriesRecordingRequest("rule")
            XCTAssertEqual(readRequest.httpMethod, "GET")
            XCTAssertEqual(readRequest.url?.path, "/prefix/LiveTv/SeriesTimers/rule")
            XCTAssertTrue(readRequest.value(forHTTPHeaderField: "Authorization")?.contains("fixture-token") == true)

            let writeRequest = try XCTUnwrap(try client.seriesRecordingUpdateRequest("rule", current: fresh, original: original, draft: draft))
            XCTAssertEqual(writeRequest.httpMethod, "POST")
            XCTAssertEqual(writeRequest.url, readRequest.url)
            XCTAssertEqual(writeRequest.value(forHTTPHeaderField: "Authorization"), readRequest.value(forHTTPHeaderField: "Authorization"))
            let fields = try body(writeRequest)
            XCTAssertEqual(fields["Id"] as? String, "rule")
            XCTAssertEqual(fields["ChannelId"] as? String, "channel")
            XCTAssertEqual(fields["ExternalChannelId"] as? String, "tuner-channel")
            XCTAssertEqual(fields["ChannelIds"] as? [String], ["emby-channel"])
            XCTAssertEqual(fields["RecordAnyChannel"] as? Bool, provider == .jellyfin)
            XCTAssertEqual(fields["RecordNewOnly"] as? Bool, true)
            XCTAssertEqual(fields["SkipEpisodesInLibrary"] as? Bool, true)
            XCTAssertEqual(fields["KeepUpTo"] as? Int, 10)
            XCTAssertEqual(fields["KeepUntil"] as? String, "UntilDeleted")
            XCTAssertEqual(fields["PrePaddingSeconds"] as? Int, 60)
            XCTAssertEqual(fields["PostPaddingSeconds"] as? Int, 180)
            XCTAssertEqual(fields["Days"] as? [String], ["Tuesday", "Wednesday"])
            XCTAssertEqual(fields["IsPrePaddingRequired"] as? Bool, true)
            XCTAssertEqual(fields["ProviderExtension"] as? [String: [String]], ["Nested": ["preserve"]])
            XCTAssertNil(try client.seriesRecordingUpdateRequest("rule", current: fresh, original: original, draft: original))
        }
    }

    func testUpdatesRejectAChangedChannelOrMissingFieldAndNeverWriteOnAnUnrelatedTimer() throws {
        let client = fixtureClient(.jellyfin)
        let initial: [String: Any] = ["Id": "rule", "ChannelId": "channel", "RecordAnyChannel": true, "KeepUpTo": 5]
        let original = SeriesRecordingSettings(fields: initial, provider: .jellyfin)
        var sameChannel = original
        sameChannel.recordAnyChannel = false
        var missingChannel = initial
        missingChannel["ChannelId"] = "00000000-0000-0000-0000-000000000000"
        let unassigned = SeriesRecordingSettings(fields: missingChannel, provider: .jellyfin)
        XCTAssertNil(unassigned.recordAnyChannel)
        XCTAssertThrowsError(try client.seriesRecordingUpdateRequest("rule", current: missingChannel, original: original, draft: sameChannel))
        var differentChannel = initial
        differentChannel["ChannelId"] = "replacement"
        XCTAssertThrowsError(try client.seriesRecordingUpdateRequest("rule", current: differentChannel, original: original, draft: sameChannel))
        XCTAssertThrowsError(try client.seriesRecordingUpdateRequest("unrelated", current: initial, original: original, draft: sameChannel))

        var retention = original
        retention.keepUpTo = 10
        var missingRetention = initial
        missingRetention.removeValue(forKey: "KeepUpTo")
        XCTAssertThrowsError(try client.seriesRecordingUpdateRequest("rule", current: missingRetention, original: original, draft: retention))
    }

    func testExplicitEpisodeEditSendsBothFlagsEvenIfFreshRuleDisplaysThatMode() throws {
        let client = fixtureClient(.jellyfin)
        let original = SeriesRecordingSettings(fields: ["RecordNewOnly": false, "SkipEpisodesInLibrary": true], provider: .jellyfin)
        var draft = original
        draft.episodes = .newOnly
        let fresh: [String: Any] = ["Id": "rule", "RecordNewOnly": true, "SkipEpisodesInLibrary": false]
        let request = try XCTUnwrap(try client.seriesRecordingUpdateRequest("rule", current: fresh, original: original, draft: draft))
        XCTAssertEqual(try body(request)["RecordNewOnly"] as? Bool, true)
        XCTAssertEqual(try body(request)["SkipEpisodesInLibrary"] as? Bool, true)
    }

    func testUnsupportedFieldsStayUnavailableAndServerDefaultsRemainEligible() {
        let emby = SeriesRecordingSettings(fields: ["ChannelIds": ["1", "2"], "RecordAnyChannel": true,
                                                      "KeepUpTo": 0, "PrePaddingSeconds": 0, "PostPaddingSeconds": -1],
                                           provider: .emby)
        XCTAssertNil(emby.recordAnyChannel)
        XCTAssertEqual(emby.keepUpTo, 0)
        XCTAssertEqual(emby.prePaddingSeconds, 0)
        XCTAssertNil(emby.postPaddingSeconds)
        XCTAssertNil(SeriesRecordingSettings(fields: ["KeepUpTo": true], provider: .jellyfin).keepUpTo)
    }

    func testLiveJellyfinPersistsNativeSeriesSettings() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_LIVE_JELLYFIN_DVR_URL"], let url = URL(string: address),
              url.host() == "127.0.0.1", let password = environment["MOONFIN_LIVE_JELLYFIN_DVR_PASSWORD"] else {
            throw XCTSkip("Run with the disposable Jellyfin DVR fixture.")
        }
        let session = try await MediaServer.signIn(baseURL: url, kind: .jellyfin, username: "viewer", password: password,
                                                   deviceID: "moonfin-dvr-integration")
        let client = LiveTVClient(session: session)
        let timers = try await client.seriesTimers()
        let timer = try XCTUnwrap(timers.first { $0.name == "Existing Series" })
        let original = try await client.seriesRecording(timer.id)
        XCTAssertEqual(original.episodes, .notRecorded)
        XCTAssertEqual(original.recordAnyChannel, false)
        XCTAssertEqual(original.keepUpTo, 5)
        XCTAssertEqual(original.prePaddingSeconds, 75)
        var draft = original
        draft.episodes = .newOnly
        draft.recordAnyChannel = true
        draft.keepUpTo = 10
        draft.prePaddingSeconds = 60

        try await client.updateSeriesRecording(timer.id, original: original, draft: draft)
        let stored = try await client.seriesRecording(timer.id)
        XCTAssertEqual(stored, draft)
    }

    private func fixtureClient(_ kind: ServerKind) -> LiveTVClient {
        LiveTVClient(session: ServerSession(baseURL: URL(string: "https://fixture.test/prefix")!, serverName: "Fixture",
                                           kind: kind, userID: "viewer", userName: "Viewer", token: "fixture-token",
                                           deviceID: "fixture"))
    }

    private func body(_ request: URLRequest) throws -> [String: Any] {
        try XCTUnwrap(try JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
    }
}
