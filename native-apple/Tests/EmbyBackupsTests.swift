import Foundation
import XCTest
@testable import MoonfinNative

final class EmbyBackupsTests: XCTestCase {
    private static let administrator = Data(#"{"Policy":{"IsAdministrator":true,"IsDisabled":false}}"#.utf8)
    private static let policyPath = "/prefix/emby/Users/fixture-admin"
    private static let inventoryPath = "/prefix/emby/BackupRestore/BackupInfo"
    private static let taskID = "emby-backup + α"
    private static let tasksPath = "/prefix/emby/ScheduledTasks"
    private static let taskPath = "\(tasksPath)/\(taskID)"
    private static let startPath = "\(tasksPath)/Running/\(taskID)"

    // Flutter admin_emby_backups_screen_test.dart and the live Emby extras test.
    func testReadsFullAndNamedDatabaseBackupsUsingTheAdministratorAndProxyPrefix() async throws {
        let trace = Trace()
        let client = client { request in
            await trace.record(request)
            if request.url?.path == Self.policyPath { return Self.administrator }
            return Data(#"""
                {
                  "FullBackupInfo":{"Name":"embyserver-backup-full","ServerVersion":"4.10.1.0",
                    "DateCreated":"2026-12-02T18:25:00.125Z","CanRestore":true},
                  "LightBackups":[
                    {"Name":"library.db-20261201","DateCreated":"2026-12-01T01:00:00+01:00"},
                    4, {"Name":17}, {"DateCreated":"2026-12-01T00:00:00Z"},
                    {"Name":"library.db-20261123","DateCreated":"0001-01-01T00:00:00Z"},
                    {"Name":"database snapshot + 漢字","DateCreated":"invalid"}]
                }
                """#.utf8)
        }
        let inventory = try await client.embyBackupInventory(isCurrent: { true })
        XCTAssertEqual(inventory.full?.name, "embyserver-backup-full")
        XCTAssertEqual(inventory.full?.serverVersion, "4.10.1.0")
        XCTAssertEqual(inventory.full?.createdAt, try Date.ISO8601FormatStyle(includingFractionalSeconds: true)
            .parse("2026-12-02T18:25:00.125Z"))
        XCTAssertEqual(inventory.database.map(\.name), ["library.db-20261201", "library.db-20261123", "database snapshot + 漢字"])
        XCTAssertEqual(inventory.database.first?.createdAt, try Date.ISO8601FormatStyle().parse("2026-12-01T00:00:00Z"))
        XCTAssertNil(inventory.database[1].createdAt)
        XCTAssertNil(inventory.database[2].createdAt)

        let requests = await trace.requests
        XCTAssertEqual(requests.map(\.path), [Self.policyPath, Self.inventoryPath])
        XCTAssertTrue(requests.allSatisfy {
            $0.method == "GET" && !$0.hasBody && $0.query == nil && $0.fresh
                && $0.authorization?.contains(#"Token="fixture-emby""#) == true
        })
    }

    func testEmptyInventoryIsDistinctFromMissingPluginAndOtherErrors() async throws {
        let empty = client { request in
            if request.url?.path == Self.policyPath { return Self.administrator }
            return Data(#"{"FullBackupInfo":{"CanRestore":false,"IsFullBackup":false},"LightBackups":[]}"#.utf8)
        }
        let inventory = try await empty.embyBackupInventory(isCurrent: { true })
        XCTAssertNil(inventory.full)
        XCTAssertTrue(inventory.database.isEmpty)

        let missing = client { request in
            if request.url?.path == Self.policyPath { return Self.administrator }
            throw MediaServerError.http(404)
        }
        do {
            _ = try await missing.embyBackupInventory(isCurrent: { true })
            XCTFail("Only the plugin inventory route's 404 represents an unavailable plugin.")
        } catch let error as EmbyBackupInventoryError {
            XCTAssertEqual(error, .pluginUnavailable)
        }

        for status in [403, 503] {
            let failing = client { request in
                if request.url?.path == Self.policyPath { return Self.administrator }
                throw MediaServerError.http(status)
            }
            do {
                _ = try await failing.embyBackupInventory(isCurrent: { true })
                XCTFail("Plugin inventory errors need the ordinary retry path.")
            } catch MediaServerError.http(let observed) {
                XCTAssertEqual(observed, status)
            }
        }

        let policyMissing = client { _ in throw MediaServerError.http(404) }
        do {
            _ = try await policyMissing.embyBackupInventory(isCurrent: { true })
            XCTFail("A missing administrator endpoint must not appear as a missing plugin.")
        } catch MediaServerError.http(404) {}
    }

    @MainActor
    func testInventoryRejectsUnsupportedDisabledAndStaleProfiles() async throws {
        let trace = Trace()
        let disabled = client { request in
            await trace.record(request)
            return Data(#"{"Policy":{"IsAdministrator":true,"IsDisabled":true}}"#.utf8)
        }
        do {
            _ = try await disabled.embyBackupInventory(isCurrent: { true })
            XCTFail("A disabled administrator must not request plugin inventory.")
        } catch MediaServerError.http(403) {}

        let jellyfin = client(kind: .jellyfin) { request in
            await trace.record(request)
            return Self.administrator
        }
        do {
            _ = try await jellyfin.embyBackupInventory(isCurrent: { true })
            XCTFail("The Emby plugin route belongs to Emby.")
        } catch let error as EmbyBackupInventoryError {
            XCTAssertEqual(error, .unsupportedProvider)
        }

        let active = Scope()
        let stale = client { request in
            await trace.record(request)
            await active.retire()
            return Self.administrator
        }
        do {
            _ = try await stale.embyBackupInventory(isCurrent: { active.current })
            XCTFail("Leaving the administrator while checking policy must stop the inventory request.")
        } catch is CancellationError {}

        let response = Scope()
        let held = client { request in
            await trace.record(request)
            if request.url?.path == Self.policyPath { return Self.administrator }
            await response.retire()
            return Data(#"{"LightBackups":[{"Name":"Private Old Archive"}]}"#.utf8)
        }
        do {
            _ = try await held.embyBackupInventory(isCurrent: { response.current })
            XCTFail("Leaving the administrator while waiting must discard the returned inventory.")
        } catch is CancellationError {}

        let requests = await trace.requests
        XCTAssertEqual(requests.map(\.path), [Self.policyPath, Self.policyPath, Self.policyPath, Self.inventoryPath])
        XCTAssertTrue(requests.allSatisfy { $0.method == "GET" })
    }

    func testCreationDiscoversTheExactHiddenTaskAndStartsItWithABodylessAuthorizedPost() async throws {
        let trace = Trace()
        let client = client { request in
            await trace.record(request)
            switch request.url?.path {
            case Self.policyPath: return Self.administrator
            case Self.tasksPath:
                return Data(#"[{"Id":"scan","Key":"RefreshLibrary","Name":"Scan"},{"Id":"emby-backup + α","Key":"EmbyServerBackup","Name":"Serveur Emby","State":"Idle","IsHidden":true}]"#.utf8)
            case Self.taskPath: return Self.taskResponse()
            case Self.startPath: return Data()
            default: throw MediaServerError.http(404)
            }
        }
        let discovered = try await client.embyBackupTask(isCurrent: { true })
        let selected = try XCTUnwrap(discovered)
        XCTAssertEqual(selected.id, Self.taskID)
        try await client.startEmbyBackup(taskID: selected.id, isCurrent: { true })
        let observed = try await client.embyBackupTask(id: selected.id, isCurrent: { true })
        XCTAssertEqual(observed.id, selected.id)
        let sent = await trace.requests
        XCTAssertEqual(sent.map(\.path), [Self.policyPath, Self.tasksPath, Self.policyPath, Self.taskPath,
                                         Self.policyPath, Self.startPath, Self.policyPath, Self.taskPath])
        XCTAssertEqual(sent.map(\.method), ["GET", "GET", "GET", "GET", "GET", "POST", "GET", "GET"])
        XCTAssertTrue(sent.allSatisfy {
            !$0.hasBody && $0.query == nil && $0.fresh && $0.authorization?.contains(#"Token="fixture-emby""#) == true
        })
    }

    func testCreationRejectsAnActiveTaskOrOneWhoseKeysChanged() async throws {
        let trace = Trace()
        for (response, expected) in [
            (Self.taskResponse(state: "Running"), EmbyBackupTaskError.alreadyRunning),
            (Self.taskResponse(state: "Cancelling"), .alreadyRunning),
            (Self.taskResponse(id: "wrong"), .taskChanged),
            (Self.taskResponse(key: "RefreshLibrary"), .taskChanged),
        ] {
            let client = client { request in
                await trace.record(request)
                return request.url?.path == Self.policyPath ? Self.administrator : response
            }
            do {
                try await client.startEmbyBackup(taskID: Self.taskID, isCurrent: { true })
                XCTFail("Every attempt must recheck the exact idle backup task before executing.")
            } catch let error as EmbyBackupTaskError {
                XCTAssertEqual(error, expected)
            }
        }
        let sent = await trace.requests
        XCTAssertEqual(sent.map(\.path), Array(repeating: [Self.policyPath, Self.taskPath], count: 4).flatMap { $0 })
        XCTAssertTrue(sent.allSatisfy { $0.method == "GET" })
    }

    @MainActor
    func testCreationStopsBeforePostingWhenTheAdministratorOrProfileChanges() async throws {
        for revokePermission in [true, false] {
            let scope = Scope()
            let trace = Trace()
            let client = client { request in
                await trace.record(request)
                if request.url?.path != Self.policyPath { return Self.taskResponse() }
                if (await trace.requests).count == 1 { return Self.administrator }
                if revokePermission { return Data(#"{"Policy":{"IsAdministrator":false}}"#.utf8) }
                await scope.retire()
                return Self.administrator
            }
            do {
                try await client.startEmbyBackup(taskID: Self.taskID, isCurrent: { scope.current })
                XCTFail("The POST must independently recheck profile lifetime and administrator permission.")
            } catch MediaServerError.http(403) {
                XCTAssertTrue(revokePermission)
            } catch is CancellationError {
                XCTAssertFalse(revokePermission)
            }
            let sent = await trace.requests
            XCTAssertEqual(sent.map(\.path), [Self.policyPath, Self.taskPath, Self.policyPath])
            XCTAssertTrue(sent.allSatisfy { $0.method == "GET" })
        }
    }

    func testCreationKeepsTheActionUnavailableWithoutAnUnambiguousTask() async throws {
        for list in [
            #"[{"Id":"backup","Key":"RefreshLibrary","Name":"Emby Server Backup"}]"#,
            #"[{"Id":"first","Key":"EmbyServerBackup","Name":"First"},{"Id":"second","Key":"EmbyServerBackup","Name":"Second"}]"#,
        ] {
            let client = client { request in
                request.url?.path == Self.policyPath ? Self.administrator : Data(list.utf8)
            }
            let task = try await client.embyBackupTask(isCurrent: { true })
            XCTAssertNil(task)
        }
    }

    private static func taskResponse(id: String = EmbyBackupsTests.taskID, key: String = "EmbyServerBackup", state: String = "Idle") -> Data {
        Data(#"{"Id":"\#(id)","Key":"\#(key)","Name":"Emby Server Backup","State":"\#(state)"}"#.utf8)
    }

    private func client(kind: ServerKind = .emby,
                        send: @escaping @Sendable (URLRequest) async throws -> Data) -> ServerAdministrationClient {
        let session = ServerSession(baseURL: URL(string: "https://emby.example.invalid/prefix/emby")!,
                                    serverName: "Fixture", kind: kind, userID: "fixture-admin",
                                    userName: "Administrator", token: "fixture-emby", deviceID: "fixture-device")
        return ServerAdministrationClient(session: session, send: send)
    }

    @MainActor
    private final class Scope {
        private(set) var current = true
        func retire() { current = false }
    }

    private actor Trace {
        struct Entry: Sendable {
            let path: String?
            let method: String?
            let hasBody: Bool
            let query: String?
            let authorization: String?
            let fresh: Bool
        }

        private(set) var requests: [Entry] = []

        func record(_ request: URLRequest) {
            requests.append(.init(path: request.url?.path, method: request.httpMethod,
                                  hasBody: request.httpBody != nil, query: request.url?.query,
                                  authorization: request.value(forHTTPHeaderField: "Authorization"),
                                  fresh: request.cachePolicy == .reloadIgnoringLocalCacheData))
        }
    }
}
