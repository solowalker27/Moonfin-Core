import Foundation
import XCTest
@testable import MoonfinNative

final class CatalogLibrarySearchTests: XCTestCase {
    func testReadingRoomSearchKeepsBothScopedMediaTypesAndUsesTheActiveAccount() throws {
        let account = session(.jellyfin)
        let bookroom = MediaItem(id: "shelf", name: "Reading Room", type: "CollectionFolder", collectionType: "books")
        let scope = try XCTUnwrap(CatalogSearchLibrary.options(libraries: [bookroom], session: account).first)
        XCTAssertEqual(scope.itemTypeBatches, [["Book"], ["AudioBook"]])
        let server = MediaServer(session: account)
        for itemTypes in scope.itemTypeBatches {
            let request = try server.request(for: .librarySearch("Dune", scope: scope, itemTypes: itemTypes))
            XCTAssertEqual(request.url?.path, "/base/Users/viewer/Items")
            XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.contains("Token=\"viewer-token\"") == true)
            XCTAssertEqual(try query(request)["SearchTerm"], "Dune")
            XCTAssertEqual(try query(request)["ParentId"], "shelf")
            XCTAssertEqual(try query(request)["IncludeItemTypes"], itemTypes.joined(separator: ","))
            XCTAssertEqual(try query(request)["Recursive"], "true")
            XCTAssertEqual(try query(request)["Limit"], "24")
        }
        XCTAssertFalse(scope.includes(MediaItem(id: "actor", name: "Dune Actor", type: "Person")))
        XCTAssertFalse(scope.includes(MediaItem(id: "channel", name: "Dune Channel", type: "TvChannel")))
        XCTAssertTrue(scope.includes(MediaItem(id: "audiobook", name: "Dune", type: "Audiobook")))
        XCTAssertThrowsError(try MediaServer(session: session(.jellyfin, user: "other"))
            .request(for: .librarySearch("Dune", scope: scope, itemTypes: ["Book"])))
    }

    func testEmbyAndPlexUseTheirExistingAuthenticatedLibraryRoutes() throws {
        let embySession = session(.emby)
        let library = MediaItem(id: "movies", name: "Movies", type: "CollectionFolder", collectionType: "movies")
        let emby = try XCTUnwrap(CatalogSearchLibrary.options(libraries: [library], session: embySession).first)
        let movies = try XCTUnwrap(emby.itemTypeBatches.first)
        let embyRequest = try MediaServer(session: embySession).request(for: .librarySearch("Alien", scope: emby, itemTypes: movies))
        XCTAssertEqual(try query(embyRequest)["ParentId"], "movies")
        XCTAssertTrue(embyRequest.value(forHTTPHeaderField: "Authorization")?.hasPrefix("Emby ") == true)

        let plexSession = session(.plex)
        let section = MediaItem(id: "plex-section:42", name: "Movies", type: "CollectionFolder", collectionType: "movies")
        let invalid = MediaItem(id: "plex-section:../42", name: "Invalid", type: "CollectionFolder", collectionType: "movies")
        let options = CatalogSearchLibrary.options(libraries: [invalid, section, section], session: plexSession)
        XCTAssertEqual(options.map(\.id), ["plex-section:42"])
        let plex = try XCTUnwrap(options.first)
        let plexRequest = try MediaServer(session: plexSession)
            .request(for: .librarySearch("Alien", scope: plex, itemTypes: try XCTUnwrap(plex.itemTypeBatches.first)))
        XCTAssertEqual(plexRequest.url?.path, "/base/library/sections/42/all")
        XCTAssertEqual(plexRequest.value(forHTTPHeaderField: "X-Plex-Token"), "viewer-token")
        XCTAssertEqual(try query(plexRequest)["title"], "Alien")
        XCTAssertEqual(try query(plexRequest)["X-Plex-Container-Size"], "60")
        let data = Data(#"{"MediaContainer":{"Metadata":[{"ratingKey":"8","type":"movie","title":"Alien"}]}}"#.utf8)
        XCTAssertEqual(try PlexCatalog.decodePage(data, endpoint: .librarySearch("Alien", scope: plex, itemTypes: movies))
            .items.map(\.name), ["Alien"])
    }

    private func session(_ kind: ServerKind, user: String = "viewer") -> ServerSession {
        ServerSession(baseURL: URL(string: "https://media.example.test/base")!, serverName: "Fixture", kind: kind,
                      userID: user, userName: user, token: "\(user)-token", deviceID: "phone")
    }

    private func query(_ request: URLRequest) throws -> [String: String] {
        let url = try XCTUnwrap(request.url)
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        return Dictionary(uniqueKeysWithValues: items.compactMap { pair in pair.value.map { (pair.name, $0) } })
    }
}
