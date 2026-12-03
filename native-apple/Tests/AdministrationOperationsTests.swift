import Foundation
import XCTest
@testable import MoonfinNative

final class AdministrationOperationsTests: XCTestCase {
    // Translates the paging, type, date, level, and username cases in admin_activity_screen_test.dart.
    func testJellyfinActivityKeepsFiltersBetweenPagesAndNormalizesEntries() async throws {
        let client = makeClient(.jellyfin) { request in
            let query = try Self.query(request)
            XCTAssertEqual(request.url?.path, "/media/System/ActivityLog/Entries")
            XCTAssertEqual(query["limit"], "25")
            XCTAssertEqual(query["hasUserId"], "true")
            XCTAssertEqual(query["username"], "Chris + family")
            XCTAssertEqual(query["severity"], "Warning")
            XCTAssertEqual(query["minDate"], "2026-10-01T00:00:00Z")
            XCTAssertEqual(query["maxDate"], "2026-10-01T23:59:59Z")
            switch query["startIndex"] {
            case "0":
                return Data(#"{"TotalRecordCount":2,"Items":[{"Id":41,"Name":"Playback started","UserId":"ABC","ItemId":"movie","Date":"2026-10-01T13:01:02.123456Z","Severity":"Warn"}]}"#.utf8)
            case "1":
                return Data(#"{"TotalRecordCount":2,"Items":[{"Id":42,"Name":"Signed in","Severity":"Info"}]}"#.utf8)
            default:
                throw MediaServerError.http(400)
            }
        }
        let filter = AdministrationActivityFilter(
            mode: .user, severity: .warning, username: "Chris + family",
            minimumDate: Date(timeIntervalSince1970: 1_790_812_800),
            maximumDate: Date(timeIntervalSince1970: 1_790_899_199)
        )
        let first = try await client.activity(filter: filter, startIndex: 0)
        XCTAssertEqual(first.nextIndex, 1)
        XCTAssertEqual(first.entries.first?.id, "41")
        XCTAssertEqual(first.entries.first?.userID, "ABC")
        XCTAssertEqual(first.entries.first?.itemID, "movie")
        XCTAssertEqual(first.entries.first?.severity, .warning)
        XCTAssertNotNil(first.entries.first?.date)
        let nextIndex = try XCTUnwrap(first.nextIndex)
        let second = try await client.activity(filter: filter, startIndex: nextIndex)
        XCTAssertNil(second.nextIndex)
        XCTAssertEqual(second.entries.first?.severity, .information)
    }

    func testEmbyActivityUsesItsSupportedQueryAndAcceptsNumericUserIDWithoutPagingLoop() async throws {
        let client = makeClient(.emby) { request in
            XCTAssertEqual(try Self.query(request), ["StartIndex": "0", "Limit": "25", "HasUserId": "false"])
            return Data(#"{"TotalRecordCount":12,"Items":[{"Id":41,"Name":"Server event","UserId":123,"Severity":"Fatal"}]}"#.utf8)
        }
        let filter = AdministrationActivityFilter(mode: .system, severity: .critical, username: "Hidden")
        let page = try await client.activity(filter: filter, startIndex: 0)
        XCTAssertEqual(page.entries.first?.userID, "123")
        XCTAssertEqual(page.entries.first?.severity, .critical)
        XCTAssertEqual(page.nextIndex, 1)

        let empty = makeClient(.emby) { _ in Data(#"{"TotalRecordCount":12,"Items":[]}"#.utf8) }
        let emptyPage = try await empty.activity(filter: .init(), startIndex: 2)
        XCTAssertNil(emptyPage.nextIndex)
    }

    // Translates the order and live badge case in admin_logs_screen_test.dart.
    func testBothProvidersListAndFetchLogFilesWithTheirRoutes() async throws {
        for kind in [ServerKind.jellyfin, .emby] {
            let client = makeClient(kind) { request in
                let path = Self.components(request)?.percentEncodedPath
                switch path {
                case "/media/System/Logs" where kind == .jellyfin,
                     "/media/System/Logs/Query" where kind == .emby:
                    let items = #"[{"Name":"old.log","Size":15,"DateModified":"2026-10-01T00:00:00Z"},{"Name":"next + #.log","Size":30,"DateModified":"2026-10-02T00:00:00Z"}]"#
                    return Data((kind == .emby ? "{\"Items\":\(items)}" : items).utf8)
                case "/media/System/Logs/Log" where kind == .jellyfin:
                    XCTAssertEqual(try Self.query(request), ["name": "next + #.log"])
                    XCTAssertTrue(request.url?.absoluteString.contains("%2B") == true)
                case "/media/System/Logs/next%20%2B%20%23.log" where kind == .emby:
                    XCTAssertNil(request.url?.query)
                default:
                    XCTFail("Unexpected log path \(path ?? "")")
                    throw MediaServerError.http(404)
                }
                XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "text/plain, */*")
                return Data("first\r\nsecond\r\n".utf8)
            }
            let files = try await client.logFiles()
            XCTAssertEqual(AdministrationLogFile.sorted(files, newestFirst: true).map(\.name), ["next + #.log", "old.log"])
            XCTAssertEqual(AdministrationLogFile.sorted(files, newestFirst: false).map(\.name), ["old.log", "next + #.log"])
            XCTAssertEqual(files.last?.size, 30)
            let content = try await client.logContents(name: "next + #.log")
            XCTAssertEqual(content, "first\r\nsecond\r\n")
        }
    }

    // Translates the word-level matching case in admin_log_viewer_screen_test.dart.
    func testLogLineFilteringHandlesEmbyWordsAndJellyfinTags() {
        let content = [
            "2026-10-01 10:10:10.100 Fatal Provider: Playback stopped",
            "2026-10-01 10:10:10.200 Warn Provider: Playback retried",
            "2026-10-01 10:10:10.300 Info Provider: Started",
            "2026-10-01 10:10:10.400 [ERR] Network: Playback failed",
            "continuation of error",
            "2026-10-01 10:10:10.500 [DBG] Network: Playback opened"
        ].joined(separator: "\r\n")
        let lines = AdministrationLogLine.matching(content, query: " PlayBack ", level: .error)
        XCTAssertEqual(lines.map(\.id), [0, 3])
        XCTAssertEqual(AdministrationLogLine.matching(content, query: "", level: .warning).map(\.id), [1])
        XCTAssertEqual(AdministrationLogLine.matching(content, query: "continuation", level: nil).map(\.id), [4])
    }

    // Translates the key creation, fallback date, and exact confirmed revoke tests in admin_api_keys_screen_test.dart.
    func testBothProvidersListCreateAndRevokeKeysWithExactAppAndToken() async throws {
        for kind in [ServerKind.jellyfin, .emby] {
            let token = "aaaa1111/bbbb+2222"
            let client = makeClient(kind) { request in
                switch (request.httpMethod, Self.components(request)?.percentEncodedPath) {
                case ("GET", "/media/Auth/Keys"):
                    let items = #"[{"AccessToken":"aaaa1111/bbbb+2222","AppName":" Home + Server ","DateLastActivity":"2026-10-01T00:00:00Z"}]"#
                    return Data((kind == .emby ? "{\"Items\":\(items),\"TotalRecordCount\":0}" : items).utf8)
                case ("POST", "/media/Auth/Keys"):
                    XCTAssertEqual(try Self.query(request), [kind == .emby ? "App" : "app": "Home + Server"])
                    XCTAssertNil(request.httpBody)
                case ("DELETE", "/media/Auth/Keys/aaaa1111%2Fbbbb%2B2222"):
                    XCTAssertNil(request.url?.query)
                default:
                    XCTFail("Unexpected key request")
                    throw MediaServerError.http(400)
                }
                return Data()
            }
            let keys = try await client.apiKeys()
            XCTAssertEqual(keys.first?.token, token)
            XCTAssertEqual(keys.first?.appName, "Home + Server")
            XCTAssertEqual(keys.first?.maskedToken, "aaaa••••2222")
            XCTAssertNotNil(keys.first?.createdAt)
            try await client.createAPIKey(appName: " Home + Server ")
            try await client.revokeAPIKey(token: token)
        }
    }

    func testRevokedPermissionsAndInvalidKeyInputsDoNotReachOperations() async throws {
        let disabled = makeClient(.jellyfin, isAdministrator: false) { _ in
            XCTFail("A non-administrator reached an administration endpoint")
            throw MediaServerError.http(500)
        }
        do {
            _ = try await disabled.logFiles()
            XCTFail("A non-administrator read server logs")
        } catch MediaServerError.http(403) {}
        do {
            try await disabled.revokeAPIKey(token: "valid-token")
            XCTFail("A non-administrator revoked an API key")
        } catch MediaServerError.http(403) {}

        let client = makeClient(.jellyfin) { _ in
            XCTFail("Invalid input reached an administration endpoint")
            throw MediaServerError.http(500)
        }
        do {
            try await client.createAPIKey(appName: "  \n ")
            XCTFail("An empty application name was accepted")
        } catch AdministrationOperationsError.missingAppName {}
        do {
            try await client.revokeAPIKey(token: "")
            XCTFail("An empty API key was accepted")
        } catch AdministrationOperationsError.missingToken {}
    }

    private func makeClient(
        _ kind: ServerKind, isAdministrator: Bool = true,
        send: @escaping @Sendable (URLRequest) async throws -> Data
    ) -> ServerAdministrationClient {
        let session = ServerSession(
            baseURL: URL(string: "https://example.test/media")!, serverName: kind.name, kind: kind,
            userID: "current", userName: "Chris", token: "test-admin-token", deviceID: "test-device"
        )
        return ServerAdministrationClient(session: session) { request in
            XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.contains("test-admin-token") == true)
            if request.url?.path == (kind == .jellyfin ? "/media/Users/Me" : "/media/Users/current") {
                return Data("{\"Policy\":{\"IsAdministrator\":\(isAdministrator)}}".utf8)
            }
            return try await send(request)
        }
    }

    private static func components(_ request: URLRequest) -> URLComponents? {
        request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }
    }

    private static func query(_ request: URLRequest) throws -> [String: String] {
        let items = try XCTUnwrap(components(request)?.queryItems)
        return Dictionary(uniqueKeysWithValues: items.compactMap { item in item.value.map { (item.name, $0) } })
    }
}
