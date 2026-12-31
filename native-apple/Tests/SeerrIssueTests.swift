import Foundation
import XCTest
@testable import MoonfinNative

final class SeerrIssueTests: XCTestCase {
    // test/data/viewmodels/seerr_issue_filter_test.dart
    func testIssuesAlwaysSendAnExplicitFilterAndLetTheServerScopeOwnership() throws {
        for filter in SeerrIssueFilter.allCases {
            let request = try client.request(.issues(filter: filter, offset: 40))
            XCTAssertEqual(request.url?.path, "/moonbox/Moonfin/Seerr/Api/issue")
            XCTAssertEqual(request.httpMethod, "GET")
            let url = try XCTUnwrap(request.url)
            let parts = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
            let query = Dictionary(uniqueKeysWithValues: parts.queryItems?.map { ($0.name, $0.value) } ?? [])
            XCTAssertEqual(query, ["filter": filter.rawValue, "skip": "40", "take": "20"])
            XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.contains("server-token") == true)
        }
    }

    func testIssueDetailsRepliesAndStatusUseSeerrRoutes() throws {
        XCTAssertEqual(try client.request(.issueUser).url?.path, "/moonbox/Moonfin/Seerr/Api/auth/me")
        XCTAssertEqual(try client.request(.issueCounts).url?.lastPathComponent, "count")
        XCTAssertEqual(try client.request(.issue(id: 23)).url?.path, "/moonbox/Moonfin/Seerr/Api/issue/23")

        let comment = try client.request(.comment(issueID: 23, message: "  I can reproduce it.\n"))
        XCTAssertEqual(comment.url?.path, "/moonbox/Moonfin/Seerr/Api/issue/23/comment")
        XCTAssertEqual(comment.httpMethod, "POST")
        XCTAssertEqual(try payload(comment)["message"] as? String, "I can reproduce it.")

        let resolved = try client.request(.issueStatus(issueID: 23, status: .resolved))
        let reopened = try client.request(.issueStatus(issueID: 23, status: .open))
        XCTAssertEqual(resolved.url?.path, "/moonbox/Moonfin/Seerr/Api/issue/23/resolved")
        XCTAssertEqual(reopened.url?.path, "/moonbox/Moonfin/Seerr/Api/issue/23/open")
        XCTAssertEqual(resolved.httpMethod, "POST")
        XCTAssertEqual(try client.request(.deleteIssue(id: 23)).httpMethod, "DELETE")
        XCTAssertThrowsError(try client.request(.comment(issueID: 23, message: " \n")))
        XCTAssertThrowsError(try client.request(.issue(id: 0)))
    }

    func testReportsUseSeerrMediaIdentityAndNormalizeTheEpisodeScope() throws {
        let film = try client.request(.reportIssue(SeerrIssueReport(mediaID: 7, kind: .movie, category: .video,
                                                                  message: "  Bad picture ", season: 2, episode: 3)))
        let filmBody = try payload(film)
        XCTAssertEqual(film.url?.path, "/moonbox/Moonfin/Seerr/Api/issue")
        XCTAssertEqual(filmBody["mediaId"] as? Int, 7)
        XCTAssertEqual(filmBody["issueType"] as? Int, 1)
        XCTAssertEqual(filmBody["message"] as? String, "Bad picture")
        XCTAssertEqual(filmBody["problemSeason"] as? Int, 0)
        XCTAssertEqual(filmBody["problemEpisode"] as? Int, 0)

        let episode = try client.request(.reportIssue(SeerrIssueReport(mediaID: 19, kind: .tv, category: .subtitles,
                                                                     message: "Wrong captions", season: 2, episode: 3)))
        let episodeBody = try payload(episode)
        XCTAssertEqual(episodeBody["issueType"] as? Int, 3)
        XCTAssertEqual(episodeBody["problemSeason"] as? Int, 2)
        XCTAssertEqual(episodeBody["problemEpisode"] as? Int, 3)

        let series = try client.request(.reportIssue(SeerrIssueReport(mediaID: 19, kind: .tv, category: .audio,
                                                                    message: "Quiet volume", season: 0, episode: 3)))
        XCTAssertEqual(try payload(series)["problemEpisode"] as? Int, 0)
    }

    #if os(iOS)
    func testLocalJellyfinReportKeepsExactTypedTitlePartAndOwnedSeerrReceipt() throws {
        let movie = try fixture(MediaItem.self, #"{"Id":"movie","Name":"Harbor Film","Type":"Movie","ProviderIds":{"Tmdb":"84"}}"#)
        let series = try fixture(MediaItem.self, #"{"Id":"series","Name":"Harbor Series","Type":"Series","ProviderIds":{"Tmdb":"85"}}"#)
        let season = try fixture(MediaItem.self, #"{"Id":"season","Name":"Harbor Season","Type":"Season","SeriesId":"series","IndexNumber":2}"#)
        let otherSeason = try fixture(MediaItem.self, #"{"Id":"other","Name":"Other Season","Type":"Season","SeriesId":"series","IndexNumber":2}"#)
        let episode = try fixture(MediaItem.self, #"{"Id":"episode","Name":"Harbor Episode","Type":"Episode","SeriesId":"series","SeasonId":"season","ParentIndexNumber":2,"IndexNumber":3}"#)
        let invalidPart = try fixture(MediaItem.self, #"{"Id":"ep0","Name":"Unknown Episode","Type":"Episode","SeriesId":"series","SeasonId":"season","ParentIndexNumber":0,"IndexNumber":3}"#)
        let film = try XCTUnwrap(JellyfinLocalSeerrIssueIdentity(item: movie))
        let show = try XCTUnwrap(JellyfinLocalSeerrIssueIdentity(item: series))
        let seasonTarget = try XCTUnwrap(JellyfinLocalSeerrIssueIdentity(item: season, series: series))
        let episodeTarget = try XCTUnwrap(JellyfinLocalSeerrIssueIdentity(item: episode, series: series, season: season))
        XCTAssertEqual([film.tmdbID, show.tmdbID, seasonTarget.tmdbID, episodeTarget.tmdbID], [84, 85, 85, 85])
        XCTAssertEqual([film.kind, show.kind], [.movie, .tv])
        XCTAssertEqual([film.season, film.episode, show.season, show.episode], [0, 0, 0, 0])
        XCTAssertEqual([seasonTarget.season, seasonTarget.episode, episodeTarget.season, episodeTarget.episode], [2, 0, 2, 3])
        XCTAssertEqual(episodeTarget.libraryTitleID, "series")
        XCTAssertNil(JellyfinLocalSeerrIssueIdentity(item: episode, series: series, season: otherSeason))
        XCTAssertNil(JellyfinLocalSeerrIssueIdentity(item: invalidPart, series: series, season: season))
        XCTAssertNil(JellyfinLocalSeerrIssueIdentity(item: season, series: movie))
        XCTAssertNil(JellyfinLocalSeerrIssueIdentity(item: episode))

        let available = try fixture(SeerrTitle.self, #"{"id":85,"mediaType":"tv","name":"Exact Series","mediaInfo":{"id":905,"status":2,"status4k":5,"jellyfinMediaId":"series"}}"#)
        let wrongMedia = try fixture(SeerrTitle.self, #"{"id":85,"mediaType":"tv","name":"Foreign Series","mediaInfo":{"id":905,"status":5,"jellyfinMediaId":"other"}}"#)
        let unavailable = try fixture(SeerrTitle.self, #"{"id":85,"mediaType":"tv","name":"Pending Series","mediaInfo":{"id":905,"status":2}}"#)
        XCTAssertEqual(episodeTarget.issueMediaID(for: available), 905)
        XCTAssertNil(episodeTarget.issueMediaID(for: wrongMedia))
        XCTAssertNil(episodeTarget.issueMediaID(for: unavailable))
        XCTAssertNil(film.issueMediaID(for: available))

        let report = SeerrIssueReport(mediaID: 905, kind: .tv, category: .subtitles,
                                      message: "  Captions drift.  ", season: 2, episode: 3)
        let receipt = try fixture(SeerrIssue.self, """
            {"id":131,"status":1,"media":{"id":905,"mediaType":"tv","tmdbId":85},"createdBy":{"id":31},
             "problemSeason":2,"problemEpisode":3,"issueType":3,"comments":[{"id":71,"message":"Captions drift."}]}
            """)
        XCTAssertTrue(receipt.confirmsLocalReport(report, issueID: 131, userID: 31, tmdbID: 85))
        XCTAssertFalse(receipt.confirmsLocalReport(report, issueID: 132, userID: 31, tmdbID: 85))
        XCTAssertFalse(receipt.confirmsLocalReport(report, issueID: 131, userID: 32, tmdbID: 85))
        XCTAssertFalse(receipt.confirmsLocalReport(report, issueID: 131, userID: 31, tmdbID: 84))
        XCTAssertFalse(receipt.confirmsLocalReport(.init(mediaID: 905, kind: .tv, category: .subtitles,
                                                         message: "Captions drift.", season: 2, episode: 1),
                                                   issueID: 131, userID: 31, tmdbID: 85))
    }
    #endif

    // test/data/services/seerr_permissions_test.dart and SeerrIssuesViewModel ownership checks.
    func testActionsRequirePermissionAndRespectThreadOwnership() throws {
        let thread = try fixture(SeerrIssue.self, """
            {"id":23,"issueType":2,"status":1,"createdBy":{"id":42,"displayName":"Creator"},
            "comments":[{"id":4,"message":"Original"},{"id":5,"message":"Reply"}]}
            """)
        let owner = try fixture(SeerrIssueUser.self, #"{"id":42,"permissions":4194304}"#)
        let viewer = try fixture(SeerrIssueUser.self, #"{"id":42,"permissions":2097152}"#)
        let otherReporter = try fixture(SeerrIssueUser.self, #"{"id":1,"permissions":4194304}"#)
        let administrator = try fixture(SeerrIssueUser.self, #"{"id":8,"permissions":2}"#)
        XCTAssertTrue(owner.canChange(thread))
        XCTAssertFalse(owner.canDelete(thread))
        XCTAssertTrue(viewer.canViewAllIssues)
        XCTAssertFalse(viewer.canChange(thread))
        XCTAssertFalse(otherReporter.canChange(thread))
        XCTAssertFalse(otherReporter.canViewAllIssues)
        XCTAssertTrue(administrator.canDelete(thread))
    }

    func testDecodesIssueThreadsAndStopsPagingAtTheServerCount() throws {
        let payload = Data("""
            {"pageInfo":{"results":21},"results":[{"id":23,"issueType":3,"status":2,"problemSeason":2,"problemEpisode":5,
            "media":{"id":76,"tmdbId":177,"mediaType":"tv","name":"Series"},
            "comments":[{"id":4,"message":"Resolved","user":{"id":42,"username":"Tester"}}]}]}
            """.utf8)
        let wrapped = try JSONSerialization.data(withJSONObject: ["FileContents": payload.base64EncodedString()])
        let page = try client.decode(SeerrIssuePage.self, data: wrapped)
        let issue = try XCTUnwrap(page.results.first)
        XCTAssertEqual(issue.status, .resolved)
        XCTAssertEqual(issue.category, .subtitles)
        XCTAssertEqual(issue.media?.tmdbId, 177)
        XCTAssertEqual(issue.comments.first?.user?.displayTitle, "Tester")
        XCTAssertNil(page.nextOffset(from: 20))
        XCTAssertEqual(page.nextOffset(from: 0), 1)
    }

    private var client: SeerrClient {
        SeerrClient(server: MediaServer(session: ServerSession(
            baseURL: URL(string: "https://example.test/moonbox")!,
            serverName: "Test", kind: .jellyfin, userID: "owner", userName: "Owner",
            token: "server-token", deviceID: "phone"
        )))
    }

    private func fixture<Value: Decodable>(_ type: Value.Type, _ json: String) throws -> Value {
        try client.decode(type, data: Data(json.utf8))
    }

    private func payload(_ request: URLRequest) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
    }
}
