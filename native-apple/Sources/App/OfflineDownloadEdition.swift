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
#endif
