import XCTest
@testable import MoonfinNative

final class NativeBuiltInThemeTests: XCTestCase {
    func testSetupUsesTheFourFlutterBuiltInIDs() {
        XCTAssertEqual(NativeBuiltInTheme.allCases.map(\.rawValue), ["moonfin", "neon_pulse", "glass", "8bit_hero"])
        for theme in NativeBuiltInTheme.allCases {
            XCTAssertFalse(CommunityThemeEntry.isCommunityID(theme.rawValue))
        }
    }

    func testEachStyledPresetHasDistinctAccessibleColorsInBothAppearances() throws {
        XCTAssertNil(NativeBuiltInTheme.moonfin.palette(isDark: false))
        XCTAssertNil(NativeBuiltInTheme.moonfin.palette(isDark: true))
        for isDark in [false, true] {
            let palettes = try NativeBuiltInTheme.allCases.dropFirst().map { try XCTUnwrap($0.palette(isDark: isDark)) }
            XCTAssertEqual(Set(palettes.map(\.accent.argb)).count, 3)
            for palette in palettes {
                XCTAssertEqual(palette.usesDarkAppearance, isDark)
                XCTAssertGreaterThan(palette.nativeTint.contrast(with: palette.nativeBackground), 4.5)
            }
        }
    }

    func testChoosingABuiltInThemePersistsWithoutRemovingTheSavedThemeOrChangingAppearance() throws {
        let suite = "MoonfinNativeSetupThemes-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let installed = try JSONDecoder().decode(CommunityTheme.self, from: Data("""
            {"id":"fixture-iris","displayName":"Iris","colors":{"background":"#183046","surface":"#152536","accent":"#EFDDFF"}}
            """.utf8))
        var library = ThemeStoreLibrary()
        library.install(installed, apply: true)
        defaults.set(library.data, forKey: ThemeStoreLibrary.storageKey)
        defaults.set("Dark", forKey: "appearance")

        NativeBuiltInTheme.neonPulse.apply(to: defaults)

        XCTAssertEqual(defaults.string(forKey: NativeBuiltInTheme.storageKey), "neon_pulse")
        XCTAssertEqual(defaults.string(forKey: "appearance"), "Dark")
        let restored = ThemeStoreLibrary(data: try XCTUnwrap(defaults.data(forKey: ThemeStoreLibrary.storageKey)))
        XCTAssertNil(restored.active)
        XCTAssertEqual(restored.themes, [installed])
    }
}
