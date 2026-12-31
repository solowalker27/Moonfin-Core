#if os(iOS)
import AVFoundation
import CryptoKit
import Foundation
import UIKit

struct OfflineSubtitleRecord: Codable {
    let id: Int
    let title: String
    var format: SavedSubtitleFormat? = nil
    var extractedFromMediaSourceID: String? = nil
    var embeddedPGSMetadata: EmbeddedPGSMetadata? = nil
    var jellyfinSecondary: OfflineJellyfinSecondarySubtitle? = nil

    private var savedFormat: SavedSubtitleFormat { format ?? .text }

    func file(in folder: URL, beside media: DownloadedMedia) -> URL? {
        guard id >= 0, !media.fileName.isEmpty,
              media.fileName == URL(fileURLWithPath: media.fileName).lastPathComponent else { return nil }
        return folder.appending(component: "\(media.fileName).caption-\(id).\(savedFormat.fileExtension)")
    }

    func track(in folder: URL, beside media: DownloadedMedia) -> PlaybackSubtitleTrack? {
        guard let file = file(in: folder, beside: media),
              let values = try? file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey]),
              values.isRegularFile == true, values.isSymbolicLink != true,
              let size = values.fileSize, (1...savedFormat.maximumBytes).contains(size) else { return nil }
        if let extractedFromMediaSourceID, extractedFromMediaSourceID != media.mediaSourceID { return nil }
        let metadata = savedFormat == .text && jellyfinSecondary?.sourceID == media.mediaSourceID
            ? jellyfinSecondary?.metadata : nil
        return PlaybackSubtitleTrack(id: id, title: title, localFile: file,
                                     supportsSecondary: savedFormat == .text, sourceLanguage: metadata?.language,
                                     secondaryRestoreMetadata: metadata, savedFormat: savedFormat,
                                     embeddedPGSMetadata: savedFormat == .pgs && extractedFromMediaSourceID != nil
                                        ? embeddedPGSMetadata : nil)
    }
}

struct OfflineSubtitleDownload: Sendable {
    let id: Int
    let title: String
    let data: Data
    var format: SavedSubtitleFormat = .text
    var extractedFromMediaSourceID: String? = nil
    var embeddedPGSMetadata: EmbeddedPGSMetadata? = nil
    var jellyfinSecondary: OfflineJellyfinSecondarySubtitle? = nil

    static func readable(_ files: [Self]) async -> [Self] {
        files.filter { file in
            guard !Task.isCancelled else { return false }
            if file.format == .pgs { return (try? PGSSubtitleTimeline(data: file.data)) != nil }
            return (try? PlaybackSubtitleCues.readable(file.data)) != nil
        }
    }
}

struct OfflineJellyfinSecondarySubtitle: Codable, Equatable, Sendable {
    let sourceID: String
    let metadata: SecondarySubtitleRestoreMetadata
    let digest: Data

    init(sourceID: String, metadata: SecondarySubtitleRestoreMetadata, data: Data) {
        self.sourceID = sourceID
        self.metadata = metadata
        digest = Data(SHA256.hash(data: data))
    }

    func load(_ file: URL) throws -> PlaybackSubtitleCues {
        let attributes = try file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
        guard file.isFileURL, attributes.isRegularFile == true, attributes.isSymbolicLink != true,
              let size = attributes.fileSize, (1...PlaybackSubtitleCues.maximumBytes).contains(size) else {
            throw PlaybackFailure("The selected subtitle is unavailable.")
        }
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        guard let data = try handle.read(upToCount: PlaybackSubtitleCues.maximumBytes + 1),
              Data(SHA256.hash(data: data)) == digest else { throw PlaybackFailure("The selected subtitle is unavailable.") }
        return try PlaybackSubtitleCues.readable(data)
    }
}

extension DownloadedMedia {
    fileprivate func canonicalJellyfinCaptionEpisode(in folder: URL) -> String? {
        guard mediaType == "Episode", quality == nil || quality == .original,
              let itemID, itemID == mediaSourceID, JellyfinEdlService.isGUID(itemID),
              folder.isFileURL, URL(fileURLWithPath: fileName).pathExtension.lowercased() == "mp4",
              localFileSize(in: folder) != nil else { return nil }
        return itemID
    }
}

@MainActor
struct DownloadedJellyfinSecondarySubtitles {
    let scope: JellyfinSecondarySubtitleChoices.Scope
    private let original: DownloadedMedia
    private let folder: URL
    private let file: URL
    private let owner: ServerSession
    private let currentDownload: () -> DownloadedMedia?

    init?(_ original: DownloadedMedia, owner: ServerSession, folder: URL,
          currentDownload: @escaping () -> DownloadedMedia?) {
        guard let episode = original.canonicalJellyfinCaptionEpisode(in: folder), original.accountID == owner.accountID,
              let scope = JellyfinSecondarySubtitleChoices.Scope(downloadedEpisodeID: episode, owner: owner),
              original.offlineCaptions?.contains(where: { $0.jellyfinSecondary?.sourceID == episode }) == true else { return nil }
        self.scope = scope
        self.original = original
        self.folder = folder
        file = folder.appendingPathComponent(original.fileName)
        self.owner = owner
        self.currentDownload = currentDownload
    }

    func permits(_ request: PlaybackRequest) -> Bool { currentOriginal(for: request) != nil }

    private func currentOriginal(for request: PlaybackRequest) -> DownloadedMedia? {
        guard request.localURL == file, request.serverURL == nil, request.serverKind == .jellyfin,
              !request.isAudio, !request.isLive, request.accountID == scope.accountID,
              request.itemID == scope.itemID, request.mediaSourceID == scope.sourceID,
              request.userID == scope.viewerID, request.deviceID == owner.deviceID,
              request.accessToken == owner.token, request.authorization == owner.authorization,
              let current = currentDownload(), current.id == original.id, current.fileName == original.fileName,
              current.downloadedAt == original.downloadedAt, current.accountID == scope.accountID,
              current.canonicalJellyfinCaptionEpisode(in: folder) == scope.sourceID else { return nil }
        return current
    }

    func sidecars(for request: PlaybackRequest) -> [PlaybackSubtitleTrack: OfflineJellyfinSecondarySubtitle] {
        guard let current = currentOriginal(for: request) else { return [:] }
        let records = current.offlineCaptions ?? []
        var sidecars: [PlaybackSubtitleTrack: OfflineJellyfinSecondarySubtitle] = [:]
        for record in records {
            guard records.filter({ $0.id == record.id }).count == 1, let binding = record.jellyfinSecondary,
                  binding.sourceID == scope.sourceID, binding.metadata.isExternal == true,
                  TextSubtitleFormat(codec: binding.metadata.codec) == .subrip,
                  let track = record.track(in: folder, beside: current), track.supportsSecondary,
                  request.offlineSubtitles.filter({ $0.id == track.id }) == [track] else { continue }
            sidecars[track] = binding
        }
        return sidecars
    }
}

extension MediaItem {
    var canonicalMobileBitmapSource: Source? {
        guard type == "Movie", !isAudiobook, let runtimeTicks, runtimeTicks > 0,
              let mediaSources, mediaSources.count == 1, let source = mediaSources.first,
              source.id == id, preferredMediaSourceID == nil || preferredMediaSourceID == source.id,
              source.container?.lowercased() == "mkv", let info = source.mediaInformation,
              info.tracks.filter({ $0.kind == .video }).count == 1,
              let video = info.tracks.first(where: { $0.kind == .video }), video.codec == "H.264",
              let width = video.width, width >= 640, let height = video.height, height > 0,
              info.tracks.filter({ $0.kind == .audio }).count == 1,
              let audio = info.tracks.first(where: { $0.kind == .audio }), audio.codec == "AAC",
              let channels = audio.channels, (1...2).contains(channels),
              source.subtitleStreams?.embeddedPGS.isEmpty == false else { return nil }
        return source
    }
}

struct OfflineSubtitleSource {
    let id: String
    let tracks: [PlaybackSubtitleTrack]

    init?(movie: MediaItem, sourceID: String?, includeExtractableEmbeddedText: Bool = false, includeExternalPGS: Bool = false,
          includeEmbeddedPGS: Bool = false) {
        let sources = movie.mediaSources ?? []
        let selected = sourceID.map { id in sources.first { $0.id == id } } ?? sources.first
        guard let source = selected else { return nil }
        self.id = source.id
        let streams = source.subtitleStreams
        let hasExactSource = sourceID != nil || sources.count == 1
        let embedded = includeExtractableEmbeddedText && hasExactSource ? streams?.extractableEmbeddedText : nil
        let bitmap = includeExternalPGS && hasExactSource ? streams?.externalPGS : nil
        let extractedBitmap = includeEmbeddedPGS && sourceID != nil ? streams?.embeddedPGS : nil
        tracks = (streams?.tracks ?? []) + (embedded ?? []) + (bitmap ?? []) + (extractedBitmap ?? [])
    }
}

struct OfflineSubtitleClient {
    let server: MediaServer

    func captions(for download: DownloadedMedia, localFile: URL, excluding stored: Set<Int>) async throws -> [OfflineSubtitleDownload] {
        let jellyfin = server.session.kind == .jellyfin
        guard download.accountID == server.session.accountID, let id = download.itemID else { return [] }
        #if MOONFIN_AETHER_COMPATIBILITY
        let canPlayMatroska = if jellyfin, download.mediaSourceID?.isEmpty == false,
                                download.supportsMatroskaCompatibility(in: localFile.deletingLastPathComponent()) {
            await MainActor.run { UIDevice.current.userInterfaceIdiom == .phone }
        } else { false }
        #else
        let canPlayMatroska = false
        #endif
        let fileFolder = localFile.deletingLastPathComponent()
        let canBindSecondary = if jellyfin, download.canonicalJellyfinCaptionEpisode(in: fileFolder) != nil,
                                  localFile == fileFolder.appendingPathComponent(download.fileName) {
            await MainActor.run { UIDevice.current.userInterfaceIdiom == .phone }
        } else { false }
        let exact = if canBindSecondary { try? await exactItem(id, type: "Episode") } else { nil as MediaItem? }
        let canLoadMobileBitmap = if jellyfin, download.jellyfinMobileSubtitlesSeparate == true, download.quality == .mobile360p,
                                     download.mediaType == "Movie", download.mediaSourceID == id,
                                     download.localFileSize(in: fileFolder) != nil,
                                     localFile == fileFolder.appendingPathComponent(download.fileName) {
            await MainActor.run { UIDevice.current.userInterfaceIdiom == .phone }
        } else { false }
        let exactMobile = if canLoadMobileBitmap { try? await exactItem(id, type: "Movie") } else { nil as MediaItem? }
        let mobileSource = if let exactMobile, let source = exactMobile.canonicalMobileBitmapSource,
                              (try? await matchesMobileBitmapClock(download, localFile: localFile, item: exactMobile, source: source)) == true {
            source
        } else { nil as MediaItem.Source? }
        try Task.checkCancellation()
        let item = if let exact = exact ?? exactMobile { exact } else { try await server.item(id) }
        guard let source = OfflineSubtitleSource(movie: item, sourceID: download.mediaSourceID,
                                                 includeExtractableEmbeddedText: jellyfin, includeExternalPGS: jellyfin,
                                                 includeEmbeddedPGS: canPlayMatroska || mobileSource != nil) else { return [] }
        let episodeSource = exact?.mediaSources?.count == 1 && exact?.mediaSources?.first?.container?.lowercased() == "mp4"
            ? exact?.mediaSources?.first : nil
        let pending = source.tracks.filter { !stored.contains($0.id) }
        let canRenderPGS = if canPlayMatroska || mobileSource != nil { true } else if pending.contains(where: { $0.savedFormat == .pgs }) {
            (try? await AVURLAsset(url: localFile).load(.isPlayable)) == true
        } else { false }
        let client = PlaybackSubtitleClient(baseURL: server.session.baseURL, authorization: server.session.authorization,
                                            itemID: id, mediaSourceID: source.id)
        var files: [OfflineSubtitleDownload] = []
        var failure: Error?
        for track in pending {
            try Task.checkCancellation()
            guard track.savedFormat == .text || canRenderPGS else { continue }
            if track.isExtractedEmbeddedPGS, let mobileSource,
               mobileSource.mediaInformation?.tracks.filter({ $0.id == track.id }).count != 1 { continue }
            do {
                let metadata = track.isJellyfinExternalSubRip
                    && episodeSource?.mediaInformation?.tracks.filter({ $0.id == track.id }).count == 1
                    ? track.secondaryRestoreMetadata : nil
                let exactData = if metadata != nil { try? await client.loadExactTextData(trackID: track.id) } else { nil as Data? }
                try Task.checkCancellation()
                let data = if let exactData { exactData }
                    else if track.savedFormat == .pgs { try await client.loadPGSData(trackID: track.id) }
                    else { try await client.loadData(trackID: track.id) }
                let binding = if let metadata, let exactData {
                    OfflineJellyfinSecondarySubtitle(sourceID: source.id, metadata: metadata, data: exactData)
                } else { nil as OfflineJellyfinSecondarySubtitle? }
                files.append(OfflineSubtitleDownload(id: track.id, title: track.title, data: data, format: track.savedFormat,
                                                     extractedFromMediaSourceID: track.isExtractedEmbeddedPGS ? source.id : nil,
                                                     embeddedPGSMetadata: track.embeddedPGSMetadata, jellyfinSecondary: binding))
            } catch {
                failure = error
            }
        }
        if files.isEmpty, let failure { throw failure }
        return files
    }

    private func matchesMobileBitmapClock(_ download: DownloadedMedia, localFile: URL,
                                          item: MediaItem, source: MediaItem.Source) async throws -> Bool {
        guard source.id == download.mediaSourceID, let savedTicks = download.runtimeTicks,
              source.runtimeTicks == savedTicks, item.runtimeTicks == savedTicks, savedTicks > 0,
              let sourceVideo = source.mediaInformation?.tracks.first(where: { $0.kind == .video }),
              let width = sourceVideo.width, let height = sourceVideo.height else { return false }
        let asset = AVURLAsset(url: localFile)
        let (duration, playable) = try await asset.load(.duration, .isPlayable)
        let videos = try await asset.loadTracks(withMediaType: .video)
        let subtitles = try await asset.loadTracks(withMediaType: .subtitle)
        guard playable, subtitles.isEmpty, videos.count == 1, let video = videos.first else { return false }
        let (range, size, transform) = try await video.load(.timeRange, .naturalSize, .preferredTransform)
        let expected = Double(savedTicks) / 10_000_000
        return transform.isIdentity && size.width == 640 && size.height > 0
            && abs(Double(size.width / size.height) - Double(width) / Double(height)) < 0.02
            && abs(range.start.seconds) <= 0.04 && abs(range.duration.seconds - expected) <= 0.12
            && abs(duration.seconds - expected) <= 0.12
    }

    private func exactItem(_ id: String, type: String) async throws -> MediaItem {
        let request = try server.request(for: .detail(id))
        let (bytes, response) = try await MediaServer.stream(for: request, allowsRedirects: false)
        guard response.statusCode == 200, response.url == request.url else { throw MediaServerError.invalidResponse }
        let data = try await MediaServer.readBoundedBody(bytes, expectedLength: response.expectedContentLength,
                                                         limit: 1_048_576, oversizedError: MediaServerError.invalidResponse)
        let item = try JSONDecoder().decode(MediaItem.self, from: data)
        guard item.id == id, item.type == type else { throw MediaServerError.invalidResponse }
        return item
    }
}
#endif
