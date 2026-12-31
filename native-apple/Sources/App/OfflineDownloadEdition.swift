#if os(iOS)
import Foundation

struct OfflineDownloadEdition {
    let mediaSourceID: String?
    let fileItemID: String?

    init(item: MediaItem) {
        guard let sources = item.mediaSources, sources.count > 1, let primary = sources.first else {
            mediaSourceID = item.preferredMediaSourceID
            fileItemID = nil
            return
        }
        let source = sources.first { $0.id == item.preferredMediaSourceID } ?? primary
        mediaSourceID = source.id
        fileItemID = source.downloadItemID ?? source.id
    }

    static func matchingOriginal(for item: MediaItem, accountID: String, in folder: URL,
                                 among downloads: [DownloadedMedia]) -> DownloadedMedia? {
        guard item.type == "Movie" || item.type == "Episode", item.isPlayable, !item.id.isEmpty, folder.isFileURL,
              item.preferredTrackSelection?.isExplicit != true else { return nil }
        let selected = item.preferredMediaSourceID ?? item.id
        let sources = item.mediaSources?.filter { $0.id.caseInsensitiveCompare(selected) == .orderedSame } ?? []
        guard sources.count == 1, let source = sources.first, source.container?.lowercased() == "mp4" else { return nil }
        if item.type == "Episode" {
            guard item.mediaSources?.count == 1, source.id.caseInsensitiveCompare(item.id) == .orderedSame,
                  item.jellyfinSeriesAudioStartup == nil, item.seriesID?.isEmpty == false,
                  item.seasonID?.isEmpty == false, item.parentIndexNumber != nil, item.indexNumber != nil else { return nil }
        }
        let copies = downloads.filter { record in
            record.accountID == accountID && record.itemID == item.id && record.mediaType == item.type
                && (record.quality ?? .original) == .original
                && record.mediaSourceID?.caseInsensitiveCompare(source.id) == .orderedSame
        }
        guard copies.count == 1, let record = copies.first,
              folder.appendingPathComponent(record.fileName).pathExtension.lowercased() == "mp4",
              record.localFileSize(in: folder) != nil else { return nil }
        if item.type == "Episode" {
            guard record.seriesID == item.seriesID, let episode = record.episodeMetadata,
                  episode.seasonID == item.seasonID, episode.season == item.parentIndexNumber,
                  episode.episode == item.indexNumber else { return nil }
        }
        return record
    }
}

struct JellyfinOfflineMarkers: Codable {
    struct Identity: Codable, Equatable {
        let accountID: String
        let itemID: String
        let sourceID: String
        let runtimeTicks: Int64
        let fileName: String
        let bytes: Int64

        init?(_ item: DownloadedMedia, owner: ServerSession, folder: URL) {
            guard owner.kind == .jellyfin, !owner.token.isEmpty, item.accountID == owner.accountID,
                  item.mediaType == "Episode", (item.quality ?? .original) == .original,
                  let itemID = item.itemID, JellyfinEdlService.isGUID(itemID),
                  let sourceID = item.mediaSourceID, sourceID.caseInsensitiveCompare(itemID) == .orderedSame,
                  let runtimeTicks = item.runtimeTicks, runtimeTicks > 0,
                  folder.appendingPathComponent(item.fileName).pathExtension.lowercased() == "mp4",
                  let bytes = item.localFileSize(in: folder) else { return nil }
            self.accountID = owner.accountID
            self.itemID = itemID
            self.sourceID = sourceID
            self.runtimeTicks = runtimeTicks
            self.fileName = item.fileName
            self.bytes = bytes
        }

        func fetch(from session: ServerSession) async throws -> JellyfinOfflineMarkers {
            guard session.kind == .jellyfin, session.accountID == accountID, !session.token.isEmpty else {
                throw MediaServerError.invalidResponse
            }
            let server = MediaServer(session: session)
            let details = try await fetchExact(server.request(for: .detail(itemID)), as: MediaItem.self)
            guard details.id.caseInsensitiveCompare(itemID) == .orderedSame, details.type == "Episode",
                  details.runtimeTicks == runtimeTicks, details.mediaSources?.count == 1,
                  let source = details.mediaSources?.first, source.id.caseInsensitiveCompare(sourceID) == .orderedSame,
                  source.container?.lowercased() == "mp4", source.runtimeTicks == runtimeTicks,
                  (source.downloadItemID ?? itemID).caseInsensitiveCompare(itemID) == .orderedSame else {
                throw MediaServerError.invalidResponse
            }

            let response = try await fetchExact(server.request(path: ["MediaSegments", itemID]), as: Response.self)
            guard response.items.count <= 256,
                  response.items.allSatisfy({ $0.itemID?.caseInsensitiveCompare(itemID) == .orderedSame }) else {
                throw MediaServerError.invalidResponse
            }
            let segments = response.items.filter { $0.kind != nil }
            guard segments.allSatisfy({ $0.startTicks >= 0 && $0.startTicks < $0.endTicks && $0.endTicks <= runtimeTicks })
            else { throw MediaServerError.invalidResponse }
            return JellyfinOfflineMarkers(identity: self, segments: segments)
        }

        private func fetchExact<Value: Decodable>(_ request: URLRequest, as type: Value.Type) async throws -> Value {
            var request = request
            request.timeoutInterval = 5
            let (body, response) = try await MediaServer.stream(for: request, allowsRedirects: false)
            guard response.statusCode == 200, response.url == request.url else { throw MediaServerError.invalidResponse }
            let data = try await MediaServer.readBoundedBody(body, expectedLength: response.expectedContentLength,
                limit: 1_048_576, oversizedError: MediaServerError.invalidResponse)
            return try JSONDecoder().decode(type, from: data)
        }
    }

    private struct Response: Decodable {
        let items: [PlaybackServer.Segment]
        enum CodingKeys: String, CodingKey { case items = "Items" }
    }

    let identity: Identity
    let segments: [PlaybackServer.Segment]

    func matches(_ request: PlaybackRequest, duration: Double) -> Bool {
        request.serverKind == .jellyfin && request.serverURL == nil && request.accountID == identity.accountID
            && request.itemID == identity.itemID && request.mediaSourceID == identity.sourceID
            && request.runtimeTicks == identity.runtimeTicks && request.localURL?.lastPathComponent == identity.fileName
            && duration.isFinite && abs(duration - Double(identity.runtimeTicks) / 10_000_000) <= 0.1
    }
}

struct JellyfinEpisodeDownloadTarget: Equatable {
    let seriesID: String
    let seasonID: String?

    init?(title: MediaItem) {
        switch title.type {
        case "Series" where JellyfinEdlService.isGUID(title.id):
            seriesID = title.id
            seasonID = nil
        case "Season" where JellyfinEdlService.isGUID(title.id):
            guard let parent = title.seriesID, JellyfinEdlService.isGUID(parent), parent != title.id else { return nil }
            seriesID = parent
            seasonID = title.id
        default:
            return nil
        }
    }

    var itemID: String { seasonID ?? seriesID }

    func matchesTitle(_ title: MediaItem) -> Bool {
        if let seasonID {
            return title.type == "Season" && title.id == seasonID && title.seriesID == seriesID
        }
        return title.type == "Series" && title.id == seriesID
    }
}

struct JellyfinEpisodeDownloadBatch {
    enum Scope: String, CaseIterable, Identifiable {
        case all, unwatched

        var id: Self { self }

        var title: LocalizedStringResource {
            switch self {
            case .all: LocalizedStringResource("All episodes")
            case .unwatched: LocalizedStringResource("All unwatched episodes")
            }
        }
    }

    struct Entry {
        struct Identity: Equatable {
            let itemID: String
            let seasonID: String
            let sourceID: String
            let runtimeTicks: Int64?
            let size: Int64?
            let width: Int?
        }

        let identity: Identity
        let item: MediaItem
        let watched: Bool
    }

    let episodes: [Entry]

    func entries(for scope: Scope) -> [Entry] {
        scope == .all ? episodes : episodes.filter { !$0.watched }
    }

    func qualities(for scope: Scope) -> [OfflineDownloadQuality] {
        let maximumWidth = entries(for: scope).compactMap(\.identity.width).max()
        return OfflineDownloadQuality.allCases.filter { quality in
            guard let width = quality.conversion?.width, let maximumWidth else { return true }
            return width <= maximumWidth
        }
    }

    func estimatedSize(for scope: Scope, quality: OfflineDownloadQuality) -> Int64? {
        let entries = entries(for: scope)
        let estimates = entries.compactMap { entry in
            DownloadStoragePolicy.estimate(runtimeTicks: entry.identity.runtimeTicks, sources: entry.item.mediaSources ?? [],
                                           sourceID: entry.identity.sourceID, quality: quality)
        }
        guard estimates.count == entries.count, !estimates.isEmpty else { return nil }
        var bytes: Int64 = 0
        for estimate in estimates {
            let sum = bytes.addingReportingOverflow(estimate)
            guard !sum.overflow else { return nil }
            bytes = sum.partialValue
        }
        return bytes
    }
}

struct JellyfinEpisodeDownloadBatchClient {
    let server: MediaServer

    private struct Viewer: Decodable {
        struct Policy: Decodable {
            let downloads: Bool
            enum CodingKeys: String, CodingKey { case downloads = "EnableContentDownloading" }
        }

        let id: String
        let policy: Policy
        enum CodingKeys: String, CodingKey { case id = "Id", policy = "Policy" }
    }

    private struct Page: Decodable {
        let items: [MediaItem]
        let total: Int
        let start: Int?
        enum CodingKeys: String, CodingKey { case items = "Items", total = "TotalRecordCount", start = "StartIndex" }
    }

    func load(_ target: JellyfinEpisodeDownloadTarget) async throws -> JellyfinEpisodeDownloadBatch {
        let session = server.session
        guard session.kind == .jellyfin, !session.token.isEmpty, JellyfinEdlService.isGUID(session.userID) else {
            throw MediaServerError.invalidResponse
        }
        let viewer: Viewer = try await exact(server.request(path: ["Users", "Me"]))
        guard viewer.id == session.userID, viewer.policy.downloads else { throw MediaServerError.invalidResponse }
        let title: MediaItem = try await exact(server.request(for: .detail(target.itemID)))
        guard target.matchesTitle(title) else { throw MediaServerError.invalidResponse }

        var entries: [JellyfinEpisodeDownloadBatch.Entry] = []
        var seen: Set<String> = []
        var total: Int?
        var offset = 0
        repeat {
            try Task.checkCancellation()
            let query = [
                URLQueryItem(name: "UserId", value: session.userID),
                URLQueryItem(name: "StartIndex", value: String(offset)),
                URLQueryItem(name: "Limit", value: String(MediaServer.pageSize)),
                URLQueryItem(name: "Fields", value: "MediaSources,MediaStreams"),
                URLQueryItem(name: "EnableUserData", value: "true"),
                URLQueryItem(name: "EnableTotalRecordCount", value: "true")
            ] + (target.seasonID.map { [URLQueryItem(name: "SeasonId", value: $0)] } ?? [])
            let page: Page = try await exact(server.request(path: ["Shows", target.seriesID, "Episodes"], query: query))
            guard page.total >= offset, total == nil || page.total == total,
                  page.start == nil || page.start == offset, page.items.count <= MediaServer.pageSize,
                  page.items.count <= page.total - offset, !page.items.isEmpty || offset == page.total else {
                throw MediaServerError.invalidResponse
            }
            total = page.total
            for episode in page.items {
                guard JellyfinEdlService.isGUID(episode.id), seen.insert(episode.id.lowercased()).inserted,
                      episode.type == "Episode", episode.seriesID == target.seriesID,
                      let season = episode.seasonID, JellyfinEdlService.isGUID(season),
                      target.seasonID == nil || season == target.seasonID else {
                    throw MediaServerError.invalidResponse
                }
                guard EpisodeQueuePlanner.hasAvailableMedia(episode), episode.locationType == "FileSystem" else { continue }
                let sources = episode.mediaSources?.filter { $0.id == episode.id } ?? []
                guard sources.count == 1, let source = sources.first, let watched = episode.userData?.played,
                      source.downloadItemID == nil || source.downloadItemID == episode.id else {
                    throw MediaServerError.invalidResponse
                }
                var selected = episode
                selected.preferredMediaSourceID = source.id
                let width = source.mediaInformation?.tracks.first { $0.kind == .video }?.width
                let identity = JellyfinEpisodeDownloadBatch.Entry.Identity(itemID: episode.id, seasonID: season, sourceID: source.id,
                                                                          runtimeTicks: episode.runtimeTicks, size: source.mediaInformation?.size, width: width)
                entries.append(.init(identity: identity, item: selected, watched: watched))
            }
            offset += page.items.count
        } while offset < (total ?? 0)
        try Task.checkCancellation()
        return JellyfinEpisodeDownloadBatch(episodes: entries)
    }

    private func exact<Value: Decodable>(_ request: URLRequest) async throws -> Value {
        var request = request
        request.timeoutInterval = 15
        let (bytes, response) = try await MediaServer.stream(for: request, allowsRedirects: false)
        guard response.statusCode == 200, response.url == request.url else { throw MediaServerError.invalidResponse }
        let data = try await MediaServer.readBoundedBody(bytes, expectedLength: response.expectedContentLength,
                                                         limit: 4_194_304, oversizedError: MediaServerError.invalidResponse)
        return try JSONDecoder().decode(Value.self, from: data)
    }
}
#endif
