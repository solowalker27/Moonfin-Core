import SwiftUI
import XCTest
@testable import MoonfinNative

final class NativeThemeGlassTests: XCTestCase {
    func testGlassFlagPersistsWithCommunityThemeAndDefaultsOff() throws {
        let glass = try theme(background: "#090C18", field: #""isGlass":true,"#)
        var library = ThemeStoreLibrary()
        library.install(glass, apply: true)
        XCTAssertTrue(ThemeStoreLibrary(data: library.data).active?.isGlass == true)
        XCTAssertFalse(try theme(background: "#090C18").isGlass)
        XCTAssertFalse(try theme(background: "#090C18", field: #""isGlass":false,"#).isGlass)
        XCTAssertFalse(try theme(background: "#090C18", field: #""isGlass":null,"#).isGlass)
    }

    func testIncreaseContrastRetainsSolidThemeCanvasAndBuiltinGlassDefault() throws {
        XCTAssertTrue(NativeThemeBackdrop.showsBloom(isGlass: true, contrast: .standard))
        XCTAssertFalse(NativeThemeBackdrop.showsBloom(isGlass: true, contrast: .increased))
        XCTAssertFalse(NativeThemeBackdrop.showsBloom(isGlass: false, contrast: .standard))
        XCTAssertTrue(NativeThemeBackdrop.usesGlass(community: nil, builtIn: .glass))
        XCTAssertFalse(NativeThemeBackdrop.usesGlass(community: nil, builtIn: .moonfin))
        let flat = try theme(background: "#090C18")
        XCTAssertFalse(NativeThemeBackdrop.usesGlass(community: flat, builtIn: .glass))
    }

    @MainActor
    func testStaticBloomPaintsDirectionalColorAndKeepsLightAndDarkTextReadable() throws {
        for dark in [true, false] {
            let background = dark ? "#090C18" : "#EFF0FF"
            let theme = try theme(background: background, field: #""isGlass":true,"#)
            let view = NativeThemeBackdrop(palette: theme.colors, isGlass: theme.isGlass)
                .frame(width: 240, height: 170)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 1
            let image = try XCTUnwrap(renderer.cgImage)
            let topLeft = try sample(in: image, x: 16, y: 16)
            let topRight = try sample(in: image, x: 224, y: 16)
            let bottomLeft = try sample(in: image, x: 16, y: 154)
            let bottomRight = try sample(in: image, x: 224, y: 154)
            let center = try sample(in: image, x: 120, y: 85)
            XCTAssertGreaterThan((topRight.blue - topRight.red) - (topLeft.blue - topLeft.red), 0.025)
            let foreground = try XCTUnwrap(ThemeColor(hex: dark ? "#FFFFFF" : "#000000"))
            for color in [topLeft, topRight, center, bottomLeft, bottomRight] {
                XCTAssertGreaterThanOrEqual(color.contrast(with: foreground), 4.5)
            }
        }
    }

    private func sample(in image: CGImage, x: Int, y: Int) throws -> ThemeColor {
        let pixel = try XCTUnwrap(image.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)))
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
        XCTAssertEqual(rgba[3], 255)
        return try XCTUnwrap(ThemeColor(hex: String(format: "#%02X%02X%02X", rgba[0], rgba[1], rgba[2])))
    }

    private func theme(background: String, field: String = "") throws -> CommunityTheme {
        try JSONDecoder().decode(CommunityTheme.self, from: Data("""
        {"schemaVersion":1,"id":"glass_sample","displayName":"Glass Sample",\(field)
         "colors":{"background":"\(background)","surface":"\(background)","accent":"#E0B7A1"}}
        """.utf8))
    }
}
