import AVFoundation
import Foundation
import XCTest
@testable import MoonfinNative

final class PlexTests: XCTestCase {
    func testPlexChromecastRejectsADifferentClientCredentialBeforeNegotiating() async throws {
        let base = try XCTUnwrap(URL(string: "https://plex.example/owned"))
        let client = PlexStreamClient(baseURL: base, deviceID: "fixture-device", token: "other-token", transport: { _ in
            XCTFail("A different Plex profile must not negotiate this receiver stream.")
            throw URLError(.unsupportedURL)
        })
        do {
            _ = try await client.resolveForChromecast(castRequest(base))
            XCTFail("The receiver should use only the request’s active server credentials.")
        } catch is PlaybackFailure {}
    }

    func testPlexChromecastUsesTheReceiverDecisionForTheExactSelectedVersion() async throws {
        let base = try XCTUnwrap(URL(string: "https://plex.example/owned"))
        let request = castRequest(base)
        let server = PlaybackServer(request: request, baseURL: base, plexTransport: { request in
            let url = try XCTUnwrap(request.url)
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Plex-Token"), "fixture+token")
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
            if url.path == "/owned/library/metadata/41" {
                return Self.castMetadata(part: "/library/parts/42/movie.mp4")
            }
            XCTAssertEqual(url.path, "/owned/video/:/transcode/universal/decision")
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            XCTAssertEqual(query.first { $0.name == "mediaIndex" }?.value, "1")
            XCTAssertEqual(query.first { $0.name == "partIndex" }?.value, "0")
            XCTAssertEqual(query.first { $0.name == "path" }?.value, "/library/metadata/41")
            XCTAssertEqual(query.first { $0.name == "directPlay" }?.value, "1")
            XCTAssertNil(query.first { $0.name == "session" })
            return Self.castDecision(partID: 42)
        })
        let resolved = try await server.resolveGoogleCast(at: 12.5)
        XCTAssertEqual(resolved.media.contentType, "video/mp4")
        XCTAssertEqual(resolved.media.position, 12.5)
        XCTAssertEqual(resolved.stream.sourceID, "18")
        XCTAssertEqual(resolved.stream.method, "DirectPlay")
        XCTAssertEqual(resolved.media.url.host, base.host)
        XCTAssertEqual(resolved.media.url.path, "/owned/library/parts/42/movie.mp4")
        let token = URLComponents(url: resolved.media.url, resolvingAgainstBaseURL: false)?.queryItems?.filter {
            $0.name == "X-Plex-Token"
        }
        XCTAssertEqual(token?.map(\.value), ["fixture+token"])
    }

    func testPlexChromecastRejectsUnownedPartRoutesAndMismatchedDecisions() async throws {
        let base = try XCTUnwrap(URL(string: "https://plex.example/owned"))
        let unsafeOffers = [
            ("https://outside.example/library/parts/42/movie.mp4", 42),
            ("/library/parts/99/movie.mp4", 42),
            ("/library/parts/42/movie.mp4", 99),
        ]
        for (part, decisionID) in unsafeOffers {
            let server = PlaybackServer(request: castRequest(base), baseURL: base, plexTransport: { request in
                let url = try XCTUnwrap(request.url)
                XCTAssertEqual(url.host, base.host)
                if url.path == "/owned/library/metadata/41" { return Self.castMetadata(part: part) }
                XCTAssertEqual(url.path, "/owned/video/:/transcode/universal/decision")
                return Self.castDecision(partID: decisionID)
            })
            do {
                _ = try await server.resolveGoogleCast(at: 12.5)
                XCTFail("A different Plex part must not receive the current profile’s token.")
            } catch is PlaybackFailure {}
            catch MediaServerError.invalidURL {}
        }
    }

    func testPlexChromecastReleasesOnlyTheUnconfirmedEncoderSession() async throws {
        actor Encoders {
            var attempted: String?
            var stopped: [String] = []

            func attempt(_ session: String) { attempted = session }
            func stop(_ session: String) { stopped.append(session) }
        }
        let encoders = Encoders()
        let base = try XCTUnwrap(URL(string: "https://plex.example/owned"))
        let server = PlaybackServer(request: castRequest(base), baseURL: base, plexTransport: { request in
            let url = try XCTUnwrap(request.url)
            XCTAssertEqual(url.host, base.host)
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Plex-Token"), "fixture+token")
            if url.path == "/owned/library/metadata/41" { return Self.castMetadata(part: "/library/parts/42/movie.mp4") }
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let session = query.first { $0.name == "session" }?.value
            switch url.path {
            case "/owned/video/:/transcode/universal/decision":
                guard let session else { return Self.castDecision(partID: 42, decision: "transcode") }
                XCTAssertEqual(query.first { $0.name == "X-Plex-Session-Identifier" }?.value, session)
                await encoders.attempt(session)
                return Self.castDecision(partID: 99, decision: "transcode")
            case "/owned/video/:/transcode/universal/stop":
                let id = try XCTUnwrap(session)
                XCTAssertEqual(query.first { $0.name == "X-Plex-Session-Identifier" }?.value, id)
                await encoders.stop(id)
                return Data()
            default:
                XCTFail("An unconfirmed encoder should never be used.")
                throw URLError(.unsupportedURL)
            }
        })
        do {
            _ = try await server.resolveGoogleCast(at: 12.5)
            XCTFail("The second decision must confirm the same authorized part.")
        } catch is PlaybackFailure {}
        let attempted = await encoders.attempted
        let stopped = await encoders.stopped
        XCTAssertEqual(stopped, [try XCTUnwrap(attempted)])
    }

    func testPlexChromecastUsesTheExactBurnedSubtitleWithoutChangingTheLibraryTrack() async throws {
        let base = try XCTUnwrap(URL(string: "https://plex.example/owned"))
        let server = PlaybackServer(request: castRequest(base), baseURL: base, plexTransport: { request in
            let url = try XCTUnwrap(request.url)
            XCTAssertEqual(request.httpMethod, "GET")
            if url.path == "/owned/library/metadata/41" {
                return Self.castMetadata(part: "/library/parts/42/movie.mp4", subtitle: 73)
            }
            XCTAssertEqual(url.path, "/owned/video/:/transcode/universal/decision")
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let subtitles = query.first { $0.name == "subtitles" }?.value
            if !query.contains(where: { $0.name == "session" }) {
                XCTAssertEqual(subtitles, "none")
                return Self.castDecision(partID: 42)
            }
            XCTAssertEqual(subtitles, "burn")
            return Self.castDecision(partID: 42, decision: "transcode", burnedSubtitle: 73)
        })
        let resolved = try await server.resolveGoogleCast(at: 12.5)
        XCTAssertEqual(resolved.media.contentType, "application/x-mpegURL")
        XCTAssertEqual(resolved.stream.method, "Transcode")
        XCTAssertEqual(resolved.stream.sessionID, resolved.stream.encoderSessionID)
    }

    func testCappedPlexEpisodeRequiresTheExactDecisionSessionAndSavedTrack() throws {
        let file = try XCTUnwrap(PlexDirectEpisodeFile(sourceID: "18", partID: 42, key: "/library/parts/42/episode.mp4"))
        let session = UUID().uuidString
        func accepts(_ changedField: String? = nil) -> Bool {
            PlexStreamClient.confirmsCappedEpisodeDecision(Self.cappedEpisodeDecision(session: session, changing: changedField),
                                                           itemID: "41", file: file, sessionID: session, bitrate: 4_000_000, savedAudioID: 7)
        }

        XCTAssertTrue(accepts())
        for field in ["item", "version", "part", "session", "bitrate", "audio", "protocol"] {
            XCTAssertFalse(accepts(field), field)
        }
    }

    private static func cappedEpisodeDecision(session: String, changing field: String? = nil) -> Data {
        let resource = field == "session" ? UUID().uuidString : session
        let item = field == "item" ? 43 : 41
        let media = field == "version" ? 19 : 18
        let part = field == "part" ? 43 : 42
        let bitrate = field == "bitrate" ? 6_000 : 576
        let selectedAudio = field == "audio" ? 8 : 7
        let delivery = field == "protocol" ? "dash" : "hls"
        return Data("""
        {"MediaContainer":{"resourceSession":"\(resource)","Metadata":[{"ratingKey":"\(item)","Media":[
          {"id":"\(media)","protocol":"\(delivery)","Part":[{"id":"\(part)","decision":"transcode","selected":true,
           "Stream":[{"id":"3","streamType":1,"decision":"transcode","bitrate":\(bitrate)},
                     {"id":"\(selectedAudio)","streamType":2,"selected":true}]}]}]}]}}
        """.utf8)
    }

    private func castRequest(_ base: URL) -> PlaybackRequest {
        PlaybackRequest(title: "Fixture Movie", itemID: "41", serverURL: base, userID: "plex-viewer",
                        authorization: "", accessToken: "fixture+token", usesJellyfinEDL: false,
                        mediaSourceID: "18", deviceID: "fixture-device", serverKind: .plex, accountID: "profile")
    }

    private static func castMetadata(part: String, subtitle: Int? = nil) -> Data {
        let tracks = subtitle.map { ",\"Stream\":[{\"id\":\($0),\"streamType\":3,\"codec\":\"srt\",\"selected\":true}]" } ?? ""
        return Data("""
        {"MediaContainer":{"Metadata":[{"ratingKey":"41","type":"movie","duration":45000,"Media":[
          {"id":17,"Part":[{"id":41,"key":"/library/parts/41/other.mp4"}]},
          {"id":18,"Part":[{"id":42,"key":"\(part)"\(tracks)}]}
        ]}]}}
        """.utf8)
    }

    private static func castDecision(partID: Int, decision: String = "directplay", burnedSubtitle: Int? = nil) -> Data {
        let tracks = burnedSubtitle.map { ",\"Stream\":[{\"id\":\($0),\"streamType\":3,\"decision\":\"burn\"}]" } ?? ""
        return Data("""
        {"MediaContainer":{"Metadata":[{"ratingKey":"41","Media":[
          {"id":18,"Part":[{"id":\(partID),"decision":"\(decision)"\(tracks)}]}
        ]}]}}
        """.utf8)
    }

    // lib/data/services/plex_tv_service.dart and the Plex sign-in screen.
    func testLinkRequestIdentifiesThisClientWithoutCollectingPlexCredentials() throws {
        let request = PlexLinkClient(deviceID: "moonfin-fixture").pinRequest()
        XCTAssertEqual(request.url?.absoluteString, "https://plex.tv/api/v2/pins")
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-Plex-Client-Identifier"), "moonfin-fixture")
        XCTAssertNil(request.value(forHTTPHeaderField: "X-Plex-Token"))

        let code = PlexLinkCode(id: 12, code: "A+B7", expiresIn: 60, authToken: nil)
        XCTAssertEqual(URLComponents(url: try XCTUnwrap(code.linkURL), resolvingAgainstBaseURL: false)?.queryItems,
                       [URLQueryItem(name: "pin", value: "A+B7")])
        XCTAssertTrue(code.linkURL?.absoluteString.contains("A%2BB7") == true)
    }

    func testHttpsRequiredResourcesRejectInsecureAndUnusableAddresses() throws {
        let data = Data(#"""
        [{
          "name":"My Plex","clientIdentifier":"pms1","provides":"server","accessToken":"issued-token","httpsRequired":true,
          "connections":[
            {"uri":"https://relay.example:443","relay":true},
            {"uri":"http://192.0.2.4:32400","local":true},
            {"uri":"https://0a0f.plex.direct:32400","local":true},
            {"uri":"https://alice:secret@bad.example:32400","local":true},
            {"uri":"https://remote.example:32400"}
          ]
        }]
        """#.utf8)
        let server = try XCTUnwrap(PlexLinkClient.servers(from: data).first)
        XCTAssertEqual(server.id, "pms1")
        XCTAssertEqual(server.candidateURLs.map(\.host), ["0a0f.plex.direct", "remote.example", "relay.example"])
    }

    // packages/server_plex/test/plex_items_api_test.dart
    func testSectionsDecodeToLibraryFoldersAndScopeTheirItems() throws {
        let payload = Data(#"""
        {"MediaContainer":{"Directory":[{"key":"7","title":"TV","type":"show"}],"size":1}}
        """#.utf8)
        let items = try PlexCatalog.decodePage(payload, endpoint: .libraries).items
        let item = try XCTUnwrap(items.first)
        XCTAssertEqual(item.type, "CollectionFolder")
        XCTAssertEqual(item.collectionType, "tvshows")
        let route = try PlexCatalog.route(for: .items(parentID: item.id, startIndex: 60, sort: .released, filter: .unplayed))
        XCTAssertEqual(route.path, "/library/sections/7/all")
        XCTAssertTrue(route.query.contains(URLQueryItem(name: "X-Plex-Container-Start", value: "60")))
        XCTAssertTrue(route.query.contains(URLQueryItem(name: "sort", value: "originallyAvailableAt:desc")))
    }

    func testHubSearchIgnoresIndirectMatchesAndDeduplicatesIdenticalTitles() throws {
        let payload = Data(#"""
        {"MediaContainer":{"Hub":[
          {"Metadata":[{"ratingKey":"44","title":"Silent Coast","type":"movie"},{"ratingKey":"51","title":"Other","type":"movie","reason":"cast"}]},
          {"Metadata":[{"ratingKey":"44","title":"Silent Coast","type":"movie"}]}
        ]}}
        """#.utf8)
        XCTAssertEqual(try PlexCatalog.decodePage(payload, endpoint: .search("Silent")).items.map(\.id), ["44"])
    }

    // packages/server_plex/lib/src/api/plex_items_api.dart splits the unified hub before paging.
    func testHomeActivityUsesPlexBookmarkPresenceAndPagesEachRowIndependently() throws {
        let payload = Data(#"""
        {"MediaContainer":{"totalSize":6,"Metadata":[
            {"ratingKey":"81","title":"Next Episode","type":"episode"},
            {"ratingKey":"41","title":"Saved Movie","type":"movie","viewOffset":17000},
            {"ratingKey":"82","title":"Later Episode","type":"episode"},
            {"ratingKey":"42","title":"Explicit Zero","type":"movie","viewOffset":0},
            {"ratingKey":"81","title":"Duplicate Next Episode","type":"episode"},
            {"ratingKey":"43","title":"More Resume","type":"movie","viewOffset":8000}
        ]}}
        """#.utf8)
        let resumeEndpoint: MediaServer.Endpoint = .resume(startIndex: 1, limit: 1)
        let nextEndpoint: MediaServer.Endpoint = .nextUp(startIndex: 0, limit: 1)
        for endpoint in [resumeEndpoint, nextEndpoint] {
            let route = try PlexCatalog.route(for: endpoint)
            XCTAssertEqual(route.path, "/hubs/continueWatching/items")
            XCTAssertTrue(route.query.isEmpty, "Plex’s window must not slice the mixed feed before each row filters it.")
        }

        let resume = try PlexCatalog.decodePage(payload, endpoint: resumeEndpoint)
        XCTAssertEqual(resume.items.map(\.id), ["42"])
        XCTAssertEqual(resume.items.first?.userData?.positionTicks, 0)
        XCTAssertEqual(resume.total, 3)

        let resumeFirst = try PlexCatalog.decodePage(payload, endpoint: .resume(startIndex: nil, limit: 1))
        XCTAssertEqual(resumeFirst.items.map(\.id), ["41"])
        XCTAssertEqual(resumeFirst.items.first?.userData?.positionTicks, 170_000_000)

        let next = try PlexCatalog.decodePage(payload, endpoint: nextEndpoint)
        XCTAssertEqual(next.items.map(\.id), ["81"])
        XCTAssertEqual(next.total, 2)
        XCTAssertEqual(try PlexCatalog.decodePage(payload, endpoint: .nextUp(startIndex: 1, limit: 1)).items.map(\.id), ["82"])
        XCTAssertTrue(try PlexCatalog.decodePage(payload, endpoint: .nextUp(startIndex: Int.max, limit: Int.max)).items.isEmpty)
    }

    #if targetEnvironment(simulator)
    @MainActor
    func testSeedTheSyntheticPlexHomeActivityProfile() throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["MOONFIN_PLEX_HOME_ACTIVITY_SEED"] == "1",
              let endpoint = environment["MOONFIN_PLEX_HOME_ACTIVITY_URL"].flatMap(URL.init(string:)),
              endpoint.host == "127.0.0.1" else {
            throw XCTSkip("Seed only a signed simulator with the Plex Home activity loopback fixture.")
        }
        let session = ServerSession(baseURL: endpoint, serverName: "Plex Home Activity Fixture", kind: .plex,
            userID: "plex-activity-viewer", userName: "Plex Activity Viewer", token: "plex-home-activity-viewer-token",
            deviceID: "plex-home-activity")
        let defaults = UserDefaults.standard
        defaults.set("useThisProfile", forKey: "startupAccountBehavior")
        defaults.set(session.accountID, forKey: "preferredStartupAccount")
        defaults.set(false, forKey: "alwaysAuthenticateSavedProfiles")
        defaults.set(true, forKey: "finishedWelcome")
        var layout = HomeLayout(data: defaults.data(forKey: HomeLayout.storageKey) ?? Data())
        layout.reset(accountID: session.accountID)
        defaults.set(layout.data, forKey: HomeLayout.storageKey)
        if environment["MOONFIN_PLEX_HOME_ACTIVITY_PAGING"] == "1" {
            var visibility = HomeVisibility(data: defaults.data(forKey: "hiddenHomeTitles") ?? Data())
            visibility.hide(MediaItem(id: "101", name: "Hidden Plex Episode", type: "Episode", seriesID: "900"),
                            accountID: session.accountID)
            defaults.set(visibility.data, forKey: "hiddenHomeTitles")
        }
        let accounts = Accounts(demo: false, defaults: defaults)
        try accounts.add(session)
        XCTAssertEqual(accounts.active, session)
    }
    #endif

    // packages/server_plex/test/plex_item_mapper_test.dart
    func testEpisodeMapsMillisecondsResumeAndSeriesIdentity() throws {
        let payload = Data(#"""
        {"MediaContainer":{"Metadata":[{"ratingKey":"900","title":"Pilot","type":"episode","parentIndex":3,
          "index":4,"grandparentTitle":"Harbor Lights","grandparentRatingKey":"82","duration":1500000,
          "viewOffset":51000,"viewCount":0,"Media":[{"id":18,"container":"mp4","Part":[{"key":"/library/parts/80/a.mp4"}]}]
        }]}}
        """#.utf8)
        let item = try XCTUnwrap(PlexCatalog.decodePage(payload, endpoint: .detail("900")).items.first)
        XCTAssertEqual(item.type, "Episode")
        XCTAssertEqual(item.seriesID, "82")
        XCTAssertEqual(item.parentIndexNumber, 3)
        XCTAssertEqual(item.runtimeTicks, 15_000_000_000)
        XCTAssertEqual(item.userData?.positionTicks, 510_000_000)
        XCTAssertEqual(item.mediaSources?.first?.id, "18")
        XCTAssertFalse(item.userData?.played ?? true)
    }

    // packages/server_plex/test/plex_playback_api_test.dart
    func testVersionAndAuthenticatedMediaURLsRemainOnTheSelectedServer() throws {
        let payload = Data(#"""
        {"MediaContainer":{"Metadata":[{"ratingKey":"900","title":"Pilot","type":"episode","duration":10000,
         "Media":[{"id":1,"Part":[{"key":"/library/parts/1/low.mp4"}]},
                  {"id":2,"Part":[{"key":"/library/parts/2/high.mp4?download=0"}]}]}]}}
        """#.utf8)
        let media = try PlexCatalog.decodePlayback(payload, preferredID: "2")
        let base = try XCTUnwrap(URL(string: "https://media.example.org/plex"))
        let stream = try PlexCatalog.url(base: base, path: media.partKey, token: "demo+abc")
        XCTAssertEqual(stream.host, "media.example.org")
        XCTAssertEqual(stream.path, "/plex/library/parts/2/high.mp4")
        XCTAssertEqual(URLComponents(url: stream, resolvingAgainstBaseURL: false)?.queryItems, [
            URLQueryItem(name: "download", value: "0"), URLQueryItem(name: "X-Plex-Token", value: "demo+abc")
        ])
        XCTAssertThrowsError(try PlexCatalog.url(base: base, path: "//other.example/part", token: "demo"))
        XCTAssertThrowsError(try PlexCatalog.url(base: base, path: "/library/%2E%2E/part", token: "demo"))
        XCTAssertThrowsError(try PlexCatalog.decodePlayback(payload, preferredID: "missing"))
    }

    func testTranscodeQuerySelectsTheRequestedMediaAndCarriesSessionIdentity() {
        let client = PlexStreamClient(baseURL: URL(string: "https://media.example.org/plex")!,
                                      deviceID: "moonfin", token: "test")
        let query = client.transcodeQuery(itemID: "42", mediaIndex: 1, isAudio: false,
                                          sessionID: "session", bitrate: 4_000_000)
        XCTAssertTrue(query.contains(URLQueryItem(name: "path", value: "/library/metadata/42")))
        XCTAssertTrue(query.contains(URLQueryItem(name: "mediaIndex", value: "1")))
        XCTAssertTrue(query.contains(URLQueryItem(name: "protocol", value: "hls")))
        XCTAssertTrue(query.contains(URLQueryItem(name: "directPlay", value: "0")))
        XCTAssertTrue(query.contains(URLQueryItem(name: "maxVideoBitrate", value: "4000")))
        XCTAssertTrue(query.contains(URLQueryItem(name: "session", value: "session")))
    }

    func testTimelineClampsTheFinalPositionToTheServerRuntime() {
        let query = PlexCatalog.timeline(itemID: "900", state: "stopped", seconds: 11.52, runtime: 10, sessionID: "stream")
        XCTAssertTrue(query.contains(URLQueryItem(name: "time", value: "10000")))
        XCTAssertTrue(query.contains(URLQueryItem(name: "duration", value: "10000")))
        XCTAssertTrue(query.contains(URLQueryItem(name: "X-Plex-Session-Identifier", value: "stream")))
    }
    @MainActor
    func testSeedDisposableStockPlexTimelineProfile() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let endpoint = environment["MOONFIN_STOCK_PLEX_TIMELINE_URL"].flatMap(URL.init(string:)),
              endpoint.scheme == "http", endpoint.host == "127.0.0.1" else {
            throw XCTSkip("Seed only the assigned simulator with the disposable stock Plex timeline profile.")
        }
        let session = ServerSession(baseURL: endpoint, serverName: "Moonfin Stock Timeline Audit", kind: .plex,
            userID: "plex-stock-timeline", userName: "Generated fixture", token: "disposable-sidecar-token", deviceID: "moonfin-stock-timeline")
        let defaults = UserDefaults.standard
        var style = NativeDetailStylePreferences(data: defaults.data(forKey: NativeDetailStylePreferences.storageKey) ?? Data())
        style.set(.premiere, for: session.accountID)
        defaults.set(style.data, forKey: NativeDetailStylePreferences.storageKey)
        let storageKey = VideoPlaybackTimePreferences.storageKey
        var layouts = defaults.data(forKey: storageKey).flatMap { try? JSONDecoder().decode([String: [String: String]].self, from: $0) } ?? [:]
        let timelineEnabled = environment["MOONFIN_STOCK_PLEX_TIMELINE_HIDE_OVERLAY"] != "YES"
        layouts[session.accountID] = ["enabled": String(timelineEnabled), "storyboardMode": "single", "plexSeekPreview": "true"]
        defaults.set(try JSONEncoder().encode(layouts), forKey: storageKey)
        defaults.set("useThisProfile", forKey: "startupAccountBehavior")
        defaults.set(session.accountID, forKey: "preferredStartupAccount")
        defaults.set(false, forKey: "alwaysAuthenticateSavedProfiles")
        defaults.set(true, forKey: "finishedWelcome")
        let accounts = Accounts(demo: false, defaults: defaults)
        try accounts.add(session)
        XCTAssertEqual(accounts.active, session)
    }

    @MainActor
    func testStockPlexTimelineSeeksToExactOriginalTimesAcrossBothFiles() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let endpoint = env["MOONFIN_STOCK_PLEX_TIMELINE_URL"].flatMap(URL.init(string:)),
              let inspector = env["MOONFIN_STOCK_PLEX_TIMELINE_INSPECTOR"].flatMap(URL.init(string:)),
              endpoint.scheme == "http", endpoint.host() == "127.0.0.1",
              inspector.scheme == "http", inspector.host() == "127.0.0.1" else {
            throw XCTSkip("Run the disposable stock Plex indexed preview fixture.")
        }
        struct Movie: Decodable {
            let item: String
            let parts: [Int]
            let offset: Int
            let duration: Int
        }
        let (data, _) = try await URLSession.shared.data(from: inspector.appending(path: "fixture/title"))
        let movie = try JSONDecoder().decode(Movie.self, from: data)
        XCTAssertEqual(movie.parts.count, 2)
        let sourceBoundary = Double(movie.offset) / 1_000
        let sourceRuntime = Double(movie.duration) / 1_000
        let capped = env["MOONFIN_STOCK_PLEX_TIMELINE_DIRECT"] != "YES"
        let resume = 63.0
        let server = ServerSession(baseURL: endpoint, serverName: "Moonfin Stock Timeline Audit", kind: .plex,
            userID: "plex-stock-timeline", userName: "Generated fixture", token: "disposable-sidecar-token", deviceID: "moonfin-stock-timeline")
        let request = PlaybackRequest(title: "Generated fixture", itemID: movie.item, serverURL: endpoint,
            userID: server.userID, authorization: server.authorization, accessToken: server.token, usesJellyfinEDL: false,
            resumeTicks: Int64(resume * 10_000_000), deviceID: server.deviceID,
            maxStreamingBitrate: capped ? 8_000_000 : nil, serverKind: .plex, accountID: server.accountID)
        let session = NativePlayerSession(request: request, startsPaused: true)
        defer { session.stop() }
        await session.start()
        XCTAssertNil(session.prompt)
        XCTAssertEqual(session.navigationPosition, resume, accuracy: 0.25)
        for sourcePosition in [sourceBoundary + 23.25, 42.5, resume] {
            await session.seekFromNavigation(to: sourcePosition)
            let part = sourcePosition >= sourceBoundary ? 1 : 0
            let local = sourcePosition - (part == 1 ? sourceBoundary : 0)
            XCTAssertNil(session.prompt)
            XCTAssertFalse(session.isFinished)
            XCTAssertEqual(session.navigationDuration, sourceRuntime)
            XCTAssertEqual(session.navigationPosition, sourcePosition, accuracy: 0.25)
            XCTAssertEqual(session.player.currentTime().seconds, local, accuracy: 0.25)
            let asset = try XCTUnwrap(session.player.currentItem?.asset as? AVURLAsset)
            if capped {
                let query = try XCTUnwrap(URLComponents(url: asset.url, resolvingAgainstBaseURL: false)?.queryItems)
                XCTAssertEqual(query.first { $0.name == "partIndex" }?.value, String(part))
            } else {
                XCTAssertTrue(asset.url.path.hasPrefix("/library/parts/\(movie.parts[part])/"))
            }
            print("Stock Plex source clock \(session.navigationPosition), file \(movie.parts[part]), local \(session.player.currentTime().seconds)")
        }
    }

    @MainActor
    func testStockPlexFilmstripReadsOnlyUniqueAuthorizedIndexedFiles() async throws {
        let env = ProcessInfo.processInfo.environment
        guard env["MOONFIN_STOCK_PLEX_TIMELINE_FILMSTRIP"] == "YES",
              let endpoint = env["MOONFIN_STOCK_PLEX_TIMELINE_URL"].flatMap(URL.init(string:)),
              let inspector = env["MOONFIN_STOCK_PLEX_TIMELINE_INSPECTOR"].flatMap(URL.init(string:)),
              endpoint.scheme == "http", endpoint.host() == "127.0.0.1",
              inspector.scheme == "http", inspector.host() == "127.0.0.1" else {
            throw XCTSkip("Run the disposable Plex fixture in Filmstrip mode.")
        }
        struct Movie: Decodable {
            let item: String
            let parts: [Int]
            let offset: Int
        }
        func inspectedRequests() async throws -> [[Int]] {
            let (data, _) = try await URLSession.shared.data(from: inspector.appending(path: "fixture/preview-requests"))
            return try JSONDecoder().decode([[Int]].self, from: data)
        }
        let (data, _) = try await URLSession.shared.data(from: inspector.appending(path: "fixture/title"))
        let movie = try JSONDecoder().decode(Movie.self, from: data)
        let first = try XCTUnwrap(movie.parts.first)
        let second = try XCTUnwrap(movie.parts.last)
        XCTAssertNotEqual(first, second)
        let capped = env["MOONFIN_STOCK_PLEX_TIMELINE_DIRECT"] != "YES"
        let server = ServerSession(baseURL: endpoint, serverName: "Moonfin Stock Timeline Audit", kind: .plex,
            userID: "plex-stock-timeline", userName: "Generated fixture", token: "disposable-sidecar-token", deviceID: "moonfin-stock-timeline")
        let request = PlaybackRequest(title: "Generated fixture", itemID: movie.item, serverURL: endpoint,
            userID: server.userID, authorization: server.authorization, accessToken: server.token, usesJellyfinEDL: false,
            resumeTicks: 630_000_000, deviceID: server.deviceID,
            maxStreamingBitrate: capped ? 8_000_000 : nil, serverKind: .plex, accountID: server.accountID)
        let session = NativePlayerSession(request: request, startsPaused: true)
        defer { session.stop() }
        await session.start()
        var profileIsCurrent = true
        let storyboard = try XCTUnwrap(session.plexTimelineStoryboard { profileIsCurrent })
        let sourceOne = 42.0
        let sourceTwo = Double(movie.offset) / 1_000 + 12
        let before = try await inspectedRequests()
        let images = await storyboard.filmstrip([sourceOne, sourceTwo, sourceOne, -1, .infinity])
        XCTAssertEqual(Set(images.keys), [sourceOne, sourceTwo])
        let reads = try await inspectedRequests()
        XCTAssertEqual(Set(reads.dropFirst(before.count)), [[first, 42_000], [second, 12_000]])
        XCTAssertEqual(reads.count - before.count, 2)

        let overBudget = await storyboard.filmstrip((0...8).map(Double.init))
        XCTAssertTrue(overBudget.isEmpty)
        profileIsCurrent = false
        let stale = await storyboard.filmstrip([sourceOne + 1, sourceTwo + 1])
        XCTAssertTrue(stale.isEmpty)
        let finalReads = try await inspectedRequests()
        XCTAssertEqual(finalReads, reads)
    }

    @MainActor
    func testStockPlexScrubRestoresThePlaybackRateOnlyInTheAuthorizedLogicalSession() async throws {
        let env = ProcessInfo.processInfo.environment
        guard env["MOONFIN_STOCK_PLEX_TIMELINE_SCRUB_PAUSE"] != nil,
              let endpoint = env["MOONFIN_STOCK_PLEX_TIMELINE_URL"].flatMap(URL.init(string:)),
              let inspector = env["MOONFIN_STOCK_PLEX_TIMELINE_INSPECTOR"].flatMap(URL.init(string:)),
              endpoint.scheme == "http", endpoint.host() == "127.0.0.1",
              inspector.scheme == "http", inspector.host() == "127.0.0.1" else {
            throw XCTSkip("Run the disposable Plex fixture with its moving source marker.")
        }
        struct Movie: Decodable {
            let item: String
            let offset: Int
        }
        let (data, _) = try await URLSession.shared.data(from: inspector.appending(path: "fixture/title"))
        let movie = try JSONDecoder().decode(Movie.self, from: data)
        let server = ServerSession(baseURL: endpoint, serverName: "Moonfin Stock Timeline Audit", kind: .plex,
            userID: "plex-stock-timeline", userName: "Generated fixture", token: "disposable-sidecar-token", deviceID: "moonfin-stock-timeline")
        let request = PlaybackRequest(title: "Generated fixture", itemID: movie.item, serverURL: endpoint,
            userID: server.userID, authorization: server.authorization, accessToken: server.token, usesJellyfinEDL: false,
            resumeTicks: 630_000_000, deviceID: server.deviceID,
            maxStreamingBitrate: env["MOONFIN_STOCK_PLEX_TIMELINE_DIRECT"] == "YES" ? nil : 8_000_000,
            serverKind: .plex, accountID: server.accountID, unpauseRewind: .ten)
        let session = NativePlayerSession(request: request)
        defer { session.stop() }
        await session.start()
        var profileIsCurrent = true
        let storyboard = try XCTUnwrap(session.plexTimelineStoryboard { profileIsCurrent })
        let actions = try XCTUnwrap(storyboard.scrubActions)
        session.player.playImmediately(atRate: 1.25)
        let drag = try XCTUnwrap(actions.begin())
        XCTAssertEqual(session.player.timeControlStatus, .paused)
        let sought = Double(movie.offset) / 1_000 + 22.75
        await actions.seek(drag, sought)
        XCTAssertNil(session.prompt)
        XCTAssertEqual(session.player.rate, 1.25, accuracy: 0.01)
        XCTAssertEqual(session.navigationPosition, sought, accuracy: 0.35)

        session.player.pause()
        XCTAssertNil(actions.begin())
        await session.seekFromNavigation(to: 63)
        XCTAssertEqual(session.navigationPosition, 63, accuracy: 0.35)
        XCTAssertEqual(session.player.timeControlStatus, .paused)

        session.player.playImmediately(atRate: 1)
        let stale = try XCTUnwrap(actions.begin())
        profileIsCurrent = false
        actions.cancel(stale)
        XCTAssertEqual(session.player.timeControlStatus, .paused)
        XCTAssertEqual(session.navigationPosition, 63, accuracy: 0.35)
    }

}
