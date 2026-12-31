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
#endif
