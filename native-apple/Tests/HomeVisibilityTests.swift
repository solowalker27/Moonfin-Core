import Foundation
import XCTest
@testable import MoonfinNative

final class HomeVisibilityTests: XCTestCase {
    // test/ui/widgets/focus/context_action_hide_resume_test.dart
    func testHiddenSeriesMutesOnlyItsResumeCardAndPreservesProgress() {
        let television = MediaItem(id: "episode-2", name: "E2", type: "Episode", seriesID: "series-1",
                                   userData: .init(positionTicks: 180_000_000, played: false))
        let sister = MediaItem(id: "episode-3", name: "E3", type: "Episode", seriesID: "series-1")
        let movie = MediaItem(id: "episode-2", name: "Same ID, separate item", type: "Movie")
        var visibility = HomeVisibility()
        visibility.hide(television, accountID: "main")
        XCTAssertEqual(visibility.continueWatching([television, sister, movie], accountID: "main"), [movie])
        XCTAssertEqual(visibility.continueWatching([television, sister], accountID: "other"), [television, sister])
        XCTAssertEqual(television.userData?.positionTicks, 180_000_000)
        XCTAssertEqual(television.userData?.played, false)
    }

    func testHiddenTitlesPersistAndRestoreOnlyForTheSelectedAccount() {
        let movie = MediaItem(id: "film-1", name: "Film", type: "Movie")
        var visibility = HomeVisibility()
        visibility.hide(movie, accountID: "main")
        visibility.hide(movie, accountID: "second")
        var reopened = HomeVisibility(data: visibility.data)
        XCTAssertTrue(reopened.hasHidden(accountID: "main"))
        reopened.restore(accountID: "main")
        XCTAssertFalse(reopened.hasHidden(accountID: "main"))
        XCTAssertEqual(reopened.continueWatching([movie], accountID: "main"), [movie])
        XCTAssertTrue(reopened.continueWatching([movie], accountID: "second").isEmpty)
    }
}
