import Foundation
import XCTest
@testable import MoonfinNative

final class EmbyConnectTests: XCTestCase {
    // Translates the address normalization cases in test/data/services/emby_connect_server_test.dart.
    func testNormalizesRemoteAndLocalAddressesWithoutChangingProxyPaths() {
        let server = EmbyConnectServer(
            id: "server", name: "Emby", accessKey: "key",
            url: " https://media.example.com:8920/front/emby/?filter=test#fragment ",
            localAddress: "http://192.0.2.14:8096/"
        )
        XCTAssertEqual(server.candidateAddresses.map(\.absoluteString), [
            "https://media.example.com:8920/front/emby", "http://192.0.2.14:8096"
        ])
    }

    func testTriesHTTPSBeforeHTTPForAnAddressWithoutASchemeAndDeduplicates() {
        let server = EmbyConnectServer(id: "server", name: "Emby", accessKey: "key",
                                       url: "media.example.com:8096", localAddress: "https://media.example.com:8096/")
        XCTAssertEqual(server.candidateAddresses.map(\.absoluteString), [
            "https://media.example.com:8096", "http://media.example.com:8096"
        ])
        let untrusted = EmbyConnectServer(id: "bad", name: "Emby", accessKey: "key", url: "ftp://media.example.com",
                                          localAddress: "https://user@media.example.com")
        XCTAssertTrue(untrusted.candidateAddresses.isEmpty)
    }

    // The cloud sign-in uses the original Flutter POST body without exposing the password in a URL.
    func testSignsInWithAFormAndKeepsTheCloudTokenOnTheCloudServerList() async throws {
        let client = EmbyConnectClient(deviceID: "device-fixture", transport: { request in
            XCTAssertEqual(request.url?.scheme, "https")
            XCTAssertEqual(request.url?.host, "connect.emby.media")
            XCTAssertTrue(request.value(forHTTPHeaderField: "X-Application")?.hasPrefix("Moonfin/") == true)
            switch request.url?.path {
            case "/service/user/authenticate":
                XCTAssertEqual(request.httpMethod, "POST")
                XCTAssertNil(request.url?.query)
                XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/x-www-form-urlencoded")
                let body = request.httpBody.flatMap { String(data: $0, encoding: .utf8) }
                XCTAssertEqual(body, "nameOrEmail=viewer%2Btest%40example.com&rawpw=secret+%26%3D")
                return try Self.response(request, body: """
                {"AccessToken":"cloud-key","User":{"Id":"user/42+","Name":"Viewer"}}
                """)
            case "/service/servers":
                XCTAssertEqual(request.httpMethod, "GET")
                XCTAssertEqual(request.value(forHTTPHeaderField: "X-Connect-UserToken"), "cloud-key")
                XCTAssertTrue(request.url?.absoluteString.hasSuffix("userId=user/42%2B") == true)
                return try Self.response(request, body: """
                {"Items":[{"SystemId":"one","Name":"Living Room","AccessKey":"server-key",
                 "Url":"https://media.example.com"}]}
                """)
            default:
                XCTFail("Unexpected Emby cloud request")
                throw URLError(.badURL)
            }
        })
        let session = try await client.signIn(username: "viewer+test@example.com", password: "secret &=")
        XCTAssertEqual(session.userID, "user/42+")
        XCTAssertEqual(session.userName, "Viewer")
        XCTAssertEqual(session.servers.map(\.id), ["one"])
    }

    func testInvalidCredentialsAreReportedBeforeLoadingServers() async throws {
        let client = EmbyConnectClient(deviceID: "device-fixture", transport: { request in
            XCTAssertEqual(request.url?.path, "/service/user/authenticate")
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertNil(request.url?.query)
            return try Self.response(request, status: 401, body: "{}")
        })
        do {
            _ = try await client.signIn(username: "viewer", password: "incorrect")
            XCTFail("Incorrect credentials should not open a session")
        } catch let error as EmbyConnectError {
            XCTAssertEqual(error, .invalidCredentials)
        }
    }

    // Mirrors the original Emby Connect /Connect/Exchange route negotiation.
    func testExchangesOnlyTheSelectedKeyAndResolvesTheLegacyEmbyBasePath() async throws {
        let server = EmbyConnectServer(id: "one", name: "Living Room", accessKey: "server-key",
                                       url: "https://media.example.com:8920/proxy", localAddress: nil)
        let client = EmbyConnectClient(deviceID: "device-fixture", transport: { request in
            XCTAssertEqual(request.url?.host, "media.example.com")
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Emby-Token"), "server-key")
            XCTAssertTrue(request.value(forHTTPHeaderField: "X-Emby-Authorization")?.contains("device-fixture") == true)
            XCTAssertNil(request.value(forHTTPHeaderField: "X-Connect-UserToken"))
            let query = request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems }
            XCTAssertEqual(query, [URLQueryItem(name: "format", value: "json"), URLQueryItem(name: "ConnectUserId", value: "cloud-member")])
            switch request.url?.path {
            case "/proxy/Connect/Exchange":
                return try Self.response(request, status: 404, body: "{}")
            case "/emby/Connect/Exchange":
                return try Self.response(request, body: #"{"LocalUserId":"local-42","AccessToken":"local-key"}"#)
            default:
                XCTFail("Unexpected Emby Connect exchange route")
                throw URLError(.badURL)
            }
        })

        let linked = EmbyConnectSession(userID: "cloud-member", userName: "Viewer", servers: [server])
        let session = try await client.connect(server, from: linked)
        XCTAssertEqual(session.kind, .emby)
        XCTAssertEqual(session.userID, "local-42")
        XCTAssertEqual(session.token, "local-key")
        XCTAssertEqual(session.baseURL.absoluteString, "https://media.example.com:8920/emby")
    }

    func testMissingExchangeTokenDoesNotCreateAnEmbySession() async throws {
        let server = EmbyConnectServer(id: "one", name: "Living Room", accessKey: "server-key",
                                       url: "https://media.example.com/emby", localAddress: nil)
        let client = EmbyConnectClient(deviceID: "device-fixture", transport: { request in
            XCTAssertEqual(request.url?.path, "/emby/Connect/Exchange")
            return try Self.response(request, body: #"{"LocalUserId":"local-42","AccessToken":""}"#)
        })
        do {
            let linked = EmbyConnectSession(userID: "cloud-member", userName: "Viewer", servers: [server])
            _ = try await client.connect(server, from: linked)
            XCTFail("An exchange without a local token must not create a session")
        } catch let error as EmbyConnectError {
            XCTAssertEqual(error, .invalidResponse)
        }
    }

    private static func response(_ request: URLRequest, status: Int = 200, body: String) throws -> (Data, HTTPURLResponse) {
        let url = try XCTUnwrap(request.url)
        return (Data(body.utf8), try XCTUnwrap(HTTPURLResponse(url: url, statusCode: status,
                                                              httpVersion: nil, headerFields: nil)))
    }
}
