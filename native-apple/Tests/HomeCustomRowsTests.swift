import Foundation
import XCTest
@testable import MoonfinNative

final class HomeCustomRowsTests: XCTestCase {
    // Ports the collection, genre, and playlist configurations from Flutter Edit Home.
    func testSavingTheSameSourceKeepsAStableRowAndItsOrderAfterRenaming() {
        let playlist = HomeCustomRow(source: .playlist("list"), title: "Evening Playlist")
        let renamed = HomeCustomRow(source: .playlist("list"), title: "Weekend Playlist")
        let collection = HomeCustomRow(source: .collection("list"), title: "Movie Collection")
        var layout = HomeLayout()
        layout.saveCustomRow(playlist, accountID: "viewer")
        layout.saveCustomRow(collection, accountID: "viewer")
        layout.move(row: collection.id, aheadOf: playlist.id, defaults: [playlist.id, collection.id], accountID: "viewer")
        layout.saveCustomRow(renamed, accountID: "viewer")

        let restored = HomeLayout(data: layout.data)
        XCTAssertEqual(playlist.id, renamed.id)
        XCTAssertNotEqual(playlist.id, collection.id)
        XCTAssertEqual(restored.customRows(accountID: "viewer").map(\.title), ["Weekend Playlist", "Movie Collection"])
        XCTAssertEqual(restored.rows(defaults: [playlist.id, collection.id], accountID: "viewer"), [collection.id, playlist.id])
        XCTAssertTrue(restored.customRows(accountID: "other-viewer").isEmpty)
    }

    func testPerLibraryGenreIDsStaySeparateAndRemovingARowClearsItsVisibilitySetting() {
        let genres = ["first-library", "second-library"].map {
            HomeCustomRow(source: .genre(libraryID: $0, genreID: "drama", scope: .movies), title: "Drama")
        }
        XCTAssertNotEqual(genres[0].id, genres[1].id)
        var layout = HomeLayout()
        for genre in genres { layout.saveCustomRow(genre, accountID: "viewer") }
        layout.setEnabled(false, row: genres[0].id, accountID: "viewer")
        XCTAssertEqual(layout.enabledRows(defaults: genres.map(\.id), accountID: "viewer"), [genres[1].id])
        layout.removeCustomRow(genres[0].id, accountID: "viewer")
        layout.saveCustomRow(genres[0], accountID: "viewer")
        XCTAssertEqual(layout.enabledRows(defaults: genres.map(\.id), accountID: "viewer"), genres.map(\.id))
    }

    func testShelfPreviewPreservesSourceOrderAndBoundsUniqueTitles() {
        let items = ["b", "a", "b", "c", "d"].map { id in
            MediaItem(id: id, name: id, type: "Movie")
        }
        XCTAssertEqual(HomeCustomRow.preview(items, limit: 3).map(\.id), ["b", "a", "c"])
    }
}
