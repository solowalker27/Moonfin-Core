import Foundation
import XCTest
@testable import MoonfinNative

final class PlexTests: XCTestCase {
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
}
