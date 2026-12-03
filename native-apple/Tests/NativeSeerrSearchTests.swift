import Foundation
import XCTest
@testable import MoonfinNative

final class NativeSeerrSearchTests: XCTestCase {
    func testOrdinarySingleWordSearchRequiresAnEntitledGlobalSeerrAccount() throws {
        let context = try XCTUnwrap(MoonbaseFeatureContext(session: session(.jellyfin), companion: nil))
        let signedIn = SeerrAccountStatus(enabled: true, authenticated: true, displayName: "Viewer", seerrUserId: 4)

        let query = try XCTUnwrap(NativeSeerrSearch.Query(term: "  Alien  ", context: context, status: signedIn,
                                                        allowsRequests: true, scopedToLibrary: false))
        XCTAssertEqual(query.term, "Alien")
        let request = try query.client.request(.search(query.term, page: 1))
        XCTAssertEqual(request.url?.path, "/media/Moonfin/Seerr/Api/search")
        XCTAssertEqual(request.url?.query, "query=Alien&page=1")
        XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.contains("Token=\"fixture-jellyfin\"") == true)

        for term in ["", " \n ", "STUDIO:A24"] {
            XCTAssertNil(NativeSeerrSearch.Query(term: term, context: context, status: signedIn,
                                                 allowsRequests: true, scopedToLibrary: false))
        }
        XCTAssertNil(NativeSeerrSearch.Query(term: "Alien", context: context, status: signedIn,
                                             allowsRequests: false, scopedToLibrary: false))
        XCTAssertNil(NativeSeerrSearch.Query(term: "Alien", context: context, status: signedIn,
                                             allowsRequests: true, scopedToLibrary: true))
        let disabled = SeerrAccountStatus(enabled: false, authenticated: true, displayName: "Viewer", seerrUserId: 4)
        let signedOut = SeerrAccountStatus(enabled: true, authenticated: false, displayName: nil, seerrUserId: nil)
        for status in [nil, disabled, signedOut] {
            XCTAssertNil(NativeSeerrSearch.Query(term: "Alien", context: context, status: status,
                                                 allowsRequests: true, scopedToLibrary: false))
        }
    }

    func testPlexRequestRetainsItsOwnCompanionAndCredential() throws {
        let account = session(.plex)
        XCTAssertNil(MoonbaseFeatureContext(session: account, companion: nil))
        let companion = try PlexMoonbaseEndpoint("https://moonbase.example.test")
        let context = try XCTUnwrap(MoonbaseFeatureContext(session: account, companion: companion))
        let status = SeerrAccountStatus(enabled: true, authenticated: true, displayName: nil, seerrUserId: 7)
        let query = try XCTUnwrap(NativeSeerrSearch.Query(term: "Spider-Man", context: context, status: status,
                                                        allowsRequests: true, scopedToLibrary: false))
        let request = try query.client.request(.search(query.term, page: 1))
        XCTAssertEqual(request.url?.host, "moonbase.example.test")
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-Plex-Token"), "fixture-plex")
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
    }

    func testRequestResultsKeepTypedIDsAndRemoveBlocklistedOrDuplicateTitles() throws {
        let page = try JSONDecoder().decode(SeerrPage.self, from: Data("""
            {"page":1,"results":[
              {"id":40,"mediaType":"movie","title":"Alien"},
              {"id":40,"mediaType":"tv","name":"Alien Series"},
              {"id":40,"mediaType":"movie","title":"Movie Duplicate"},
              {"id":45,"mediaType":"movie","title":"Blocked","mediaInfo":{"status":6}},
              {"id":46,"mediaType":"person","name":"Actor"},
              {"id":0,"mediaType":"movie","title":"Invalid"}
            ]}
            """.utf8))
        let regular = NativeSeerrSearch.titles(page.media)
        XCTAssertEqual(regular.map(\.id), ["movie:40", "tv:40"])
        XCTAssertEqual(regular.map(\.name), ["Alien", "Alien Series"])
        XCTAssertEqual(NativeSeerrSearch.titles(page.media, excluding: Set(["movie:40"])).map(\.id), ["tv:40"])
    }

    private func session(_ kind: ServerKind) -> ServerSession {
        ServerSession(baseURL: URL(string: "https://media.example.test/media")!, serverName: "Fixture", kind: kind,
                      userID: "viewer", userName: "Viewer", token: "fixture-\(kind.rawValue)", deviceID: "phone",
                      plexHome: kind == .plex ? PlexHomeCredential(cloudToken: "fixture-cloud", serverIdentifier: "server") : nil)
    }
}
