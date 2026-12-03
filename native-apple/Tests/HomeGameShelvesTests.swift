import XCTest
@testable import MoonfinNative

final class HomeGameShelvesTests: XCTestCase {
    func testRecentRequestsKeepLibraryAndSortOnTheAuthenticatedMoonbaseRoute() throws {
        let session = account()
        let client = MoonbaseGamesClient(server: MediaServer(session: session))
        for (mode, raw) in [(MoonbaseRecentGameSort.added, "added"), (.released, "released")] {
            let request = try client.request(.recent(libraryID: "Arcade / Retro", sort: mode))
            XCTAssertEqual(request.url?.absoluteString,
                "https://moonbase.example.test/proxy/Moonfin/Games/Arcade%20%2F%20Retro/Recent?sort=\(raw)&limit=16")
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), session.authorization)
        }
    }

    func testEachLibraryModeHasItsOwnOptInOrderAndProfileScope() throws {
        let libraries = try libraries()
        let choices = HomeGameShelf.choices(in: libraries)
        XCTAssertEqual(choices.map(\.title), ["Recently Added Retro Library", "Recently Released Retro Library",
                                               "Recently Added Archive", "Recently Released Archive"])
        XCTAssertEqual(Set(choices.map(\.id)).count, 4)
        var layout = HomeLayout()
        XCTAssertFalse(layout.hasEnabledGameShelves(accountID: "viewer"))
        XCTAssertTrue(HomeGameShelf.enabled(in: libraries, layout: layout, accountID: "viewer").isEmpty)

        let selected = [choices[1], choices[2]]
        for shelf in selected { layout.setEnabled(true, row: shelf.id, accountID: "viewer") }
        layout.move(row: selected[1].id, aheadOf: selected[0].id, defaults: choices.map(\.id), accountID: "viewer")
        let saved = HomeLayout(data: layout.data)
        XCTAssertTrue(saved.hasEnabledGameShelves(accountID: "viewer"))
        XCTAssertFalse(saved.hasEnabledGameShelves(accountID: "guest"))
        XCTAssertEqual(HomeGameShelf.enabled(in: libraries, layout: saved, accountID: "viewer").map(\.id),
            selected.reversed().map(\.id))
        XCTAssertTrue(HomeGameShelf.enabled(in: libraries, layout: saved, accountID: "guest").isEmpty)
    }

    func testOnlyEnabledLibraryModesLoadAndAnUnavailableRowDoesNotHideAPassingRow() async throws {
        let fixture = RecentFixture()
        let client = MoonbaseGamesClient(server: MediaServer(session: account()), transport: { try await fixture.send($0) })
        let libraries = try libraries()
        var layout = HomeLayout()
        let empty = await HomeGameShelf.load(HomeGameShelf.enabled(in: libraries, layout: layout, accountID: "viewer"), client: client)
        let initialRequests = await fixture.requests
        XCTAssertTrue(empty.isEmpty)
        XCTAssertTrue(initialRequests.isEmpty)

        let retroReleased = HomeGameShelf(library: libraries[0], sort: .released)
        let archiveAdded = HomeGameShelf(library: libraries[1], sort: .added)
        for shelf in [retroReleased, archiveAdded] { layout.setEnabled(true, row: shelf.id, accountID: "viewer") }
        let result = await HomeGameShelf.load(HomeGameShelf.enabled(in: libraries, layout: layout, accountID: "viewer"), client: client)
        let requests = await fixture.requests
        XCTAssertEqual(Set(requests), ["retro:released", "archive:added"])
        XCTAssertEqual(requests.count, 2)
        XCTAssertEqual(result[retroReleased.id]?.map(\.id), ["newest", "older"])
        XCTAssertTrue(result[archiveAdded.id]?.isEmpty ?? true)
    }

    private func libraries() throws -> [MoonbaseGameLibrary] {
        try JSONDecoder().decode([MoonbaseGameLibrary].self, from: Data("""
            [{"id":"retro","name":"Retro Library"},{"id":"archive","name":"Archive"}]
            """.utf8))
    }

    private func account() -> ServerSession {
        ServerSession(baseURL: URL(string: "https://moonbase.example.test/proxy")!, serverName: "Fixture", kind: .jellyfin,
                      userID: "viewer", userName: "Viewer", token: "fixture-token", deviceID: "fixture-device")
    }

    private actor RecentFixture {
        private(set) var requests: [String] = []

        func send(_ request: URLRequest) throws -> (Data, HTTPURLResponse) {
            let url = try XCTUnwrap(request.url)
            let library = url.deletingLastPathComponent().lastPathComponent
            let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
            let sort = components?.queryItems?.first { $0.name == "sort" }?.value ?? ""
            requests.append("\(library):\(sort)")
            let status = library == "retro" ? 200 : 404
            let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil))
            let data = Data("""
                [{"id":"newest","title":"First"},{"id":"older","title":"Second"},{"id":"newest","title":"Duplicate"}]
                """.utf8)
            return (data, response)
        }
    }
}
