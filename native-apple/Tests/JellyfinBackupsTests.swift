import Foundation
import XCTest
@testable import MoonfinNative

final class JellyfinBackupsTests: XCTestCase {
    private static let date = Date(timeIntervalSince1970: 1_790_848_800.125)
    private static let currentPath = #"C:\Moonfin backups\jellyfin + October.zip"#
    private static let oldestPath = "/config/old.zip"
    private static let undatedPath = "/config/unknown.zip"
    private static let inventoryJSON = #"""
        [
          {"Path":"/config/old.zip","DateCreated":"2026-09-01T10:00:00Z"},
          {"Path":"/config/unknown.zip","DateCreated":"bad-date"},
          {"Path":"C:\\Moonfin backups\\jellyfin + October.zip","DateCreated":"2026-10-01T12:00:00.125+02:00"},
          {"Path":"/config/same-time.zip","DateCreated":"2026-10-01T10:00:00.125Z"},
          {"Path":"/config/minimum.zip","DateCreated":"0001-01-01T00:00:00Z"},
          {"DateCreated":null}
        ]
        """#
    private static let administrator = Data(#"{"Policy":{"IsAdministrator":true,"IsDisabled":false}}"#.utf8)

    func testUsesExactAuthorizedStockRoutesAndPreservesServerIssuedPath() async throws {
        let trace = Trace()
        let client = Self.client { request in
            await trace.record(request)
            switch request.url?.path {
            case "/prefix/Users/Me": return Self.administrator
            case "/prefix/Backup": return Data(Self.inventoryJSON.utf8)
            case "/prefix/Backup/Manifest": return Data(#"{"Options":{"Database":true},"Contents":["first","second"]}"#.utf8)
            default: throw MediaServerError.http(404)
            }
        }
        let inventory = try await client.inventory(isCurrent: { true })
        XCTAssertEqual(inventory.archives.map(\.path), [
            Self.currentPath, "/config/same-time.zip", Self.oldestPath, Self.undatedPath, "/config/minimum.zip", nil,
        ])
        XCTAssertEqual(inventory.archives[0].name, "jellyfin + October.zip")
        XCTAssertEqual(inventory.archives[0].createdAt, Self.date)
        XCTAssertNil(inventory.archives[3].createdAt)
        XCTAssertNil(inventory.archives[4].createdAt)
        XCTAssertNil(inventory.archives[5].name)
        let document = try await client.manifest(for: inventory.archives[0], in: inventory, isCurrent: { true })
        let json = try XCTUnwrap(document)
        XCTAssertTrue(json.contains("\n"))
        XCTAssertTrue(json.contains("Database"))
        let requests = await trace.requests
        XCTAssertEqual(requests.map(\.path), ["/prefix/Users/Me", "/prefix/Backup", "/prefix/Users/Me", "/prefix/Backup/Manifest"])
        XCTAssertEqual(requests.map(\.query), [[], [], [], [URLQueryItem(name: "path", value: Self.currentPath)]])
        XCTAssertTrue(requests.last?.encodedQuery?.contains("%2B") == true)
        XCTAssertTrue(requests.allSatisfy {
            $0.method == "GET" && !$0.hasBody && $0.authorization?.contains(#"Token="fixture-token""#) == true
        })
    }

    func testInventory404IsUnavailableAndManifest404MeansArchiveMissing() async throws {
        let list = Self.client { request in
            guard request.url?.path == "/prefix/Users/Me" else { throw MediaServerError.http(404) }
            return Self.administrator
        }
        do {
            _ = try await list.inventory(isCurrent: { true })
            XCTFail("An unsupported list must have its own state.")
        } catch let error as JellyfinBackupsError {
            XCTAssertEqual(error, .unavailable)
        }

        let manifest = Self.client { request in
            switch request.url?.path {
            case "/prefix/Users/Me": return Self.administrator
            case "/prefix/Backup": return Data(Self.inventoryJSON.utf8)
            default: throw MediaServerError.http(404)
            }
        }
        let inventory = try await manifest.inventory(isCurrent: { true })
        do {
            _ = try await manifest.manifest(for: inventory.archives[0], in: inventory, isCurrent: { true })
            XCTFail("A deleted archive must have its own state.")
        } catch let error as JellyfinBackupsError {
            XCTAssertEqual(error, .archiveMissing)
        }
    }

    func testMissingAuthorizationEndpointIsNotInterpretedAsBackupAvailability() async throws {
        let trace = Trace()
        let client = Self.client { request in
            await trace.record(request)
            throw MediaServerError.http(404)
        }
        do {
            _ = try await client.inventory(isCurrent: { true })
            XCTFail("A missing policy endpoint must stop before requesting backups.")
        } catch MediaServerError.http(404) {}
        let requests = await trace.requests
        XCTAssertEqual(requests.map(\.path), ["/prefix/Users/Me"])
    }

    func testEmptyManifestAndEmptyInventoryAreSuccessful() async throws {
        let empty = Self.client { request in
            request.url?.path == "/prefix/Users/Me" ? Self.administrator : Data("[]".utf8)
        }
        let emptyInventory = try await empty.inventory(isCurrent: { true })
        XCTAssertTrue(emptyInventory.archives.isEmpty)

        let manifest = Self.client { request in
            switch request.url?.path {
            case "/prefix/Users/Me": return Self.administrator
            case "/prefix/Backup": return Data(Self.inventoryJSON.utf8)
            default: return Data()
            }
        }
        let inventory = try await manifest.inventory(isCurrent: { true })
        let document = try await manifest.manifest(for: inventory.archives[2], in: inventory, isCurrent: { true })
        XCTAssertNil(document)
    }

    func testUnsupportedAndForbiddenAccountsDoNotReadBackupRoutes() async throws {
        let trace = Trace()
        for kind in [ServerKind.plex, .emby] {
            let client = Self.client(kind: kind) { request in
                await trace.record(request)
                return Self.administrator
            }
            do {
                _ = try await client.inventory(isCurrent: { true })
                XCTFail("Stock Jellyfin backup endpoints are Jellyfin-only.")
            } catch let error as JellyfinBackupsError {
                XCTAssertEqual(error, .unavailable)
            }
        }

        for policy in [
            #"{"Policy":{"IsAdministrator":false,"IsDisabled":false}}"#,
            #"{"Policy":{"IsAdministrator":true,"IsDisabled":true}}"#,
        ] {
            let client = Self.client { request in
                await trace.record(request)
                return Data(policy.utf8)
            }
            do {
                _ = try await client.inventory(isCurrent: { true })
                XCTFail("Each read requires an enabled administrator.")
            } catch MediaServerError.http(403) {}
        }
        let requests = await trace.requests
        XCTAssertEqual(requests.map(\.path), ["/prefix/Users/Me", "/prefix/Users/Me"])
    }

    func testCannotOpenMissingPathOrReuseAnotherSessionOrAbsentArchive() async throws {
        let trace = Trace()
        let client = Self.client { request in
            await trace.record(request)
            return request.url?.path == "/prefix/Users/Me" ? Self.administrator : Data(Self.inventoryJSON.utf8)
        }
        let other = Self.client(token: "different-token") { request in
            await trace.record(request)
            return request.url?.path == "/prefix/Users/Me" ? Self.administrator : Data(#"[{"Path":"unlisted.zip"}]"#.utf8)
        }
        let origin = try await client.inventory(isCurrent: { true })
        let different = try await other.inventory(isCurrent: { true })
        for (candidate, archive) in [(client, origin.archives[5]), (other, origin.archives[0]),
                                     (client, different.archives[0])] {
            do {
                _ = try await candidate.manifest(for: archive, in: origin, isCurrent: { true })
                XCTFail("Only the active account's exact archive from its authorized inventory can be opened.")
            } catch let error as JellyfinBackupsError {
                XCTAssertEqual(error, .invalidSelection)
            }
        }
        let requests = await trace.requests
        XCTAssertEqual(requests.map(\.path), ["/prefix/Users/Me", "/prefix/Backup", "/prefix/Users/Me", "/prefix/Backup"])
    }

    func testManifestUsesTheExactStringFromTheAuthorizedInventory() async throws {
        let trace = Trace()
        let serverPath = "/backup/cafe\u{0301}.zip"
        let callerPath = "/backup/caf\u{00E9}.zip"
        let client = Self.client { request in
            await trace.record(request)
            switch request.url?.path {
            case "/prefix/Users/Me": return Self.administrator
            case "/prefix/Backup": return try JSONEncoder().encode([["Path": serverPath]])
            default: return Data()
            }
        }
        let inventory = try await client.inventory(isCurrent: { true })
        let callerData = try JSONEncoder().encode(["Path": callerPath])
        let callerArchive = try JSONDecoder().decode(JellyfinBackupInventory.Archive.self, from: callerData)
        XCTAssertEqual(inventory.archives.first, callerArchive)
        XCTAssertNotEqual(Array(serverPath.utf8), Array(callerPath.utf8))
        _ = try await client.manifest(for: callerArchive, in: inventory, isCurrent: { true })
        let requests = await trace.requests
        let requested = try XCTUnwrap(requests.last?.query.first?.value)
        XCTAssertEqual(Array(requested.utf8), Array(serverPath.utf8))
    }

    func testManifestFreshPermissionDenialStopsBeforeManifestRequest() async throws {
        let trace = Trace()
        let client = Self.client { request in
            let count = await trace.record(request)
            if request.url?.path == "/prefix/Users/Me" {
                return count == 1 ? Self.administrator : Data(#"{"Policy":{"IsAdministrator":true,"IsDisabled":true}}"#.utf8)
            }
            return Data(Self.inventoryJSON.utf8)
        }
        let inventory = try await client.inventory(isCurrent: { true })
        do {
            _ = try await client.manifest(for: inventory.archives[0], in: inventory, isCurrent: { true })
            XCTFail("An inventory never substitutes for a fresh authorization check.")
        } catch MediaServerError.http(403) {}
        let requests = await trace.requests
        XCTAssertEqual(requests.map(\.path), ["/prefix/Users/Me", "/prefix/Backup", "/prefix/Users/Me"])
    }

    @MainActor
    func testScopeChangeDuringAuthorizationPreventsArchiveListRequest() async throws {
        let scope = Scope()
        let trace = Trace()
        let client = Self.client { request in
            await trace.record(request)
            await scope.retire()
            return Self.administrator
        }
        do {
            _ = try await client.inventory(isCurrent: { scope.current })
            XCTFail("A superseded admin scope cannot launch the next request.")
        } catch is CancellationError {}
        let requests = await trace.requests
        XCTAssertEqual(requests.map(\.path), ["/prefix/Users/Me"])
    }

    @MainActor
    func testBackupsDiscardsAnOldProfileManifestSuccessOrFailure() async throws {
        for missing in [false, true] {
            let scope = Scope()
            let client = Self.client { request in
                switch request.url?.path {
                case "/prefix/Users/Me": return Self.administrator
                case "/prefix/Backup": return Data(Self.inventoryJSON.utf8)
                default:
                    await scope.retire()
                    if missing { throw MediaServerError.http(404) }
                    return Data(#"{"Contents":["old profile"]}"#.utf8)
                }
            }
            let inventory = try await client.inventory(isCurrent: { scope.current })
            do {
                _ = try await client.manifest(for: inventory.archives[0], in: inventory, isCurrent: { scope.current })
                XCTFail("The previous profile's completion must be discarded.")
            } catch is CancellationError {}
        }
    }

    private static func client(kind: ServerKind = .jellyfin, token: String = "fixture-token",
                               send: @escaping @Sendable (URLRequest) async throws -> Data) -> JellyfinBackupsClient {
        let session = ServerSession(baseURL: URL(string: "https://backups.example.invalid/prefix")!,
                                    serverName: "Fixture", kind: kind, userID: "user",
                                    userName: "Fixture", token: token, deviceID: "fixture-device")
        return JellyfinBackupsClient(session: session, send: send)
    }

    @MainActor
    private final class Scope {
        private(set) var current = true
        func retire() { current = false }
    }

    private actor Trace {
        struct Entry: Sendable {
            let path: String?
            let query: [URLQueryItem]
            let encodedQuery: String?
            let method: String?
            let authorization: String?
            let hasBody: Bool
        }

        private(set) var requests: [Entry] = []

        @discardableResult
        func record(_ request: URLRequest) -> Int {
            let components = request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }
            requests.append(.init(path: request.url?.path, query: components?.queryItems ?? [],
                                  encodedQuery: components?.percentEncodedQuery, method: request.httpMethod,
                                  authorization: request.value(forHTTPHeaderField: "Authorization"),
                                  hasBody: request.httpBody != nil))
            return requests.count
        }
    }
}
