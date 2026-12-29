import CoreGraphics
import Foundation

struct PGSSubtitleFrame: Sendable {
    struct Picture: Sendable {
        let bounds: CGRect
        let image: CGImage
    }

    let canvasSize: CGSize
    let pictures: [Picture]
}

/// At most one bitmap expands at a time. A late result may only publish for its current request.
@MainActor
final class PGSSubtitleRenderer {
    private struct Request {
        let generation: UInt64
        let timeline: PGSSubtitleTimeline
        let index: Int
        let publish: @MainActor (PGSSubtitleFrame?) -> Void
    }

    private let render: @Sendable (PGSSubtitleTimeline, Int) async -> PGSSubtitleFrame?
    private var generation: UInt64 = 0
    private var requestedIndex: Int?
    private var pending: Request?
    private var renderTask: Task<PGSSubtitleFrame?, Never>?
    private var draining: Task<Void, Never>?

    init(render: @escaping @Sendable (PGSSubtitleTimeline, Int) async -> PGSSubtitleFrame? = { $0.renderFrame($1) }) {
        self.render = render
    }

    deinit { renderTask?.cancel() }

    func update(timeline: PGSSubtitleTimeline?, index: Int?, publish: @escaping @MainActor (PGSSubtitleFrame?) -> Void) {
        guard index != requestedIndex else { return }
        reset(publish: publish)
        guard let timeline, let index else { return }
        requestedIndex = index
        pending = Request(generation: generation, timeline: timeline, index: index, publish: publish)
        startNext()
    }

    func reset(publish: @MainActor (PGSSubtitleFrame?) -> Void) {
        generation &+= 1
        requestedIndex = nil
        pending = nil
        renderTask?.cancel()
        publish(nil)
    }

    func waitForRender() async {
        while let draining { await draining.value }
    }

    private func startNext() {
        guard renderTask == nil, let request = pending else { return }
        pending = nil
        let timeline = request.timeline, index = request.index, render = self.render
        let work = Task.detached(priority: .userInitiated) { () -> PGSSubtitleFrame? in
            guard !Task.isCancelled else { return nil }
            return await render(timeline, index)
        }
        renderTask = work
        draining = Task { [weak self] in
            let frame = await work.value
            guard let self else { return }
            self.renderTask = nil
            self.draining = nil
            if request.generation == self.generation { request.publish(frame) }
            self.startNext()
        }
    }
}

/// Indexes Blu-ray SUP display sets on their 90 kHz presentation clock. Only the visible set is expanded to RGBA.
struct PGSSubtitleTimeline: Sendable {
    static let maximumBytes = 64 * 1_048_576
    private static let maximumPixels = 4_096 * 2_160
    private static let maximumFrames = 32_768
    private static let maximumObjects = 64

    private enum Invalid: Error { case data, limit }

    private let frames: [Frame]

    init(data: Data) throws {
        guard !data.isEmpty, data.count <= Self.maximumBytes else { throw Invalid.limit }
        var parser = Parser(bytes: Array(data))
        frames = try parser.parse()
    }

    static func load(from url: URL) async throws -> Self {
        guard url.isFileURL else { throw Invalid.data }
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true,
              let length = values.fileSize, (1...maximumBytes).contains(length) else { throw Invalid.data }
        return try Self(data: Data(contentsOf: url, options: .mappedIfSafe))
    }

    func frameIndex(at seconds: Double) -> Int? {
        guard seconds.isFinite, seconds >= 0 else { return nil }
        let index = insertionIndex(after: seconds) - 1
        guard index >= 0, !frames[index].layers.isEmpty else { return nil }
        return index
    }

    func preview(at position: Double, delayMilliseconds: Int) -> PrimarySubtitleCuePreview {
        let duration = PrimarySubtitleCuePreview.duration
        let sourcePosition = position.isFinite ? max(0, position) : 0
        let start = max(0, sourcePosition - duration / 2)
        let end = start + duration
        let delay = Double(delayMilliseconds) / 1_000
        let first = max(0, insertionIndex(after: start - delay) - 1)
        var bars: [PrimarySubtitleCuePreview.Bar] = []
        for index in first..<frames.count {
            let frame = frames[index]
            let from = frame.time + delay
            if from >= end { break }
            if frame.layers.isEmpty { continue }
            let to = index + 1 < frames.count ? frames[index + 1].time + delay : .infinity
            guard to > start else { continue }
            let left = (max(start, from) - start) / duration
            let width = (min(end, to) - start) / duration - left
            bars.append(.init(left: left, width: max(0.004, width), text: String(localized: "Bitmap Subtitle"),
                              active: from <= sourcePosition && sourcePosition < to))
        }
        return PrimarySubtitleCuePreview(start: start, playhead: (sourcePosition - start) / duration, bars: bars)
    }

    private func insertionIndex(after seconds: Double) -> Int {
        var low = 0
        var high = frames.count
        while low < high {
            let middle = low + (high - low) / 2
            if frames[middle].time <= seconds { low = middle + 1 }
            else { high = middle }
        }
        return low
    }

    func renderFrame(_ index: Int) -> PGSSubtitleFrame? {
        guard frames.indices.contains(index), !Task.isCancelled else { return nil }
        let frame = frames[index]
        let pictures = frame.layers.compactMap { layer -> PGSSubtitleFrame.Picture? in
            guard let image = try? layer.render() else { return nil }
            return .init(bounds: layer.destination, image: image)
        }
        guard !pictures.isEmpty, !Task.isCancelled else { return nil }
        return .init(canvasSize: frame.size, pictures: pictures)
    }

    private struct Frame: Sendable {
        let time: Double
        let size: CGSize
        let layers: [Layer]
    }

    private struct Layer: Sendable {
        let object: Object
        let palette: [UInt32]
        let source: CGRect
        let destination: CGRect

        func render() throws -> CGImage {
            let x = Int(source.minX), y = Int(source.minY)
            let width = Int(source.width), height = Int(source.height)
            try Task.checkCancellation()
            var pixels = [UInt32](repeating: 0, count: width * height)
            try object.visitRuns { row, column, count, index in
                guard row >= y, row < y + height else { return }
                let start = max(x, column), end = min(x + width, column + count)
                guard start < end else { return }
                let line = (row - y) * width - x
                let color = palette[Int(index)].bigEndian
                pixels.withUnsafeMutableBufferPointer { buffer in
                    guard let base = buffer.baseAddress else { return }
                    base.advanced(by: line + start).update(repeating: color, count: end - start)
                }
            }
            try Task.checkCancellation()
            let data = pixels.withUnsafeBytes { Data($0) }
            let format = CGBitmapInfo.byteOrder32Big.union(CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue))
            guard let provider = CGDataProvider(data: data as CFData), let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
                  let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                    bytesPerRow: width * 4, space: colorSpace, bitmapInfo: format, provider: provider,
                    decode: nil, shouldInterpolate: true, intent: .defaultIntent) else { throw Invalid.data }
            return image
        }
    }

    private struct Object: Sendable {
        let width: Int
        let height: Int
        let rle: [UInt8]

        func visitRuns(_ visit: (Int, Int, Int, UInt8) -> Void) throws {
            var reader = Cursor(rle)
            var row = 0, column = 0
            while reader.remaining > 0 {
                guard row < height else { throw Invalid.data }
                var color = try reader.byte()
                var length = 1
                if color == 0 {
                    let flags = try reader.byte()
                    if flags == 0 {
                        try Task.checkCancellation()
                        row += 1
                        column = 0
                        continue
                    }
                    length = Int(flags & 0x3F)
                    if flags & 0x40 != 0 { length = (length << 8) + Int(try reader.byte()) }
                    if flags & 0x80 != 0 { color = try reader.byte() }
                }
                guard length > 0, length <= width - column else { throw Invalid.data }
                visit(row, column, length, color)
                column += length
            }
            guard row == height else { throw Invalid.data }
        }
    }

    private struct Fragment {
        let width: Int
        let height: Int
        let version: UInt8
        let length: Int
        var bytes: [UInt8] = []
    }

    private struct Placement {
        let object: Int
        let window: Int
        let position: CGPoint
        let crop: CGRect?
    }

    private struct Composition {
        let time: Double
        let size: CGSize
        let palette: Int
        let placements: [Placement]
    }

    private struct Parser {
        let bytes: [UInt8]
        private var palettes: [Int: [UInt32]] = [:]
        private var windows: [Int: CGRect] = [:]
        private var objects: [Int: Object] = [:]
        private var fragments: [Int: Fragment] = [:]
        private var composition: Composition?
        private var previousPTS: Int?
        private var timeBase: Int64 = 0
        private var frames: [Frame] = []

        init(bytes: [UInt8]) { self.bytes = bytes }

        mutating func parse() throws -> [Frame] {
            var reader = Cursor(bytes)
            while reader.remaining > 0 {
                try Task.checkCancellation()
                guard try reader.number(2) == 0x5047 else { throw Invalid.data }
                let pts = try reader.number(4)
                _ = try reader.number(4)
                let type = try reader.byte()
                let length = try reader.number(2)
                var segment = try reader.slice(length)
                switch type {
                case 0x14: try addPalette(&segment)
                case 0x15: try addObject(&segment)
                case 0x16: try startComposition(&segment, pts: pts)
                case 0x17: try addWindows(&segment)
                case 0x80:
                    guard segment.remaining == 0, let composition else { throw Invalid.data }
                    try publish(composition)
                    self.composition = nil
                default: break
                }
            }
            guard composition == nil, fragments.isEmpty, frames.contains(where: { !$0.layers.isEmpty }) else { throw Invalid.data }
            return frames
        }

        private mutating func addPalette(_ segment: inout Cursor) throws {
            let id = try segment.number(1)
            _ = try segment.byte()
            guard segment.remaining % 5 == 0, segment.remaining <= 256 * 5 else { throw Invalid.data }
            var palette = palettes[id] ?? Array(repeating: 0, count: 256)
            let usesSDPalette = composition.map { $0.size.height <= 576 } ?? false
            let matrix: (redCr: Double, greenCb: Double, greenCr: Double, blueCb: Double) = usesSDPalette
                ? (1.596, 0.392, 0.813, 2.017)
                : (1.793, 0.213, 0.533, 2.112)
            while segment.remaining > 0 {
                let index = try segment.number(1)
                let luminance = 1.164 * (Double(try segment.byte()) - 16)
                let cr = Double(try segment.byte()) - 128
                let cb = Double(try segment.byte()) - 128
                let alpha = UInt32(try segment.byte())
                func premultiplied(_ value: Double) -> UInt32 {
                    let channel = UInt32(max(0, min(255, Int(value.rounded()))))
                    return (channel * alpha + 127) / 255
                }
                let red = premultiplied(luminance + matrix.redCr * cr)
                let green = premultiplied(luminance - matrix.greenCb * cb - matrix.greenCr * cr)
                let blue = premultiplied(luminance + matrix.blueCb * cb)
                palette[index] = (red << 24) | (green << 16) | (blue << 8) | alpha
            }
            palettes[id] = palette
        }

        private mutating func addObject(_ segment: inout Cursor) throws {
            let id = try segment.number(2)
            let version = try segment.byte()
            let sequence = try segment.byte()
            var fragment: Fragment
            if sequence & 0x80 != 0 {
                let length = try segment.number(3) - 4
                let width = try segment.number(2), height = try segment.number(2)
                guard fragments[id] == nil, length > 0, length <= bytes.count,
                      Self.validSize(width: width, height: height),
                      objects[id] != nil || objects.count + fragments.count < PGSSubtitleTimeline.maximumObjects else { throw Invalid.limit }
                fragment = Fragment(width: width, height: height, version: version, length: length)
            } else {
                guard let pending = fragments.removeValue(forKey: id), pending.version == version else { throw Invalid.data }
                fragment = pending
            }
            guard segment.remaining <= fragment.length - fragment.bytes.count else { throw Invalid.data }
            fragment.bytes.append(contentsOf: segment.remainder)
            if sequence & 0x40 != 0 {
                guard fragment.bytes.count == fragment.length else { throw Invalid.data }
                let object = Object(width: fragment.width, height: fragment.height, rle: fragment.bytes)
                try object.visitRuns { _, _, _, _ in }
                objects[id] = object
            } else {
                guard fragment.bytes.count < fragment.length else { throw Invalid.data }
                fragments[id] = fragment
            }
        }

        private mutating func startComposition(_ segment: inout Cursor, pts: Int) throws {
            let width = try segment.number(2), height = try segment.number(2)
            guard composition == nil, Self.validSize(width: width, height: height) else { throw Invalid.data }
            _ = try segment.byte()
            _ = try segment.number(2)
            let state = try segment.byte()
            _ = try segment.byte()
            let palette = try segment.number(1), count = try segment.number(1)
            guard count <= 4 else { throw Invalid.limit }
            if state & 0xC0 != 0 {
                guard fragments.isEmpty else { throw Invalid.data }
                palettes.removeAll(keepingCapacity: true)
                windows.removeAll(keepingCapacity: true)
                objects.removeAll(keepingCapacity: true)
            }
            var placements: [Placement] = []
            for _ in 0..<count {
                let id = try segment.number(2), window = try segment.number(1)
                let flags = try segment.byte()
                let position = CGPoint(x: try segment.number(2), y: try segment.number(2))
                let crop = flags & 0x80 == 0 ? nil : try segment.rectangle()
                placements.append(Placement(object: id, window: window, position: position, crop: crop))
            }
            guard segment.remaining == 0 else { throw Invalid.data }
            if let previousPTS, pts < previousPTS {
                guard previousPTS - pts > Int(UInt32.max) / 2 else { throw Invalid.data }
                timeBase += Int64(UInt32.max) + 1
            }
            previousPTS = pts
            composition = Composition(time: Double(timeBase + Int64(pts)) / 90_000,
                                      size: CGSize(width: width, height: height), palette: palette, placements: placements)
        }

        private mutating func addWindows(_ segment: inout Cursor) throws {
            let count = try segment.number(1)
            guard count <= 16 else { throw Invalid.limit }
            for _ in 0..<count {
                let id = try segment.number(1)
                windows[id] = try segment.rectangle()
            }
            guard segment.remaining == 0 else { throw Invalid.data }
        }

        private mutating func publish(_ composition: Composition) throws {
            guard frames.count < PGSSubtitleTimeline.maximumFrames else { throw Invalid.limit }
            let canvas = CGRect(origin: .zero, size: composition.size)
            var layers: [Layer] = []
            var pixels = 0
            for placement in composition.placements {
                guard let object = objects[placement.object], fragments[placement.object] == nil,
                      let palette = palettes[composition.palette] else { throw Invalid.data }
                let bounds = CGRect(x: 0, y: 0, width: object.width, height: object.height)
                let crop = placement.crop ?? bounds
                guard !crop.isEmpty, bounds.contains(crop) else { throw Invalid.data }
                let display = CGRect(origin: placement.position, size: crop.size)
                let visible = display.intersection(canvas).intersection(windows[placement.window] ?? canvas)
                guard !visible.isEmpty, !visible.isNull else { continue }
                pixels += Int(visible.width) * Int(visible.height)
                guard pixels <= PGSSubtitleTimeline.maximumPixels else { throw Invalid.limit }
                let source = CGRect(x: crop.minX + visible.minX - display.minX, y: crop.minY + visible.minY - display.minY,
                                    width: visible.width, height: visible.height)
                layers.append(Layer(object: object, palette: palette, source: source, destination: visible))
            }
            let frame = Frame(time: composition.time, size: composition.size, layers: layers)
            if frames.last?.time == frame.time { frames.removeLast() }
            frames.append(frame)
        }

        private static func validSize(width: Int, height: Int) -> Bool {
            (1...4_096).contains(width) && (1...2_160).contains(height) && width * height <= PGSSubtitleTimeline.maximumPixels
        }
    }

    private struct Cursor {
        let bytes: [UInt8]
        private var position: Int
        private let end: Int

        init(_ bytes: [UInt8], range: Range<Int>? = nil) {
            self.bytes = bytes
            let range = range ?? bytes.indices
            position = range.lowerBound
            end = range.upperBound
        }

        var remaining: Int { end - position }
        var remainder: ArraySlice<UInt8> { bytes[position..<end] }

        mutating func number(_ length: Int) throws -> Int {
            guard remaining >= length else { throw Invalid.data }
            let limit = position + length
            var value = 0
            while position < limit {
                value = (value << 8) + Int(bytes[position])
                position += 1
            }
            return value
        }

        mutating func byte() throws -> UInt8 { UInt8(try number(1)) }

        mutating func slice(_ length: Int) throws -> Cursor {
            guard remaining >= length else { throw Invalid.data }
            let range = position..<(position + length)
            position = range.upperBound
            return Cursor(bytes, range: range)
        }

        mutating func rectangle() throws -> CGRect {
            try CGRect(x: number(2), y: number(2), width: number(2), height: number(2))
        }
    }
}
