import Foundation
import XCTest
@testable import MoonfinNative

final class LiveTVChannelPickerTests: XCTestCase {
    #if os(tvOS) && targetEnvironment(simulator)
    @MainActor
    func testSeedAppleTVChannelCarouselAccount() throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["MOONFIN_LIVE_TV_CAROUSEL_SEED"] == "1",
              let endpoint = environment["MOONFIN_LIVE_TV_CAROUSEL_URL"].flatMap(URL.init(string:)),
              endpoint.host == "127.0.0.1" else {
            throw XCTSkip("Seed only the disposable Apple TV channel carousel fixture.")
        }
        let server = ServerSession(baseURL: endpoint, serverName: "Native DVR Fixture", kind: .jellyfin,
                                   userID: "viewer", userName: "Viewer", token: "native-dvr-fixture-token",
                                   deviceID: "fixture-carousel")
        let defaults = UserDefaults.standard
        defaults.set("useThisProfile", forKey: "startupAccountBehavior")
        defaults.set(server.accountID, forKey: "preferredStartupAccount")
        defaults.set(false, forKey: "alwaysAuthenticateSavedProfiles")
        defaults.set(true, forKey: "finishedWelcome")
        let accounts = Accounts(demo: false, defaults: defaults)
        try accounts.add(server)
        XCTAssertEqual(accounts.active, server)
    }
    #endif

    func testCarouselPrefetchesOnlyFocusedNeighborsInServerOrder() throws {
        let channels = try (0..<12).map { index in
            try channel("ch\(index)", name: "Channel \(index)", number: "\(index)")
        }
        XCTAssertEqual(LiveTVChannelLineup.carouselScheduleIDs(channels, focusedChannelID: "ch6"), (3...9).map { "ch\($0)" })
        XCTAssertEqual(LiveTVChannelLineup.carouselScheduleIDs(channels, focusedChannelID: "ch11"), (8...11).map { "ch\($0)" })
        XCTAssertEqual(LiveTVChannelLineup.carouselScheduleIDs(channels, focusedChannelID: "missing"), (0...3).map { "ch\($0)" })
        XCTAssertEqual(LiveTVChannelLineup.carouselScheduleIDs([], focusedChannelID: "missing"), [])
    }

    func testCarouselArtworkUsesOnlyAChannelPrimaryTagOnTheCurrentServer() throws {
        let tagged = try JSONDecoder().decode(LiveTVItem.self, from: Data(#"""
        {"Id":"news","Name":"Local News","ImageTags":{"Primary":"channel-tag"}}
        """#.utf8))
        let untagged = try channel("plain", name: "Unknown", number: "8")
        for (kind, tokenKey) in [(ServerKind.jellyfin, "ApiKey"), (.emby, "api_key")] {
            let client = LiveTVClient(session: session(kind))
            let url = try XCTUnwrap(client.channelArtwork(tagged))
            XCTAssertEqual(url.host, "fixture.test")
            XCTAssertEqual(url.path, "/prefix/Items/news/Images/Primary")
            let query = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
            XCTAssertTrue(query.contains(URLQueryItem(name: tokenKey, value: "synthetic")))
            XCTAssertTrue(query.contains(URLQueryItem(name: "tag", value: "channel-tag")))
            XCTAssertNil(client.channelArtwork(untagged))
        }
        XCTAssertNil(LiveTVClient(session: session(.plex)).channelArtwork(tagged))
    }

    func testBrowseLoadsCurrentProgramAndAuthenticatedFavoriteData() throws {
        for provider: ServerKind in [.jellyfin, .emby] {
            let server = session(provider)
            let request = try LiveTVClient(session: server).channelsRequest()
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.url?.path, "/prefix/LiveTv/Channels")
            let url = try XCTUnwrap(request.url)
            let query = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
            XCTAssertTrue(query.contains(URLQueryItem(name: "UserId", value: "viewer")))
            XCTAssertTrue(query.contains(URLQueryItem(name: "AddCurrentProgram", value: "true")))
            XCTAssertTrue(query.contains(URLQueryItem(name: "EnableUserData", value: "true")))
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), server.authorization)
        }

        let favorite = try channel("first", name: "Local News", number: "101.2", favorite: true)
        let missing = try channel("second", name: "Film Channel", number: "15")
        XCTAssertTrue(favorite.isFavorite)
        XCTAssertFalse(missing.isFavorite)
        XCTAssertEqual(favorite.label, "101.2  Local News")
    }

    func testChannelFavoriteUsesEachProviderUserLibraryRoute() throws {
        for (provider, path): (ServerKind, String) in [
            (.jellyfin, "/prefix/UserFavoriteItems/channel"), (.emby, "/prefix/Users/viewer/FavoriteItems/channel")
        ] {
            let server = session(provider)
            let client = LiveTVClient(session: server)
            for (enabled, method) in [(true, "POST"), (false, "DELETE")] {
                let request = try client.channelFavoriteRequest("channel", enabled: enabled)
                XCTAssertEqual(request.url?.path, path)
                XCTAssertEqual(request.httpMethod, method)
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), server.authorization)
            }
        }
        XCTAssertThrowsError(try LiveTVClient(session: session(.plex)).channelFavoriteRequest("channel", enabled: true))
    }

    func testPickerFiltersFavoritesAndChannelNumbersWithoutChangingLineupOrder() throws {
        let channels = try [
            channel("first", name: "Local News", number: "101.2", favorite: true),
            channel("second", name: "Film Channel", number: "15"),
            channel("third", name: "NEWS World", number: "222", favorite: true),
        ]
        XCTAssertEqual(LiveTVChannelLineup.visible(channels, query: "", favoritesOnly: false).map(\.id), ["first", "second", "third"])
        XCTAssertEqual(LiveTVChannelLineup.visible(channels, query: " news ", favoritesOnly: true).map(\.id), ["first", "third"])
        XCTAssertEqual(LiveTVChannelLineup.visible(channels, query: "101.2", favoritesOnly: false).map(\.id), ["first"])
        XCTAssertEqual(LiveTVChannelLineup.visible(channels, query: "Film", favoritesOnly: true).map(\.id), [])
    }

    func testRetuningPreservesAccountAndStreamPreferencesButDropsOldTunerSelection() throws {
        let selected = try channel("next", name: "Cinema", number: "5")
        let authorized = session(.jellyfin)
        var request = playback(authorized)
        request.resumeTicks = 800_000
        request.mediaSourceID = "old-source"
        request.runtimeTicks = 1_200_000
        let next = try XCTUnwrap(request.replacingLiveChannel(with: selected, session: authorized))
        XCTAssertEqual(next.itemID, "next")
        XCTAssertEqual(next.title, "Cinema")
        XCTAssertEqual(next.accountID, authorized.accountID)
        XCTAssertEqual(next.accessToken, authorized.token)
        XCTAssertEqual(next.authorization, authorized.authorization)
        XCTAssertEqual(next.maxStreamingBitrate, 8_000_000)
        XCTAssertEqual(next.resumeTicks, 0)
        XCTAssertNil(next.mediaSourceID)
        XCTAssertNil(next.runtimeTicks)
        XCTAssertTrue(next.isLive)
        XCTAssertNil(request.replacingLiveChannel(with: try channel("current", name: "Same", number: "4"), session: authorized))
        XCTAssertNil(request.replacingLiveChannel(with: selected, session: session(.jellyfin, user: "other")))
        request.isLive = false
        XCTAssertNil(request.replacingLiveChannel(with: selected, session: authorized))
    }

    func testStoppedReportAttemptsTunerCloseAndRequiresBothAcknowledgements() async throws {
        for (stopped, closed, success) in [(204, 204, true), (503, 204, false), (204, 503, false)] {
            let authorized = session(.jellyfin)
            let recorder = ReleaseRecorder(stopped: stopped, closed: closed)
            let server = PlaybackServer(request: playback(authorized), baseURL: authorized.baseURL, transport: { request in
                await recorder.response(for: request)
            })
            let stream = PlaybackServer.Stream(url: authorized.baseURL.appending(path: "live.m3u8"), sourceID: "source",
                                               sessionID: "stream", liveStreamID: "tuner", runtime: nil, method: "DirectStream")
            let released = await server.report(.stop, stream: stream, seconds: 17, paused: false, muted: false)
            XCTAssertEqual(released, success)
            let calls = await recorder.requests
            XCTAssertEqual(calls.compactMap { $0.url?.path }, ["/prefix/Sessions/Playing/Stopped", "/prefix/LiveStreams/Close"])
            XCTAssertEqual(calls.last?.url?.query, "LiveStreamId=tuner")
            let stopData = try XCTUnwrap(calls.first?.httpBody)
            let stop = try XCTUnwrap(JSONSerialization.jsonObject(with: stopData) as? [String: Any])
            XCTAssertEqual(stop["ItemId"] as? String, "current")
            XCTAssertEqual(stop["PlaySessionId"] as? String, "stream")
            XCTAssertEqual(stop["MediaSourceId"] as? String, "source")
            XCTAssertNil(stop["LiveStreamId"], "Only the explicit close should release the tuner.")
        }
    }

    private func channel(_ id: String, name: String, number: String, favorite: Bool? = nil) throws -> LiveTVItem {
        var fields: [String: Any] = ["Id": id, "Name": name, "ChannelNumber": number]
        if let favorite { fields["UserData"] = ["IsFavorite": favorite] }
        return try JSONDecoder().decode(LiveTVItem.self, from: JSONSerialization.data(withJSONObject: fields))
    }

    private func session(_ kind: ServerKind, user: String = "viewer") -> ServerSession {
        ServerSession(baseURL: URL(string: "https://fixture.test/prefix")!, serverName: "Fixture", kind: kind,
                      userID: user, userName: "Viewer", token: "synthetic", deviceID: "fixture")
    }

    private func playback(_ session: ServerSession) -> PlaybackRequest {
        PlaybackRequest(title: "Current", itemID: "current", serverURL: session.baseURL, userID: session.userID,
                        authorization: session.authorization, accessToken: session.token, usesJellyfinEDL: false,
                        isLive: true, deviceID: session.deviceID, maxStreamingBitrate: 8_000_000,
                        serverKind: session.kind, accountID: session.accountID)
    }

    private actor ReleaseRecorder {
        let stopped: Int
        let closed: Int
        private(set) var requests: [URLRequest] = []

        init(stopped: Int, closed: Int) {
            self.stopped = stopped
            self.closed = closed
        }

        func response(for request: URLRequest) -> (Data, HTTPURLResponse) {
            requests.append(request)
            let url = request.url!
            let status = url.path.hasSuffix("/Stopped") ? stopped : closed
            return (Data(), HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!)
        }
    }
}
