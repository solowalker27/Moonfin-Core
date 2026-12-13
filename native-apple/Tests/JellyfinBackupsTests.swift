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

    // packages/server_jellyfin/test/jellyfin_admin_backup_and_plugins_api_test.dart
    func testBackupCreationUsesASeparateFreshAdminCheckAndTheStockLongRequest() async throws {
        let trace = Trace()
        let client = Self.client { request in
            await trace.record(request)
            switch request.url?.path {
            case "/prefix/Users/Me": return Self.administrator
            case "/prefix/ScheduledTasks":
                return Data(#"""
                    [{"Id":"busy","Name":"Scan Media Library","State":"Running"},
                     {"Id":"idle","Name":"Clean Cache Directory","State":"Idle"},
                     {"Id":"unset","Name":"Unknown State"},
                     {"Id":"stopping","Name":"Clean Logs","State":"Cancelling"}]
                    """#.utf8)
            case "/prefix/Backup/Create":
                return Data(#"{"Path":"/backup/created.zip","Options":{"Database":true}}"#.utf8)
            default: throw MediaServerError.http(404)
            }
        }
        let running = try await client.runningTasks(isCurrent: { true })
        XCTAssertEqual(running, ["Scan Media Library", "Clean Logs"])
        try await client.create(options: .init(subtitles: true), isCurrent: { true })
        try await client.create(options: .init(metadata: true, trickplay: true), isCurrent: { true })
        let receipts = await trace.requests
        XCTAssertEqual(receipts.map(\.path), [
            "/prefix/Users/Me", "/prefix/ScheduledTasks", "/prefix/Users/Me", "/prefix/Backup/Create",
            "/prefix/Users/Me", "/prefix/Backup/Create",
        ])
        XCTAssertEqual(receipts[1].query, [.init(name: "isHidden", value: "false")])
        let requests = receipts.filter { $0.method == "POST" }
        let bodies = try requests.map { try JSONDecoder().decode([String: Bool].self, from: XCTUnwrap($0.body)) }
        XCTAssertEqual(bodies, [
            ["Database": true, "Metadata": false, "Subtitles": true, "Trickplay": false],
            ["Database": true, "Metadata": true, "Subtitles": false, "Trickplay": true],
        ])
        XCTAssertTrue(requests.allSatisfy {
            $0.query.isEmpty && $0.contentType == "application/json" && $0.timeout == 12 * 60 * 60
                && $0.authorization?.contains(#"Token="fixture-token""#) == true
        })
    }

    @MainActor
    func testBackupCreationCannotWriteWithStaleOrRevokedAdministratorScope() async throws {
        let scope = Scope()
        let trace = Trace()
        let stale = Self.client { request in
            await trace.record(request)
            await scope.retire()
            return Self.administrator
        }
        do {
            try await stale.create(options: .init(), isCurrent: { scope.current })
            XCTFail("Retiring the scope during the fresh admin check must stop the write.")
        } catch is CancellationError {}

        let revoked = Self.client { request in
            await trace.record(request)
            return Data(#"{"Policy":{"IsAdministrator":true,"IsDisabled":true}}"#.utf8)
        }
        do {
            try await revoked.create(options: .init(), isCurrent: { true })
            XCTFail("A disabled administrator cannot create a backup.")
        } catch MediaServerError.http(403) {}

        let emby = Self.client(kind: .emby) { request in
            await trace.record(request)
            return Self.administrator
        }
        do {
            try await emby.create(options: .init(), isCurrent: { true })
            XCTFail("Jellyfin's stock backup creation route cannot run on Emby.")
        } catch JellyfinBackupsError.unavailable {}

        let requests = await trace.requests
        XCTAssertEqual(requests.map(\.path), ["/prefix/Users/Me", "/prefix/Users/Me"])
        XCTAssertTrue(requests.allSatisfy { $0.method == "GET" })
    }

    // Flutter sends ArchiveFileName to the sole stock restore route and never
    // tries a different endpoint after a 404.
    func testRestoreUsesTheSelectedServerListedBytesAndKeeps404AsArchiveMissing() async throws {
        let composed = "/backup/caf\u{00E9}.zip"
        let decomposed = "/backup/cafe\u{0301}.zip"
        let inventoryData = try JSONEncoder().encode([["Path": decomposed], ["Path": composed]])
        let trace = Trace()
        let client = Self.client { request in
            await trace.record(request)
            switch request.url?.path {
            case "/prefix/Users/Me": return Self.administrator
            case "/prefix/Backup": return inventoryData
            case "/prefix/Backup/Restore": throw MediaServerError.http(404)
            default: throw MediaServerError.invalidResponse
            }
        }
        let inventory = try await client.inventory(isCurrent: { true })
        let chosen = try XCTUnwrap(inventory.archives.first(where: { $0.path?.utf8.elementsEqual(composed.utf8) == true }))
        do {
            try await client.restore(archive: chosen, in: inventory, isCurrent: { true })
            XCTFail("A missing restore archive must surface as a missing archive.")
        } catch let error as JellyfinBackupsError {
            XCTAssertEqual(error, .archiveMissing)
        }
        let requests = await trace.requests
        XCTAssertEqual(requests.map(\.path), ["/prefix/Users/Me", "/prefix/Backup", "/prefix/Users/Me", "/prefix/Backup/Restore"])
        let write = try XCTUnwrap(requests.last)
        let body = try JSONDecoder().decode([String: String].self, from: XCTUnwrap(write.body))
        XCTAssertEqual(Set(body.keys), ["ArchiveFileName"])
        XCTAssertEqual(Array(try XCTUnwrap(body["ArchiveFileName"]).utf8), Array(composed.utf8))
        XCTAssertEqual(write.method, "POST")
        XCTAssertEqual(write.query, [])
        XCTAssertEqual(write.contentType, "application/json")
        XCTAssertTrue(write.authorization?.contains(#"Token="fixture-token""#) == true)
    }

    @MainActor
    func testRestoreCannotWriteForAnotherProfileOrAnExpiredAuthorization() async throws {
        let trace = Trace()
        let state = Scope()
        let origin = Self.client { request in
            let count = await trace.record(request)
            if request.url?.path == "/prefix/Backup" { return Data(Self.inventoryJSON.utf8) }
            if count == 3 { await state.retire() }
            return Self.administrator
        }
        let wrongProfile = Self.client(token: "another-admin-token") { request in
            await trace.record(request)
            return Self.administrator
        }
        let inventory = try await origin.inventory(isCurrent: { state.current })
        let archive = try XCTUnwrap(inventory.archives.first)
        let unlisted = try JSONDecoder().decode(JellyfinBackupInventory.Archive.self, from: Data(#"{"Path":"missing.zip"}"#.utf8))

        for (client, candidate) in [(wrongProfile, archive), (origin, unlisted)] {
            do {
                try await client.restore(archive: candidate, in: inventory, isCurrent: { state.current })
                XCTFail("Only a listed archive under the same active administrator may be restored.")
            } catch let error as JellyfinBackupsError {
                XCTAssertEqual(error, .invalidSelection)
            }
        }
        do {
            try await origin.restore(archive: archive, in: inventory, isCurrent: { state.current })
            XCTFail("A profile that changed while checking administrator access must never submit a restore.")
        } catch is CancellationError {}
        let seen = await trace.requests
        XCTAssertEqual(seen.map(\.path), ["/prefix/Users/Me", "/prefix/Backup", "/prefix/Users/Me"])
        XCTAssertTrue(seen.allSatisfy { $0.method == "GET" })
    }

    func testRestoreRecoveryPollsOnlyPublicJellyfinInformation() async throws {
        let trace = Trace()
        let client = Self.client { request in
            let count = await trace.record(request)
            switch count {
            case 1: throw MediaServerError.http(503)
            case 2: return Data(#"{"unrelated":true}"#.utf8)
            default: return Data(#"{"ServerName":"Jellyfin Fixture","Version":"12.4.0"}"#.utf8)
            }
        }
        try await client.waitForServer(isCurrent: { true }, retryInterval: .milliseconds(1))
        let probes = await trace.requests
        XCTAssertEqual(probes.map(\.path), Array(repeating: "/prefix/System/Info/Public", count: 3))
        XCTAssertTrue(probes.allSatisfy { $0.method == "GET" && $0.authorization == nil && !$0.hasBody && $0.query.isEmpty })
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
            let body: Data?
            let contentType: String?
            let timeout: TimeInterval
        }

        private(set) var requests: [Entry] = []

        @discardableResult
        func record(_ request: URLRequest) -> Int {
            let components = request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }
            requests.append(.init(path: request.url?.path, query: components?.queryItems ?? [],
                                  encodedQuery: components?.percentEncodedQuery, method: request.httpMethod,
                                  authorization: request.value(forHTTPHeaderField: "Authorization"),
                                  hasBody: request.httpBody != nil, body: request.httpBody,
                                  contentType: request.value(forHTTPHeaderField: "Content-Type"),
                                  timeout: request.timeoutInterval))
            return requests.count
        }
    }
}
