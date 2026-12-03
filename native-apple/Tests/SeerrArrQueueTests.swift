import Foundation
import XCTest
@testable import MoonfinNative

final class SeerrArrQueueTests: XCTestCase {
    // Flutter seerr_http_client uses Moonbase routes rather than Seerr's request proxy.
    func testRoutesUseDistinctProviderKeysAndRetainJellyfinAuthorization() throws {
        let capability = try client.request(.capability)
        XCTAssertEqual(capability.url?.path, "/moonbox/Moonfin/Ping")

        let radarr = try client.request(.queue(.movie(tmdbID: 111)))
        XCTAssertEqual(radarr.url?.path, "/moonbox/Moonfin/Seerr/Radarr/Queue")
        XCTAssertEqual(radarr.url?.query, "tmdbId=111")
        XCTAssertEqual(radarr.httpMethod, "GET")
        XCTAssertTrue(radarr.value(forHTTPHeaderField: "Authorization")?.contains("server-token") == true)

        let sonarr = try client.request(.queue(.series(tvdbID: 222)))
        XCTAssertEqual(sonarr.url?.path, "/moonbox/Moonfin/Seerr/Sonarr/Queue")
        XCTAssertEqual(sonarr.url?.query, "tvdbId=222")
        XCTAssertThrowsError(try client.request(.queue(.series(tvdbID: 0))))

        let removal = try client.request(.remove(.sonarr, queueID: 53))
        XCTAssertEqual(removal.url?.path, "/moonbox/Moonfin/Seerr/Sonarr/Queue/53")
        XCTAssertEqual(removal.httpMethod, "DELETE")
        XCTAssertNil(removal.url?.query)
        XCTAssertThrowsError(try client.request(.remove(.radarr, queueID: -1)))
    }

    func testTargetsUseTheActualProviderIDOnlyOnActiveStandardRequests() throws {
        let series = try decode(SeerrRequestEntry.self, """
            {"id":17,"type":"tv","status":2,"media":{"tmdbId":111,"tvdbId":222,"status":4}}
            """)
        let movie = try decode(SeerrRequestEntry.self, """
            {"id":17,"type":"movie","status":2,"media":{"tmdbId":111,"tvdbId":222,"status":3}}
            """)
        XCTAssertEqual(series.arrQueueTarget, .series(tvdbID: 222))
        XCTAssertEqual(movie.arrQueueTarget, .movie(tmdbID: 111))
        XCTAssertNil(try decode(SeerrRequestEntry.self, """
            {"id":17,"type":"tv","status":2,"media":{"tmdbId":111,"status":3}}
            """).arrQueueTarget)
        XCTAssertNil(try decode(SeerrRequestEntry.self, """
            {"id":17,"type":"tv","status":2,"is4k":true,"media":{"tvdbId":222,"status":3,"status4k":3}}
            """).arrQueueTarget)
        XCTAssertNil(try decode(SeerrRequestEntry.self, """
            {"id":17,"type":"movie","status":4,"media":{"tmdbId":111,"status":3}}
            """).arrQueueTarget)
        XCTAssertNil(try decode(SeerrRequestEntry.self, """
            {"id":17,"type":"movie","status":2,"media":{"tmdbId":111,"status":5}}
            """).arrQueueTarget)
    }

    // test/data/services/seerr/arr_queue_test.dart and seerr_arr_queue_view_models_test.dart.
    func testQueueUsesSeasonScopeReasonsAndServerEntitlementForRemovals() throws {
        let sample = """
            "service":"sonarr","inArr":true,"monitored":true,"items":[
              {"id":71,"seasonNumber":1,"downloadId":"S01","size":100,"sizeleft":40,"status":"warning",
               "errorMessage":"Season one has no seeders"},
              {"id":75,"seasonNumber":2,"downloadId":"S02","size":100,"sizeleft":5,"status":"completed",
               "trackedDownloadState":"importPending","trackedDownloadStatus":"warning",
               "statusMessages":[{"title":"Import refused","messages":["Executable in release"]}]},
              {"id":79,"seasonNumber":3,"downloadId":"S03","size":100,"sizeleft":45,"status":"downloading",
               "timeleft":"00:05:00"}
            ]
            """
        let missingEntitlement = try decode(SeerrArrQueue.self, "{\(sample)}").scoped(to: [2, 3])
        XCTAssertEqual(missingEntitlement.items.compactMap(\.id), [75, 79])
        XCTAssertEqual(missingEntitlement.progress?.state, .importBlocked)
        XCTAssertEqual(missingEntitlement.progress?.reason, "Executable in release")
        XCTAssertEqual(missingEntitlement.progress?.stuckQueueID, 75)
        XCTAssertNil(missingEntitlement.removableItem)

        let denied = try decode(SeerrArrQueue.self, "{\(sample),\"canRemove\":false}").scoped(to: [2, 3])
        XCTAssertNil(denied.removableItem)
        let entitled = try decode(SeerrArrQueue.self, "{\(sample),\"canRemove\":true}")
        XCTAssertEqual(entitled.scoped(to: [2, 3]).removableItem?.id, 75)
        XCTAssertNil(entitled.scoped(to: [3]).removableItem)
        XCTAssertNil(try decode(SeerrArrQueue.self, """
            {"service":"radarr","inArr":true,"canRemove":true,
             "items":[{"downloadId":"anonymous","status":"warning","errorMessage":"No peers"}]}
            """).removableItem)
    }

    func testReportsSearchingNotFoundAndFutureAvailabilityOnlyWhenMonitored() throws {
        let film = try decode(SeerrArrQueue.self, """
            {"service":"radarr","inArr":true,"monitored":true,"hasFile":false,"isAvailable":true,
             "lastSearchTime":"2026-12-03T09:41:00Z"}
            """)
        XCTAssertEqual(film.wait?.state, .notFound)
        XCTAssertNotNil(film.wait?.date)
        let upcoming = try decode(SeerrArrQueue.self, """
            {"service":"radarr","inArr":true,"monitored":true,"hasFile":false,"isAvailable":false,
             "releaseDate":"2027-02-10T00:00:00Z"}
            """)
        XCTAssertEqual(upcoming.wait?.state, .notReleased)
        let series = try decode(SeerrArrQueue.self, """
            {"service":"sonarr","inArr":true,"monitored":true,"seasons":[
              {"seasonNumber":1,"monitored":true,"episodeCount":8,"episodeFileCount":7},
              {"seasonNumber":2,"monitored":true,"episodeCount":4,"episodeFileCount":4,
               "nextAiring":"2027-02-12T00:00:00Z"},
              {"seasonNumber":3,"monitored":false,"episodeCount":2,"episodeFileCount":0}
            ]}
            """)
        XCTAssertEqual(series.wait?.state, .notFound)
        XCTAssertEqual(series.scoped(to: [2]).wait?.state, .nextEpisode)
        XCTAssertNil(series.scoped(to: [3]).wait)
        let searching = try decode(SeerrArrQueue.self, """
            {"service":"radarr","inArr":true,"monitored":true,"searching":true,"hasFile":false}
            """)
        XCTAssertEqual(searching.wait?.state, .searching)
        XCTAssertNil(try decode(SeerrArrQueue.self, """
            {"service":"radarr","inArr":true,"monitored":false,"searching":true}
            """).wait)
    }

    func testCapabilityAndRemovalFailClosedOnMissingOrAmbiguousBackendResponses() throws {
        XCTAssertFalse(try decode(SeerrArrQueueCapability.self, "{}").available)
        XCTAssertFalse(try decode(SeerrArrQueueCapability.self, #"{"arrQueueAvailable":false}"#).available)
        XCTAssertTrue(try decode(SeerrArrQueueCapability.self, #"{"arrQueueAvailable":true}"#).available)
        XCTAssertTrue(SeerrArrQueueClient.itemAlreadyGone(status: 404,
            data: Data(#"{"error":"That download is no longer in the Radarr queue"}"#.utf8)))
        XCTAssertFalse(SeerrArrQueueClient.itemAlreadyGone(status: 404,
            data: Data(#"{"error":"No radarr server is configured in Seerr"}"#.utf8)))
        XCTAssertFalse(SeerrArrQueueClient.itemAlreadyGone(status: 403,
            data: Data(#"{"error":"That download is no longer in the Radarr queue"}"#.utf8)))
    }

    private var client: SeerrArrQueueClient {
        SeerrArrQueueClient(server: MediaServer(session: ServerSession(
            baseURL: URL(string: "https://example.test/moonbox")!, serverName: "Test", kind: .jellyfin,
            userID: "media-user", userName: "Member", token: "server-token", deviceID: "phone"
        )))
    }

    private func decode<Value: Decodable>(_ type: Value.Type, _ json: String) throws -> Value {
        try JSONDecoder().decode(type, from: Data(json.utf8))
    }
}
