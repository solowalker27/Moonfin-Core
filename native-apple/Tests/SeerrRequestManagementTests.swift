import Foundation
import XCTest
@testable import MoonfinNative

final class SeerrRequestManagementTests: XCTestCase {
    // Flutter SeerrRequestsViewModel scopes the initial filter and sends subsequent filters to Seerr.
    func testManagementFiltersUseServerScopeAndNewestFirstPaging() throws {
        let member = try user(id: 42, permissions: 32)
        let manager = try user(id: 12, permissions: 16)
        let viewer = try user(id: 20, permissions: 16_384)
        XCTAssertEqual(member.requestOwnerScope, 42)
        XCTAssertEqual(member.initialRequestFilter, .all)
        XCTAssertNil(manager.requestOwnerScope)
        XCTAssertEqual(manager.initialRequestFilter, .pending)
        XCTAssertNil(viewer.requestOwnerScope)
        XCTAssertEqual(viewer.initialRequestFilter, .all)

        for filter in SeerrRequestFilter.allCases {
            let request = try client.request(.managedRequests(offset: 50, filter: filter,
                                                              requestedBy: member.requestOwnerScope))
            XCTAssertEqual(request.url?.path, "/moonbox/Moonfin/Seerr/Api/request")
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(query(request)["skip"], "50")
            XCTAssertEqual(query(request)["take"], "25")
            XCTAssertEqual(query(request)["sort"], "added")
            XCTAssertEqual(query(request)["requestedBy"], "42")
            XCTAssertEqual(query(request)["filter"], filter == .all ? nil : filter.rawValue)
            XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.contains("server-token") == true)
        }
        let unscoped = try client.request(.managedRequests(offset: -4, filter: .all,
                                                           requestedBy: manager.requestOwnerScope))
        XCTAssertNil(query(unscoped)["requestedBy"])
        XCTAssertEqual(query(unscoped)["skip"], "0")
    }

    // Flutter request-list actions and title-detail cancellation use the account's actual permissions.
    func testPendingCancellationIsOwnerScopedAndAdministrationRequiresEntitlement() throws {
        let owner = try user(id: 42, permissions: 32)
        let stranger = try user(id: 7, permissions: 32)
        let viewer = try user(id: 7, permissions: 16_384)
        let manager = try user(id: 7, permissions: 16)
        let admin = try user(id: 7, permissions: 2)
        let pending = try entry(status: 1, owner: 42)
        XCTAssertEqual(pending.actions(for: owner), [.cancel])
        XCTAssertEqual(pending.actions(for: stranger), [])
        XCTAssertEqual(pending.actions(for: viewer), [])
        XCTAssertEqual(pending.actions(for: manager), [.approve, .decline])
        XCTAssertEqual(pending.actions(for: admin), [.approve, .decline])
        XCTAssertEqual(try entry(status: 1, owner: 7).actions(for: manager), [.approve, .decline, .cancel])
        XCTAssertEqual(try entry(status: 1, owner: nil).actions(for: owner), [])
        XCTAssertEqual(try entry(status: 2, owner: 42).actions(for: owner), [])
        XCTAssertEqual(try entry(status: 3, owner: 42).actions(for: manager), [])
        XCTAssertEqual(try entry(status: 4, owner: 42).actions(for: manager), [.retry])
        XCTAssertEqual(try entry(status: 4, owner: 42).actions(for: owner), [])
        XCTAssertEqual(try entry(status: 49, owner: 42).actions(for: owner), [])
    }

    func testMutationsUseRequestIdentityMethodsAndRoutes() throws {
        let root = "/moonbox/Moonfin/Seerr/Api/request/29"
        for (action, method, path) in [
            (SeerrRequestAction.cancel, "DELETE", root),
            (.approve, "POST", root + "/approve"),
            (.decline, "POST", root + "/decline"),
            (.retry, "POST", root + "/retry")
        ] {
            let request = try client.request(.requestAction(id: 29, action: action))
            XCTAssertEqual(request.url?.path, path)
            XCTAssertEqual(request.httpMethod, method)
            XCTAssertThrowsError(try client.request(.requestAction(id: 0, action: action)))
        }
    }

    // Page totals come from Seerr's pageInfo, while skips count raw rows even across overlapping pages.
    func testPagingRetainsServerOrderAndUsesRawOffsets() throws {
        let first = try fixture(SeerrRequestPage.self, """
            {"pageInfo":{"results":4},"results":[{"id":21,"type":"movie","status":1},
            {"id":19,"type":"tv","status":2}]}
            """)
        let second = try fixture(SeerrRequestPage.self, """
            {"pageInfo":{"results":4},"results":[{"id":19,"type":"tv","status":2},
            {"id":15,"type":"movie","status":4}]}
            """)
        var results = SeerrRequestResults()
        results.replace(with: first)
        XCTAssertEqual(results.entries.map(\.id), [21, 19])
        XCTAssertEqual(results.nextOffset, 2)
        results.append(second, offset: 2)
        XCTAssertEqual(results.entries.map(\.id), [21, 19, 15])
        XCTAssertNil(results.nextOffset)

        let earlyEnd = try fixture(SeerrRequestPage.self, #"{"results":[{"id":15,"type":"movie","status":4}]}"#)
        results.replace(with: earlyEnd)
        XCTAssertNil(results.nextOffset)
        results.replace(with: try fixture(SeerrRequestPage.self, #"{"pageInfo":{"results":4},"results":[]}"#))
        XCTAssertNil(results.nextOffset)
    }

    // Flutter status-pill presentation distinguishes administrative approval from media availability and quality.
    func testDisplayStatusUsesRequestStateAndMatchingQuality() throws {
        XCTAssertEqual(try entry(status: 1, owner: 42, hd: 2).displayStatus, .pending)
        XCTAssertEqual(try entry(status: 2, owner: 42, hd: 3).displayStatus, .requested)
        XCTAssertEqual(try entry(status: 2, owner: 42, hd: 3, hdQueue: true).displayStatus, .processing)
        XCTAssertEqual(try entry(status: 2, owner: 42, hd: 4).displayStatus, .partiallyAvailable)
        XCTAssertEqual(try entry(status: 2, owner: 42, hd: 5).displayStatus, .available)
        XCTAssertEqual(try entry(status: 2, owner: 42, hd: 5, ultraHD: true, fourK: 3).displayStatus, .requested)
        XCTAssertEqual(try entry(status: 2, owner: 42, hd: 5, ultraHD: true, fourK: 3, fourKQueue: true).displayStatus, .processing)
        XCTAssertEqual(try entry(status: 2, owner: 42, hd: 5, ultraHD: true).displayStatus, .approved)
        XCTAssertEqual(try entry(status: 3, owner: 42, hd: 5).displayStatus, .declined)
        XCTAssertEqual(try entry(status: 4, owner: 42, hd: 5).displayStatus, .failed)
        XCTAssertEqual(try entry(status: 5, owner: 42).displayStatus, .available)
        XCTAssertEqual(try entry(status: 5, owner: 42, hd: 7).displayStatus, .deleted)
        XCTAssertEqual(try entry(status: 2, owner: 42, hd: 6).displayStatus, .blocklisted)

        let series = try fixture(SeerrRequestEntry.self, """
            {"id":32,"type":"tv","status":1,"is4k":true,"media":{"name":"Series","tmdbId":808},
            "requestedBy":{"id":42,"displayName":"Moon Fan"},
            "seasons":[{"seasonNumber":4},{"seasonNumber":2},{"seasonNumber":2}]}
            """)
        XCTAssertEqual(series.displayTitle, "Series")
        XCTAssertEqual(series.seasonNumbers, [2, 4])
        XCTAssertEqual(series.requestedBy?.displayTitle, "Moon Fan")
        XCTAssertEqual(series.media?.tmdbId, 808)
    }

    private var client: SeerrClient {
        SeerrClient(server: MediaServer(session: ServerSession(
            baseURL: URL(string: "https://example.test/moonbox")!, serverName: "Test", kind: .jellyfin,
            userID: "media-user", userName: "Member", token: "server-token", deviceID: "phone"
        )))
    }

    private func query(_ request: URLRequest) -> [String: String] {
        guard let url = request.url else { return [:] }
        return Dictionary(uniqueKeysWithValues:
            (URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? [])
                .compactMap { item in item.value.map { (item.name, $0) } })
    }

    private func user(id: Int, permissions: Int) throws -> SeerrIssueUser {
        try fixture(SeerrIssueUser.self, #"{"id":\#(id),"permissions":\#(permissions)}"#)
    }

    private func entry(status: Int, owner: Int?, hd: Int = 1,
                       ultraHD: Bool = false, fourK: Int = 1, hdQueue: Bool = false,
                       fourKQueue: Bool = false) throws -> SeerrRequestEntry {
        try fixture(SeerrRequestEntry.self, """
            {"id":29,"type":"movie","status":\(status),"is4k":\(ultraHD),
            "requestedBy":\(owner.map { #"{"id":\#($0)}"# } ?? "null"),
            "media":{"status":\(hd),"status4k":\(fourK),
            "downloadStatus":\(hdQueue ? "[{}]" : "[]"),"downloadStatus4k":\(fourKQueue ? "[{}]" : "[]")}}
            """)
    }

    private func fixture<Value: Decodable>(_ type: Value.Type, _ json: String) throws -> Value {
        let payload = Data(json.utf8).base64EncodedString()
        let wrapped = try JSONSerialization.data(withJSONObject: ["FileContents": payload])
        return try client.decode(type, data: wrapped)
    }
}
