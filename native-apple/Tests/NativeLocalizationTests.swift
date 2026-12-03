import Foundation
import XCTest

final class NativeLocalizationTests: XCTestCase {
    func testPrimaryNavigationUsesExistingMoonfinTranslations() throws {
        for (locale, home, settings) in [("es", "Inicio", "Ajustes"), ("fr", "Accueil", "Paramètres"),
                                         ("de", "Startseite", "Einstellungen"), ("ja", "ホーム", "設定")] {
            let translated = try localization(locale)
            XCTAssertEqual(translated.localizedString(forKey: "Home", value: nil, table: nil), home)
            XCTAssertEqual(translated.localizedString(forKey: "Settings", value: nil, table: nil), settings)
        }
    }

    func testEnglishAndUntranslatedRuntimeTextRetainTheirOriginalValue() throws {
        let spanish = try localization("es")
        XCTAssertEqual(spanish.localizedString(forKey: "moonfin fixture title", value: nil, table: nil), "moonfin fixture title")
        XCTAssertTrue(Bundle.main.localizations.contains("en"))
    }

    private func localization(_ language: String) throws -> Bundle {
        let path = try XCTUnwrap(Bundle.main.path(forResource: language, ofType: "lproj"))
        return try XCTUnwrap(Bundle(path: path))
    }
}
