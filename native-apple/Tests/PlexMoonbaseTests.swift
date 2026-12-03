import Foundation
import Security
import XCTest
@testable import MoonfinNative

final class PlexMoonbaseTests: XCTestCase {
    // Translates Moonbase's default-port selection while keeping credential use explicit.
    func testSuggestsTheEncodedLANAddressButRequiresHTTPSForPublicAddresses() throws {
        let direct = try XCTUnwrap(URL(string: "https://192-168-1-10.abcde.plex.direct:32400"))
        XCTAssertEqual(PlexMoonbaseEndpoint.suggested(for: direct)?.absoluteString, "http://192.168.1.10:32500")
        let remote = try XCTUnwrap(URL(string: "https://203-0-113-42.abcde.plex.direct:32400"))
        XCTAssertNil(PlexMoonbaseEndpoint.suggested(for: remote))
        XCTAssertThrowsError(try PlexMoonbaseEndpoint("http://moonbase.example.com:32500"))
        XCTAssertThrowsError(try PlexMoonbaseEndpoint("https://user@moonbase.example.com"))
        XCTAssertThrowsError(try PlexMoonbaseEndpoint("https://moonbase.example.com?token=anything"))
        XCTAssertEqual(try PlexMoonbaseEndpoint(" https://moonbase.example.com/reverse/moonbase/ ").baseURL.absoluteString,
                       "https://moonbase.example.com/reverse/moonbase")
    }

    func testUnconfiguredLegacyOrCloudEquivalentTokensNeverReachATrustedCompanion() async throws {
        let endpoint = try PlexMoonbaseEndpoint("https://moonbase.example.com")
        let companion = PlexMoonbaseCompanion(endpoint: endpoint) { _ in
            XCTFail("A cloud or unidentified token must not reach the companion")
            throw URLError(.badURL)
        }
        let unconfigured = MoonbasePINClient(account: try profile()) { _ in
            XCTFail("The LAN suggestion must not be used until selected")
            throw URLError(.badURL)
        }
        let equivalent = MoonbasePINClient(account: try profile(serverToken: "cloud-token"), plexCompanion: companion)
        let legacy = MoonbasePINClient(account: try profile(cloudToken: nil), plexCompanion: companion)

        let unconfiguredStatus = try await unconfigured.status()
        let equivalentStatus = try await equivalent.status()
        let legacyStatus = try await legacy.status()
        XCTAssertEqual(unconfiguredStatus, .unavailable)
        XCTAssertEqual(equivalentStatus, .unavailable)
        XCTAssertEqual(legacyStatus, .unavailable)
    }

    // Translates server_pin_service_test.dart's Plex requests with a distinct cloud credential.
    func testAuthenticatedPingAndPINRequestsUseOnlyThePMSTokenAtTheExplicitEndpoint() async throws {
        let account = try profile()
        let endpoint = try PlexMoonbaseEndpoint("https://moonbase.example.com:8443/reverse/moonbase")
        let companion = PlexMoonbaseCompanion(endpoint: endpoint) { request in
            XCTAssertEqual(request.url?.scheme, "https")
            XCTAssertEqual(request.url?.host, "moonbase.example.com")
            XCTAssertEqual(request.url?.port, 8443)
            XCTAssertNil(request.url?.query)
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Plex-Token"), "pms-token")
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
            switch (request.httpMethod, request.url?.path) {
            case ("GET", "/reverse/moonbase/Moonfin/Ping"):
                return try Self.response(request, body: #"{"installed":true,"pinSupported":true}"#)
            case ("GET", "/reverse/moonbase/Moonfin/Pin"):
                return try Self.response(request, body: #"{"enabled":true}"#)
            case ("POST", "/reverse/moonbase/Moonfin/Pin/Verify"):
                XCTAssertEqual(try JSONDecoder().decode([String: String].self, from: XCTUnwrap(request.httpBody)), ["pin": "4821"])
                return try Self.response(request, body: #"{"valid":true}"#)
            default:
                XCTFail("Unexpected companion request")
                throw URLError(.badURL)
            }
        }
        let client = MoonbasePINClient(account: account, plexCompanion: companion)
        let status = try await client.status()
        let verification = try await client.verify("4821")
        XCTAssertEqual(status, .enabled)
        XCTAssertEqual(verification, .accepted)
    }

    func testFailedOrRedirectedPingNeverReceivesAPIN() async throws {
        let account = try profile()
        let endpoint = try PlexMoonbaseEndpoint("https://moonbase.example.com")
        for status in [200, 302, 401] {
            let companion = PlexMoonbaseCompanion(endpoint: endpoint) { request in
                XCTAssertEqual(request.url?.path, "/Moonfin/Ping")
                XCTAssertNil(request.httpBody)
                let body = status == 200 ? #"{"installed":false}"# : #"{"installed":true}"#
                return try Self.response(request, status: status, body: body, headers: ["Location": "https://external.example.com"])
            }
            let client = MoonbasePINClient(account: account, plexCompanion: companion)
            let result = try await client.verify("4821")
            XCTAssertEqual(result, status == 401 ? .authorizationFailed : .unavailable)
        }
    }

    @MainActor
    func testProtectedSavedProfilesPreventChangingTheirCompanionAuthority() throws {
        let domain = "org.moonfin.native.test.companion.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        let accountStore = AccountKeychain(service: domain)
        let pins = AccountPINKeychain(service: domain + ".pins")
        #if targetEnvironment(simulator)
        do {
            _ = try accountStore.load()
        } catch ConnectionError.keychain(errSecMissingEntitlement) {
            throw XCTSkip("Run the simulator tests with ad hoc signing to enable Keychain access.")
        }
        #endif
        let active = try profile()
        let other = try profile(userID: "other")
        defer {
            try? pins.clear(for: other)
            try? accountStore.save([])
            defaults.removePersistentDomain(forName: domain)
        }
        let accounts = Accounts(demo: false, keychain: accountStore, pins: pins, defaults: defaults,
                                kidsMode: KidsMode(keychain: AccountPINKeychain(service: domain + ".kids")))
        try accounts.add(other)
        try accounts.add(active)
        let approved = try PlexMoonbaseEndpoint("https://approved.example.com")
        try accounts.setPlexMoonbaseEndpoint(approved, for: active)
        XCTAssertEqual(accounts.plexMoonbaseEndpoint(for: other), approved)

        try pins.markServerBacked(for: other)
        XCTAssertThrowsError(try accounts.setPlexMoonbaseEndpoint(nil, for: active))
        XCTAssertThrowsError(try accounts.setPlexMoonbaseEndpoint(PlexMoonbaseEndpoint("https://other.example.com"), for: active))
        XCTAssertEqual(accounts.plexMoonbaseEndpoint(for: other), approved)
        XCTAssertTrue(try pins.isServerBacked(for: other))
    }

    private func profile(serverToken: String = "pms-token", cloudToken: String? = "cloud-token",
                         userID: String = "viewer") throws -> ServerSession {
        ServerSession(baseURL: try ServerAddress.parse("https://192-168-1-10.abcde.plex.direct:32400"), serverName: "Home", kind: .plex,
                      userID: userID, userName: userID, token: serverToken, deviceID: "device",
                      plexHome: cloudToken.map { PlexHomeCredential(cloudToken: $0, serverIdentifier: "pms-fixture") })
    }

    private static func response(_ request: URLRequest, status: Int = 200, body: String,
                                 headers: [String: String]? = nil) throws -> (Data, HTTPURLResponse) {
        let url = try XCTUnwrap(request.url)
        return (Data(body.utf8), try XCTUnwrap(HTTPURLResponse(url: url, statusCode: status,
                                                              httpVersion: nil, headerFields: headers)))
    }
}
