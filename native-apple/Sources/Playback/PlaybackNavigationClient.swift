import Foundation

struct PlaybackNavigationClient {
    let baseURL: URL
    let authorization: String
    let userID: String
    let itemID: String
    let sourceID: String?
    let serverKind: ServerKind
    var transport: JellyfinEdlService.Transport = PlaybackHTTP.data(for:)

    private let embyWidth = 320

    private struct LibraryAncestor: Decodable {
        let id: String?
        let type: String?
        let collectionType: String?

        enum CodingKeys: String, CodingKey {
            case id = "Id", type = "Type", collectionType = "CollectionType"
        }

        var libraryType: String? {
            guard id?.isEmpty == false, type == "CollectionFolder" || type == "UserView" else { return nil }
            return collectionType?.lowercased()
        }
    }

    func load(runtime: Double?, includePreviews: Bool, includeMarkers: Bool = false,
              includeChapterArtwork: Bool = false) async -> PlaybackNavigationMetadata {
        guard serverKind == .jellyfin || serverKind == .emby else { return PlaybackNavigationMetadata() }
        async let item = loadItem(runtime: runtime, includePreviews: includePreviews, includeMarkers: includeMarkers,
                                  includeChapterArtwork: includeChapterArtwork)
        async let frameManifest = loadEmbyFrames(includePreviews: includePreviews)
        let (metadata, frames) = await (item, frameManifest)
        return PlaybackNavigationMetadata(chapters: metadata.chapters, previewManifest: metadata.previewManifest ?? frames,
                                          runtime: runtime, embyMarkers: metadata.embyMarkers,
                                          verifiedChapterSourceID: metadata.verifiedChapterSourceID,
                                          chapterArtwork: metadata.chapterArtwork)
    }

    func isInMusicLibrary() async -> Bool {
        guard serverKind == .jellyfin || serverKind == .emby, !userID.isEmpty, !authorization.isEmpty else { return false }
        let userKey = serverKind == .emby ? "UserId" : "userId"
        guard var request = request(path: ["Items", itemID, "Ancestors"],
                                    query: [URLQueryItem(name: userKey, value: userID)], accept: "application/json") else { return false }
        request.timeoutInterval = 2
        guard let data = await metadataData(for: request), !Task.isCancelled,
              let ancestors = try? JSONDecoder().decode([LibraryAncestor].self, from: data) else { return false }
        return Set(ancestors.compactMap(\.libraryType)) == ["music"]
    }

    func previewRequest(_ image: PlaybackPreviewImage) -> URLRequest? {
        switch image {
        case .sprite(let width, let index):
            return request(path: ["Videos", itemID, "Trickplay", String(width), "\(index).jpg"],
                           query: versionParameter("mediaSourceId"), accept: "image/jpeg")
        case .frame(let width, let ticks, let tag):
            return request(path: ["Items", itemID, "Images", "Thumbnail"], query: [
                URLQueryItem(name: "maxWidth", value: String(width)),
                URLQueryItem(name: "tag", value: tag),
                URLQueryItem(name: "PositionTicks", value: String(ticks)),
                URLQueryItem(name: "quality", value: "90")
            ] + versionParameter("MediaSourceId"), accept: "image/jpeg")
        }
    }

    #if os(tvOS)
    func chapterArtworkRequest(_ artwork: PlaybackChapterArtwork) -> URLRequest? {
        guard serverKind == .jellyfin, !authorization.isEmpty, !userID.isEmpty,
              sourceID?.caseInsensitiveCompare(itemID) == .orderedSame else { return nil }
        return request(path: ["Items", itemID, "Images", "Chapter", String(artwork.index)], query: [
            URLQueryItem(name: "tag", value: artwork.tag), URLQueryItem(name: "maxWidth", value: "440"),
        ], accept: "image/jpeg")
    }
    #endif

    private func loadItem(runtime: Double?, includePreviews: Bool, includeMarkers: Bool,
                          includeChapterArtwork: Bool) async -> PlaybackNavigationMetadata {
        var fields = "Chapters,MediaSources"
        if includePreviews && serverKind == .jellyfin { fields += ",Trickplay" }
        let path = ["Users", userID, "Items", itemID]
        guard let request = request(path: path, query: [URLQueryItem(name: "Fields", value: fields)],
                                    accept: "application/json"),
              let data = await metadataData(for: request),
              let metadata = try? PlaybackNavigationMetadata.decodeItem(
                data, sourceID: sourceID, runtime: runtime, includePreviews: includePreviews,
                embyMarkerItemID: includeMarkers && serverKind == .emby ? itemID : nil,
                jellyfinArtworkItemID: includeChapterArtwork && serverKind == .jellyfin ? itemID : nil
              ) else { return PlaybackNavigationMetadata() }
        return metadata
    }

    private func loadEmbyFrames(includePreviews: Bool) async -> PlaybackPreviewManifest? {
        guard includePreviews, serverKind == .emby else { return nil }
        let path = ["Items", itemID, "ThumbnailSet"]
        let query = [URLQueryItem(name: "Width", value: String(embyWidth))] + versionParameter("MediaSourceId")
        guard let request = request(path: path, query: query, accept: "application/json"),
              let data = await metadataData(for: request) else { return nil }
        return try? PlaybackPreviewManifest.decodeEmbyFrames(data, width: embyWidth)
    }

    private func metadataData(for request: URLRequest) async -> Data? {
        guard let (data, response) = try? await transport(request),
              response.statusCode == 200, data.count <= 8 * 1_048_576 else { return nil }
        return data
    }

    private func versionParameter(_ name: String) -> [URLQueryItem] {
        guard let sourceID, !sourceID.isEmpty else { return [] }
        return [URLQueryItem(name: name, value: sourceID)]
    }

    private func request(path: [String], query: [URLQueryItem], accept: String) -> URLRequest? {
        guard path.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else { return nil }
        let endpoint = path.reduce(baseURL) { $0.appending(component: $1) }
        var components = URLComponents(url: endpoint, resolvingAgainstBaseURL: false)
        components?.queryItems = query.isEmpty ? nil : query
        if let encoded = components?.percentEncodedQuery {
            components?.percentEncodedQuery = encoded.replacingOccurrences(of: "+", with: "%2B")
        }
        guard let url = components?.url else { return nil }
        var request = URLRequest(url: url, timeoutInterval: 12)
        request.setValue(authorization, forHTTPHeaderField: "Authorization")
        request.setValue(accept, forHTTPHeaderField: "Accept")
        return request
    }
}
