import CryptoKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers
#if os(iOS)
import CoreTransferable
#endif

struct AchievementChatPhoto: Hashable, Identifiable, Sendable {
    let messageID: String
    let conversationID: String
    let senderID: String
    let attachmentID: String

    var id: String { messageID }

    static func isValidAttachmentID(_ id: String) -> Bool {
        id.utf8.count <= 64 && AchievementFriendRequest.isValid(id)
    }
}

struct AchievementChatPhotoPresentation: Sendable {
    struct Animation: Sendable {
        struct Frame: Sendable {
            let image: CGImage
            let endsAt: TimeInterval
        }

        let frames: [Frame]
        let minimumInterval: TimeInterval
        let cycles: Int?

        func frame(at elapsed: TimeInterval) -> CGImage? {
            guard let last = frames.last, last.endsAt > 0 else { return nil }
            guard elapsed.isFinite, elapsed >= 0 else { return frames.first?.image }
            if let cycles, elapsed / last.endsAt >= Double(cycles) { return last.image }
            let offset = elapsed.truncatingRemainder(dividingBy: last.endsAt)
            return frames.first(where: { $0.endsAt > offset })?.image ?? last.image
        }
    }

    let still: CGImage
    let animation: Animation?

    func frame(at elapsed: TimeInterval, isActive: Bool, reduceMotion: Bool) -> CGImage {
        guard isActive, !reduceMotion else { return still }
        return animation?.frame(at: elapsed) ?? still
    }
}

enum AchievementPhotoReader {
    static let maximumBytes = 8 * 1_048_576
    private static let maximumPixels = 40_000_000
    static let maximumAnimationFrames = 60
    static let maximumAnimationSourcePixels = 80_000_000
    static let maximumAnimationRetainedPixels = 24_000_000
    private static let maximumAnimatedThumbnailSize = 640
    private static let supportedMIMEs: Set<String> = ["image/png", "image/jpeg", "image/gif", "image/webp"]

    static func read(_ request: URLRequest) async throws -> AchievementChatPhotoPresentation {
        let (body, response) = try await MediaServer.stream(for: request, allowsRedirects: false)
        defer { body.task.cancel() }
        // Foundation can replace mimeType with a sniffed type. Validate the server's declaration against ImageIO.
        let declaredType = response.value(forHTTPHeaderField: "Content-Type").map {
            $0.prefix(while: { $0 != ";" }).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        }
        guard response.statusCode == 200, response.url == request.url,
              let mime = declaredType, supportedMIMEs.contains(mime) else {
            throw MediaServerError.invalidResponse
        }
        let data = try await withTaskCancellationHandler {
            try await MediaServer.readBoundedBody(body, expectedLength: response.expectedContentLength, limit: maximumBytes,
                                                  oversizedError: MediaServerError.invalidResponse)
        } onCancel: {
            body.task.cancel()
        }
        try Task.checkCancellation()
        let photo = try presentation(data, mime: mime)
        try Task.checkCancellation()
        return photo
    }

    static func decode(_ data: Data, mime: String) throws -> CGImage {
        try inspect(data, declaredMIME: mime).preview
    }

    static func presentation(_ data: Data, mime: String) throws -> AchievementChatPhotoPresentation {
        let photo = try inspect(data, declaredMIME: mime)
        let animation = animation(in: photo.source, mime: photo.mime, first: photo.preview,
                                  firstSize: (photo.width, photo.height))
        return AchievementChatPhotoPresentation(still: photo.preview, animation: animation)
    }

    static func inspect(_ data: Data, declaredMIME: String? = nil) throws
        -> (source: CGImageSource, mime: String, width: Int, height: Int, preview: CGImage) {
        guard !data.isEmpty, data.count <= maximumBytes,
              let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetStatus(source) == .statusComplete,
              let actual = CGImageSourceGetType(source), let type = UTType(actual as String),
              let mime = declaredMIME ?? type.preferredMIMEType, supportedMIMEs.contains(mime), UTType(mimeType: mime) == type,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int, (1...16_384).contains(width),
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              (1...min(16_384, maximumPixels / width)).contains(height),
              let image = thumbnail(source, at: 0, maximumSize: 2_048) else {
            throw MediaServerError.invalidResponse
        }
        return (source, mime, width, height, image)
    }

    private static func thumbnail(_ source: CGImageSource, at index: Int, maximumSize: Int) -> CGImage? {
        CGImageSourceCreateThumbnailAtIndex(source, index, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maximumSize,
        ] as CFDictionary)
    }

    static func reserveAnimationPixels(width: Int, height: Int, remaining: inout Int) -> Bool {
        guard width > 0, height > 0, width <= remaining / height else { return false }
        remaining -= width * height
        return true
    }

    private static func animation(in source: CGImageSource, mime: String, first: CGImage,
                                  firstSize: (width: Int, height: Int)) -> AchievementChatPhotoPresentation.Animation? {
        let isGIF = mime == "image/gif"
        guard isGIF || mime == "image/webp" else { return nil }
        let count = CGImageSourceGetCount(source)
        guard (2...maximumAnimationFrames).contains(count) else { return nil }

        let dictionaryKey = isGIF ? kCGImagePropertyGIFDictionary : kCGImagePropertyWebPDictionary
        let unclampedKey = isGIF ? kCGImagePropertyGIFUnclampedDelayTime : kCGImagePropertyWebPUnclampedDelayTime
        let delayKey = isGIF ? kCGImagePropertyGIFDelayTime : kCGImagePropertyWebPDelayTime
        let loopKey = isGIF ? kCGImagePropertyGIFLoopCount : kCGImagePropertyWebPLoopCount
        let canvasWidthKey = isGIF ? kCGImagePropertyGIFCanvasPixelWidth : kCGImagePropertyWebPCanvasPixelWidth
        let canvasHeightKey = isGIF ? kCGImagePropertyGIFCanvasPixelHeight : kCGImagePropertyWebPCanvasPixelHeight
        let sourceProperties = CGImageSourceCopyProperties(source, nil) as? [CFString: Any]
        let globalTiming = sourceProperties?[dictionaryKey] as? [CFString: Any]
        let canvasWidth = (globalTiming?[canvasWidthKey] as? Int) ?? firstSize.width
        let canvasHeight = (globalTiming?[canvasHeightKey] as? Int) ?? firstSize.height
        var sourcePixels = maximumAnimationSourcePixels
        var delays: [TimeInterval] = []
        for index in 0..<count {
            guard !Task.isCancelled, CGImageSourceGetStatusAtIndex(source, index) == .statusComplete,
                  let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any],
                  let frameWidth = properties[kCGImagePropertyPixelWidth] as? Int,
                  let frameHeight = properties[kCGImagePropertyPixelHeight] as? Int else { return nil }
            // Delta frames still need the complete composed canvas.
            let width = max(frameWidth, canvasWidth)
            let height = max(frameHeight, canvasHeight)
            guard (1...16_384).contains(width), (1...min(16_384, maximumPixels / width)).contains(height),
                  reserveAnimationPixels(width: width, height: height, remaining: &sourcePixels) else { return nil }
            let timing = properties[dictionaryKey] as? [CFString: Any]
            let delay = (timing?[unclampedKey] as? TimeInterval) ?? (timing?[delayKey] as? TimeInterval) ?? 0.1
            delays.append(delay.isFinite && delay >= 0.02 ? delay : 0.1)
        }

        var retainedPixels = maximumAnimationRetainedPixels
        var frames: [AchievementChatPhotoPresentation.Animation.Frame] = []
        var endsAt: TimeInterval = 0
        for (index, delay) in delays.enumerated() {
            guard !Task.isCancelled,
                  let image = index == 0 ? first : thumbnail(source, at: index, maximumSize: maximumAnimatedThumbnailSize),
                  reserveAnimationPixels(width: image.width, height: image.height, remaining: &retainedPixels) else { return nil }
            endsAt += delay
            guard endsAt.isFinite else { return nil }
            frames.append(.init(image: image, endsAt: endsAt))
        }

        let loops = (globalTiming?[loopKey] as? Int).flatMap { (0...65_535).contains($0) ? $0 : nil }
        let cycles = loops == 0 ? nil : loops.map { isGIF ? $0 + 1 : $0 } ?? 1
        return .init(frames: frames, minimumInterval: delays.min() ?? 0.1, cycles: cycles)
    }
}

struct AchievementOutgoingPhoto: Identifiable, Sendable {
    let id = UUID()
    let bytes: Data
    let digest: SHA256.Digest
    let mime: String
    let width: Int
    let height: Int
    let preview: CGImage

    var filename: String { "photo." + (UTType(mimeType: mime)?.preferredFilenameExtension ?? "img") }

    private init(bytes: Data, mime: String, width: Int, height: Int, preview: CGImage) {
        self.bytes = bytes
        digest = SHA256.hash(data: bytes)
        self.mime = mime
        self.width = width
        self.height = height
        self.preview = preview
    }

    static func prepare(_ bytes: Data) throws -> Self {
        let image = try AchievementPhotoReader.inspect(bytes)
        return Self(bytes: bytes, mime: image.mime, width: image.width, height: image.height, preview: image.preview)
    }
}

#if os(iOS)
extension AchievementOutgoingPhoto: Transferable {
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .image) { file in
            try readPhoto(at: file.file)
        }
    }

    static func prepareFile(_ url: URL) throws -> Self {
        guard url.isFileURL else { throw MediaServerError.invalidURL }
        let hasAccess = url.startAccessingSecurityScopedResource()
        defer { if hasAccess { url.stopAccessingSecurityScopedResource() } }

        var coordinationError: NSError?
        var result: Result<Self, Error>?
        NSFileCoordinator().coordinate(readingItemAt: url, options: .withoutChanges, error: &coordinationError) { readableURL in
            result = Result { try readPhoto(at: readableURL) }
        }
        if let coordinationError { throw coordinationError }
        guard let result else { throw MediaServerError.invalidResponse }
        return try result.get()
    }

    private static func readPhoto(at url: URL) throws -> Self {
        guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
            throw MediaServerError.invalidResponse
        }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let limit = AchievementPhotoReader.maximumBytes
        guard let bytes = try handle.read(upToCount: limit + 1) else { throw MediaServerError.invalidResponse }
        return try prepare(bytes)
    }
}
#endif

struct AchievementPhotoViewportTransform: Equatable {
    static let identity = Self(scale: 1, offset: .zero)
    private static let maximumScale: CGFloat = 2.5

    let scale: CGFloat
    let offset: CGSize

    static func fit(_ image: CGSize, in viewport: CGSize) -> CGSize {
        guard image.width > 0, image.height > 0, viewport.width > 0, viewport.height > 0 else { return .zero }
        let factor = min(viewport.width / image.width, viewport.height / image.height)
        return CGSize(width: image.width * factor, height: image.height * factor)
    }

    func applying(magnification: CGFloat, anchor: UnitPoint, translation: CGSize,
                  viewport: CGSize, fitted: CGSize) -> Self {
        let nextScale = min(max(scale * magnification, 1), Self.maximumScale)
        let ratio = nextScale / scale
        let focalX = (anchor.x - 0.5) * viewport.width
        let focalY = (anchor.y - 0.5) * viewport.height
        let x = offset.width * ratio + focalX * (1 - ratio) + translation.width
        let y = offset.height * ratio + focalY * (1 - ratio) + translation.height
        let limitX = max(0, (fitted.width * nextScale - viewport.width) / 2)
        let limitY = max(0, (fitted.height * nextScale - viewport.height) / 2)
        return Self(scale: nextScale, offset: CGSize(width: min(max(x, -limitX), limitX),
                                                      height: min(max(y, -limitY), limitY)))
    }
}

struct AchievementChatPhotoView: View {
    let isCurrent: () -> Bool
    let load: (() -> Bool) async -> AchievementChatPhotoPresentation?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var photo: AchievementChatPhotoPresentation?
    @State private var animationStarted = Date.now
    @State private var loaded = false
    #if os(iOS)
    private typealias PhotoGesture = SimultaneousGesture<MagnifyGesture, DragGesture>

    @GestureState private var liveGesture: PhotoGesture.Value? = nil
    @State private var viewportTransform = AchievementPhotoViewportTransform.identity
    #endif

    private var mayDisplay: Bool { scenePhase != .background && isCurrent() }

    var body: some View {
        ZStack {
            if mayDisplay, let photo {
                #if os(iOS)
                zoomablePhoto(photo)
                #else
                renderedPhoto(photo).padding()
                #endif
            } else if !mayDisplay || loaded {
                ContentUnavailableView("Photo Unavailable", systemImage: "photo")
            } else {
                ProgressView("Loading Photo")
            }
        }
        .navigationTitle("Chat Photo")
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Done") { dismiss() }
                    .accessibilityIdentifier("achievements.messages.closePhoto")
            }
        }
        .task(id: scenePhase == .background) {
            photo = nil
            loaded = false
            #if os(iOS)
            viewportTransform = .identity
            #endif
            guard mayDisplay else { return }
            let fetched = await load { mayDisplay }
            guard mayDisplay, !Task.isCancelled else { return }
            photo = fetched
            animationStarted = .now
            loaded = true
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { animationStarted = .now }
        }
    }

    #if os(iOS)
    private func zoomablePhoto(_ photo: AchievementChatPhotoPresentation) -> some View {
        GeometryReader { geometry in
            let viewport = geometry.size
            let fitted = AchievementPhotoViewportTransform.fit(
                CGSize(width: photo.still.width, height: photo.still.height), in: viewport
            )
            let visible = adjustedViewport(for: liveGesture, viewport: viewport, fitted: fitted)
            ZStack {
                renderedPhoto(photo)
                    .frame(width: fitted.width, height: fitted.height)
                    .scaleEffect(visible.scale)
                    .offset(visible.offset)
                    .accessibilityValue(Text(Double(visible.scale), format: .percent.precision(.fractionLength(0))))
                    .accessibilityAdjustableAction { direction in
                        adjustZoom(direction, viewport: viewport, fitted: fitted)
                    }
            }
            .frame(width: viewport.width, height: viewport.height)
            .clipped()
            .contentShape(Rectangle())
            .gesture(
                MagnifyGesture().simultaneously(with: DragGesture())
                    .updating($liveGesture) { gesture, pending, _ in pending = gesture }
                    .onEnded { gesture in
                        viewportTransform = adjustedViewport(for: gesture, viewport: viewport, fitted: fitted)
                    }
            )
        }
        .padding()
    }

    private func adjustedViewport(for gesture: PhotoGesture.Value?, viewport: CGSize,
                                  fitted: CGSize) -> AchievementPhotoViewportTransform {
        viewportTransform.applying(magnification: gesture?.first?.magnification ?? 1,
                                   anchor: gesture?.first?.startAnchor ?? .center,
                                   translation: gesture?.second?.translation ?? .zero,
                                   viewport: viewport, fitted: fitted)
    }

    private func adjustZoom(_ direction: AccessibilityAdjustmentDirection, viewport: CGSize, fitted: CGSize) {
        let step: CGFloat
        switch direction {
        case .increment: step = 0.5
        case .decrement: step = -0.5
        @unknown default: return
        }
        viewportTransform = viewportTransform.applying(
            magnification: (viewportTransform.scale + step) / viewportTransform.scale,
            anchor: .center, translation: .zero, viewport: viewport, fitted: fitted
        )
    }
    #endif

    @ViewBuilder
    private func renderedPhoto(_ photo: AchievementChatPhotoPresentation) -> some View {
        if let animation = photo.animation, !reduceMotion, scenePhase == .active {
            TimelineView(.animation(minimumInterval: animation.minimumInterval)) { context in
                let elapsed = context.date.timeIntervalSince(animationStarted)
                image(photo.frame(at: elapsed, isActive: scenePhase == .active, reduceMotion: reduceMotion))
            }
        } else {
            image(photo.still)
        }
    }

    private func image(_ frame: CGImage) -> some View {
        Image(frame, scale: 1, label: Text("Chat Photo"))
            .resizable()
            .scaledToFit()
            .accessibilityIdentifier("achievements.messages.photoImage")
    }
}
