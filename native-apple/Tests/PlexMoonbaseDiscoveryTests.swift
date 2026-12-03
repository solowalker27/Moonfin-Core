import Foundation
import XCTest
@testable import MoonfinNative

final class PlexMoonbaseDiscoveryTests: XCTestCase {
    // lib/data/services/moonbase_endpoint.dart
    func testDiscoveryProbesTheCompanionOnTheLocalPlexHostWithTheServerToken() async throws {
        let account = try session("https://192-168-0-20.abc123.plex.direct:32400/reverse-proxy")
        let discovered = try await PlexMoonbaseDiscovery(transport: { request in
            XCTAssertEqual(request.url?.absoluteString, "http://192.168.0.20:32500/Moonfin/Ping")
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Plex-Token"), "pms-test")
            XCTAssertLessThanOrEqual(request.timeoutInterval, 3)
            return try Self.response(to: request, body: #"{"installed":true,"pinSupported":false}"#)
        }).find(for: account)
        XCTAssertEqual(discovered?.baseURL.absoluteString, "http://192.168.0.20:32500")
    }

    func testUnauthenticatedOrUnrelatedAddressesNeverBecomeAutomaticCompanions() async throws {
        let discovery = PlexMoonbaseDiscovery(transport: { _ in
            XCTFail("This profile has no eligible default companion.")
            throw MediaServerError.invalidResponse
        })
        for account in [try session("https://plex.example.com"), try session("http://localhost:32400", token: "cloud-test"),
                        try session("http://localhost:32400", token: ""), try session("http://localhost:32400", home: nil)] {
            let endpoint = try await discovery.find(for: account)
            XCTAssertNil(endpoint)
        }
    }

    func testDiscoveryRequiresAnInstalledResponseAtTheSameURL() async throws {
        let account = try session("http://localhost:32400")
        for (body, status, redirects) in [(#"{"installed":false}"#, 200, false), (#"{"text":"Plex"}"#, 200, false),
                                          (#"{"installed":true}"#, 401, false), (#"{"installed":true}"#, 200, true)] {
            let endpoint = try await PlexMoonbaseDiscovery(transport: { request in
                try Self.response(to: request, body: body, status: status, redirects: redirects)
            }).find(for: account)
            XCTAssertNil(endpoint)
        }
    }

    @MainActor
    func testDiscoveredCompanionAppliesToTheAuthorizedProfileAndManualAddressWins() async throws {
        let domain = "org.moonfin.native.test.plex-discovery.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        let keychain = AccountKeychain(service: domain)
        defer {
            try? keychain.save([])
            defaults.removePersistentDomain(forName: domain)
        }
        let accounts = Accounts(demo: false, keychain: keychain, pins: AccountPINKeychain(service: domain + ".pins"),
                                defaults: defaults, kidsMode: KidsMode(restore: false))
        let account = try session("http://localhost:32400")
        let refreshed = try session("http://localhost:32400", token: "rotated-pms-token")
        let discovery = PlexMoonbaseDiscovery(transport: { try Self.response(to: $0, body: #"{"installed":true}"#) })
        await accounts.discoverPlexMoonbase(for: account, discovery: discovery)
        XCTAssertNil(accounts.plexFeatureMoonbaseEndpoint(for: account))

        try accounts.add(account)
        await accounts.discoverPlexMoonbase(for: account, discovery: discovery)
        XCTAssertEqual(accounts.plexFeatureMoonbaseEndpoint(for: account)?.baseURL.absoluteString, "http://localhost:32500")
        XCTAssertNil(accounts.plexMoonbaseEndpoint(for: account))
        XCTAssertNil(accounts.plexFeatureMoonbaseEndpoint(for: refreshed))

        let manual = try PlexMoonbaseEndpoint("https://moonbase.example.com/bridge")
        try accounts.setPlexMoonbaseEndpoint(manual, for: account)
        XCTAssertEqual(accounts.plexFeatureMoonbaseEndpoint(for: account), manual)
        XCTAssertEqual(accounts.plexMoonbaseEndpoint(for: account), manual)
    }

    private func session(_ address: String, token: String = "pms-test",
                         home: PlexHomeCredential? = .init(cloudToken: "cloud-test", serverIdentifier: "pms")) throws -> ServerSession {
        ServerSession(baseURL: try ServerAddress.parse(address), serverName: "Plex", kind: .plex,
                      userID: "owner", userName: "Owner", token: token, deviceID: "phone", plexHome: home)
    }

    private static func response(to request: URLRequest, body: String, status: Int = 200,
                                 redirects: Bool = false) throws -> (Data, HTTPURLResponse) {
        let url = redirects ? URL(string: "https://elsewhere.example") : request.url
        let response = HTTPURLResponse(url: try XCTUnwrap(url), statusCode: status,
                                       httpVersion: nil, headerFields: nil)
        return (Data(body.utf8), try XCTUnwrap(response))
    }
}
