import ImageIO
import SwiftUI
import UniformTypeIdentifiers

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
    private static let maximumBytes = 8 * 1_048_576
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
        guard supportedMIMEs.contains(mime), !data.isEmpty, data.count <= maximumBytes,
              let expected = UTType(mimeType: mime),
              let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetStatus(source) == .statusComplete,
              let actual = CGImageSourceGetType(source), UTType(actual as String) == expected,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int, (1...16_384).contains(width),
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              (1...min(16_384, maximumPixels / width)).contains(height),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 2_048,
              ] as CFDictionary) else { throw MediaServerError.invalidResponse }
        return image
    }
}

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
