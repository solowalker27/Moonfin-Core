import Foundation
import XCTest
@testable import MoonfinNative

final class AdministrationTaskTests: XCTestCase {
    // test/ui/screens/admin/admin_tasks_screen_test.dart and provider API tests.
    func testRunAndStopRequireARecentAdministratorPolicyAndKeepTheSameTaskID() async throws {
        for kind in [ServerKind.jellyfin, .emby] {
            let client = makeClient(kind: kind) { request in
                let path = try XCTUnwrap(request.url?.path)
                if path.hasPrefix("/media/Users/") {
                    return Data(#"{"Policy":{"IsAdministrator":true}}"#.utf8)
                }
                XCTAssertEqual(path, "/media/ScheduledTasks/Running/scan")
                XCTAssertTrue(["POST", "DELETE"].contains(request.httpMethod ?? ""))
                XCTAssertNil(request.httpBody)
                return Data()
            }
            try await client.setTaskRunning(true, id: "scan")
            try await client.setTaskRunning(false, id: "scan")
        }
    }

    func testARevokedAdministratorCannotTriggerAWrite() async throws {
        let client = makeClient(kind: .jellyfin) { request in
            XCTAssertEqual(request.url?.path, "/media/Users/Me")
            return Data(#"{"Policy":{"IsAdministrator":false}}"#.utf8)
        }
        do {
            try await client.setTaskRunning(true, id: "scan")
            XCTFail("A revoked policy cannot start a task")
        } catch MediaServerError.http(403) {}
    }

    // test/ui/screens/admin/admin_task_detail_screen_test.dart
    func testAddingATriggerPreservesExistingUnknownServerFields() async throws {
        let existingData = Data(#"{"Id":"scan","Name":"Scan","State":"Idle","Triggers":[{"Type":"DailyTrigger","TimeOfDayTicks":0,"MaxRuntimeTicks":54000000000,"FutureField":{"Enabled":true}}]}"#.utf8)
        let task = try JSONDecoder().decode(AdministrationTask.self, from: existingData)
        XCTAssertEqual(task.triggers?.first?.timeOfDayTicks, 0)
        XCTAssertEqual(task.triggers?.first?.maximumRuntimeTicks, 54_000_000_000)
        let client = makeClient(kind: .jellyfin) { request in
            switch request.url?.path {
            case "/media/Users/Me": return Data(#"{"Policy":{"IsAdministrator":true}}"#.utf8)
            case "/media/ScheduledTasks/scan": return existingData
            case "/media/ScheduledTasks/scan/Triggers":
                XCTAssertEqual(request.httpMethod, "POST")
                let payload = try XCTUnwrap(request.httpBody)
                let objects = try XCTUnwrap(JSONSerialization.jsonObject(with: payload) as? [[String: Any]])
                XCTAssertEqual(objects.count, 2)
                XCTAssertEqual((objects.first?["FutureField"] as? [String: Bool])?["Enabled"], true)
                XCTAssertEqual(objects.last?["Type"] as? String, "IntervalTrigger")
                XCTAssertEqual(objects.last?["IntervalTicks"] as? Int64, 9_000_000_000)
                return Data()
            default:
                throw MediaServerError.invalidResponse
            }
        }
        let previous = try XCTUnwrap(task.triggers)
        try await client.updateTaskTriggers(id: "scan", previous: previous, proposed: previous + [.interval(minutes: 15)])
    }

    private func makeClient(kind: ServerKind, send: @escaping @Sendable (URLRequest) async throws -> Data)
        -> ServerAdministrationClient {
        ServerAdministrationClient(session: ServerSession(
            baseURL: URL(string: "https://example.test/media")!, serverName: "Test", kind: kind,
            userID: "account", userName: "User", token: "token", deviceID: "phone"
        ), send: send)
    }
}
