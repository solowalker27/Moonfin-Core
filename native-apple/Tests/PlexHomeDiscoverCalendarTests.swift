import Foundation
import XCTest
@testable import MoonfinNative

final class PlexHomeDiscoverCalendarTests: XCTestCase {
    // Flutter CalendarRepository uses the active library's series favorite and playback state.
    func testPlexSeriesProgressUsesViewedAndTotalEpisodeCounts() throws {
        let data = Data("""
            {"MediaContainer":{"Metadata":[
             {"ratingKey":"501","title":"In Progress","type":"show","leafCount":12,"viewedLeafCount":3,"userRating":10},
             {"ratingKey":"502","title":"New Series","type":"show","leafCount":4,"viewedLeafCount":0},
             {"ratingKey":"503","title":"Finished","type":"show","leafCount":4,"viewedLeafCount":4},
             {"ratingKey":"504","title":"Previously Started","type":"show","leafCount":2,"lastViewedAt":1700000000},
             {"ratingKey":"505","title":"Film","type":"movie","leafCount":1,"viewedLeafCount":1},
             {"ratingKey":"invalid","title":"Invalid","type":"show","leafCount":5,"viewedLeafCount":2}
            ]}}
            """.utf8)
        let progress = try PlexCatalog.decodeCalendarSeriesProgress(data)
        XCTAssertEqual(Set(progress.keys), ["501", "502", "503", "504"])
        XCTAssertTrue(progress["501"]?.favorite == true)
        XCTAssertTrue(progress["501"]?.behind == true)
        XCTAssertEqual(progress["501"]?.unplayed, 9)
        XCTAssertEqual(progress["502"]?.started, false)
        XCTAssertEqual(progress["503"]?.behind, false)
        XCTAssertTrue(progress["504"]?.started == true)
    }

    @MainActor
    func testPlexHomeUsesCompanionShelvesAndPMSProgressThenClearsRestrictedDiscover() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let pms = environment["MOONFIN_PLEX_DISCOVER_PMS"], let pmsURL = URL(string: pms),
              let moonbase = environment["MOONFIN_PLEX_DISCOVER_COMPANION"],
              pmsURL.host == "127.0.0.1", URL(string: moonbase)?.host == "127.0.0.1" else {
            throw XCTSkip("Run with the two loopback endpoints of the Plex Discover fixture.")
        }
        let endpoint = try PlexMoonbaseEndpoint(moonbase)
        let session = ServerSession(baseURL: pmsURL, serverName: "Fixture Plex", kind: .plex,
                                    userID: "viewer", userName: "Fixture Viewer", token: "fixture-home-pms",
                                    deviceID: "phone", plexHome: PlexHomeCredential(cloudToken: "fixture-home-cloud",
                                                                                     serverIdentifier: "fixture"))
        let mediaServer = MediaServer(session: session)
        let home = SeerrManagedHome()
        let discover = SeerrClient(server: mediaServer, companion: endpoint)
        async let libraryStatus = discover.establishAccount()
        await home.load(server: mediaServer, companion: endpoint, allowed: true)
        let status = try await libraryStatus
        XCTAssertTrue(status.authenticated == true)
        XCTAssertEqual(home.shelves.map(\.title), ["Companion Picks"])
        XCTAssertEqual(home.navigation?.client.companion, endpoint)
        await home.load(server: mediaServer, companion: endpoint, allowed: false)
        XCTAssertTrue(home.shelves.isEmpty)
        XCTAssertNil(home.navigation)

        let calendar = ReleaseCalendarClient(server: mediaServer, companion: endpoint)
        let entry = ReleaseCalendarEntry(id: "fixture", title: "In Progress", date: .now, hasTime: true,
                                        release: .airing, season: 2, episode: 2, itemID: "501")
        let progress = await calendar.seriesProgress(for: [entry])
        XCTAssertTrue(progress["501"]?.behind == true)
        XCTAssertEqual(progress["501"]?.unplayed, 9)
    }
}
