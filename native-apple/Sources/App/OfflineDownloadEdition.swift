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

    static func matchingOriginal(for movie: MediaItem, accountID: String, in folder: URL,
                                 among downloads: [DownloadedMedia]) -> DownloadedMedia? {
        guard movie.type == "Movie", movie.isPlayable, !movie.id.isEmpty, folder.isFileURL,
              movie.preferredTrackSelection?.isExplicit != true else { return nil }
        let selected = movie.preferredMediaSourceID ?? movie.id
        let sources = movie.mediaSources?.filter { $0.id.caseInsensitiveCompare(selected) == .orderedSame } ?? []
        guard sources.count == 1, let source = sources.first, source.container?.lowercased() == "mp4" else { return nil }
        let copies = downloads.filter { record in
            record.accountID == accountID && record.itemID == movie.id && record.mediaType == "Movie"
                && (record.quality ?? .original) == .original
                && record.mediaSourceID?.caseInsensitiveCompare(source.id) == .orderedSame
        }
        guard copies.count == 1, let record = copies.first,
              folder.appendingPathComponent(record.fileName).pathExtension.lowercased() == "mp4",
              record.localFileSize(in: folder) != nil else { return nil }
        return record
    }
}
#endif
