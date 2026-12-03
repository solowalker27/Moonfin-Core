import Foundation
import XCTest
@testable import MoonfinNative

final class SeerrDiscoveryPreferencesTests: XCTestCase {
    // Flutter SeerrPreferences.blockNsfw is enabled by default and keyed to the signed-in profile.
    func testAdultVisibilityPreferencePersistsPerFullServerAccount() {
        let viewer = account(host: "first.example.test", id: "7")
        let peer = account(host: "first.example.test", id: "9")
        let sameIDElsewhere = account(host: "second.example.test", id: "7")
        var prefs = SeerrDiscoveryPreferences()
        XCTAssertTrue(prefs.hidesAdultContent(accountID: viewer))
        prefs.setHidesAdultContent(false, accountID: viewer)

        let restored = SeerrDiscoveryPreferences(data: prefs.data)
        XCTAssertFalse(restored.hidesAdultContent(accountID: viewer))
        XCTAssertTrue(restored.hidesAdultContent(accountID: peer))
        XCTAssertTrue(restored.hidesAdultContent(accountID: sameIDElsewhere))
        XCTAssertTrue(SeerrDiscoveryPreferences(data: Data("invalid".utf8)).hidesAdultContent(accountID: viewer))

        prefs.setHidesAdultContent(true, accountID: viewer)
        XCTAssertTrue(SeerrDiscoveryPreferences(data: prefs.data).hidesAdultContent(accountID: viewer))
    }

    // Flutter SeerrDiscoverViewModel.isNsfw uses TMDb's flag, then title and overview.
    func testDiscoverPolicyUsesMetadataAndWholeWordHeuristicsAndAlwaysRejectsBlockedTitles() throws {
        let titles = try JSONDecoder().decode(SeerrPage.self, from: Data("""
            {"results":[
             {"id":1,"title":"Sussex History","overview":"A historic documentary"},
             {"id":2,"title":"Unmarked Title","adult":true},
             {"id":3,"title":"An AFFAIR in Winter"},
             {"id":4,"name":"Example Series","overview":"Explores NUDITY in art"},
             {"id":5,"title":"Term Boundaries","overview":"An author visited Essex"},
             {"id":6,"title":"Blocked","mediaInfo":{"status":6}}
            ]}
            """.utf8)).media
        XCTAssertEqual(SeerrDiscoverContentPolicy(hidesAdultContent: true).visible(titles).map(\.tmdbID), [1, 5])
        XCTAssertEqual(SeerrDiscoverContentPolicy(hidesAdultContent: false).visible(titles).map(\.tmdbID), [1, 2, 3, 4, 5])
    }

    func testAdultMetadataSurvivesRecentRowsWithoutTitleEnrichment() throws {
        let page = try JSONDecoder().decode(SeerrRecentMediaPage.self, from: Data("""
            {"results":[
             {"id":31,"tmdbId":65,"mediaType":"movie","title":"Provider Title","adult":true,"status":5},
             {"id":32,"tmdbId":66,"mediaType":"tv","name":"Safe Release","status":5}
            ]}
            """.utf8))
        XCTAssertEqual(SeerrDiscoverContentPolicy(hidesAdultContent: true).visible(page.titles).map(\.tmdbID), [66])
        XCTAssertEqual(SeerrDiscoverContentPolicy(hidesAdultContent: false).visible(page.titles).map(\.tmdbID), [65, 66])
        let hydrated = try JSONDecoder().decode(SeerrTitle.self,
            from: Data(#"{"id":65,"title":"Hydrated title without adult field"}"#.utf8))
        XCTAssertTrue(SeerrDiscoverContentPolicy(hidesAdultContent: true)
            .visible([hydrated.preservingAdultSignal(from: page.titles[0])]).isEmpty)
    }

    private func account(host: String, id: String) -> String {
        ServerSession(baseURL: URL(string: "https://\(host)")!, serverName: "Fixture", kind: .jellyfin, userID: id,
                      userName: "Viewer", token: "fixture", deviceID: "phone").accountID
    }
}
