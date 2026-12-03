import Foundation
import XCTest
@testable import MoonfinNative

final class HomeLayoutTests: XCTestCase {
    private let defaults = ["builtin:resume", "builtin:latest", "library:movies", "library:shows"]

    // lib/preference/home_section_config.dart
    func testNewRowsAppendAfterSavedOrderAndKeepTheirDefaultVisibility() {
        var layout = HomeLayout()
        layout.setEnabled(false, row: "builtin:resume", accountID: "owner")
        layout.move(row: "library:movies", aheadOf: "builtin:resume", defaults: defaults, accountID: "owner")
        let saved = HomeLayout(data: layout.data)
        let rows = saved.rows(defaults: defaults + ["library:music"], accountID: "owner")
        XCTAssertEqual(rows, ["library:movies", "builtin:resume", "builtin:latest", "library:shows", "library:music"])
        XCTAssertEqual(saved.enabledRows(defaults: rows, accountID: "owner"),
                       ["library:movies", "builtin:latest", "library:shows", "library:music"])
    }

    func testUnavailableRowsRetainPositionsAndSettingsAcrossAccounts() {
        var layout = HomeLayout()
        layout.setEnabled(false, row: "library:movies", accountID: "owner")
        layout.move(row: "library:movies", aheadOf: "builtin:resume", defaults: defaults, accountID: "owner")
        let available = defaults.filter { $0 != "library:movies" }
        layout.move(row: "library:shows", aheadOf: "builtin:latest", defaults: available, accountID: "owner")
        XCTAssertEqual(layout.rows(defaults: defaults, accountID: "owner").first, "library:movies")
        XCTAssertEqual(layout.enabledRows(defaults: defaults, accountID: "guest"), defaults)
        XCTAssertEqual(layout.rows(defaults: defaults, accountID: "guest"), defaults)
    }

    // test/ui/screens/home/row_see_all_test.dart
    func testPinnedLibraryUsesStableIdentityDespiteRenamingAndCanBeRemoved() {
        var layout = HomeLayout()
        layout.setPinned(true, libraryID: "library-42", accountID: "owner")
        let renamed = MediaItem(id: "library-42", name: "Renamed", type: "CollectionFolder")
        let next = MediaItem(id: "library-51", name: "Original Name", type: "CollectionFolder")
        XCTAssertEqual(HomeLayout(data: layout.data).pinned(in: [renamed, next], accountID: "owner"), [renamed])
        XCTAssertTrue(layout.pinned(in: [renamed, next], accountID: "guest").isEmpty)
        layout.setPinned(false, libraryID: renamed.id, accountID: "owner")
        XCTAssertTrue(layout.pinned(in: [renamed, next], accountID: "owner").isEmpty)
    }

    func testInvalidSavedStateFallsBackAndResetRestoresTheAccountOnly() {
        var layout = HomeLayout(data: Data("invalid".utf8))
        XCTAssertEqual(layout.enabledRows(defaults: defaults, accountID: "owner"), defaults)
        layout.setEnabled(false, row: "builtin:latest", accountID: "owner")
        layout.setEnabled(false, row: "builtin:resume", accountID: "guest")
        layout.reset(accountID: "owner")
        XCTAssertEqual(layout.enabledRows(defaults: defaults, accountID: "owner"), defaults)
        XCTAssertEqual(layout.enabledRows(defaults: defaults, accountID: "guest"), Array(defaults.dropFirst()))
    }
}
