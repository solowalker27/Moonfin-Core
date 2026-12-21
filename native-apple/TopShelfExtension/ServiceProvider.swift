import OSLog
import TVServices

final class ServiceProvider: TVTopShelfContentProvider {
    private let log = Logger(subsystem: "org.moonfin.native.tv.topshelf", category: "TopShelf")

    override func loadTopShelfContent(completionHandler: @escaping ((any TVTopShelfContent)?) -> Void) {
        guard let store = JellyfinTVTopShelfStore.shared else {
            log.error("Top Shelf shared container unavailable")
            completionHandler(nil)
            return
        }
        guard let snapshot = store.read() else {
            log.notice("Top Shelf showing the app banner")
            completionHandler(nil)
            return
        }
        let items = snapshot.items.map { tile -> TVTopShelfCarouselItem in
            let item = TVTopShelfCarouselItem(identifier: tile.id)
            item.title = tile.title
            item.contextTitle = "Latest Media"
            item.displayAction = TVTopShelfAction(url: tile.displayURL)
            if let playURL = tile.playURL {
                item.playAction = TVTopShelfAction(url: playURL)
            }
            if let imageURL = store.imageURL(for: tile) {
                item.setImageURL(imageURL, for: [.screenScale1x, .screenScale2x])
            }
            return item
        }
        log.notice("Top Shelf read \(items.count, privacy: .public) authorized tiles")
        completionHandler(TVTopShelfCarouselContent(style: .actions, items: items))
    }
}
