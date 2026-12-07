import Foundation
import XCTest
@testable import MoonfinNative

final class CombinedHomeActivityTests: XCTestCase {
    // Flutter home_merged_resume_paging_test.dart applies appendNewArrivals to an empty row for the first page.
    func testCombinesRecencyWithStableTiesAndPrefersTheResumeCopy() throws {
        let resume = try [
            item("older", "Older Resume", played: "2026-08-01T00:00:00Z"),
            item("shared", "Dated Resume Copy", played: "2026-09-01T00:00:00Z"),
            item("missing", "Undated Resume Copy"),
            item("tied", "Tied Resume", played: "2026-09-01T00:00:00Z"),
        ]
        let nextUp = try [
            item("shared", "More Recent Duplicate", played: "2026-12-01T00:00:00Z"),
            item("missing", "Dated Next Up Copy", played: "2026-11-01T00:00:00.125Z"),
            item("next", "Undated Next Up"),
            item("tied-next", "Tied Next Up", played: "2026-09-01T00:00:00Z"),
        ]
        XCTAssertEqual(CombinedHomeActivity.titles(resume: resume, nextUp: nextUp).map(\.name), [
            "Dated Next Up Copy", "Dated Resume Copy", "Tied Resume", "Tied Next Up", "Older Resume", "Undated Next Up",
        ])
    }

    // One empty or failed first page does not remove successful activity from the other source.
    func testCombinesTheSourceThatSucceededAndHidesAnEmptyShelf() throws {
        let resume = [try item("resume", "Resume Movie")]
        let nextUp = [try item("next", "Next Episode")]
        XCTAssertEqual(CombinedHomeActivity.titles(resume: resume, nextUp: []), resume)
        XCTAssertEqual(CombinedHomeActivity.titles(resume: [], nextUp: nextUp), nextUp)
        XCTAssertTrue(CombinedHomeActivity.titles(resume: [], nextUp: []).isEmpty)
    }

    func testFederatedMergeKeepsAnExactCopyPerServerAccount() throws {
        let sourceA = session("alpha")
        let sourceB = session("beta")
        let continuing = FederatedSearch.Hit(session: sourceA,
            item: try item("shared", "Alpha Resume", played: "2026-08-01T00:00:00Z"))
        let duplicate = FederatedSearch.Hit(session: sourceA,
            item: try item("shared", "Alpha Next Duplicate", played: "2026-10-01T00:00:00Z"))
        let remote = FederatedSearch.Hit(session: sourceB,
            item: try item("shared", "Beta Next", played: "2026-09-01T00:00:00Z"))
        XCTAssertEqual(CombinedHomeActivity.hits(resume: [continuing], nextUp: [duplicate, remote]), [remote, continuing])
    }

    func testPreservesSavedRowOrderVisibilityAndIsolatesThePreferencePerProfile() throws {
        let previous = Data("""
            {"owner":{"order":["builtin:featured","builtin:next","builtin:latest","builtin:resume"],"hidden":[],"pinned":[]}}
            """.utf8)
        let defaults = [HomeLayout.featured, HomeLayout.resume, HomeLayout.nextUp, HomeLayout.latest]
        let saved = [HomeLayout.featured, HomeLayout.nextUp, HomeLayout.latest, HomeLayout.resume]
        var layout = HomeLayout(data: previous)
        XCTAssertFalse(layout.mergesContinueWatchingAndNextUp(accountID: "owner"))
        XCTAssertEqual(layout.enabledRows(defaults: defaults, accountID: "owner"), saved)

        layout.setMergesContinueWatchingAndNextUp(true, accountID: "owner")
        layout = HomeLayout(data: layout.data)
        XCTAssertTrue(layout.mergesContinueWatchingAndNextUp(accountID: "owner"))
        XCTAssertFalse(layout.mergesContinueWatchingAndNextUp(accountID: "guest"))
        XCTAssertEqual(layout.enabledRows(defaults: defaults, accountID: "owner", mergingActivity: true),
                       [HomeLayout.featured, HomeLayout.latest, HomeLayout.resume])
        XCTAssertEqual(layout.enabledRows(defaults: defaults, accountID: "owner"), saved)
        layout.setEnabled(false, row: HomeLayout.resume, accountID: "owner")
        XCTAssertEqual(layout.enabledRows(defaults: defaults, accountID: "owner", mergingActivity: true),
                       [HomeLayout.featured, HomeLayout.latest])
        XCTAssertEqual(layout.enabledRows(defaults: defaults, accountID: "owner"),
                       [HomeLayout.featured, HomeLayout.nextUp, HomeLayout.latest])
        layout.reset(accountID: "owner")
        XCTAssertFalse(layout.mergesContinueWatchingAndNextUp(accountID: "owner"))
        XCTAssertEqual(layout.enabledRows(defaults: defaults, accountID: "owner"), defaults)
    }

    private func item(_ id: String, _ name: String, played: String? = nil) throws -> MediaItem {
        var payload: [String: Any] = ["Id": id, "Name": name, "Type": "Episode"]
        if let played { payload["UserData"] = ["LastPlayedDate": played] }
        return try JSONDecoder().decode(MediaItem.self, from: JSONSerialization.data(withJSONObject: payload))
    }

    private func session(_ host: String) -> ServerSession {
        ServerSession(baseURL: URL(string: "https://\(host).example.test/jellyfin")!, serverName: host, kind: .jellyfin,
                      userID: "fixture", userName: "Fixture Viewer", token: "fixture-token", deviceID: "fixture-device")
    }
}
