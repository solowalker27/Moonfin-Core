import Foundation

struct MediaChapterEntry: Decodable, Hashable, Sendable {
    enum Marker: Int, Hashable, Sendable {
        case chapter, introStart, introEnd, creditsStart

        init?(name: String) {
            switch name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "chapter": self = .chapter
            case "introstart": self = .introStart
            case "introend": self = .introEnd
            case "creditsstart": self = .creditsStart
            default: return nil
            }
        }
    }

    let name: String?
    let ticks: Int64?
    let imageTag: String?
    let marker: Marker?

    init(name: String?, ticks: Int64?, imageTag: String?) {
        self.name = name
        self.ticks = ticks
        self.imageTag = imageTag
        marker = nil
    }

    init(from decoder: Decoder) {
        let values = try? decoder.container(keyedBy: CodingKeys.self)
        name = try? values?.decode(String.self, forKey: .name)
        ticks = try? values?.decode(Int64.self, forKey: .ticks)
        imageTag = try? values?.decode(String.self, forKey: .imageTag)
        if let ordinal = try? values?.decode(Int.self, forKey: .markerType) {
            marker = Marker(rawValue: ordinal)
        } else {
            marker = (try? values?.decode(String.self, forKey: .markerType)).flatMap(Marker.init(name:))
        }
    }

    func title(index: Int) -> String {
        let name = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return name.isEmpty ? String(localized: "Chapter \(index + 1)") : name
    }

    private enum CodingKeys: String, CodingKey {
        case name = "Name", ticks = "StartPositionTicks", imageTag = "ImageTag", markerType = "MarkerType"
    }
}

struct TitleChapter: Identifiable, Equatable {
    let title: String
    let startTicks: Int64
    let imageIndex: Int
    let imageTag: String?
    let sourceID: String?
    var verifiedArtworkItemID: String? = nil

    var id: Int64 { startTicks }

    static func list(from title: MediaItem, sourceID: String?) -> [TitleChapter] {
        let source: MediaItem.Source?
        if let sourceID {
            guard let match = title.mediaSources?.first(where: {
                $0.id.caseInsensitiveCompare(sourceID) == .orderedSame
            }) else { return [] }
            source = match
        } else {
            source = title.mediaSources?.first
        }
        let runtime = source?.runtimeTicks ?? title.runtimeTicks
        let entries = source?.chapters?.isEmpty == false ? source?.chapters : title.chapters
        return list(entries, runtime: runtime, sourceID: source?.id)
    }

    static func isJellyfinAlternateChapterSource(_ sourceID: String, of root: MediaItem) -> Bool {
        guard root.type == "Movie", sourceID.caseInsensitiveCompare(root.id) != .orderedSame,
              let groupedSources = root.mediaSources else { return false }
        return groupedSources.filter({ $0.id.caseInsensitiveCompare(root.id) == .orderedSame }).count == 1
            && groupedSources.filter({ $0.id.caseInsensitiveCompare(sourceID) == .orderedSame }).count == 1
    }

    static func verifiedJellyfinAlternateList(root: MediaItem, edition: MediaItem, sourceID: String) -> [TitleChapter] {
        guard isJellyfinAlternateChapterSource(sourceID, of: root), edition.type == "Movie",
              edition.id.caseInsensitiveCompare(sourceID) == .orderedSame,
              let exactSources = edition.mediaSources else { return [] }
        let matches = exactSources.filter { $0.id.caseInsensitiveCompare(sourceID) == .orderedSame }
        guard matches.count == 1, let exact = matches.first else { return [] }
        return list(edition.chapters, runtime: exact.runtimeTicks ?? edition.runtimeTicks,
                    sourceID: exact.id, verifiedArtworkItemID: edition.id)
    }

    #if os(iOS) || os(tvOS)
    static func loadJellyfinChapterEdition(sourceID: String, server: MediaServer) async throws -> MediaItem {
        guard server.session.kind == .jellyfin, !server.session.userID.isEmpty, !server.session.token.isEmpty else {
            throw MediaServerError.invalidResponse
        }
        let request = try server.request(path: ["Users", server.session.userID, "Items", sourceID], query: [
            URLQueryItem(name: "Fields", value: "Chapters,MediaSources")
        ])
        return try await loadAuthorizedJellyfinChapterItem(request)
    }

    static func loadAuthorizedJellyfinChapterItem(_ request: URLRequest) async throws -> MediaItem {
        let (bytes, response) = try await MediaServer.stream(for: request, allowsRedirects: false)
        guard response.statusCode == 200, response.url == request.url else { throw MediaServerError.invalidResponse }
        let data = try await MediaServer.readBoundedBody(bytes, expectedLength: response.expectedContentLength,
                                                        limit: 2 * 1_048_576,
                                                        oversizedError: MediaServerError.invalidResponse)
        return try JSONDecoder().decode(MediaItem.self, from: data)
    }
    #endif

    private static func list(_ entries: [MediaChapterEntry]?, runtime: Int64?, sourceID: String?,
                             verifiedArtworkItemID: String? = nil) -> [TitleChapter] {
        var usedStarts = Set<Int64>()
        return (entries ?? []).enumerated().compactMap { index, entry -> TitleChapter? in
            guard let ticks = entry.ticks, ticks >= 0, runtime.map({ ticks < $0 }) ?? true,
                  usedStarts.insert(ticks).inserted else { return nil }
            return TitleChapter(title: entry.title(index: index), startTicks: ticks, imageIndex: index,
                                imageTag: entry.imageTag, sourceID: sourceID, verifiedArtworkItemID: verifiedArtworkItemID)
        }.sorted { $0.startTicks < $1.startTicks }
    }

    func playbackItem(_ item: MediaItem) -> MediaItem {
        guard let sourceID else { return item }
        var selected = item
        selected.preferredMediaSourceID = sourceID
        if selected.preferredTrackSelection?.sourceID?.caseInsensitiveCompare(sourceID) != .orderedSame {
            selected.preferredTrackSelection = nil
        }
        return selected
    }

    func verifiedEditionArtworkRequest(server: MediaServer) -> URLRequest? {
        guard server.session.kind == .jellyfin, !server.session.userID.isEmpty, !server.session.token.isEmpty,
              let verifiedArtworkItemID, let imageTag, !imageTag.isEmpty else { return nil }
        var request = try? server.request(path: ["Items", verifiedArtworkItemID, "Images", "Chapter", String(imageIndex)], query: [
            URLQueryItem(name: "maxWidth", value: "440"),
            URLQueryItem(name: "tag", value: imageTag)
        ])
        request?.setValue("image/jpeg", forHTTPHeaderField: "Accept")
        return request
    }

    func artworkURL(itemID: String, server: MediaServer) -> URL? {
        guard verifiedArtworkItemID == nil, let imageTag, !imageTag.isEmpty else { return nil }
        let session = server.session
        if session.kind == .plex {
            return try? PlexCatalog.url(base: session.baseURL, path: imageTag, token: session.token)
        }
        return try? server.request(path: ["Items", itemID, "Images", "Chapter", String(imageIndex)], query: [
            URLQueryItem(name: "maxWidth", value: "440"),
            URLQueryItem(name: "tag", value: imageTag),
            URLQueryItem(name: session.kind.artworkTokenParameter, value: session.token)
        ]).url
    }
}
