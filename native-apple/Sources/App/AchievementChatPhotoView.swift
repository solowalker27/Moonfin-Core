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

enum AchievementPhotoReader {
    static let maximumBytes = 8 * 1_048_576
    private static let maximumPixels = 40_000_000
    private static let supportedMIMEs: Set<String> = ["image/png", "image/jpeg", "image/gif", "image/webp"]

    static func read(_ request: URLRequest) async throws -> CGImage {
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
        return try decode(data, mime: mime)
    }

    static func decode(_ data: Data, mime: String) throws -> CGImage {
        try inspect(data, declaredMIME: mime).preview
    }

    static func inspect(_ data: Data, declaredMIME: String? = nil) throws -> (mime: String, width: Int, height: Int, preview: CGImage) {
        guard !data.isEmpty, data.count <= maximumBytes,
              let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetStatus(source) == .statusComplete,
              let actual = CGImageSourceGetType(source), let type = UTType(actual as String),
              let mime = declaredMIME ?? type.preferredMIMEType, supportedMIMEs.contains(mime), UTType(mimeType: mime) == type,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int, (1...16_384).contains(width),
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              (1...min(16_384, maximumPixels / width)).contains(height),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 2_048,
              ] as CFDictionary) else { throw MediaServerError.invalidResponse }
        return (mime, width, height, image)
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

struct AchievementChatPhotoView: View {
    let isCurrent: () -> Bool
    let load: (() -> Bool) async -> CGImage?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var image: CGImage?
    @State private var loaded = false

    private var mayDisplay: Bool { scenePhase != .background && isCurrent() }

    var body: some View {
        ZStack {
            if mayDisplay, let image {
                Image(image, scale: 1, label: Text("Chat Photo"))
                    .resizable()
                    .scaledToFit()
                    .padding()
                    .accessibilityIdentifier("achievements.messages.photoImage")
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
            image = nil
            loaded = false
            guard mayDisplay else { return }
            let fetched = await load { mayDisplay }
            guard mayDisplay, !Task.isCancelled else { return }
            image = fetched
            loaded = true
        }
    }
}
