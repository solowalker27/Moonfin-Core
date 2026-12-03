import Foundation
import Security
import XCTest
@testable import MoonfinNative

final class MoonbasePINTests: XCTestCase {
    // Translates server_pin_service_test.dart's request, status and failure contracts.
    func testReadsThePluginWithTheSelectedAccountOnBothBackends() async throws {
        for kind in [ServerKind.jellyfin, .emby] {
            let account = try profile(kind)
            let client = MoonbasePINClient(account: account) { request in
                XCTAssertEqual(request.url?.absoluteString, "https://media.example.com/library/Moonfin/Pin")
                XCTAssertEqual(request.httpMethod, "GET")
                let authorization = request.value(forHTTPHeaderField: "Authorization")
                XCTAssertTrue(authorization?.hasPrefix("MediaBrowser ") == true)
                XCTAssertTrue(authorization?.contains("Token=\"fixture-token\"") == true)
                XCTAssertNil(request.url?.query)
                return try Self.response(request, body: #"{"enabled":true}"#)
            }
            let status = try await client.status()
            XCTAssertEqual(status, .enabled)
        }
    }

    func testDistinguishesMissingPluginAndAuthenticationFailureFromDisabledPIN() async throws {
        let account = try profile()
        let missing = MoonbasePINClient(account: account) { try Self.response($0, status: 404, body: "{}") }
        let denied = MoonbasePINClient(account: account) { try Self.response($0, status: 401, body: "{}") }
        let disabled = MoonbasePINClient(account: account) { try Self.response($0, body: #"{"enabled":false}"#) }
        let offline = MoonbasePINClient(account: account) { _ in throw URLError(.notConnectedToInternet) }

        let missingStatus = try await missing.status()
        let deniedStatus = try await denied.status()
        let disabledStatus = try await disabled.status()
        let offlineStatus = try await offline.status()
        XCTAssertEqual(missingStatus, .unavailable)
        XCTAssertEqual(deniedStatus, .authorizationFailed)
        XCTAssertEqual(disabledStatus, .disabled)
        XCTAssertEqual(offlineStatus, .unavailable)
    }

    func testPostsThePINAndDistinguishesAuthoritativeAbsenceAndLockout() async throws {
        let account = try profile()
        let missingPIN = MoonbasePINClient(account: account) { request in
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.url?.path, "/library/Moonfin/Pin/Verify")
            XCTAssertNil(request.url?.query)
            let body = try XCTUnwrap(request.httpBody)
            XCTAssertEqual(try JSONDecoder().decode([String: String].self, from: body), ["pin": "4821"])
            return try Self.response(request, status: 404, body: #"{"error":"No PIN is set"}"#)
        }
        let bodyLockout = MoonbasePINClient(account: account) {
            try Self.response($0, status: 429, body: #"{"retryAfterSeconds":45}"#, headers: ["Retry-After": "90"])
        }
        let headerLockout = MoonbasePINClient(account: account) {
            try Self.response($0, status: 429, body: "{}", headers: ["Retry-After": "90"])
        }
        let missingPlugin = MoonbasePINClient(account: account) { try Self.response($0, status: 404, body: "{}") }

        let none = try await missingPIN.verify("4821")
        let bodyWait = try await bodyLockout.verify("4821")
        let headerWait = try await headerLockout.verify("4821")
        let unknown = try await missingPlugin.verify("4821")
        XCTAssertEqual(none, .noPIN)
        XCTAssertEqual(bodyWait, .locked(seconds: 45))
        XCTAssertEqual(headerWait, .locked(seconds: 90))
        XCTAssertEqual(unknown, .unavailable)
    }

    func testWritesTheCurrentPINAndDoesNotSwallowCancellation() async throws {
        let account = try profile()
        let client = MoonbasePINClient(account: account) { request in
            XCTAssertEqual(request.url?.path, "/library/Moonfin/Pin")
            XCTAssertEqual(request.httpMethod, "PUT")
            XCTAssertNil(request.url?.query)
            let body = try XCTUnwrap(request.httpBody)
            XCTAssertEqual(try JSONDecoder().decode([String: String].self, from: body), ["pin": "3182", "currentPin": "4821"])
            return try Self.response(request, status: 403, body: #"{"error":"The current PIN is wrong"}"#)
        }
        let rejected = try await client.update("3182", currentPIN: "4821")
        XCTAssertEqual(rejected, .rejected)

        let cancelled = MoonbasePINClient(account: account) { _ in throw URLError(.cancelled) }
        do {
            _ = try await cancelled.status()
            XCTFail("Expected cancellation to propagate")
        } catch is CancellationError {
            // Navigating away must not apply an unavailable result.
        }
    }

    // Translates the online-first and offline-fallback paths in pin_guard_test.dart.
    func testServerRejectionAndLockoutOverrideTheCachedPIN() async throws {
        let account = try profile()
        let pins = try testKeychain(account)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let accepting = MoonbaseAccountPIN(client: MoonbasePINClient(account: account) { request in
            if request.httpMethod == "GET" { return try Self.response(request, body: #"{"enabled":true}"#) }
            return try Self.response(request, body: #"{"valid":true}"#)
        }, pins: pins)
        let enabled = try await accepting.isRequired()
        let accepted = try await accepting.verify("4821", now: now)
        XCTAssertTrue(enabled)
        XCTAssertEqual(accepted, .accepted)
        defer { _ = try? pins.clear(for: account) }

        let rejecting = MoonbaseAccountPIN(client: MoonbasePINClient(account: account) {
            try Self.response($0, body: #"{"valid":false}"#)
        }, pins: pins)
        let rejected = try await rejecting.verify("4821", now: now)
        XCTAssertEqual(rejected, .rejected)

        let rateLimited = MoonbaseAccountPIN(client: MoonbasePINClient(account: account) {
            try Self.response($0, status: 429, body: #"{"retryAfterSeconds":90}"#)
        }, pins: pins)
        let locked = try await rateLimited.verify("4821", now: now)
        XCTAssertEqual(locked, .locked(until: now.addingTimeInterval(90)))

        let offline = MoonbaseAccountPIN(client: MoonbasePINClient(account: account) { _ in throw URLError(.timedOut) }, pins: pins)
        let offlineLocked = try await offline.verify("4821", now: now)
        let offlineAccepted = try await offline.verify("4821", now: now.addingTimeInterval(90))
        let offlineChange = try await offline.update("3182", currentPIN: "4821", now: now.addingTimeInterval(90))
        XCTAssertEqual(offlineLocked, locked)
        XCTAssertEqual(offlineAccepted, .accepted)
        XCTAssertEqual(offlineChange, .serverUnavailable)
    }

    func testUnavailableServerDoesNotUnlockADeviceWithoutACachedVerifier() async throws {
        let account = try profile()
        let pins = try testKeychain(account)
        let configured = MoonbaseAccountPIN(client: MoonbasePINClient(account: account) {
            try Self.response($0, body: #"{"enabled":true}"#)
        }, pins: pins)
        let enabled = try await configured.isRequired()
        XCTAssertTrue(enabled)
        defer { _ = try? pins.clear(for: account) }

        let offline = MoonbaseAccountPIN(client: MoonbasePINClient(account: account) { _ in throw URLError(.timedOut) }, pins: pins)
        let stillRequired = try await offline.isRequired()
        let unavailable = try await offline.verify("4821")
        XCTAssertTrue(stillRequired)
        XCTAssertEqual(unavailable, .serverUnavailable)

        let removed = MoonbaseAccountPIN(client: MoonbasePINClient(account: account) {
            try Self.response($0, body: #"{"enabled":false}"#)
        }, pins: pins)
        let noLongerRequired = try await removed.isRequired()
        XCTAssertFalse(noLongerRequired)
    }

    private func profile(_ kind: ServerKind = .jellyfin) throws -> ServerSession {
        ServerSession(baseURL: try ServerAddress.parse("https://media.example.com/library"), serverName: "Home", kind: kind,
                      userID: "viewer", userName: "Viewer", token: "fixture-token", deviceID: "device")
    }

    private func testKeychain(_ account: ServerSession) throws -> AccountPINKeychain {
        let pins = AccountPINKeychain(service: "org.moonfin.native.test.moonbase.pin.\(UUID().uuidString)")
        #if targetEnvironment(simulator)
        do {
            _ = try pins.hasPIN(for: account)
        } catch ConnectionError.keychain(errSecMissingEntitlement) {
            throw XCTSkip("Run the simulator tests with ad hoc signing to enable Keychain access.")
        }
        #endif
        return pins
    }

    private static func response(_ request: URLRequest, status: Int = 200, body: String,
                                 headers: [String: String]? = nil) throws -> (Data, HTTPURLResponse) {
        let url = try XCTUnwrap(request.url)
        return (Data(body.utf8), try XCTUnwrap(HTTPURLResponse(url: url, statusCode: status,
                                                              httpVersion: nil, headerFields: headers)))
    }
}
