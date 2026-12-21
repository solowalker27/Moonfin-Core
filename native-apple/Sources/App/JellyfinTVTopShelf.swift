#if os(tvOS)
import Foundation
import ImageIO
import TVServices
import UniformTypeIdentifiers

enum JellyfinTVTopShelfMode: String {
    static let storageKey = "tvTopShelfContent"

    case latestMedia, appBanner
}

enum JellyfinTVTopShelfSelection {
    static func items(_ shelves: [CatalogModel.Shelf]) -> [MediaItem] {
        var seen = Set<String>()
        var items: [MediaItem] = []
        for shelf in shelves {
            guard let id = shelf.stableID, id == HomeLayout.latest || HomeLayout.isLatestInLibrary(id) else { continue }
            for item in shelf.items {
                guard let id = JellyfinTVTitleLink.identifier(item.id), !item.isTrailer,
                      item.isVirtualItem != true, item.isMissing != true, item.isPlaceholder != true,
                      item.type != "TvChannel", item.isPlayable || ["Series", "Season", "MusicAlbum"].contains(item.type),
                      !item.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      seen.insert(id).inserted else { continue }
                items.append(item)
                if items.count == JellyfinTVTopShelfStore.maximumItems { return items }
            }
        }
        return items
    }

    static func offersPlay(for item: MediaItem) -> Bool {
        ["Movie", "Episode", "Video", "MusicVideo"].contains(item.type) && !item.isTrailer
            && !item.hasChildren && item.mediaType != "Audio" && item.isVirtualItem != true && item.isMissing != true && item.isPlaceholder != true
    }

    static func displayLink(itemID: String, session: ServerSession) -> URL? {
        guard let id = JellyfinTVTitleLink.identifier(itemID),
              let endpoint = try? ServerAddress.parse(session.baseURL.absoluteString) else { return nil }
        var components = URLComponents()
        components.scheme = "moonfin"
        components.host = "item"
        components.queryItems = [URLQueryItem(name: "id", value: id),
                                 URLQueryItem(name: "serverId", value: endpoint.absoluteString),
                                 URLQueryItem(name: "userId", value: session.userID)]
        guard let url = components.url, JellyfinTVTitleLink(url)?.permits(session) == true else { return nil }
        return url
    }
}

@MainActor
final class JellyfinTVTopShelfPublisher {
    struct Context: Equatable {
        let session: ServerSession?
        let profileRevision: UUID
        let mode: JellyfinTVTopShelfMode
        let kidsMode: Bool

        var eligibleSession: ServerSession? {
            guard mode == .latestMedia, !kidsMode, let session, session.kind == .jellyfin,
                  !session.token.isEmpty, JellyfinTVTitleLink.identifier(session.userID) != nil else { return nil }
            return session
        }
    }

    static let shared = JellyfinTVTopShelfPublisher(store: JellyfinTVTopShelfStore.shared) {
        TVTopShelfContentProvider.topShelfContentDidChange()
    }

    private let store: JellyfinTVTopShelfStore?
    private let changed: () -> Void
    private var selected: Context?
    private var generation = UUID()

    init(store: JellyfinTVTopShelfStore?, changed: @escaping () -> Void) {
        self.store = store
        self.changed = changed
    }

    func select(_ context: Context) {
        guard selected != context else { return }
        invalidate()
        selected = context
    }

    func invalidate() {
        selected = nil
        generation = UUID()
        store?.invalidate()
        changed()
    }

    func publish(_ shelves: [CatalogModel.Shelf], in context: Context,
                 stillCurrent: () -> Bool = { true }, artwork: (MediaItem) async -> Data?) async {
        guard let store, let session = context.eligibleSession, selected == context, stillCurrent() else { return }
        let ticket = UUID()
        generation = ticket
        var entries: [JellyfinTVTopShelfStore.Entry] = []
        func mayPublish() -> Bool {
            !Task.isCancelled && generation == ticket && selected == context && stillCurrent()
        }
        for item in JellyfinTVTopShelfSelection.items(shelves) {
            guard mayPublish() else { return }
            guard let link = JellyfinTVTopShelfSelection.displayLink(itemID: item.id, session: session),
                  let id = JellyfinTVTitleLink.identifier(item.id) else { continue }
            let image = await artwork(item)
            guard mayPublish() else { return }
            let title = String(item.name.trimmingCharacters(in: .whitespacesAndNewlines).unicodeScalars.prefix(160))
            entries.append(.init(id: id, title: title, displayURL: link, artwork: image,
                                 offersPlay: JellyfinTVTopShelfSelection.offersPlay(for: item)))
        }
        guard mayPublish() else { return }
        do {
            try store.replace(with: entries)
            changed()
        } catch {
            store.invalidate()
            changed()
        }
    }
}

extension MediaServer {
    func jellyfinTVTopShelfArtwork(for item: MediaItem) async -> Data? {
        guard session.kind == .jellyfin, !session.token.isEmpty else { return nil }
        let path: [String]
        let tag: String
        if let thumb = item.imageTags?["Thumb"], !thumb.isEmpty {
            path = [item.id, "Images", "Thumb"]
            tag = thumb
        } else if let backdrop = item.taggedBackdrop {
            path = [backdrop.ownerID, "Images", "Backdrop", "0"]
            tag = backdrop.tag
        } else if let primary = item.imageTags?["Primary"], !primary.isEmpty {
            path = [item.id, "Images", "Primary"]
            tag = primary
        } else {
            return nil
        }
        guard JellyfinTVTitleLink.identifier(path[0]) != nil else { return nil }
        do {
            var request = try request(path: ["Items"] + path, query: [
                URLQueryItem(name: "tag", value: tag), URLQueryItem(name: "maxWidth", value: "1280"),
                URLQueryItem(name: "maxHeight", value: "720"),
            ])
            guard let url = request.url, PlaybackHTTP.sameOrigin(url, session.baseURL) else { return nil }
            request.setValue("image/*", forHTTPHeaderField: "Accept")
            request.httpShouldHandleCookies = false
            request.timeoutInterval = 12
            let (bytes, response) = try await Self.stream(for: request, allowsRedirects: false)
            defer { bytes.task.cancel() }
            guard response.url == url, response.statusCode == 200,
                  response.mimeType?.hasPrefix("image/") == true else { return nil }
            let data = try await withTaskCancellationHandler {
                try await Self.readBoundedBody(bytes, expectedLength: response.expectedContentLength,
                                               limit: 4 * 1024 * 1024, oversizedError: MediaServerError.invalidResponse)
            } onCancel: {
                bytes.task.cancel()
            }
            try Task.checkCancellation()
            return Self.topShelfJPEG(data)
        } catch {
            return nil
        }
    }

    private static func topShelfJPEG(_ data: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int, (1...8192).contains(width),
              let height = properties[kCGImagePropertyPixelHeight] as? Int, (1...8192).contains(height),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: 1280,
              ] as CFDictionary) else { return nil }
        let output = NSMutableData()
        guard let jpeg = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(jpeg, image, [kCGImageDestinationLossyCompressionQuality: 0.76] as CFDictionary)
        guard CGImageDestinationFinalize(jpeg), output.length <= JellyfinTVTopShelfStore.maximumImageBytes else { return nil }
        return output as Data
    }
}
#endif
