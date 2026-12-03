import Foundation
import XCTest
@testable import MoonfinNative

final class SiloDeviceCodeTests: XCTestCase {
    // Translates Flutter Silo device capability, start, pending, approval, and cancellation.
    func testAnonymousDeviceCodeUsesServerTimingAndConsumesApprovedAccountOnce() async throws {
        let polls = SiloPollCounter()
        let client = makeClient { request in
            let path = try XCTUnwrap(request.url?.path)
            if path != "/moon/api/v2/profiles" {
                XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
                XCTAssertNil(request.value(forHTTPHeaderField: "X-Profile-Id"))
            }
            switch path {
            case "/moon/api/v2/auth/device/capability":
                return Self.capability
            case "/moon/api/v2/auth/device/start":
                XCTAssertEqual(request.httpMethod, "POST")
                let body = try Self.body(request)
                XCTAssertNotNil(body["device_name"])
                XCTAssertEqual(body["device_platform"], "ios")
                return Self.start
            case "/moon/api/v2/auth/device/poll":
                XCTAssertEqual(try Self.body(request), ["device_code": "dc_123"])
                if await polls.next() == 1 {
                    return Self.json("""
                    {"status":"pending","opened":true,"poll_after":5,"expires_at":"2099-10-18T20:20:00.000Z"}
                    """)
                }
                return Self.json("""
                {"status":"approved","tokens":{
                  "access_token":"approved","refresh_token":"refresh-approved","expires_in":3600,
                  "user":{"id":"account","username":"viewer","password_change_required":true}
                }}
                """)
            case "/moon/api/v2/profiles":
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer approved")
                XCTAssertNil(request.value(forHTTPHeaderField: "X-Profile-Id"))
                return Self.json(#"{"items":[{"id":"profile","name":"Family"}]}"#)
            default:
                throw Self.unexpected(request)
            }
        }
        let challenge = try await client.beginDeviceSignIn()
        XCTAssertEqual(challenge.displayCode, "4821-7730")
        XCTAssertEqual(challenge.verificationURL?.absoluteString, "https://silo.example/moon/activate?code=48217730")
        XCTAssertEqual(challenge.interval, 3)
        let first = try await client.pollDeviceSignIn(challenge)
        guard case .pending(let updated, let opened) = first else { return XCTFail("Expected server pending state") }
        XCTAssertTrue(opened)
        XCTAssertEqual(updated.interval, 5)
        XCTAssertGreaterThan(updated.expiresAt, challenge.expiresAt)

        let second = try await client.pollDeviceSignIn(updated)
        guard case .approved(let account) = second else { return XCTFail("Expected an approved account") }
        XCTAssertEqual(account.username, "viewer")
        XCTAssertTrue(account.passwordChangeRequired)
        let profiles = try await client.profiles()
        XCTAssertEqual(profiles.map(\.name), ["Family"])
        do {
            _ = try await client.pollDeviceSignIn(updated)
            XCTFail("A consumed device code must not be polled twice.")
        } catch SiloClientError.deviceSignInEnded {}
        let count = await polls.value
        XCTAssertEqual(count, 2)
    }

    func testDisabledCapabilityDoesNotStartDeviceSignIn() async throws {
        let client = makeClient { request in
            XCTAssertEqual(request.url?.path, "/moon/api/v2/auth/device/capability")
            return Self.json(#"{"state":"disabled"}"#)
        }
        do {
            _ = try await client.beginDeviceSignIn()
            XCTFail("A server may disable device login.")
        } catch SiloClientError.deviceSignInUnavailable {}
    }

    func testCancelStopsPollingAndUsesTheAnonymousDeviceCancellationRoute() async throws {
        let cancels = SiloPollCounter()
        let client = makeClient { request in
            switch request.url?.path {
            case "/moon/api/v2/auth/device/capability":
                return Self.capability
            case "/moon/api/v2/auth/device/start":
                return Self.start
            case "/moon/api/v2/auth/device/cancel":
                XCTAssertEqual(request.httpMethod, "POST")
                XCTAssertEqual(try Self.body(request), ["device_code": "dc_123"])
                XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
                _ = await cancels.next()
                return Self.json(#"{"status":"canceled"}"#)
            default:
                throw Self.unexpected(request)
            }
        }
        let challenge = try await client.beginDeviceSignIn()
        try await client.cancelDeviceSignIn(challenge)
        try await client.cancelDeviceSignIn(challenge)
        do {
            _ = try await client.pollDeviceSignIn(challenge)
            XCTFail("A canceled code must never be polled.")
        } catch SiloClientError.deviceSignInEnded {}
        let count = await cancels.value
        XCTAssertEqual(count, 1)
    }

    func testApprovalUsesAccountScopeAndNormalizesEightDigitCode() async throws {
        let client = makeClient { request in
            if request.url?.path == "/moon/api/v2/auth/login" {
                return Self.json("""
                {"access_token":"account","refresh_token":"refresh","expires_in":3600,"user":{"id":"1","username":"viewer"}}
                """)
            }
            XCTAssertEqual(request.url?.path, "/moon/api/v2/auth/device/approve")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer account")
            XCTAssertNil(request.value(forHTTPHeaderField: "X-Profile-Id"))
            XCTAssertEqual(try Self.body(request), ["code": "48217730"])
            return Self.json(#"{"status":"approved"}"#)
        }
        _ = try await client.signIn(username: "viewer", password: "password")
        let profile = SiloProfile(id: "profile", name: "Family", hasPIN: false, isPrimary: true, isChild: false)
        try await client.selectProfile(profile)
        let accepted = try await client.approveDeviceSignIn(" 4821-7730 ")
        XCTAssertTrue(accepted)
    }

    private func makeClient(_ transport: @escaping SiloClient.Transport) -> SiloClient {
        SiloClient(baseURL: URL(string: "https://silo.example/moon")!, deviceID: "fixture-1", transport: transport)
    }

    private static let capability = json(#"{"state":"available","cancel":true}"#)
    private static let start = json("""
    {"device_code":"dc_123","user_code":"4821-7730","verification_uri":"/activate",
     "verification_uri_complete":"/activate?code=48217730","expires_in":900,"interval":3}
    """, status: 201)

    private static func body(_ request: URLRequest) throws -> [String: String] {
        let body = try XCTUnwrap(request.httpBody)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: String])
    }

    private static func json(_ value: String, status: Int = 200) -> (Data, Int) { (Data(value.utf8), status) }

    private static func unexpected(_ request: URLRequest) -> Error {
        XCTFail("Unexpected request \(request.httpMethod ?? "") \(request.url?.path ?? "")")
        return URLError(.unsupportedURL)
    }
}

private actor SiloPollCounter {
    private(set) var value = 0

    func next() -> Int {
        value += 1
        return value
    }
}
