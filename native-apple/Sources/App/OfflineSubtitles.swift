#if os(iOS)
import Foundation

struct OfflineSubtitleRecord: Codable {
    let id: Int
    let title: String

    func file(in folder: URL, beside media: DownloadedMedia) -> URL? {
        guard id >= 0, !media.fileName.isEmpty,
              media.fileName == URL(fileURLWithPath: media.fileName).lastPathComponent else { return nil }
        return folder.appending(component: "\(media.fileName).caption-\(id).js")
    }

    func track(in folder: URL, beside media: DownloadedMedia) -> PlaybackSubtitleTrack? {
        guard let file = file(in: folder, beside: media),
              let values = try? file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey]),
              values.isRegularFile == true, values.isSymbolicLink != true,
              let size = values.fileSize, size > 0, size <= PlaybackSubtitleCues.maximumBytes else { return nil }
        return PlaybackSubtitleTrack(id: id, title: title, localFile: file)
    }
}

struct OfflineSubtitleDownload {
    let id: Int
    let title: String
    let data: Data
}

struct OfflineSubtitleSource {
    let id: String
    let tracks: [PlaybackSubtitleTrack]

    init?(movie: MediaItem, sourceID: String?, includeExtractableEmbeddedText: Bool = false) {
        let sources = movie.mediaSources ?? []
        let selected = sourceID.map { id in sources.first { $0.id == id } } ?? sources.first
        guard let source = selected else { return nil }
        self.id = source.id
        let streams = source.subtitleStreams
        let hasExactSource = sourceID != nil || sources.count == 1
        let embedded = includeExtractableEmbeddedText && hasExactSource ? streams?.extractableEmbeddedText : nil
        tracks = (streams?.tracks ?? []) + (embedded ?? [])
    }
}

struct OfflineSubtitleClient {
    let server: MediaServer

    func captions(for download: DownloadedMedia, excluding stored: Set<Int>) async throws -> [OfflineSubtitleDownload] {
        guard download.accountID == server.session.accountID, let id = download.itemID,
              let source = OfflineSubtitleSource(movie: try await server.item(id), sourceID: download.mediaSourceID,
                                                 includeExtractableEmbeddedText: server.session.kind == .jellyfin) else { return [] }
        let client = PlaybackSubtitleClient(baseURL: server.session.baseURL, authorization: server.session.authorization,
                                            itemID: id, mediaSourceID: source.id)
        var files: [OfflineSubtitleDownload] = []
        var failure: Error?
        for track in source.tracks where !stored.contains(track.id) {
            try Task.checkCancellation()
            do {
                let data = try await client.loadData(trackID: track.id)
                files.append(OfflineSubtitleDownload(id: track.id, title: track.title, data: data))
            } catch {
                failure = error
            }
        }
        if files.isEmpty, let failure { throw failure }
        return files
    }
}
#endif
