#if os(iOS)
import CoreGraphics
import Foundation
import XCTest
@testable import MoonfinNative

final class PGSSubtitleTests: XCTestCase {
    func testFragmentedObjectProducesExactIndexedPixelsAndFollowsClearAndSeek() throws {
        let time = 90_000
        let display = presentation(at: time, references: rectangle())
            + palette(at: time)
            + segment(at: time, kind: 0x15, payload: objectHeader(width: 3, height: 2, length: bitmap.count, sequence: 0x80) + bitmap.prefix(5))
            + segment(at: time, kind: 0x15, payload: [0, 0, 0, 0x40] + bitmap.dropFirst(5))
            + end(at: time)
        let clear = presentation(at: time * 2, references: [], epoch: false) + end(at: time * 2)
        let reuse = presentation(at: time * 3, references: rectangle(x: 4, y: 2), epoch: false) + end(at: time * 3)
        let cues = try PGSSubtitleTimeline(data: Data(display + clear + reuse))
        XCTAssertNil(cues.frameIndex(at: 0.99))
        let first = try XCTUnwrap(cues.frameIndex(at: 1))
        let frame = try XCTUnwrap(cues.renderFrame(first))
        XCTAssertEqual(frame.canvasSize, CGSize(width: 12, height: 10))
        let picture = try XCTUnwrap(frame.pictures.first)
        XCTAssertEqual(picture.bounds, CGRect(x: 2, y: 3, width: 3, height: 2))
        XCTAssertEqual(try bytes(picture.image), [
            255, 255, 255, 255, 0, 0, 0, 128, 0, 0, 0, 128,
            0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
        ])
        XCTAssertNil(cues.frameIndex(at: 2))
        let later = try XCTUnwrap(cues.frameIndex(at: 3.1))
        XCTAssertEqual(cues.renderFrame(later)?.pictures.first?.bounds.origin, CGPoint(x: 4, y: 2))
        XCTAssertEqual(cues.frameIndex(at: 1.1), first, "Seeking back resolves the original display set by its PTS.")
    }

    func testCompositionCropAndWindowKeepTheAuthoredPixelPositions() throws {
        let time = 90_000
        let cropped: [UInt8] = [0, 0, 0, 0x80, 0, 2, 0, 3, 0, 1, 0, 0, 0, 2, 0, 1]
        let window: [UInt8] = [1, 0, 0, 3, 0, 3, 0, 1, 0, 1]
        let data = presentation(at: time, references: cropped) + palette(at: time)
            + segment(at: time, kind: 0x17, payload: window)
            + segment(at: time, kind: 0x15, payload: objectHeader(width: 3, height: 2, length: bitmap.count) + bitmap)
            + end(at: time)
        let cues = try PGSSubtitleTimeline(data: Data(data))
        let index = try XCTUnwrap(cues.frameIndex(at: 1))
        let picture = try XCTUnwrap(cues.renderFrame(index)?.pictures.first)
        XCTAssertEqual(picture.bounds, CGRect(x: 3, y: 3, width: 1, height: 1))
        XCTAssertEqual(try bytes(picture.image), [0, 0, 0, 128])
    }

    func testSDAndHDPalettesRenderTheirExpectedPremultipliedColors() throws {
        let time = 90_000
        let pixels: [UInt8] = [1, 0, 0]
        let color = segment(at: time, kind: 0x14, payload: [0, 0, 1, 128, 180, 90, 128])
        let object = segment(at: time, kind: 0x15, payload: objectHeader(width: 1, height: 1, length: pixels.count) + pixels)
        for (height, expected) in [(480, [107, 52, 27, 128]), (1080, [112, 56, 25, 128])] {
            let display = presentation(at: time, references: rectangle(), height: height) + color + object + end(at: time)
            let timeline = try PGSSubtitleTimeline(data: Data(display))
            let index = try XCTUnwrap(timeline.frameIndex(at: 1))
            let picture = try XCTUnwrap(timeline.renderFrame(index)?.pictures.first)
            XCTAssertEqual(try bytes(picture.image), expected.map(UInt8.init))
        }
    }

    func testRejectsTruncatedPacketsExcessDimensionsAndInvalidRLE() {
        let time = 90_000
        let prefix = presentation(at: time, references: rectangle()) + palette(at: time)
        let exact = segment(at: time, kind: 0x15, payload: objectHeader(width: 3, height: 2, length: bitmap.count) + bitmap)
        let huge = segment(at: time, kind: 0x15, payload: objectHeader(width: 65_535, height: 65_535, length: bitmap.count) + bitmap)
        let badLength = segment(at: time, kind: 0x15, payload: objectHeader(width: 3, height: 2, length: 0xFF_FF_F0) + bitmap)
        let oversizedRun: [UInt8] = [0, 0x1F, 0, 0, 0, 1, 0, 0]
        let tooWide = segment(at: time, kind: 0x15, payload: objectHeader(width: 3, height: 2, length: oversizedRun.count) + oversizedRun)
        let unfinished = segment(at: time, kind: 0x15, payload: objectHeader(width: 3, height: 2, length: bitmap.count, sequence: 0x80) + bitmap.prefix(2))
        let contaminated = [prefix + Array(exact.dropLast()), prefix + huge + end(at: time), prefix + badLength + end(at: time),
                            prefix + tooWide + end(at: time), prefix + unfinished + end(at: time), [0x50, 0x47, 0]]
        for bytes in contaminated {
            XCTAssertThrowsError(try PGSSubtitleTimeline(data: Data(bytes)))
        }
    }

    private let bitmap: [UInt8] = [1, 0, 0x82, 2, 0, 0, 0, 3, 0, 0]

    private func bytes(_ image: CGImage) throws -> [UInt8] {
        let data = try XCTUnwrap(image.dataProvider?.data) as Data
        return Array(data)
    }

    private func rectangle(x: UInt8 = 2, y: UInt8 = 3) -> [UInt8] {
        [0, 0, 0, 0, 0, x, 0, y]
    }

    private func presentation(at time: Int, references: [UInt8], epoch: Bool = true, height: Int = 10) -> [UInt8] {
        let descriptor: [UInt8] = [0x10, 0, 0, epoch ? 0x80 : 0, 0, 0, references.isEmpty ? 0 : 1]
        return segment(at: time, kind: 0x16, payload: [0, 12] + integer(height, size: 2) + descriptor + references)
    }

    private func palette(at time: Int) -> [UInt8] {
        segment(at: time, kind: 0x14, payload: [0, 0, 1, 235, 128, 128, 255, 2, 16, 128, 128, 128])
    }

    private func end(at time: Int) -> [UInt8] {
        segment(at: time, kind: 0x80, payload: [])
    }

    private func objectHeader(width: Int, height: Int, length: Int, sequence: UInt8 = 0xC0) -> [UInt8] {
        [0, 0, 0, sequence] + integer(length + 4, size: 3) + integer(width, size: 2) + integer(height, size: 2)
    }

    private func segment(at time: Int, kind: UInt8, payload: [UInt8]) -> [UInt8] {
        [0x50, 0x47] + integer(time, size: 4) + integer(time, size: 4) + [kind] + integer(payload.count, size: 2) + payload
    }

    private func integer(_ number: Int, size: Int) -> [UInt8] {
        (0..<size).reversed().map { UInt8(truncatingIfNeeded: number >> ($0 * 8)) }
    }
}
#endif
