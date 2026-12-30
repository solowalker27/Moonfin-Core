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

    // Flutter SeerrRequestsViewModel uses the same server sort on the first page and every continuation.
    func testOwnedLastModifiedRequestsKeepTheSelectedStatusAndRawOffset() throws {
        let member = try user(id: 42, permissions: 32)
        for offset in [0, 2, 5] {
            let request = try client.request(.managedRequests(offset: offset, filter: .pending,
                                                              requestedBy: member.requestOwnerScope, sort: .lastModified))
            XCTAssertEqual(request.url?.path, "/moonbox/Moonfin/Seerr/Api/request")
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(query(request), ["skip": String(offset), "take": "25", "sort": "modified",
                                            "requestedBy": "42", "filter": "pending"])
            XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.contains("server-token") == true)
        }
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

    // test/ui/widgets/seerr/seerr_request_action_test.dart
    func testDiscoverCancellationIsOwnedPendingAndConfirmsTheExactTitleQualityAndSeasons() throws {
        let owner = try user(id: 42, permissions: 0)
        let manager = try user(id: 42, permissions: 16)
        let series = try fixture(SeerrTitle.self, """
            {"id":719,"mediaType":"tv","name":"Series","mediaInfo":{"status":4,"status4k":2,"requests":[
              {"id":142,"status":1,"requestedBy":{"id":42},"seasons":[{"seasonNumber":4}]},
              {"id":143,"status":1,"is4k":true,"requestedBy":{"id":42}},
              {"id":144,"status":1,"requestedBy":{"id":88}},
              {"id":145,"status":2,"requestedBy":{"id":42}},
              {"id":146,"status":1},
              {"id":147,"status":1,"requestedBy":{"id":42}},
              {"id":147,"status":1,"requestedBy":{"id":42}}
            ]}}
            """)
        let targets = SeerrOwnedPendingRequest.candidates(in: series, for: owner, account: client.accountScope)
        XCTAssertEqual(targets.map(\.id), [142, 143])
        XCTAssertEqual(targets.map(\.quality), [.hd, .ultraHD])
        XCTAssertTrue(SeerrOwnedPendingRequest.candidates(in: series, for: manager, account: client.accountScope).isEmpty)
        let target = try XCTUnwrap(targets.first)

        func entry(kind: String = "tv", titleID: Int = 719, ownerID: Int = 42, status: Int = 1,
                   is4k: Bool = false, season: Int = 4) throws -> SeerrRequestEntry {
            try fixture(SeerrRequestEntry.self, """
                {"id":142,"type":"\(kind)","status":\(status),"is4k":\(is4k),"requestedBy":{"id":\(ownerID)},
                 "media":{"tmdbId":\(titleID)},"seasons":[{"seasonNumber":\(season)}]}
                """)
        }
        XCTAssertTrue(target.matches(try entry(), viewer: owner))
        XCTAssertFalse(target.matches(try entry(kind: "movie"), viewer: owner))
        XCTAssertFalse(target.matches(try entry(titleID: 720), viewer: owner))
        XCTAssertFalse(target.matches(try entry(ownerID: 88), viewer: owner))
        XCTAssertFalse(target.matches(try entry(status: 2), viewer: owner))
        XCTAssertFalse(target.matches(try entry(is4k: true), viewer: owner))
        XCTAssertFalse(target.matches(try entry(season: 2), viewer: owner))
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
