import Foundation
import XCTest
@testable import MoonfinNative

final class ExternalHomeRowTests: XCTestCase {
    func testProviderReferencesNormalizeToTheExactMoonbaseRecipes() throws {
        let list = try ExternalHomeRow.Draft(title: "  My Films  ", kind: .tmdbList,
                                             reference: "https://www.themoviedb.org/list/123?language=fr#top").row()
        XCTAssertEqual(list.title, "My Films")
        XCTAssertEqual(list.chart.source.rawValue, "tmdb")
        XCTAssertEqual(list.chart.type, "user_list")
        XCTAssertEqual(list.chart.params, ["id": "123"])

        let collection = try ExternalHomeRow.Draft(title: "Films", kind: .tmdbCollection,
                                                   reference: "https://themoviedb.org/collection/10-film-series/").row()
        XCTAssertEqual(collection.chart.type, "movie_collection")
        XCTAssertEqual(collection.chart.params, ["id": "10"])

        let diary = try ExternalHomeRow.Draft(title: "Diary", kind: .letterboxdDiary, reference: "WeeknightFan").row()
        XCTAssertEqual(diary.chart.source.rawValue, "letterboxd")
        XCTAssertEqual(diary.chart.type, "user_diary")
        XCTAssertEqual(diary.chart.params, ["user": "weeknightfan"])

        let official = try ExternalHomeRow.Draft(title: "Series", kind: .mdbListURL,
                                                 reference: "https://mdblist.com/lists/official/shows/streaming-charts/?view=6").row()
        XCTAssertEqual(official.chart.source.rawValue, "mdblist")
        XCTAssertEqual(official.chart.type, "list_url")
        XCTAssertEqual(official.chart.params, ["username": "official", "listname": "streaming-charts", "mediatype": "show"])
        XCTAssertEqual(try ExternalHomeRow.Draft(official).row(id: official.id), official)

        let privateList = try ExternalHomeRow.Draft(title: "Private List", kind: .mdbListUser, reference: "my-favorites",
                                                    username: "MoonfinOwner").row()
        XCTAssertEqual(privateList.chart.type, "user_list")
        XCTAssertEqual(privateList.chart.params, ["username": "MoonfinOwner", "listname": "my-favorites"])
    }

    func testInvalidReferencesStayOutOfMoonbaseRequests() {
        let invalid: [ExternalHomeRow.Draft] = [
            .init(title: " ", kind: .tmdbList, reference: "12"),
            .init(title: "List", kind: .tmdbList, reference: "0"),
            .init(title: "List", kind: .tmdbList, reference: "https://www.themoviedb.org.example.test/list/2"),
            .init(title: "List", kind: .tmdbList, reference: "https://www.themoviedb.org/collection/2"),
            .init(title: "Diary", kind: .letterboxdDiary, reference: "jo/rss"),
            .init(title: "List", kind: .mdbListURL, reference: "https://mdblist.com@elsewhere.test/lists/owner/films"),
            .init(title: "List", kind: .mdbListURL, reference: "https://mdblist.com/lists/owner/%2E%2E"),
            .init(title: "List", kind: .mdbListUser, reference: "my-list", username: "a/user")
        ]
        for draft in invalid { XCTAssertThrowsError(try draft.row()) }
    }

    func testValidatedEditKeepsPlacementAndHiddenStateAndDeletionStaysOnThatProfile() throws {
        let account = "jellyfin|https://first.example.test|1"
        let other = "jellyfin|https://first.example.test|2"
        let row = try ExternalHomeRow.Draft(title: "Original", kind: .tmdbList, reference: "4").row()
        var layout = HomeLayout()
        XCTAssertTrue(layout.saveExternalRow(row, replacing: nil, accountID: account))
        XCTAssertTrue(layout.saveExternalRow(row, replacing: nil, accountID: other))
        XCTAssertTrue(layout.isEnabled(row: row.chart.homeRowID, accountID: account))
        layout.setEnabled(false, row: row.chart.homeRowID, accountID: account)
        let defaultRows = [HomeLayout.featured, row.chart.homeRowID]
        layout.move(row: row.chart.homeRowID, aheadOf: HomeLayout.featured, defaults: defaultRows, accountID: account)

        var draft = ExternalHomeRow.Draft(row)
        draft.title = "Edited"
        draft.reference = "18"
        let edited = try draft.row(id: row.id)
        XCTAssertTrue(layout.saveExternalRow(edited, replacing: row, accountID: account))
        XCTAssertEqual(layout.rows(defaults: defaultRows, accountID: account), [row.chart.homeRowID, HomeLayout.featured])
        XCTAssertFalse(layout.isEnabled(row: edited.chart.homeRowID, accountID: account))
        XCTAssertFalse(layout.saveExternalRow(row, replacing: row, accountID: account))
        XCTAssertEqual(HomeLayout(data: layout.data).externalRows(accountID: account), [edited])
        XCTAssertEqual(HomeLayout(data: layout.data).externalRows(accountID: other), [row])

        layout.removeExternalRow(edited.id, accountID: account)
        XCTAssertTrue(layout.externalRows(accountID: account).isEmpty)
        XCTAssertFalse(layout.saveExternalRow(edited, replacing: edited, accountID: account))
        XCTAssertEqual(layout.externalRows(accountID: other), [row])
        XCTAssertEqual(layout.rows(defaults: defaultRows, accountID: account), defaultRows)
    }

    func testUserSortingReadsMoonbaseValuesAndKeepsTiedServerOrder() throws {
        let payload = Data("""
            {"success":true,"items":[
             {"name":"Zebra","type":"Movie","providerIds":{"Tmdb":"1"},"rating":6.1,"popularity":2.0,"userRating":"★★★★"},
             {"name":"Aster","type":"Movie","providerIds":{"Tmdb":"2"},"rating":8.1,"popularity":2.0},
             {"name":"Beryl","type":"Movie","providerIds":{"Tmdb":"3"},"rating":7.1,"popularity":4.0}]}
            """.utf8)
        let entries = try ExternalChartsClient.decode(payload)
        XCTAssertEqual(entries.first?.userRating, "★★★★")
        XCTAssertEqual(ExternalHomeRow.Sort.popularity.apply(to: entries, order: .descending).map(\.title),
                       ["Beryl", "Zebra", "Aster"])
        XCTAssertEqual(ExternalHomeRow.Sort.rating.apply(to: entries, order: .descending).map(\.title),
                       ["Aster", "Beryl", "Zebra"])
        XCTAssertEqual(ExternalHomeRow.Sort.title.apply(to: entries, order: .ascending).map(\.title),
                       ["Aster", "Beryl", "Zebra"])
    }
}
