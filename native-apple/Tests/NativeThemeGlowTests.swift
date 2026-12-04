import SwiftUI
import XCTest
@testable import MoonfinNative

final class NativeThemeGlowTests: XCTestCase {
    func testFlutterShadowListPreservesARGBOffsetsAndDefaultsAcrossSavedThemeReload() throws {
        let configured = try theme(with: #"""
        "textGlow":[{"color":"#6600E5FF","blurRadius":8,"offsetX":-3,"offsetY":2.5},{"color":"#abc"}],
        """#)
        XCTAssertEqual(configured.textGlow.map(\.color.argb), [0x6600E5FF, 0xFFAABBCC])
        XCTAssertEqual(configured.textGlow.map(\.blurRadius), [8, 0])
        XCTAssertEqual(configured.textGlow.map(\.offsetX), [-3, 0])
        XCTAssertEqual(configured.textGlow.map(\.offsetY), [2.5, 0])
        var saved = ThemeStoreLibrary()
        saved.install(configured, apply: true)
        XCTAssertEqual(ThemeStoreLibrary(data: saved.data).active?.textGlow, configured.textGlow)
        XCTAssertEqual(try theme().textGlow, [])
        XCTAssertEqual(try theme(with: #""textGlow":null,"#).textGlow, [])
    }

    func testFlutterShadowLimitsRejectMalformedColorRadiusAndLayerCount() throws {
        let accepted = Array(repeating: ##"{"color":"#ABCDEF","blurRadius":64}"##, count: 8).joined(separator: ",")
        XCTAssertEqual(try theme(with: ##""textGlow":[\##(accepted)],"##).textGlow.count, 8)
        let rejected = [##""textGlow":true,"##,
                        ##""textGlow":[{"color":"#xyy"}],"##,
                        ##""textGlow":[{"color":"#4AF","blurRadius":65}],"##,
                        ##""textGlow":[{"color":"#4AF","blurRadius":-1}],"##,
                        ##""textGlow":[\##(accepted),{"color":"#4AF"}],"##]
        for entry in rejected { XCTAssertThrowsError(try theme(with: entry), entry) }
    }

    func testContrastPreferenceAndInactiveLyricSuppressDecorativeShadows() throws {
        let glow = try theme(with: ##""textGlow":[{"color":"#44FFFF","blurRadius":8}],"##).textGlow
        XCTAssertEqual(NativeThemeGlowRenderer.visibleShadows(glow, active: true, contrast: .standard), glow)
        XCTAssertTrue(NativeThemeGlowRenderer.visibleShadows(glow, active: true, contrast: .increased).isEmpty)
        XCTAssertTrue(NativeThemeGlowRenderer.visibleShadows(glow, active: false, contrast: .standard).isEmpty)
    }

    private func theme(with field: String = "") throws -> CommunityTheme {
        try JSONDecoder().decode(CommunityTheme.self, from: Data("""
        {"schemaVersion":1,"id":"glow_sample","displayName":"Glow Sample",\(field)
         "colors":{"background":"#282A36","surface":"#21222C","accent":"#FFBA71"}}
        """.utf8))
    }
}
