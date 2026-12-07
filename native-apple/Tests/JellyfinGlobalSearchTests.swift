import Foundation
import XCTest
@testable import MoonfinNative

final class JellyfinGlobalSearchTests: XCTestCase {
    // test/data/repositories/search_repository_groups_test.dart
    func testInitialAndRefillRequestsUseTheAuthorizedJellyfinScopeAndExactQueries() throws {
        let server = MediaServer(session: session(.jellyfin))
        let initial = try server.request(for: .jellyfinSearch(.title("Atlas Needle"), page: .initial))
        XCTAssertEqual(initial.url?.path, "/media/Users/viewer/Items")
        XCTAssertTrue(initial.value(forHTTPHeaderField: "Authorization")?.contains("Token=\"jellyfin-token\"") == true)
        let broad = try parameters(initial)
        XCTAssertEqual(broad["SearchTerm"], "Atlas Needle")
        XCTAssertEqual(broad["ExcludeItemTypes"], "Person,Studio,Genre,MusicGenre,TvChannel")
        XCTAssertEqual(broad["Limit"], "240")
        XCTAssertEqual(broad["Recursive"], "true")
        XCTAssertNil(broad["IncludeItemTypes"])
        XCTAssertNil(broad["ParentId"])

        let refill = try server.request(for: .jellyfinSearch(.studio("Moonfin Studio"), page: .refill(["Movie"])))
        let group = try parameters(refill)
        XCTAssertEqual(group["Studios"], "Moonfin Studio")
        XCTAssertEqual(group["IncludeItemTypes"], "Movie")
        XCTAssertEqual(group["Limit"], "24")
        XCTAssertEqual(group["Recursive"], "true")
        XCTAssertNil(group["SearchTerm"])
        XCTAssertNil(group["ExcludeItemTypes"])
        XCTAssertNil(group["ParentId"])

        for provider in [ServerKind.emby, .plex] {
            XCTAssertThrowsError(try MediaServer(session: session(provider))
                .request(for: .jellyfinSearch(.title("Atlas Needle"), page: .initial)))
        }
    }

    func testAnIncompletePageReturnsItsRowsWithoutRefills() async throws {
        let requests = Requests()
        let primary = item("seed", "Movie")
        let result = try await JellyfinGlobalSearch().search { page in
            await requests.record(page)
            return [primary]
        }
        let pages = await requests.pages
        XCTAssertEqual(result, [primary])
        XCTAssertEqual(pages, [.initial])
    }

    func testAFullPageKeepsProgramsAndRefillsOnlyShortGroupsWithoutDuplicatingIDs() async throws {
        let requests = Requests()
        let episodePage = (0..<238).map { item("episode-\($0)", "Episode") }
        let movie = item("first-film", "Movie")
        let program = item("program", "Program")
        let movieRefill = item("second-film", "Movie")
        let show = item("first-show", "Series")
        let collection = item("first-collection", "BoxSet")
        let result = try await JellyfinGlobalSearch().search { page in
            await requests.record(page)
            switch page {
            case .initial: return [movie, program] + episodePage
            case .refill(["Movie"]): return [movie, movieRefill, item("unexpected-series", "Series")]
            case .refill(["Series"]): return [show]
            case .refill(["BoxSet"]): return [collection]
            case .refill(["Folder", "CollectionFolder", "UserView"]): throw URLError(.cannotConnectToHost)
            case .refill: return []
            }
        }
        let pages = await requests.pages
        XCTAssertEqual(pages.filter { $0 == .initial }.count, 1)
        XCTAssertFalse(pages.contains(.refill(["Episode"])))
        XCTAssertTrue(pages.contains(.refill(["Folder", "CollectionFolder", "UserView"])))
        XCTAssertEqual(result.filter { $0.type == "Episode" }.map(\.id), Array(episodePage.prefix(24)).map(\.id))
        XCTAssertEqual(result.filter { $0.type == "Movie" }, [movie, movieRefill])
        XCTAssertEqual(result.filter { $0.type == "Series" }, [show])
        XCTAssertEqual(result.filter { $0.type == "BoxSet" }, [collection])
        XCTAssertEqual(result.filter { $0.type == "Program" }, [program])
    }

    func testRestrictedResultsDoNotUseUpTheVisibleGroupLimit() async throws {
        let blocked = (0..<24).map { item("blocked-\($0)", "Movie") }
        let allowed = (0..<27).map { item("allowed-\($0)", "Movie") }
        let result = try await JellyfinGlobalSearch().search(allowing: { $0.id.hasPrefix("allowed") }) { _ in
            blocked + allowed
        }
        XCTAssertEqual(result, Array(allowed.prefix(24)))
    }

    func testCancellationAfterTheInitialPageSkipsEverythingFromTheOldProfile() async throws {
        let load = HeldLoad()
        let task = Task {
            try await JellyfinGlobalSearch().search { page in
                await load.fetch(page)
            }
        }
        await load.waitForInitialPage()
        task.cancel()
        let saturated = (0..<240).map { item("episode-\($0)", "Episode") }
        await load.release(with: saturated)
        do {
            _ = try await task.value
            XCTFail("Cancelled Jellyfin searches should never publish the old results.")
        } catch {
            XCTAssertTrue(error is CancellationError, "\(error)")
        }
        let pages = await load.pages
        XCTAssertEqual(pages, [.initial])
    }

    private func session(_ provider: ServerKind) -> ServerSession {
        ServerSession(baseURL: URL(string: "https://media.example.test/media")!, serverName: "Fixture", kind: provider,
                      userID: "viewer", userName: "Viewer", token: "\(provider.rawValue)-token", deviceID: "phone")
    }

    private func parameters(_ request: URLRequest) throws -> [String: String] {
        let url = try XCTUnwrap(request.url)
        let values = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        return Dictionary(uniqueKeysWithValues: values.compactMap { item in item.value.map { (item.name, $0) } })
    }
}

private func item(_ id: String, _ type: String) -> MediaItem {
    MediaItem(id: id, name: id, type: type)
}

private actor Requests {
    private(set) var pages: [JellyfinGlobalSearch.Page] = []

    func record(_ page: JellyfinGlobalSearch.Page) { pages.append(page) }
}

private actor HeldLoad {
    private(set) var pages: [JellyfinGlobalSearch.Page] = []
    private var first: CheckedContinuation<[MediaItem], Never>?
    private var started: CheckedContinuation<Void, Never>?

    func fetch(_ page: JellyfinGlobalSearch.Page) async -> [MediaItem] {
        pages.append(page)
        guard page == .initial else { return [] }
        return await withCheckedContinuation {
            first = $0
            started?.resume()
            started = nil
        }
    }

    func waitForInitialPage() async {
        guard first == nil else { return }
        await withCheckedContinuation { started = $0 }
    }

    func release(with items: [MediaItem]) {
        first?.resume(returning: items)
        first = nil
    }
}
