import Foundation
import XCTest
@testable import MoonfinNative

final class MoonbaseGamesTests: XCTestCase {
    // test/data/moonbase_games_api_test.dart
    func testAccountRoutesPreserveProxyPrefixAndNeverPutAccessTokenInTheURL() throws {
        for kind in [ServerKind.jellyfin, .emby] {
            let client = makeClient(kind: kind)
            for (action, method) in [(RommAccountAction.read, "GET"), (.start, "POST"), (.unlink, "DELETE")] {
                let request = try client.request(.account(action))
                XCTAssertEqual(request.url?.path, "/proxy/Moonfin/Games/Romm/Account")
                XCTAssertNil(request.url?.query)
                XCTAssertEqual(request.httpMethod, method)
                XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.contains("Token=\"viewer-token\"") == true)
            }
            let request = try client.request(.games(libraryID: "arcade/nes", systemID: "archive + 1"))
            let url = try XCTUnwrap(request.url)
            XCTAssertTrue(url.absoluteString.contains("/arcade%2Fnes/Games"))
            XCTAssertTrue(url.absoluteString.contains("system=archive%20%2B%201"))
        }
    }

    func testPlexUsesOnlyAConfirmedCompanionAndItsServerToken() throws {
        let companion = try PlexMoonbaseEndpoint("http://127.0.0.1:32500/bridge")
        let client = makeClient(kind: .plex, companion: companion)
        let request = try client.request(.libraries)
        XCTAssertEqual(request.url?.absoluteString, "http://127.0.0.1:32500/bridge/Moonfin/Games/Libraries")
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-Plex-Token"), "viewer-token")
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
        XCTAssertThrowsError(try makeClient(kind: .plex).request(.libraries))
        XCTAssertThrowsError(try makeClient(kind: .plex, companion: companion, token: "cloud-only").request(.libraries))
    }

    func testLegacyPluginLeavesAccountUnavailableWithoutBreakingTheCatalog() async throws {
        let client = makeClient(transport: { request in
            if request.url?.path.hasSuffix("/Romm/Account") == true {
                return try Self.response(request, status: 404)
            }
            return try Self.response(request, json: "[{\"id\":\"retro\",\"name\":\"Retro Library\"}]")
        })
        let account = try await client.account()
        XCTAssertEqual(account, .unavailable)
        let libraries = try await client.libraries()
        XCTAssertEqual(libraries.map(\.id), ["retro"])
    }

    func testPlexCompanionMustRespondBeforeGameRequestsAreSent() async throws {
        let recorder = Recorder()
        let client = try makeClient(kind: .plex, companion: PlexMoonbaseEndpoint("http://127.0.0.1:32500"), transport: { request in
            await recorder.add(request)
            return try Self.response(request, json: "{\"installed\":false}")
        })
        do {
            _ = try await client.libraries()
            XCTFail("An unverified companion cannot receive game API requests.")
        } catch MoonbaseGamesError.unavailable {}
        let paths = await recorder.paths
        XCTAssertEqual(paths, ["/Moonfin/Ping"])
    }

    func testPairingLinkAndPollingIntervalRejectUnsafeOrMalformedValues() throws {
        let account = try decode(RommAccount.self, """
            {"available":true,"linked":false,"pending":{"userCode":"ABCD1234","verificationUrl":"http://romm.lan/pair",
            "verificationUrlComplete":"http://other.lan/pair?code=ABCD1234","intervalSeconds":0}}
            """)
        let challenge = try XCTUnwrap(account.pending)
        XCTAssertEqual(challenge.userCode, "ABCD1234")
        XCTAssertEqual(challenge.approvalURL.absoluteString, "http://romm.lan/pair")
        XCTAssertEqual(challenge.pollInterval, .seconds(2))
        let malformed = try decode(RommAccount.self, """
            {"available":"yes","linked":"yes","error":3,"pending":{"userCode":"A","verificationUrl":"javascript:alert(1)"}}
            """)
        XCTAssertEqual(malformed, .unavailable)
    }

    // test/ui/screens/games/romm_account_screen_test.dart
    @MainActor
    func testPairingRefreshRetainsCodeAfterFailureThenOffersUnlink() async throws {
        let recorder = Recorder()
        let client = makeClient(transport: { request in
            let count = await recorder.add(request)
            switch count {
            case 1, 5:
                return try Self.response(request, json: "{\"available\":true,\"linked\":false}")
            case 2:
                return try Self.response(request, json: """
                    {"available":true,"linked":false,"pending":{"userCode":"ABCD1234",
                    "verificationUrl":"http://romm.lan/pair","verificationUrlComplete":"http://romm.lan/pair?code=ABCD1234"}}
                    """)
            case 3:
                throw URLError(.timedOut)
            default:
                return try Self.response(request, json: "{\"available\":true,\"linked\":true,\"username\":\"viewer\"}")
            }
        })
        let model = RommAccountModel(client: client)
        await model.refresh()
        XCTAssertEqual(model.account?.linked, false)
        await model.start()
        let challenge = try XCTUnwrap(model.account?.pending)
        XCTAssertEqual(challenge.approvalURL.absoluteString, "http://romm.lan/pair?code=ABCD1234")
        XCTAssertEqual(challenge.pollInterval, .seconds(5))
        await model.check(challenge)
        XCTAssertEqual(model.account?.pending, challenge)
        XCTAssertNotNil(model.failure)
        await model.check(challenge)
        XCTAssertNil(model.account?.pending)
        XCTAssertEqual(model.account?.username, "viewer")
        await model.check(challenge)
        await model.unlink()
        XCTAssertEqual(model.account?.linked, false)
        let methods = await recorder.methods
        XCTAssertEqual(methods, ["GET", "POST", "GET", "GET", "DELETE"])
    }

    @MainActor
    func testCancellingALinkSupersedesAnInFlightPoll() async throws {
        let recorder = Recorder()
        let pollStarted = expectation(description: "Approval check is in flight")
        let client = makeClient(transport: { request in
            let index = await recorder.add(request)
            if index == 1 {
                return try Self.response(request, json: """
                    {"available":true,"linked":false,"pending":{"userCode":"ABCD1234",
                    "verificationUrl":"http://romm.lan/pair"}}
                    """)
            }
            if index == 2 {
                pollStarted.fulfill()
                try await Task.sleep(for: .seconds(5))
            }
            return try Self.response(request, json: #"{"available":true,"linked":false}"#)
        })
        let model = RommAccountModel(client: client)
        await model.start()
        let challenge = try XCTUnwrap(model.account?.pending)
        let poll = Task { await model.check(challenge) }
        defer { poll.cancel() }
        await fulfillment(of: [pollStarted], timeout: 3)
        await model.unlink()
        XCTAssertNil(model.account?.pending)
        let methods = await recorder.methods
        XCTAssertEqual(methods, ["POST", "GET", "DELETE"])
    }

    // test/ui/screens/games/game_library_screen_test.dart
    func testSystemsUseServerCountsAndGamesAreLoadedOnlyWhenRequested() async throws {
        let recorder = Recorder()
        let client = makeClient(transport: { request in
            let count = await recorder.add(request)
            switch count {
            case 1:
                return try Self.response(request, json: """
                    [{"id":"nes","name":"Nintendo","core":"fceumm","gameCount":12}]
                    """)
            case 2:
                return try Self.response(request, json: """
                    [{"id":"game","title":"Sample Game","system":"nes","core":"fceumm","fileName":"game.nes"},
                     null, {"id":"game","title":"Duplicate"}, {"title":"No ID"}]
                    """)
            default:
                return try Self.response(request, json: """
                    {"id":"game","title":"Sample Game","system":"nes","core":"fceumm","overview":"A fixture game.",
                     "sizeBytes":8192,"year":1989,"developers":[],"players":2,"rating":7.5}
                    """)
            }
        })
        let systems = try await client.systems(in: "retro")
        XCTAssertEqual(systems.first?.gameCount, 12)
        let initial = await recorder.paths
        XCTAssertEqual(initial, ["/proxy/Moonfin/Games/retro/Systems"])
        let games = try await client.games(in: "retro", systemID: "nes")
        XCTAssertEqual(games.map(\.title), ["Sample Game"])
        let detail = try await client.game(in: "retro", id: "game")
        XCTAssertEqual(detail.overview, "A fixture game.")
        XCTAssertEqual(detail.players, 2)
        XCTAssertEqual(detail.rating, 7.5)
        let paths = await recorder.paths
        XCTAssertEqual(paths, ["/proxy/Moonfin/Games/retro/Systems",
                               "/proxy/Moonfin/Games/retro/Games",
                               "/proxy/Moonfin/Games/retro/Games/game"])
    }

    func testArtworkRequestUsesHeadersAndKeepsTheLegacyCacheVersion() throws {
        let request = try makeClient().request(.artwork(libraryID: "retro", gameID: "game"))
        XCTAssertEqual(request.url?.absoluteString,
                       "https://media.example/proxy/Moonfin/Games/retro/Thumb/game?type=boxart&artVersion=2")
        XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.contains("viewer-token") == true)
        XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "image/*")
    }

    private func makeClient(kind: ServerKind = .jellyfin, companion: PlexMoonbaseEndpoint? = nil, token: String = "viewer-token",
                            transport: MoonbaseGamesClient.Transport? = nil) -> MoonbaseGamesClient {
        let account = ServerSession(baseURL: URL(string: "https://media.example/proxy")!, serverName: "Fixture",
                                    kind: kind, userID: "viewer", userName: "Viewer", token: token, deviceID: "phone",
                                    plexHome: kind == .plex ? .init(cloudToken: "cloud-only", serverIdentifier: "server") : nil)
        return MoonbaseGamesClient(server: MediaServer(session: account), companion: companion, transport: transport)
    }

    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try JSONDecoder().decode(type, from: Data(json.utf8))
    }

    private static func response(_ request: URLRequest, status: Int = 200, json: String = "") throws -> (Data, HTTPURLResponse) {
        let url = try XCTUnwrap(request.url)
        let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil))
        return (Data(json.utf8), response)
    }

    private actor Recorder {
        var requests: [URLRequest] = []
        var paths: [String] { requests.compactMap { $0.url?.path } }
        var methods: [String] { requests.compactMap(\.httpMethod) }

        @discardableResult
        func add(_ request: URLRequest) -> Int {
            requests.append(request)
            return requests.count
        }
    }
}
