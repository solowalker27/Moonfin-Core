import XCTest

#if os(iOS)
final class NativeLocalizationUITests: XCTestCase {
    @MainActor
    func testSpanishUsesLocalizedNativeTabBar() {
        let app = XCUIApplication()
        app.launchArguments = ["--demo", "-AppleLanguages", "(es)", "-AppleLocale", "es_ES"]
        app.launch()

        let home = app.tabBars.buttons["Inicio"]
        XCTAssertTrue(home.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertTrue(app.tabBars.buttons["Bibliotecas"].exists)
        let settings = app.tabBars.buttons["Ajustes"]
        XCTAssertTrue(settings.exists)
        settings.tap()
        XCTAssertTrue(app.navigationBars["Ajustes"].waitForExistence(timeout: 10))
    }
}
#endif
