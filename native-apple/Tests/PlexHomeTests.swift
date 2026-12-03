import Foundation
import XCTest
@testable import MoonfinNative

final class PlexHomeTests: XCTestCase {
    func testLoadsManagedProfilesWithCloudCredentialAndKeepsTheirProtectionFlag() async throws {
        let client = PlexHomeClient(deviceID: "device-fixture", transport: { request in
            XCTAssertEqual(request.url?.absoluteString, "https://plex.tv/api/v2/home/users")
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Plex-Token"), "cloud-owner")
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Plex-Client-Identifier"), "device-fixture")
            return try Self.response(request, body: """
            {"users":[{"uuid":"owner","title":"Parent","protected":true},
                      {"uuid":"managed","title":"Family","protected":false}]}
            """)
        })

        let members = try await client.members(on: Self.owner)
        XCTAssertEqual(members.map(\.id), ["owner", "managed"])
        XCTAssertEqual(members.map(\.name), ["Parent", "Family"])
        XCTAssertEqual(members.map(\.requiresPIN), [true, false])
    }

    // Mirrors lib/auth/repositories/plex_repository.dart: a Home switch exchanges
    // the cloud token, then resolves the member's separate access key for the same PMS.
    func testSwitchUsesTheMemberServerTokenAndKeepsTheCloudTokenSeparate() async throws {
        let client = PlexHomeClient(deviceID: "device-fixture", transport: { request in
            switch request.url?.host {
            case "plex.tv":
                XCTAssertEqual(request.httpMethod, "POST")
                XCTAssertEqual(request.url?.path, "/api/v2/home/users/managed/switch")
                XCTAssertEqual(request.value(forHTTPHeaderField: "X-Plex-Token"), "cloud-owner")
                let query = request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems }
                XCTAssertEqual(query, [URLQueryItem(name: "pin", value: "0021")])
                return try Self.response(request, body: #"{"authToken":"cloud-member"}"#)
            case "clients.plex.tv":
                XCTAssertEqual(request.url?.path, "/api/v2/resources")
                XCTAssertEqual(request.value(forHTTPHeaderField: "X-Plex-Token"), "cloud-member")
                return try Self.response(request, body: """
                [{"clientIdentifier":"other-pms","name":"Other","provides":"server","accessToken":"other-key",
                  "connections":[{"uri":"https://other.example"}]},
                 {"clientIdentifier":"selected-pms","name":"Home PMS","provides":"server","accessToken":"member-pms-key",
                  "connections":[{"uri":"https://pms.example:32400","local":true}]}]
                """)
            case "pms.example":
                XCTAssertNil(request.value(forHTTPHeaderField: "X-Plex-Token"))
                XCTAssertEqual(request.url?.path, "/identity")
                return try Self.response(request, body: #"{"MediaContainer":{"machineIdentifier":"selected-pms"}}"#)
            default:
                XCTFail("Unexpected request")
                throw URLError(.badURL)
            }
        })

        let destination = PlexHomeMember(id: "managed", name: "Family", requiresPIN: true)
        let session = try await client.switchProfile(destination, pin: "0021", from: Self.owner)
        XCTAssertEqual(session.userID, "managed")
        XCTAssertEqual(session.userName, "Family")
        XCTAssertEqual(session.token, "member-pms-key")
        XCTAssertEqual(session.plexHome, PlexHomeCredential(cloudToken: "cloud-member", serverIdentifier: "selected-pms"))
        XCTAssertEqual(session.baseURL, Self.owner.baseURL)
        XCTAssertTrue(session.requiresPlexHomeSwitch)
    }

    // Mirrors plexWrongPin in test/data/services/plex_tv_service_test.dart.
    func testOnlyThePlexWrongPINCodeOpensThePINRetry() async throws {
        for (code, expected) in [(1041, PlexHomeError.wrongPIN), (1029, .http(401))] {
            let client = PlexHomeClient(deviceID: "device-fixture", transport: { request in
                XCTAssertEqual(request.url?.path, "/api/v2/home/users/managed/switch")
                return try Self.response(request, status: 401, body: """
                {"errors":[{"code":\(code),"message":"refused","status":401}]}
                """)
            })
            do {
                _ = try await client.switchProfile(.init(id: "managed", name: "Family", requiresPIN: true),
                                                  pin: "1234", from: Self.owner)
                XCTFail("Expected Plex to reject the switch")
            } catch let error as PlexHomeError {
                XCTAssertEqual(error, expected)
            }
        }
    }

    func testMissingInvalidAndNonASCIIPINsNeverMakeANetworkRequest() async throws {
        let client = PlexHomeClient(deviceID: "device-fixture", transport: { _ in
            XCTFail("Invalid PIN must be resolved before making a request")
            throw URLError(.badURL)
        })
        for pin in [nil, "", "123", "１２３４", "12345", "1+34"] as [String?] {
            do {
                _ = try await client.switchProfile(.init(id: "managed", name: "Family", requiresPIN: true),
                                                  pin: pin, from: Self.owner)
                XCTFail("Expected PIN validation to fail")
            } catch let error as PlexHomeError {
                XCTAssertEqual(error, .pinRequired)
            }
        }
    }

    func testSwitchFailsIfSelectedServerIsNotSharedWithTheMember() async throws {
        let client = PlexHomeClient(deviceID: "device-fixture", transport: { request in
            if request.url?.host == "plex.tv" {
                return try Self.response(request, body: #"{"authToken":"cloud-member"}"#)
            }
            XCTAssertEqual(request.url?.host, "clients.plex.tv")
            return try Self.response(request, body: """
            [{"clientIdentifier":"other-pms","name":"Other","provides":"server","accessToken":"other-key",
              "connections":[{"uri":"https://other.example"}]}]
            """)
        })
        do {
            _ = try await client.switchProfile(.init(id: "managed", name: "Family", requiresPIN: false),
                                              pin: nil, from: Self.owner)
            XCTFail("A different Plex server must not be substituted")
        } catch let error as PlexHomeError {
            XCTAssertEqual(error, .serverUnavailable)
        }
    }

    func testLegacyPlexSessionsRemainDecodableAndHaveNoCloudCredential() throws {
        let data = Data("""
        {"baseURL":"https://pms.example:32400","serverName":"Home PMS","kind":"plex",
         "userID":"owner","userName":"Parent","token":"owner-pms-key","deviceID":"device-fixture"}
        """.utf8)
        let session = try JSONDecoder().decode(ServerSession.self, from: data)
        XCTAssertNil(session.plexHome)
        XCTAssertEqual(session.token, "owner-pms-key")
        XCTAssertFalse(session.requiresPlexHomeSwitch)
    }

    func testNewCredentialRoundTripsWithTheServerSession() throws {
        let data = try JSONEncoder().encode(Self.owner)
        let reloaded = try JSONDecoder().decode(ServerSession.self, from: data)
        XCTAssertEqual(reloaded, Self.owner)
        XCTAssertTrue(reloaded.requiresPlexHomeSwitch)
    }

    private static let owner = ServerSession(
        baseURL: URL(string: "https://pms.example:32400")!, serverName: "Home PMS", kind: .plex,
        userID: "owner", userName: "Parent", token: "owner-pms-key", deviceID: "device-fixture",
        plexHome: PlexHomeCredential(cloudToken: "cloud-owner", serverIdentifier: "selected-pms")
    )

    private static func response(_ request: URLRequest, status: Int = 200, body: String) throws -> (Data, HTTPURLResponse) {
        let url = try XCTUnwrap(request.url)
        return (Data(body.utf8), try XCTUnwrap(HTTPURLResponse(url: url, statusCode: status,
                                                              httpVersion: nil, headerFields: nil)))
    }
}
