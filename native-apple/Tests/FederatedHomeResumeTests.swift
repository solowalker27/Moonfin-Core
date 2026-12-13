import Foundation
import XCTest
@testable import MoonfinNative

@MainActor
final class FederatedHomeResumeTests: XCTestCase {
    func testRecentProgressIsOrderedAcrossAuthorizedServersAndKeepsIndependentCopies() async throws {
        let alpha = session("alpha"), beta = session("beta"), offline = session("offline"), closed = session("closed")
        let sessions = FederatedSearch.sources(active: alpha, authorized: [alpha, beta, offline], includeOthers: true)
        let loaded = RequestLog()
        let loader = FederatedHomeActivity(load: { source, limit in
            await loaded.record(source, limit: limit)
            switch source {
            case alpha:
                return [Self.item("shared", name: "Alpha Older Duplicate", date: "2026-11-11T12:00:00Z"),
                        Self.item("shared", name: "Alpha Latest", date: "2026-11-13T12:00:00Z"),
                        Self.item("undated", name: "Alpha Undated", date: nil)]
            case beta:
                return [Self.item("shared", name: "Beta Copy", date: "2026-11-13T11:59:00Z")]
            default:
                throw MediaServerError.http(503)
            }
        })
        let snapshot = try await loader.snapshot(sources: sessions)
        let hits = snapshot.visible(to: sessions, visibility: HomeVisibility())
        XCTAssertEqual(hits.map(\.item.name), ["Alpha Latest", "Beta Copy", "Alpha Undated"])
        XCTAssertEqual(hits.map(\.session), [alpha, beta, alpha])
        XCTAssertEqual(snapshot.failedServerCount, 1)
        let limits = await loaded.limits
        XCTAssertEqual(limits, [alpha.accountID: 45, beta.accountID: 45, offline.accountID: 45])
        XCTAssertNil(limits[closed.accountID])

        var visibility = HomeVisibility()
        visibility.hide(hits[0].item, accountID: alpha.accountID)
        XCTAssertEqual(snapshot.visible(to: sessions, visibility: visibility).map(\.item.name), ["Beta Copy", "Alpha Undated"])
        XCTAssertEqual(snapshot.visible(to: [beta], visibility: HomeVisibility()).map(\.item.name), ["Beta Copy"])
    }

    func testShelfLimitIsAppliedAfterProfileVisibilityAndProviderPaging() async throws {
        let account = session("active")
        let sourceItems = (0..<22).map { Self.item("item-\($0)", name: "Item \($0)", date: nil) }
        let loader = FederatedHomeActivity(load: { _, _ in sourceItems })
        let snapshot = try await loader.snapshot(sources: [account])
        var visibility = HomeVisibility()
        for item in sourceItems.prefix(4) { visibility.hide(item, accountID: account.accountID) }
        XCTAssertEqual(snapshot.visible(to: [account], visibility: visibility).map(\.item.id), Array(sourceItems[4..<19]).map(\.id))

        let jellyfin = try MediaServer(session: account).request(for: .resume(startIndex: nil, limit: 45))
        XCTAssertEqual(jellyfin.url?.path, "/active/UserItems/Resume")
        XCTAssertEqual(try query(jellyfin)["Limit"], "45")
        XCTAssertEqual(try query(jellyfin)["MediaTypes"], "Video")

        let emby = try MediaServer(session: session("emby", kind: .emby)).request(for: .resume(startIndex: nil, limit: 45))
        XCTAssertEqual(emby.url?.path, "/emby/Users/viewer/Items/Resume")
        XCTAssertEqual(try query(emby)["Limit"], "45")

        let plex = try MediaServer(session: session("plex", kind: .plex)).request(for: .resume(startIndex: nil, limit: 45))
        XCTAssertEqual(plex.url?.path, "/plex/hubs/continueWatching/items")
        XCTAssertTrue(try query(plex).isEmpty)
        XCTAssertEqual(plex.value(forHTTPHeaderField: "X-Plex-Token"), "plex-token")
    }

    func testUnavailableServersCannotReplaceThePreviousShelfWithAnEmptySuccess() async throws {
        let loader = FederatedHomeActivity(load: { _, _ in throw MediaServerError.http(503) })
        do {
            _ = try await loader.snapshot(sources: [session("alpha"), session("beta")])
            XCTFail("An outage across every source must fail the refresh.")
        } catch MediaServerError.invalidResponse {}
    }

    private func session(_ server: String, kind: ServerKind = .jellyfin) -> ServerSession {
        ServerSession(baseURL: URL(string: "https://media.example.test/\(server)")!, serverName: server, kind: kind,
                      userID: "viewer", userName: "Viewer", token: "\(server)-token", deviceID: "phone")
    }

    private nonisolated static func item(_ id: String, name: String, date: String?) -> MediaItem {
        MediaItem(id: id, name: name, type: "Movie", userData: .init(positionTicks: 30, played: false, lastPlayedDate: date),
                  providerIDs: ["Tmdb": "42"])
    }

    private func query(_ request: URLRequest) throws -> [String: String] {
        let url = try XCTUnwrap(request.url)
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        return Dictionary(uniqueKeysWithValues: items.compactMap { pair in pair.value.map { (pair.name, $0) } })
    }

    private actor RequestLog {
        private(set) var limits: [String: Int] = [:]
        func record(_ session: ServerSession, limit: Int) { limits[session.accountID] = limit }
    }
}
