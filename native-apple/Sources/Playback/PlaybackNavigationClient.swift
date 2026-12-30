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

        var isLibrary: Bool { type == "CollectionFolder" || type == "UserView" }

        var libraryType: String? {
            guard id?.isEmpty == false, isLibrary else { return nil }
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
                                          chapterArtwork: metadata.chapterArtwork,
                                          canonicalChapterSourceID: metadata.canonicalChapterSourceID)
    }

    func isInMusicLibrary(visibleMusicLibraryIDs: Set<String>? = nil) async -> Bool {
        guard serverKind == .jellyfin || serverKind == .emby, !userID.isEmpty, !authorization.isEmpty,
              visibleMusicLibraryIDs?.isEmpty != true else { return false }
        let userKey = serverKind == .emby ? "UserId" : "userId"
        guard var request = request(path: ["Items", itemID, "Ancestors"],
                                    query: [URLQueryItem(name: userKey, value: userID)], accept: "application/json") else { return false }
        request.timeoutInterval = 2
        guard let data = await metadataData(for: request), !Task.isCancelled,
              let ancestors = try? JSONDecoder().decode([LibraryAncestor].self, from: data) else { return false }
        guard Set(ancestors.compactMap(\.libraryType)) == ["music"] else { return false }
        guard let visibleMusicLibraryIDs else { return true }
        let libraries = ancestors.filter(\.isLibrary)
        guard libraries.count == 1, let id = libraries.first?.id else { return false }
        return visibleMusicLibraryIDs.contains { $0.caseInsensitiveCompare(id) == .orderedSame }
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
    static func matchesTVAlternateChapterStream(_ stream: PlaybackServer.Stream, request: PlaybackRequest) -> Bool {
        guard request.serverKind == .jellyfin, request.isMovie, !request.isAudio, !request.isLive,
              request.localURL == nil, request.cinemaPreroll == nil,
              let base = request.serverURL, PlaybackHTTP.sameOrigin(base, stream.url),
              let source = request.mediaSourceID, !source.isEmpty,
              !sameJellyfinItemID(source, request.itemID), let activeSource = stream.sourceID,
              sameJellyfinItemID(activeSource, source), let session = stream.sessionID, !session.isEmpty,
              let route = URLComponents(url: stream.url, resolvingAgainstBaseURL: false) else { return false }
        let videos = base.appending(component: "Videos")
        let parent = stream.url.deletingLastPathComponent()
        let routeVideos = parent.deletingLastPathComponent()
        guard routeVideos.deletingLastPathComponent().path == videos.deletingLastPathComponent().path,
              routeVideos.lastPathComponent.caseInsensitiveCompare(videos.lastPathComponent) == .orderedSame,
              sameJellyfinItemID(parent.lastPathComponent, request.itemID) else { return false }
        func values(_ key: String) -> [String] {
            (route.queryItems ?? []).filter { $0.name.caseInsensitiveCompare(key) == .orderedSame }.map { $0.value ?? "" }
        }
        let sources = values("MediaSourceId")
        guard sources.count == 1, sameJellyfinItemID(sources[0], source), values("PlaySessionId") == [session] else { return false }
        if stream.method == "DirectPlay", !stream.usesServerEncoder {
            return stream.url.lastPathComponent.caseInsensitiveCompare("stream") == .orderedSame && values("Static") == ["true"]
        }
        return stream.usesServerEncoder && stream.url.pathExtension.lowercased() == "m3u8"
            && (stream.method == "DirectStream" || stream.method == "Transcode")
    }

    private static func sameJellyfinItemID(_ lhs: String, _ rhs: String) -> Bool {
        func compact(_ value: String) -> String {
            UUID(uuidString: value)?.uuidString.replacingOccurrences(of: "-", with: "") ?? value
        }
        return compact(lhs).caseInsensitiveCompare(compact(rhs)) == .orderedSame
    }

    func loadTVAlternateEditionChapters(
        read: (URLRequest) async throws -> MediaItem = TitleChapter.loadAuthorizedJellyfinChapterItem
    ) async -> [TitleChapter] {
        guard serverKind == .jellyfin, !authorization.isEmpty, !userID.isEmpty,
              let sourceID, !sourceID.isEmpty, sourceID.caseInsensitiveCompare(itemID) != .orderedSame else { return [] }
        func itemRequest(_ id: String) -> URLRequest? {
            request(path: ["Users", userID, "Items", id],
                    query: [URLQueryItem(name: "Fields", value: "Chapters,MediaSources")], accept: "application/json")
        }
        guard let rootRequest = itemRequest(itemID), let root = try? await read(rootRequest), !Task.isCancelled,
              root.id.caseInsensitiveCompare(itemID) == .orderedSame,
              TitleChapter.isJellyfinAlternateChapterSource(sourceID, of: root),
              let editionRequest = itemRequest(sourceID), let edition = try? await read(editionRequest),
              !Task.isCancelled else { return [] }
        return TitleChapter.verifiedJellyfinAlternateList(root: root, edition: edition, sourceID: sourceID)
    }

    func chapterArtworkRequest(_ artwork: PlaybackChapterArtwork, alternateEditionID: String? = nil) -> URLRequest? {
        let owner = alternateEditionID ?? itemID
        guard serverKind == .jellyfin, !authorization.isEmpty, !userID.isEmpty,
              sourceID?.caseInsensitiveCompare(owner) == .orderedSame else { return nil }
        if let alternateEditionID, alternateEditionID.caseInsensitiveCompare(itemID) == .orderedSame { return nil }
        return request(path: ["Items", owner, "Images", "Chapter", String(artwork.index)], query: [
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
