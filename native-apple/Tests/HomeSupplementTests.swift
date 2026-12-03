import Foundation
import XCTest
@testable import MoonfinNative

final class HomeSupplementTests: XCTestCase {
    // lib/preference/home_section_config.dart
    func testNewOptionalRowsStayHiddenUntilEnabledForTheActiveProfile() {
        let ids = [HomeLayout.resume, HomeSupplement.favoriteMovies.id, HomeSupplement.playlists.id]
        var layout = HomeLayout()
        XCTAssertEqual(layout.enabledRows(defaults: ids, accountID: "right"), [HomeLayout.resume])
        layout.setEnabled(true, row: HomeSupplement.playlists.id, accountID: "right")
        let saved = HomeLayout(data: layout.data)
        XCTAssertEqual(saved.enabledRows(defaults: ids, accountID: "right"), [HomeLayout.resume, HomeSupplement.playlists.id])
        XCTAssertEqual(saved.enabledRows(defaults: ids, accountID: "other"), [HomeLayout.resume])
        layout.setEnabled(false, row: HomeSupplement.playlists.id, accountID: "right")
        XCTAssertEqual(layout.enabledRows(defaults: ids, accountID: "right"), [HomeLayout.resume])
    }

    func testAddingRowsDoesNotDiscardAnExistingHomeLayout() {
        let old = Data(#"{"profile":{"order":["builtin:latest","builtin:resume"],"hidden":["builtin:resume"],"pinned":["library"]}}"#.utf8)
        let saved = HomeLayout(data: old)
        let ids = [HomeLayout.resume, HomeLayout.latest, HomeSupplement.collections.id]
        XCTAssertEqual(saved.rows(defaults: ids, accountID: "profile"), [HomeLayout.latest, HomeLayout.resume, HomeSupplement.collections.id])
        XCTAssertEqual(saved.enabledRows(defaults: ids, accountID: "profile"), [HomeLayout.latest])
        XCTAssertTrue(saved.isPinned(libraryID: "library", accountID: "profile"))
    }

    func testFavoriteSectionRequestsOnlyTheCurrentUsersMatchingType() throws {
        let provider = MediaServer(session: ServerSession(baseURL: URL(string: "https://example.test/proxy")!,
            serverName: "Home", kind: .jellyfin, userID: "account", userName: "User", token: "fixture", deviceID: "device"))
        let request = try HomeSupplement.favoriteMovies.favoriteRequest(server: provider)
        let url = try XCTUnwrap(request.url)
        XCTAssertEqual(url.path, "/proxy/Users/account/Items")
        let values = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        XCTAssertTrue(values.contains(URLQueryItem(name: "IncludeItemTypes", value: "Movie")))
        XCTAssertTrue(values.contains(URLQueryItem(name: "Filters", value: "IsFavorite")))
    }
}
