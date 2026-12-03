import Foundation
import XCTest
@testable import MoonfinNative

final class MoonbaseCompleteShowingTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    func testFeatureRequiresBaseCapabilityAndSkipsTheGracePeriod() async throws {
        let fixture = Fixture(capability: #"{"extendedCompleteShowingsSupported":true}"#)
        let client = makeClient(.jellyfin, fixture: fixture)
        let airing = try makeAiring()

        let withoutBase = try await client.offer(for: airing, at: now)
        XCTAssertNil(withoutBase)
        let pingOnly = await fixture.paths
        XCTAssertEqual(pingOnly, ["/prefix/Moonfin/Ping"])

        let freshFixture = Fixture()
        let fresh = try makeAiring(begin: -60)
        let duringGrace = try await makeClient(.jellyfin, fixture: freshFixture).offer(for: fresh, at: now)
        XCTAssertNil(duringGrace)
        let noRequests = await freshFixture.paths
        XCTAssertEqual(noRequests, [])
    }

    func testRequiresCurrentAccountLiveTVManagementPermission() async throws {
        for policy in [
            #"{"Id":"viewer","Policy":{"EnableLiveTvManagement":false}}"#,
            #"{"Id":"different","Policy":{"EnableLiveTvManagement":true}}"#,
            #"{"Id":"viewer","Policy":{"IsAdministrator":true}}"#
        ] {
            let fixture = Fixture(policy: policy)
            let offer = try await makeClient(.jellyfin, fixture: fixture).offer(for: makeAiring(), at: now)
            XCTAssertNil(offer)
            let paths = await fixture.paths
            XCTAssertEqual(paths, ["/prefix/Moonfin/Ping", "/prefix/Users/Me"])
        }
    }

    func testLegacySearchRequiresNumberedEpisodeAndUsesIdempotentPluginRequest() async throws {
        let fixture = Fixture(capability: #"{"incompleteRecordingsSupported":true}"#)
        let client = makeClient(.emby, fixture: fixture)
        let unnumbered = try await client.offer(for: makeAiring(numbered: false), at: now)
        XCTAssertNil(unnumbered)
        let airing = try makeAiring()
        let response = try await client.offer(for: airing, at: now)
        let offer = try XCTUnwrap(response)
        XCTAssertTrue(offer.canSearch)
        XCTAssertNil(offer.showing)
        try await client.schedule(offer, for: airing, at: now) {}
        let requests = await fixture.requests
        XCTAssertTrue(requests.contains { $0.url?.path == "/prefix/Users/viewer" && $0.value(forHTTPHeaderField: "Authorization")?.hasPrefix("Emby ") == true })
        XCTAssertFalse(requests.contains { $0.url?.path.hasSuffix("/Options") == true })
        let post = try XCTUnwrap(requests.last)
        XCTAssertEqual(post.url?.path, "/prefix/Moonfin/LiveTv/CompleteShowing")
        XCTAssertEqual(try body(post)["programId"] as? String, "current")
    }

    func testSuggestionPreservesTheExactServerPayloadForBothProviders() async throws {
        let options = try suggestionJSON()
        for provider: ServerKind in [.jellyfin, .emby] {
            let fixture = Fixture(options: options)
            let client = makeClient(provider, fixture: fixture)
            let airing = try makeAiring(numbered: false)
            let response = try await client.offer(for: airing, at: now)
            let offer = try XCTUnwrap(response)
            XCTAssertTrue(offer.showing?.alreadyScheduled == true)
            XCTAssertFalse(offer.canSearch)
            XCTAssertEqual(offer.showing?.start, now.addingTimeInterval(600))
            try await client.schedule(offer, for: airing, at: now) {}
            let requests = await fixture.requests
            let read = try XCTUnwrap(requests.first { $0.url?.path.hasSuffix("/Options") == true })
            XCTAssertEqual(read.url?.query, "programId=current")
            let post = try XCTUnwrap(requests.last)
            XCTAssertEqual(post.url?.path, "/prefix/Moonfin/LiveTv/CompleteShowing/Suggestion")
            XCTAssertTrue(post.value(forHTTPHeaderField: "Authorization")?.hasPrefix("MediaBrowser ") == true)
            let values = try body(post)
            XCTAssertEqual(values["programId"] as? String, "current")
            XCTAssertEqual((values["showing"] as? [String: Any])?["cancellationVersion"] as? String, "unchanged-version")
            XCTAssertEqual((values["showing"] as? [String: Any])?["serverExtension"] as? [String: String], ["opaque": "keep"])
        }
    }

    func testAuthoritativeEmptyOptionsDoNotFallBackAndExpiredSuggestionIsRejected() async throws {
        let fixture = Fixture(options: #"{"canSearch":false,"showing":null}"#)
        let response = try await makeClient(.jellyfin, fixture: fixture).offer(for: makeAiring(), at: now)
        XCTAssertNil(response)

        let outdated = Fixture(options: try suggestionJSON(start: now.addingTimeInterval(-1)))
        let oldOption = try await makeClient(.jellyfin, fixture: outdated).offer(for: makeAiring(), at: now)
        XCTAssertNil(oldOption)

        let valid = Fixture(options: try suggestionJSON())
        let client = makeClient(.jellyfin, fixture: valid)
        let airing = try makeAiring()
        let futureResponse = try await client.offer(for: airing, at: now)
        let future = try XCTUnwrap(futureResponse)
        await assertRefusal {
            try await client.schedule(future, for: airing, at: self.now.addingTimeInterval(600)) {}
        }
        let requests = await valid.requests
        XCTAssertFalse(requests.contains { $0.httpMethod == "POST" })
    }

    func testWrongAiringAccountAndFailedValidationNeverWrite() async throws {
        let fixture = Fixture(options: try suggestionJSON())
        let client = makeClient(.jellyfin, fixture: fixture)
        let airing = try makeAiring()
        let response = try await client.offer(for: airing, at: now)
        let offer = try XCTUnwrap(response)
        let changed = try makeAiring(id: "replacement")
        let otherTime = try makeAiring(begin: -100)
        let otherAccount = makeClient(.jellyfin, user: "another-viewer", fixture: fixture)
        await assertRefusal { try await client.schedule(offer, for: changed, at: self.now) {} }
        await assertRefusal { try await client.schedule(offer, for: otherTime, at: self.now) {} }
        await assertRefusal { try await otherAccount.schedule(offer, for: airing, at: self.now) {} }
        await assertRefusal {
            try await client.schedule(offer, for: airing, at: self.now) { throw LiveTVPlaybackRecordingError.airingChanged }
        }
        let requests = await fixture.requests
        XCTAssertFalse(requests.contains { $0.httpMethod == "POST" })
    }

    func testACombinedFailureDoesNotRetryTheCurrentTimerAndLaterOnlyNeverCreatesIt() async throws {
        let sequence = Actions()
        let partial = try await MoonbaseCompleteShowingWorkflow.run(.currentAndLater, recordCurrent: {
            await sequence.append("current")
        }, scheduleLater: {
            await sequence.append("later")
            throw MediaServerError.http(409)
        })
        XCTAssertEqual(partial, .currentScheduledLaterFailed)
        XCTAssertTrue(partial.recordedCurrentAiring)
        let afterPartial = await sequence.events
        XCTAssertEqual(afterPartial, ["current", "later"])

        let later = try await MoonbaseCompleteShowingWorkflow.run(.laterOnly, recordCurrent: {
            await sequence.append("stock must not run")
        }, scheduleLater: { await sequence.append("later only") })
        XCTAssertEqual(later, .laterRequested)
        XCTAssertFalse(later.recordedCurrentAiring)
        let afterLater = await sequence.events
        XCTAssertEqual(afterLater, ["current", "later", "later only"])
    }

    func testActualMoonbaseConfirmsAnExistingFutureTimerWithoutCreatingAnother() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["MOONFIN_LIVE_COMPLETE_SHOWING_URL"], let url = URL(string: address),
              url.host() == "127.0.0.1", let password = environment["MOONFIN_LIVE_COMPLETE_SHOWING_PASSWORD"] else {
            throw XCTSkip("Run with the disposable Jellyfin and Moonbase guide fixture.")
        }
        let session = try await MediaServer.signIn(baseURL: url, kind: .jellyfin, username: "viewer", password: password,
                                                   deviceID: "moonfin-complete-showing-integration")
        let liveTV = LiveTVClient(session: session)
        let channels = try await liveTV.channels()
        let channel = try XCTUnwrap(channels.first { $0.name == "Moonbase Fixture Channel" })
        let current = try await liveTV.recordingAiring(channelID: channel.id)
        let airing = try XCTUnwrap(current)
        let client = MoonbaseCompleteShowingClient(session: session)
        let original = try await client.offer(for: airing)
        let offer = try XCTUnwrap(original)
        XCTAssertEqual(offer.showing?.alreadyScheduled, false)

        for _ in 0..<2 {
            try await client.schedule(offer, for: airing) {
                let latest = try await liveTV.recordingAiring(channelID: channel.id)
                try airing.validateCurrent(against: latest)
            }
        }
        let refreshed = try await client.offer(for: airing)
        XCTAssertTrue(refreshed?.showing?.alreadyScheduled == true)
        let timers = try await liveTV.timers()
        XCTAssertEqual(timers.count, 1)
        let timerStart = try XCTUnwrap(timers.first?.startDate)
        let time = try Date.ISO8601FormatStyle(includingFractionalSeconds: timerStart.contains(".")).parse(timerStart)
        XCTAssertEqual(time, offer.showing?.start)
    }

    private func makeAiring(id: String = "current", begin: TimeInterval = -120, numbered: Bool = true) throws -> LiveTVRecordingAiring {
        var program: [String: Any] = [
            "Id": id, "ChannelId": "channel", "Name": "Current Episode",
            "StartDate": now.addingTimeInterval(begin).ISO8601Format(),
            "EndDate": now.addingTimeInterval(1800).ISO8601Format(),
        ]
        if numbered {
            program["ParentIndexNumber"] = 1
            program["IndexNumber"] = 3
        }
        let data = try JSONSerialization.data(withJSONObject: program)
        let decoded = try JSONDecoder().decode(LiveTVProgram.self, from: data)
        return try XCTUnwrap(LiveTVRecordingAiring.current(channelID: "channel", programs: [decoded], timers: [], at: now))
    }

    private func suggestionJSON(start: Date? = nil) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: [
            "canSearch": false, "showing": [
                "programId": "later", "name": "Future Episode", "description": "Matches the original.",
                "startDate": (start ?? now.addingTimeInterval(600)).ISO8601Format(),
                "channelName": "Channel 2", "channelNumber": "2",
                "alreadyScheduled": true, "cancellationVersion": "unchanged-version",
                "serverExtension": ["opaque": "keep"]
            ]
        ])
        return String(decoding: data, as: UTF8.self)
    }

    private func makeClient(_ provider: ServerKind, user: String = "viewer", fixture: Fixture) -> MoonbaseCompleteShowingClient {
        let session = ServerSession(baseURL: URL(string: "https://fixture.test/prefix")!, serverName: "Fixture",
                                    kind: provider, userID: user, userName: "Viewer", token: "synthetic", deviceID: "fixture")
        return MoonbaseCompleteShowingClient(session: session) { try await fixture.send($0) }
    }

    private func body(_ request: URLRequest) throws -> [String: Any] {
        try XCTUnwrap(try JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
    }

    private func assertRefusal(_ action: () async throws -> Void, file: StaticString = #filePath, line: UInt = #line) async {
        do {
            try await action()
            XCTFail("The stale or unvalidated request was accepted.", file: file, line: line)
        } catch {}
    }

    private actor Fixture {
        let capability: String
        let policy: String
        let options: String
        private(set) var requests: [URLRequest] = []
        var paths: [String] { requests.compactMap { $0.url?.path } }

        init(capability: String = #"{"incompleteRecordingsSupported":true,"extendedCompleteShowingsSupported":true}"#,
             policy: String = #"{"Id":"viewer","Policy":{"EnableLiveTvManagement":true}}"#,
             options: String = #"{"canSearch":true,"showing":null}"#) {
            self.capability = capability
            self.policy = policy
            self.options = options
        }

        func send(_ request: URLRequest) throws -> Data {
            requests.append(request)
            switch request.url?.path {
            case "/prefix/Moonfin/Ping": return Data(capability.utf8)
            case "/prefix/Users/Me", "/prefix/Users/viewer": return Data(policy.utf8)
            case "/prefix/Moonfin/LiveTv/CompleteShowing/Options": return Data(options.utf8)
            case "/prefix/Moonfin/LiveTv/CompleteShowing", "/prefix/Moonfin/LiveTv/CompleteShowing/Suggestion": return Data()
            default: throw MediaServerError.http(404)
            }
        }
    }

    private actor Actions {
        private(set) var events: [String] = []
        func append(_ event: String) { events.append(event) }
    }
}
