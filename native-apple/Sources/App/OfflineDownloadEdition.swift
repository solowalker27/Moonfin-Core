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
}
#endif
