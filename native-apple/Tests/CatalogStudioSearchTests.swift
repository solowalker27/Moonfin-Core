import Foundation
import XCTest
@testable import MoonfinNative

final class CatalogStudioSearchTests: XCTestCase {
    func testStudioSyntaxPreservesTheStudioNameAndRejectsAnEmptyFilter() {
        XCTAssertEqual(CatalogSearchTerm("  STUDIO:  Moonfin Studio "), .studio("Moonfin Studio"))
        XCTAssertEqual(CatalogSearchTerm("Studio 54"), .title("Studio 54"))
        XCTAssertNil(CatalogSearchTerm("studio: "))
        XCTAssertNil(CatalogSearchTerm("  "))
        XCTAssertFalse(NativeSmartSearch.shouldSearch("STUDIO:Moonfin Studio"))
        XCTAssertFalse(NativeSeerrSearch.Query.supports("STUDIO:Moonfin Studio"))
    }

    func testJellyfinAndEmbyUseAuthenticatedStudioFilteringGloballyAndWithinTheSelectedLibrary() throws {
        for provider in [ServerKind.jellyfin, .emby] {
            let account = session(provider)
            let server = MediaServer(session: account)
            let global = try server.request(for: .search("STUDIO:Moonfin Studio"))
            XCTAssertEqual(global.url?.path, "/media/Users/viewer/Items")
            XCTAssertEqual(try query(global)["Studios"], "Moonfin Studio")
            XCTAssertEqual(try query(global)["Recursive"], "true")
            XCTAssertNil(try query(global)["SearchTerm"])
            XCTAssertTrue(global.value(forHTTPHeaderField: "Authorization")?.contains("Token=\"\(provider.rawValue)-token\"") == true)

            let library = MediaItem(id: "movies", name: "Movies", type: "CollectionFolder", collectionType: "movies")
            let scope = try XCTUnwrap(CatalogSearchLibrary.options(libraries: [library], session: account).first)
            let scoped = try server.request(for: .librarySearch("studio:Moonfin Studio", scope: scope,
                                                                itemTypes: try XCTUnwrap(scope.itemTypeBatches.first)))
            XCTAssertEqual(try query(scoped)["Studios"], "Moonfin Studio")
            XCTAssertEqual(try query(scoped)["ParentId"], "movies")
            XCTAssertNil(try query(scoped)["SearchTerm"])
            XCTAssertEqual(try query(server.request(for: .search("Studio 54")))["SearchTerm"], "Studio 54")
            XCTAssertThrowsError(try server.request(for: .search("studio:")))
        }
    }

    func testPlexStudioSearchUsesPMSLibraryResponsesRatherThanSearchHubs() throws {
        let account = session(.plex)
        let server = MediaServer(session: account)
        let endpoint = MediaServer.Endpoint.search("studio:Moonfin Studio")
        let request = try server.request(for: endpoint)
        XCTAssertEqual(request.url?.path, "/media/library/all")
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-Plex-Token"), "plex-token")
        XCTAssertEqual(try query(request)["studio"], "Moonfin Studio")
        XCTAssertEqual(try query(request)["X-Plex-Container-Size"], "60")
        XCTAssertNil(try query(request)["query"])
        let response = Data(#"{"MediaContainer":{"Metadata":[{"ratingKey":"52","type":"movie","title":"Movie by Moonfin Studio"}]}}"#.utf8)
        XCTAssertEqual(try PlexCatalog.decodePage(response, endpoint: endpoint).items.map(\.id), ["52"])
        XCTAssertEqual(try server.request(for: .search("Moonfin Studio")).url?.path, "/media/hubs/search")

        let library = MediaItem(id: "plex-section:42", name: "Movies", type: "CollectionFolder", collectionType: "movies")
        let scope = try XCTUnwrap(CatalogSearchLibrary.options(libraries: [library], session: account).first)
        let scoped = try server.request(for: .librarySearch("studio:Moonfin Studio", scope: scope,
                                                            itemTypes: try XCTUnwrap(scope.itemTypeBatches.first)))
        XCTAssertEqual(scoped.url?.path, "/media/library/sections/42/all")
        XCTAssertEqual(try query(scoped)["studio"], "Moonfin Studio")
        XCTAssertNil(try query(scoped)["title"])
    }

    private func session(_ provider: ServerKind) -> ServerSession {
        ServerSession(baseURL: URL(string: "https://media.example.test/media")!, serverName: "Fixture", kind: provider,
                      userID: "viewer", userName: "Viewer", token: "\(provider.rawValue)-token", deviceID: "phone")
    }

    private func query(_ request: URLRequest) throws -> [String: String] {
        let url = try XCTUnwrap(request.url)
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        return Dictionary(uniqueKeysWithValues: items.compactMap { pair in pair.value.map { (pair.name, $0) } })
    }
}
