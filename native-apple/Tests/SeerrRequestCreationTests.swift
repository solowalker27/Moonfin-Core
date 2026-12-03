import Foundation
import XCTest
@testable import MoonfinNative

final class SeerrRequestCreationTests: XCTestCase {
    // Translated from Flutter's Seerr permission, quality, settings, and request-dialog tests.
    func testPermissionsAreMediaSpecificAnd4KRequiresExplicitRouting() throws {
        let movie = try decode(SeerrTitle.self, #"{"id":7,"title":"Film"}"#)
        let series = try decode(SeerrTitle.self, #"{"id":7,"name":"Series","numberOfSeasons":2}"#)
        let movieAccount = try decode(SeerrIssueUser.self, #"{"id":42,"permissions":264192}"#)
        let route = try decode(SeerrPublicSettings.self, #"{"movie4kEnabled":true,"series4kEnabled":false}"#)
        let missingRoute = try decode(SeerrPublicSettings.self, #"{}"#)
        let admin = try decode(SeerrIssueUser.self, #"{"id":1,"permissions":2}"#)

        XCTAssertTrue(SeerrRequestPolicy(title: movie, user: movieAccount, settings: route).permits(.hd))
        XCTAssertTrue(SeerrRequestPolicy(title: movie, user: movieAccount, settings: route).permits(.ultraHD))
        XCTAssertFalse(SeerrRequestPolicy(title: series, user: movieAccount, settings: route).permits(.hd))
        XCTAssertFalse(SeerrRequestPolicy(title: series, user: admin, settings: route).permits(.ultraHD))
        XCTAssertFalse(SeerrRequestPolicy(title: movie, user: admin, settings: missingRoute).permits(.ultraHD))
        XCTAssertFalse(SeerrRequestPolicy(title: movie, user: admin).permits(.ultraHD))
        XCTAssertTrue(SeerrRequestPolicy(title: series, user: admin).permits(.hd))
        XCTAssertFalse(SeerrRequestPolicy(title: movie, user: nil, settings: route).permits(.hd))
    }

    func testEligibleSeasonsUseTheirOwnQualityAndIgnoreCompletedRequests() throws {
        let title = try seriesFixture()
        let user = try decode(SeerrIssueUser.self, #"{"id":42,"permissions":1056}"#)
        let settings = try decode(SeerrPublicSettings.self, #"{"series4kEnabled":true}"#)
        let policy = SeerrRequestPolicy(title: title, user: user, settings: settings)
        XCTAssertEqual(policy.eligibleSeasonNumbers(for: .hd), [3, 4])
        XCTAssertEqual(policy.eligibleSeasonNumbers(for: .ultraHD), [1, 3])
        XCTAssertEqual(try policy.selection(.hd), .seasons([3, 4]))
        XCTAssertEqual(try policy.selection(.ultraHD, seasonNumbers: [1]), .seasons([1]))
        XCTAssertThrowsError(try policy.selection(.hd, seasonNumbers: [1, 3])) {
            XCTAssertEqual($0 as? SeerrRequestCreationError, .seasonUnavailable)
        }
    }

    func testRequestsCannotDuplicateAnUnscopedPendingTrackAndCanUseAllKnownSeasons() throws {
        let user = try decode(SeerrIssueUser.self, #"{"id":42,"permissions":32}"#)
        let pending = try decode(SeerrTitle.self, #"{"id":7,"name":"Series","numberOfSeasons":2,"mediaInfo":{"status":2}}"#)
        let unknown = try decode(SeerrTitle.self, #"{"id":8,"name":"Series","numberOfSeasons":2}"#)
        let available = try decode(SeerrTitle.self, #"{"id":9,"title":"Film","mediaInfo":{"status":5}}"#)

        XCTAssertTrue(SeerrRequestPolicy(title: pending, user: user).eligibleSeasonNumbers(for: .hd).isEmpty)
        XCTAssertEqual(try SeerrRequestPolicy(title: unknown, user: user).selection(.hd), .allSeasons)
        XCTAssertThrowsError(try SeerrRequestPolicy(title: available, user: user).selection(.hd)) {
            XCTAssertEqual($0 as? SeerrRequestCreationError, .titleUnavailable)
        }
    }

    func testQuotaCountsEligibleSeasonsAndMoviesSeparatelyAcrossQualities() throws {
        let user = try decode(SeerrIssueUser.self, #"{"id":42,"permissions":1056}"#)
        let settings = try decode(SeerrPublicSettings.self, #"{"series4kEnabled":true}"#)
        let quota = try decode(SeerrRequestQuota.self, #"{"movie":{"remaining":0,"limit":2,"restricted":true},"tv":{"remaining":1,"limit":3}}"#)
        let series = SeerrRequestPolicy(title: try seriesFixture(), user: user, settings: settings, quota: quota)
        XCTAssertThrowsError(try series.selection(.hd)) { XCTAssertEqual($0 as? SeerrRequestCreationError, .quotaExceeded) }
        XCTAssertThrowsError(try series.selection(.ultraHD)) { XCTAssertEqual($0 as? SeerrRequestCreationError, .quotaExceeded) }
        XCTAssertEqual(try series.selection(.hd, seasonNumbers: [3]), .seasons([3]))
        let movie = try decode(SeerrTitle.self, #"{"id":9,"title":"Film"}"#)
        XCTAssertThrowsError(try SeerrRequestPolicy(title: movie, user: user, quota: quota).selection(.hd)) {
            XCTAssertEqual($0 as? SeerrRequestCreationError, .quotaExceeded)
        }
        XCTAssertEqual(try SeerrRequestPolicy(title: movie, user: user).selection(.hd), .movie)
    }

    func testQuotaIsAuthenticatedAndNoEligibleSeasonsIsAnErrorEvenWithA202() throws {
        let request = try client().request(.quota(userID: 42))
        XCTAssertEqual(request.url?.path, "/proxy/Moonfin/Seerr/Api/user/42/quota")
        XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.contains("fixture-token") == true)
        XCTAssertThrowsError(try client().request(.quota(userID: 0)))
        XCTAssertThrowsError(try client().validateRequestResponse(status: 202, data: Data())) {
            XCTAssertEqual($0 as? SeerrRequestCreationError, .seasonUnavailable)
        }
        XCTAssertThrowsError(try client().validateRequestResponse(status: 409, data: Data())) {
            XCTAssertEqual($0 as? SeerrRequestCreationError, .duplicate)
        }
        XCTAssertNoThrow(try client().validateRequestResponse(status: 201, data: Data()))
    }

    private func seriesFixture() throws -> SeerrTitle {
        try decode(SeerrTitle.self, """
        {"id":7,"name":"Series","seasons":[{"seasonNumber":0},{"seasonNumber":1},{"seasonNumber":2},{"seasonNumber":3},{"seasonNumber":4}],
         "mediaInfo":{"status":4,"status4k":4,
         "seasons":[{"seasonNumber":1,"status":5,"status4k":1},{"seasonNumber":2,"status":1,"status4k":5},{"seasonNumber":3,"status":7}],
         "requests":[{"id":1,"status":1,"is4k":false,"seasons":[{"seasonNumber":2}]},
          {"id":2,"status":2,"is4k":true,"seasons":[{"seasonNumber":4}]},
          {"id":3,"status":5,"is4k":false,"seasons":[{"seasonNumber":3}]}]}}
        """)
    }

    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try client().decode(type, data: Data(json.utf8))
    }

    private func client() -> SeerrClient {
        SeerrClient(server: MediaServer(session: ServerSession(
            baseURL: URL(string: "https://example.test/proxy")!, serverName: "Test", kind: .jellyfin,
            userID: "viewer", userName: "Viewer", token: "fixture-token", deviceID: "phone"
        )))
    }
}
