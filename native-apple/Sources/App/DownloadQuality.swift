import Foundation

enum OfflineDownloadQuality: String, CaseIterable, Codable, Identifiable, Sendable {
    case original, high1080p, medium720p, low480p, mobile360p

    static let smartDefaultKey = "defaultDownloadQuality"

    static func smartDefault(_ stored: String?) -> Self {
        stored.flatMap(Self.init(rawValue:)) ?? .original
    }

    var id: Self { self }

    var title: String {
        switch self {
        case .original: "Original"
        case .high1080p: "High (1080p)"
        case .medium720p: "Medium (720p)"
        case .low480p: "Low (480p)"
        case .mobile360p: "Mobile (360p)"
        }
    }

    var conversion: (width: Int, videoBitRate: Int, audioBitRate: Int)? {
        switch self {
        case .original: nil
        case .high1080p: (1920, 4_000_000, 192_000)
        case .medium720p: (1280, 2_000_000, 128_000)
        case .low480p: (854, 1_000_000, 96_000)
        case .mobile360p: (640, 500_000, 64_000)
        }
    }

    static func canTranscode(kind: ServerKind?, type: String) -> Bool {
        (kind == .jellyfin || kind == .emby) && ["Movie", "Episode", "MusicVideo", "Video"].contains(type)
    }
}

struct JellyfinMobileMovieAudio: Codable, Hashable, Sendable {
    let itemID: String
    let sourceID: String
    let runtimeTicks: Int64
    let track: JellyfinMovieNativeAudio

    static let unavailable = LocalizedStringResource("The selected audio track is unavailable.")

    static func canonicalSource(for item: MediaItem) -> MediaItem.Source? {
        guard item.type == "Movie", !item.isAudiobook, JellyfinEdlService.isGUID(item.id),
              let sources = item.mediaSources, sources.count == 1, let source = sources.first,
              source.id == item.id, item.preferredMediaSourceID == nil || item.preferredMediaSourceID == source.id,
              source.container?.lowercased() == "mp4", source.downloadItemID == nil || source.downloadItemID == item.id,
              let runtimeTicks = item.runtimeTicks, runtimeTicks > 0, source.runtimeTicks == runtimeTicks,
              let tracks = source.mediaInformation?.tracks,
              tracks.filter({ $0.kind == .video }).count == 1,
              let video = tracks.first(where: { $0.kind == .video }), video.codec == "H.264",
              let width = video.width, width >= 640 else { return nil }
        return source
    }

    init?(item: MediaItem, index: Int) {
        guard let source = Self.canonicalSource(for: item), let runtimeTicks = source.runtimeTicks,
              let tracks = source.mediaInformation?.tracks,
              tracks.filter({ $0.id == index }).count == 1,
              let selected = tracks.first(where: { $0.id == index }).flatMap(JellyfinMovieNativeAudio.init),
              selected.hasUniqueNativeLanguage(in: tracks) else { return nil }
        itemID = item.id
        sourceID = source.id
        self.runtimeTicks = runtimeTicks
        track = selected
    }

    func authorize(using server: MediaServer) async throws {
        guard server.session.kind == .jellyfin, !server.session.token.isEmpty, JellyfinEdlService.isGUID(itemID),
              sourceID == itemID else { throw MediaServerError.invalidResponse }
        var request = try server.request(for: .detail(itemID))
        request.timeoutInterval = 10
        let (bytes, response) = try await MediaServer.stream(for: request, allowsRedirects: false)
        guard response.statusCode == 200, response.url == request.url else { throw MediaServerError.invalidResponse }
        let data = try await MediaServer.readBoundedBody(bytes, expectedLength: response.expectedContentLength,
                                                         limit: 1_048_576, oversizedError: MediaServerError.invalidResponse)
        let item = try JSONDecoder().decode(MediaItem.self, from: data)
        guard JellyfinMobileMovieAudio(item: item, index: track.index) == self else { throw MediaServerError.invalidResponse }
        try Task.checkCancellation()
    }
}
