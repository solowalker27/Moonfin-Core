import SwiftUI
import UIKit
import XCTest
@testable import MoonfinNative

final class NativeThemeTypographyTests: XCTestCase {
    func testFlutterFontNamePersistsWithSavedThemeAndDoesNotRequireAFontToDecode() throws {
        let supported = try theme(fontField: #""fontFamily":"  NeonPulseDisplay  ","#)
        XCTAssertEqual(supported.fontFamily, "NeonPulseDisplay")
        XCTAssertEqual(supported.nativeFontFamily, .neonPulseDisplay)
        var library = ThemeStoreLibrary()
        library.install(supported, apply: true)
        XCTAssertEqual(ThemeStoreLibrary(data: library.data).active?.nativeFontFamily, .neonPulseDisplay)

        let unseen = try theme(fontField: #""fontFamily":"Future Typeface","#)
        XCTAssertEqual(unseen.fontFamily, "Future Typeface")
        XCTAssertNil(unseen.nativeFontFamily)
        XCTAssertNil(try theme(fontField: #""fontFamily":42,"#).fontFamily)
        XCTAssertNil(try theme(fontField: #""fontFamily":"  ","#).fontFamily)
        XCTAssertNil(try theme().fontFamily)
    }

    func testEveryFlutterFontFamilyUsesRegisteredPostScriptFaces() throws {
        let expected: [(NativeCommunityThemeFont, String, String)] = [
            (.roboto, "Roboto-Regular", "Roboto-Bold"),
            (.neonPulseDisplay, "Orbitron-Regular", "Orbitron-Bold"),
            (.neonPulseBody, "Rajdhani-Regular", "Rajdhani-Bold"),
            (.notoSans, "NotoSans-Regular", "NotoSans-Regular"),
            (.eightBitHero, "PressStart2P-Regular", "PressStart2P-Regular"),
            (.literata, "Literata-Regular", "Literata-SemiBold"),
            (.jersey10, "Jersey10-Regular", "Jersey10-Regular"),
        ]
        XCTAssertEqual(expected.map(\.0), NativeCommunityThemeFont.allCases)
        for (family, regular, bold) in expected {
            XCTAssertEqual(family.postScriptName(weight: .regular), regular)
            XCTAssertEqual(family.postScriptName(weight: .bold), bold)
            XCTAssertEqual(try XCTUnwrap(UIFont(name: regular, size: 17)).fontName, regular)
            XCTAssertEqual(try XCTUnwrap(UIFont(name: bold, size: 17)).fontName, bold)
        }
        XCTAssertEqual(NativeCommunityThemeFont.roboto.postScriptName(weight: .medium), "Roboto-Medium")
        XCTAssertNotNil(UIFont(name: "Roboto-Medium", size: 17))
    }

    @MainActor
    func testInstalledFontChangesLiveTextAndPreviewScalesWithDynamicType() throws {
        let pixel = try theme(fontField: #""fontFamily":"EightBitHero","#)
        let fallback = try theme(fontField: #""fontFamily":"UnavailableFamily","#)
        func measureLiveText(theme: CommunityTheme?) -> CGSize {
            measure(Text("iiiiiiii").nativeThemeFont(.title2, weight: .bold).fixedSize()
                .modifier(NativeThemeStyle(builtInTheme: .moonfin, communityTheme: theme))
                .dynamicTypeSize(.large))
        }

        XCTAssertGreaterThan(measureLiveText(theme: pixel).width, measureLiveText(theme: nil).width * 1.4)
        XCTAssertEqual(measureLiveText(theme: fallback), measureLiveText(theme: nil))
        let small = measure(ThemeTypographyPreview(theme: pixel).dynamicTypeSize(.large))
        let accessible = measure(ThemeTypographyPreview(theme: pixel).dynamicTypeSize(.accessibility3))
        XCTAssertGreaterThan(accessible.height, small.height * 1.35)
    }

    @MainActor
    private func measure<V: View>(_ view: V) -> CGSize {
        UIHostingController(rootView: view).sizeThatFits(in: CGSize(width: 300, height: 1000))
    }

    private func theme(fontField: String = "") throws -> CommunityTheme {
        try JSONDecoder().decode(CommunityTheme.self, from: Data("""
        {"schemaVersion":1,"id":"type_sample","displayName":"Type Sample",
         \(fontField)"colors":{"background":"#282A36","surface":"#21222C","accent":"#141527"}}
        """.utf8))
    }
}
