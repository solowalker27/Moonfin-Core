import SwiftUI
import XCTest
@testable import MoonfinNative

final class NativeThemePixelTests: XCTestCase {
    func testFlutterPixelFlagPersistsAndCommunityChoiceOverridesTheBuiltin() throws {
        let pixel = try theme(with: #""isPixel":true,"#)
        let flat = try theme()
        var library = ThemeStoreLibrary()
        library.install(pixel, apply: true)
        XCTAssertTrue(ThemeStoreLibrary(data: library.data).active?.isPixel == true)
        XCTAssertFalse(flat.isPixel)
        XCTAssertFalse(try theme(with: #""isPixel":false,"#).isPixel)
        XCTAssertFalse(try theme(with: #""isPixel":null,"#).isPixel)
        XCTAssertTrue(NativePixelArtworkFrame.usesPixel(community: nil, builtIn: .eightBitHero))
        XCTAssertEqual(NativeBuiltInTheme.eightBitHero.cardAppearance?.border?.color.argb, 0xFF566C86)
        XCTAssertEqual(NativeBuiltInTheme.eightBitHero.cardAppearance?.border?.width, 2)
        XCTAssertFalse(NativePixelArtworkFrame.usesPixel(community: nil, builtIn: .glass))
        XCTAssertFalse(NativePixelArtworkFrame.usesPixel(community: flat, builtIn: .eightBitHero))
        XCTAssertTrue(NativePixelArtworkFrame.usesPixel(community: pixel, builtIn: .moonfin))
    }

    func testChamferedArtworkReservesFourPointsForItsShadowAndClampsTinyCorners() {
        let shape = NativePixelArtworkShape()
        let path = shape.path(in: CGRect(x: 0, y: 0, width: 80, height: 50))
        XCTAssertEqual(path.boundingRect, CGRect(x: 0, y: 0, width: 76, height: 46))
        let shadow = NativePixelArtworkShape(shadow: true).path(in: CGRect(x: 0, y: 0, width: 80, height: 50))
        XCTAssertEqual(shadow.boundingRect, CGRect(x: 4, y: 4, width: 76, height: 46))
        XCTAssertFalse(path.contains(CGPoint(x: 1, y: 1)))
        XCTAssertTrue(path.contains(CGPoint(x: 4.5, y: 0.5)))
        XCTAssertFalse(path.contains(CGPoint(x: 79, y: 25)))
        let tiny = shape.path(in: CGRect(x: 0, y: 0, width: 6, height: 6))
        XCTAssertEqual(tiny.boundingRect, CGRect(x: 0, y: 0, width: 2, height: 2))
        XCTAssertTrue(shape.path(in: CGRect(x: 0, y: 0, width: 4, height: 4)).isEmpty)
    }

    @MainActor
    func testPixelArtworkDrawsAHardPhysicalShadowWithoutChangingTheFrame() throws {
        for direction in [LayoutDirection.leftToRight, .rightToLeft] {
            let view = Color.red.frame(width: 80, height: 50)
                .nativeThemeCardFrame(defaultCornerRadius: 13)
                .environment(\.nativeThemeUsesPixel, true)
                .environment(\.layoutDirection, direction)
                .background(.white)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 1
            let image = try XCTUnwrap(renderer.cgImage)
            XCTAssertEqual(image.width, 80)
            XCTAssertEqual(image.height, 50)
            XCTAssertEqual(try pixel(in: image, x: 1, y: 1), [255, 255, 255])
            XCTAssertGreaterThan(try pixel(in: image, x: 73, y: 25)[0], 170)
            let shadow = try pixel(in: image, x: 77, y: 25)
            XCTAssertTrue(shadow.allSatisfy { (55...95).contains($0) }, "\(direction) shadow \(shadow)")
            XCTAssertEqual(try pixel(in: image, x: 79, y: 25), shadow)
        }
    }

    private func pixel(in image: CGImage, x: Int, y: Int) throws -> [UInt8] {
        let cropped = try XCTUnwrap(image.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)))
        var rgba = [UInt8](repeating: 0, count: 4)
        let drew = rgba.withUnsafeMutableBytes { bytes in
            guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let context = CGContext(data: bytes.baseAddress, width: 1, height: 1, bitsPerComponent: 8,
                                          bytesPerRow: 4, space: space,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(cropped, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            return true
        }
        XCTAssertTrue(drew)
        return Array(rgba.prefix(3))
    }

    private func theme(with field: String = "") throws -> CommunityTheme {
        try JSONDecoder().decode(CommunityTheme.self, from: Data("""
        {"schemaVersion":1,"id":"pixel_sample","displayName":"Pixel Sample",\(field)
         "colors":{"background":"#FFF9F1","surface":"#F8E5C0","accent":"#9E1257"}}
        """.utf8))
    }
}
