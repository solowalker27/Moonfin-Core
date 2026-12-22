#if os(iOS)
import AVFoundation
import Foundation
#if MOONFIN_AETHER_COMPATIBILITY
import UIKit
#endif

struct OfflineSubtitleRecord: Codable {
    let id: Int
    let title: String
    var format: SavedSubtitleFormat? = nil
    var extractedFromMediaSourceID: String? = nil
    var embeddedPGSMetadata: EmbeddedPGSMetadata? = nil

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
        return PlaybackSubtitleTrack(id: id, title: title, localFile: file,
                                     supportsSecondary: savedFormat == .text, savedFormat: savedFormat,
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

    static func readable(_ files: [Self]) async -> [Self] {
        files.filter { file in
            guard !Task.isCancelled else { return false }
            if file.format == .pgs { return (try? PGSSubtitleTimeline(data: file.data)) != nil }
            return (try? PlaybackSubtitleCues.readable(file.data)) != nil
        }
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
        guard let source = OfflineSubtitleSource(movie: try await server.item(id), sourceID: download.mediaSourceID,
                                                 includeExtractableEmbeddedText: jellyfin, includeExternalPGS: jellyfin,
                                                 includeEmbeddedPGS: canPlayMatroska) else { return [] }
        let pending = source.tracks.filter { !stored.contains($0.id) }
        let canRenderPGS = if canPlayMatroska { true } else if pending.contains(where: { $0.savedFormat == .pgs }) {
            (try? await AVURLAsset(url: localFile).load(.isPlayable)) == true
        } else { false }
        let client = PlaybackSubtitleClient(baseURL: server.session.baseURL, authorization: server.session.authorization,
                                            itemID: id, mediaSourceID: source.id)
        var files: [OfflineSubtitleDownload] = []
        var failure: Error?
        for track in pending {
            try Task.checkCancellation()
            guard track.savedFormat == .text || canRenderPGS else { continue }
            do {
                let data = if track.savedFormat == .pgs { try await client.loadPGSData(trackID: track.id) }
                    else { try await client.loadData(trackID: track.id) }
                files.append(OfflineSubtitleDownload(id: track.id, title: track.title, data: data, format: track.savedFormat,
                                                     extractedFromMediaSourceID: track.isExtractedEmbeddedPGS ? source.id : nil,
                                                     embeddedPGSMetadata: track.embeddedPGSMetadata))
            } catch {
                failure = error
            }
        }
        if files.isEmpty, let failure { throw failure }
        return files
    }
}
#endif
