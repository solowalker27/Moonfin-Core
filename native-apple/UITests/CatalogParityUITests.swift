import XCTest

#if os(iOS)
final class CatalogParityUITests: XCTestCase {
    override func setUp() {
        super.setUp()
        continueAfterFailure = false
    }

    // test/ui/screens/browse/book_genres_screen_test.dart
    func testLibraryGenreShowsOnlyMatchingTitlesAndOpensTheSelection() {
        let app = launchDemo()
        destination("Libraries", in: app).tap()
        element("catalog.library.movies", in: app).tap()
        let genres = element("catalog.genres", in: app)
        XCTAssertTrue(genres.waitForExistence(timeout: 10))
        genres.tap()
        let mystery = element("genre.Mystery", in: app)
        XCTAssertTrue(mystery.waitForExistence(timeout: 10))
        mystery.tap()
        let movie = app.buttons["catalog.item.silent-coast"]
        XCTAssertTrue(movie.waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["catalog.item.last-observatory"].exists)
        movie.tap()
        XCTAssertTrue(element("detail.play", in: app).waitForExistence(timeout: 10))
    }

    // test/ui/screens/home/row_see_all_test.dart
    func testPinnedLibraryOpensItsLibraryAndCanBeUnpinned() {
        let app = launchDemo()
        destination("Libraries", in: app).tap()
        let movies = element("catalog.library.movies", in: app)
        XCTAssertTrue(movies.waitForExistence(timeout: 10))
        movies.press(forDuration: 1)
        let toggle = app.buttons["Pin to Home"]
        if !toggle.exists {
            app.buttons["Unpin from Home"].tap()
            movies.press(forDuration: 1)
        }
        toggle.tap()
        destination("Home", in: app).tap()
        let pin = app.buttons["home.pinned.movies"]
        XCTAssertTrue(pin.waitForExistence(timeout: 10))
        pin.tap()
        XCTAssertTrue(app.buttons["catalog.item.silent-coast"].waitForExistence(timeout: 10))
        destination("Libraries", in: app).tap()
        movies.press(forDuration: 1)
        app.buttons["Unpin from Home"].tap()
    }

    func testLibraryListViewPersistsOnRelaunchWithoutChangingOtherLibraries() {
        var app = launchDemo()
        destination("Libraries", in: app).tap()
        element("catalog.library.movies", in: app).tap()
        selectLayout("List", in: app)
        assertRowWidth(for: "catalog.item.silent-coast", isList: true, in: app)

        app.terminate()
        app = launchDemo()
        destination("Libraries", in: app).tap()
        element("catalog.library.shows", in: app).tap()
        assertRowWidth(for: "catalog.item.harbor-lights", isList: false, in: app)
        app.navigationBars.buttons.firstMatch.tap()
        element("catalog.library.movies", in: app).tap()
        assertRowWidth(for: "catalog.item.silent-coast", isList: true, in: app)
        selectLayout("Grid", in: app)
    }

    private func assertRowWidth(for identifier: String, isList: Bool, in app: XCUIApplication) {
        let row = app.buttons[identifier]
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        let threshold = app.frame.width * 0.75
        let layout = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            isList ? row.frame.width > threshold : row.frame.width < threshold
        }, object: row)
        XCTAssertEqual(XCTWaiter.wait(for: [layout], timeout: 10), .completed)
    }

    private func selectLayout(_ layout: String, in app: XCUIApplication) {
        let options = element("catalog.view-options", in: app)
        XCTAssertTrue(options.waitForExistence(timeout: 10))
        options.tap()
        let choice = app.buttons[layout].firstMatch
        if !choice.exists {
            app.buttons["View As"].firstMatch.tap()
        }
        XCTAssertTrue(choice.waitForExistence(timeout: 10))
        choice.tap()
    }

    private func launchDemo() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--demo"]
        app.launch()
        return app
    }

    private func destination(_ title: String, in app: XCUIApplication) -> XCUIElement {
        let tab = app.tabBars.buttons[title]
        return tab.exists ? tab : app.buttons[title].firstMatch
    }

    private func element(_ id: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }
}
#endif
