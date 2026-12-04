import SwiftUI
import XCTest
@testable import MoonfinNative

final class NativeThemeCardTests: XCTestCase {
    func testFlutterCardFramingKeepsARGBAndFourPhysicalCornersAcrossSaveAndReload() throws {
        let theme = try theme(with: ##"""
        {"cardBorder":{"color":"#99FF00FF","width":2.5},
         "cardRadius":{"topLeft":0,"topRight":18,"bottomLeft":5},"focusBorder":{"width":3}}
        """##)
        let card = try XCTUnwrap(theme.cardAppearance)
        XCTAssertEqual(card.border?.color.argb, 0x99FF00FF)
        XCTAssertEqual(card.border?.width, 2.5)
        XCTAssertEqual(card.radius?.topLeft, 0)
        XCTAssertEqual(card.radius?.topRight, 18)
        XCTAssertEqual(card.radius?.bottomLeft, 5)
        XCTAssertEqual(card.radius?.bottomRight, 0)

        var library = ThemeStoreLibrary()
        library.install(theme, apply: true)
        XCTAssertEqual(ThemeStoreLibrary(data: library.data).active?.cardAppearance, card)
    }

    func testAbsentCardTokensAndTransparentStrokeCanKeepTheDefaultCard() throws {
        XCTAssertNil(try theme().cardAppearance)
        let focusedOnly = try theme(with: #"{"focusGlow":[]}"#)
        XCTAssertFalse(focusedOnly.cardAppearance?.hasFrame == true)
        let clear = try theme(with: ##"{"cardBorder":{"color":"#00FF00FF"}}"##)
        XCTAssertEqual(clear.cardAppearance?.border?.width, 1)
        XCTAssertFalse(clear.cardAppearance?.hasFrame == true)
        XCTAssertEqual(try theme(with: #"{"cardRadius":0}"#).cardAppearance?.radius?.bottomRight, 0)
        XCTAssertTrue(try theme(with: #"{"cardRadius":0}"#).cardAppearance?.hasFrame == true)
        for malformed in [#"{"cardRadius":-1}"#, #"{"cardRadius":{"bottomLeft":-1}}"#,
                          #"{"cardRadius":10000}"#, #"{"cardBorder":{"width":17}}"#] {
            XCTAssertThrowsError(try theme(with: malformed), malformed)
        }
    }

    @MainActor
    func testNativeClippingUsesPhysicalCornersInBothReadingDirections() throws {
        let configured = try theme(with: #"{"cardRadius":{"topRight":20,"bottomRight":20}}"#)
        for direction in [LayoutDirection.leftToRight, .rightToLeft] {
            let view = Color.red.frame(width: 60, height: 50)
                .nativeThemeCardFrame(defaultCornerRadius: 13)
                .environment(\.nativeThemeCardAppearance, configured.cardAppearance)
                .environment(\.layoutDirection, direction)
                .background(.black)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 1
            let rendered = try XCTUnwrap(renderer.cgImage)
            XCTAssertTrue(try redPixel(in: rendered, x: 1), "\(direction)")
            XCTAssertFalse(try redPixel(in: rendered, x: 58), "\(direction)")
        }
    }

    private func redPixel(in image: CGImage, x: Int) throws -> Bool {
        let pixel = try XCTUnwrap(image.cropping(to: CGRect(x: x, y: 1, width: 1, height: 1)))
        var rgba = [UInt8](repeating: 0, count: 4)
        let drew = rgba.withUnsafeMutableBytes { bytes in
            guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let context = CGContext(data: bytes.baseAddress, width: 1, height: 1, bitsPerComponent: 8,
                                          bytesPerRow: 4, space: space,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            return true
        }
        XCTAssertTrue(drew)
        return rgba[0] > 150
    }

    private func theme(with borders: String? = nil) throws -> CommunityTheme {
        let field = borders.map { "\"borders\":\($0)," } ?? ""
        return try JSONDecoder().decode(CommunityTheme.self, from: Data("""
        {"schemaVersion":1,"id":"frame_sample","displayName":"Frame Sample",\(field)
         "colors":{"background":"#282A36","surface":"#21222C","accent":"#FFBA71"}}
        """.utf8))
    }
}
