#if os(iOS)
import CoreGraphics
import Foundation
import XCTest
@testable import MoonfinNative

private actor BitmapRenderGate {
    private var entered: Set<Int> = []
    private var released: Set<Int> = []
    private var starts: [Int: CheckedContinuation<Void, Never>] = [:]
    private var finishes: [Int: CheckedContinuation<Void, Never>] = [:]
    private(set) var cancelled = false

    func waitForStart(_ index: Int = 0) async {
        if entered.contains(index) { return }
        await withCheckedContinuation { starts[index] = $0 }
    }

    func waitForRelease(_ index: Int = 0) async {
        entered.insert(index)
        starts.removeValue(forKey: index)?.resume()
        if !released.contains(index) { await withCheckedContinuation { finishes[index] = $0 } }
        cancelled = Task.isCancelled
    }

    func release(_ index: Int = 0) {
        released.insert(index)
        finishes.removeValue(forKey: index)?.resume()
    }
}

final class PGSSubtitleTests: XCTestCase {
    @MainActor
    func testClearingAnInFlightBitmapCancelsItAndDiscardsItsLateImage() async throws {
        let timeline = try singleFrame()
        let frame = try XCTUnwrap(timeline.renderFrame(0))
        let gate = BitmapRenderGate()
        var images: [PGSSubtitleFrame] = []
        let renderer = PGSSubtitleRenderer { _, _ in
            await gate.waitForRelease()
            return frame
        }
        renderer.update(timeline: timeline, index: 0) { if let frame = $0 { images.append(frame) } }
        await gate.waitForStart()
        renderer.reset { if let frame = $0 { images.append(frame) } }
        await gate.release()
        await renderer.waitForRender()
        let cancelled = await gate.cancelled
        XCTAssertTrue(cancelled)
        XCTAssertTrue(images.isEmpty, "A completed render cannot republish subtitles after Off, a clear, or teardown.")
    }

    @MainActor
    func testLateWorkerFromPreviousSelectionCannotReplaceNewBitmap() async throws {
        let timeline = try singleFrame()
        let stale = try XCTUnwrap(timeline.renderFrame(0))
        let gate = BitmapRenderGate()
        var visible: [CGRect] = []
        let renderer = PGSSubtitleRenderer { _, index in
            await gate.waitForRelease(index)
            if index == 0 { return stale }
            var picture = stale.pictures[0].bounds
            picture.origin.x += 2
            return PGSSubtitleFrame(canvasSize: stale.canvasSize,
                                    pictures: [.init(bounds: picture, image: stale.pictures[0].image)])
        }
        renderer.update(timeline: timeline, index: 0) { frame in
            if let position = frame?.pictures.first?.bounds { visible.append(position) }
        }
        await gate.waitForStart()
        renderer.reset { _ in }
        renderer.update(timeline: timeline, index: 1) { frame in
            if let position = frame?.pictures.first?.bounds { visible.append(position) }
        }
        await gate.release(1)
        await gate.release(0)
        await renderer.waitForRender()
        XCTAssertEqual(visible.map(\.minX), [4])
    }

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

    func testBitmapTimingPreviewUsesShiftedOriginalDisplayAndClearTimes() throws {
        let time = 90_000
        let display = presentation(at: time, references: rectangle()) + palette(at: time)
            + segment(at: time, kind: 0x15, payload: objectHeader(width: 3, height: 2, length: bitmap.count, sequence: 0xC0) + bitmap)
            + end(at: time)
        let clear = presentation(at: time * 2, references: [], epoch: false) + end(at: time * 2)
        let later = presentation(at: time * 3, references: rectangle(x: 4, y: 2), epoch: false) + end(at: time * 3)
        let timeline = try PGSSubtitleTimeline(data: Data(display + clear + later))

        let normal = timeline.preview(at: 1.05, delayMilliseconds: 0)
        XCTAssertEqual(normal.playhead, 0.105, accuracy: 0.0001)
        XCTAssertEqual(normal.bars.map(\.active), [true, false])
        let delayed = timeline.preview(at: 1.05, delayMilliseconds: 100)
        XCTAssertEqual(delayed.playhead, normal.playhead)
        XCTAssertEqual(delayed.bars.map(\.active), [false, false])
        XCTAssertEqual(try XCTUnwrap(delayed.bars.first).left, 0.11, accuracy: 0.0001)
        XCTAssertEqual(try XCTUnwrap(delayed.bars.first).width, 0.10, accuracy: 0.0001)
        XCTAssertEqual(timeline.preview(at: 2.05, delayMilliseconds: 0).bars.map(\.active), [false, false])
        XCTAssertEqual(timeline.preview(at: 2.05, delayMilliseconds: 100).bars.map(\.active), [true, false])
        XCTAssertEqual(timeline.preview(at: 2.95, delayMilliseconds: -100).bars.map(\.active), [false, true])
        XCTAssertEqual(timeline.preview(at: 55, delayMilliseconds: 0).bars.map(\.active), [true])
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

    private func singleFrame() throws -> PGSSubtitleTimeline {
        let time = 90_000
        let picture = segment(at: time, kind: 0x15, payload: objectHeader(width: 3, height: 2, length: bitmap.count) + bitmap)
        return try PGSSubtitleTimeline(data: Data(presentation(at: time, references: rectangle()) + palette(at: time) + picture + end(at: time)))
    }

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
