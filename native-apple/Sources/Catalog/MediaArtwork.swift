import SwiftUI

struct MediaArtwork: View {
    let catalog: CatalogModel
    let item: MediaItem
    var wide = false
    var prominent = false
    var homeImageType: NativeHomeRowImageType? = nil

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            Group {
                if let server = catalog.server,
                   let url = homeImageType.flatMap({ server.homeRowArtwork(for: item, type: $0) })
                        ?? server.artwork(for: item, wide: wide) {
                    AsyncImage(url: url) { phase in
                        if let image = phase.image {
                            image.resizable().scaledToFill()
                        } else {
                            placeholder
                        }
                    }
                } else {
                    placeholder
                }
            }
            .frame(width: size.width, height: size.height)
            .clipped()
        }
        .accessibilityHidden(true)
    }

    private var placeholder: some View {
        let colors = switch item.artworkSymbol {
        case "film": [Color(red: 0.12, green: 0.22, blue: 0.36), Color(red: 0.24, green: 0.10, blue: 0.28)]
        case "tv": [Color(red: 0.12, green: 0.31, blue: 0.29), Color(red: 0.09, green: 0.14, blue: 0.28)]
        case "music.note": [Color(red: 0.31, green: 0.16, blue: 0.36), Color(red: 0.14, green: 0.13, blue: 0.26)]
        default: [Color(red: 0.19, green: 0.28, blue: 0.39), Color(red: 0.13, green: 0.18, blue: 0.25)]
        }
        return ZStack {
            LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)
            Image(systemName: item.artworkSymbol)
                .font(prominent ? .system(size: 54, weight: .light) : .title)
                .foregroundStyle(.white.opacity(0.75))
        }
    }
}

struct MediaTile: View {
    let catalog: CatalogModel
    let item: MediaItem
    var wide = false
    var homeImageType: NativeHomeRowImageType? = nil
    var playlistOccurrence: Int? = nil
    var boundsArtworkInteraction = false
    var accessibilityID: String? = nil
    var subtitle: String? = nil
    var libraryPoster: LibraryPosterPresentation? = nil
    let open: (MediaItem) -> Void
    @Environment(\.homeCardPresentation) private var homeCardPresentation
    @Environment(\.showsHomeUnwatchedCount) private var showsHomeUnwatchedCount
    @Environment(\.locale) private var locale

    var body: some View {
        let current = catalog.resolved(item)
        let caption = subtitle ?? current.metadata
        let progress: Double? = if let libraryPoster {
            libraryPoster.progress(for: current)
        } else if homeCardPresentation?.hidesWatchProgress != true && current.progress > 0 && current.userData?.played != true {
            current.progress
        } else {
            nil
        }
        let unwatched = if let libraryPoster {
            libraryPoster.unwatchedCount(for: current) ?? 0
        } else {
            showsHomeUnwatchedCount && current.type == "Series" && current.userData?.played != true
                ? current.userData?.unplayedItemCount ?? 0 : 0
        }
        let activate = { open(current) }
        let titleID = "catalog.item.\(current.id)"
        let identifier = playlistOccurrence.map { "\(titleID).occurrence.\($0)" } ?? titleID
        Button(action: activate) {
            VStack(alignment: .leading, spacing: 6) {
                Color.clear
                    .aspectRatio(homeImageType?.aspectRatio ?? (wide ? 16 / 9.0 : aspectRatio), contentMode: .fit)
                    .overlay {
                        MediaArtwork(catalog: catalog, item: current, wide: wide, homeImageType: homeImageType)
                            .allowsHitTesting(!boundsArtworkInteraction)
                    }
                    .overlay(alignment: .topLeading) {
                        if unwatched > 0 {
                            Text(unwatched > 99 ? 99.formatted(.number.locale(locale)) + "+" : unwatched.formatted(.number.locale(locale)))
                                .font(.caption.weight(.semibold))
                                .monospacedDigit()
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5)
                                .foregroundStyle(.white)
                                .background(.ultraThinMaterial, in: .capsule)
                                .padding(6)
                                .accessibilityHidden(true)
                        }
                    }
                    .overlay(alignment: .topTrailing) {
                        if current.userData?.isFavorite == true {
                            Image(systemName: "heart.fill")
                                .font(.caption.weight(.semibold))
                                .padding(7)
                                .foregroundStyle(.white)
                                .background(.ultraThinMaterial, in: .circle)
                                .padding(6)
                                .accessibilityHidden(true)
                        }
                    }
                    .overlay(alignment: .bottom) {
                        if let progress {
                            ProgressView(value: progress)
                                .tint(.white)
                                .padding(8)
                                .accessibilityHidden(true)
                        }
                    }
                    .nativeThemeCardFrame(defaultCornerRadius: 13)
                Text(current.name)
                    .nativeThemeFont(.subheadline, weight: .semibold)
                    .lineLimit(2)
                    .foregroundStyle(.primary)
                if !caption.isEmpty {
                    Text(caption)
                        .nativeThemeFont(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(boundsArtworkInteraction ? .interaction : [], Rectangle())
        }
        #if os(tvOS)
        .buttonStyle(.card)
        #else
        .buttonStyle(.plain)
        #endif
        .accessibilityLabel(current.name)
        .accessibilityValue(accessibilityWatchValue(unwatched: unwatched, progress: progress))
        .accessibilityHint(caption)
        .accessibilityIdentifier(accessibilityID ?? identifier)
        .modifier(RemoteCatalogTileFocus(activate: activate))
    }

    private func accessibilityWatchValue(unwatched: Int, progress: Double?) -> String {
        let progressLabel = progress.map {
            if libraryPoster != nil {
                return $0.formatted(.percent.precision(.fractionLength(0)).locale(locale))
            }
            return $0.formatted(.percent.locale(locale))
        }
        if unwatched > 0 {
            let label = String(localized: LocalizedStringResource("Unwatched", locale: locale))
            let count = "\(label): \(unwatched.formatted(.number.locale(locale)))"
            if libraryPoster != nil, let progressLabel { return count + " · " + progressLabel }
            return count
        }
        guard homeCardPresentation != nil || libraryPoster != nil else { return "" }
        return progressLabel ?? ""
    }

    private var aspectRatio: Double {
        ["MusicAlbum", "MusicArtist", "Audio", "Person", "Photo"].contains(item.type) ? 1 : 2.0 / 3
    }
}

struct PlaylistShelfOccurrence: Identifiable {
    struct ID: Hashable {
        let mediaID: String
        let occurrence: Int
    }

    let id: ID
    let item: MediaItem

    static func ordered(_ items: [MediaItem]) -> [Self] {
        var occurrences: [String: Int] = [:]
        return items.map { item in
            let occurrence = occurrences[item.id, default: 0]
            occurrences[item.id] = occurrence + 1
            return .init(id: .init(mediaID: item.id, occurrence: occurrence), item: item)
        }
    }
}

struct DetailEpisodeActivityMenu {
    enum Row: String {
        case resume
        case nextUp = "next-up"
    }

    let episodeID: String
    let offersResume: Bool
    let offersNextUp: Bool
    struct Commands {
        let play: (() -> Void)?
        let playTitle: LocalizedStringKey
        let watched: Bool
        let favorite: Bool
        let setWatched: () -> Void
        let setFavorite: () -> Void
        let addToPlaylist: (() -> Void)?
        let goToSeries: (() -> Void)?
    }

    let disabled: Bool
    let hide: (Row) -> Void
    var commands: Commands? = nil

    @ViewBuilder var actions: some View {
        if let commands, let play = commands.play {
            button(commands.playTitle, icon: "play.fill", id: "play", action: play)
        }
        if let commands {
            button(commands.watched ? "Mark Unwatched" : "Mark Watched",
                   icon: commands.watched ? "eye.slash" : "eye", id: "watched", action: commands.setWatched)
        }
        if offersResume { button("Hide from Continue Watching", icon: "eye.slash", id: "hide-\(Row.resume.rawValue)") { hide(.resume) } }
        if offersNextUp { button("Hide from Next Up", icon: "eye.slash", id: "hide-\(Row.nextUp.rawValue)") { hide(.nextUp) } }
        if let commands {
            button(commands.favorite ? "Remove from Favorites" : "Add to Favorites",
                   icon: commands.favorite ? "heart.fill" : "heart", id: "favorite", action: commands.setFavorite)
            if let add = commands.addToPlaylist {
                button("Add to Playlist", icon: "music.note.list", id: "playlist", action: add)
            }
            if let goToSeries = commands.goToSeries {
                button("Go to Series", icon: "tv", id: "series", action: goToSeries)
            }
        }
    }

    private func button(_ title: LocalizedStringKey, icon: String, id: String, action: @escaping () -> Void) -> some View {
        Button(title, systemImage: icon, action: action)
            .disabled(disabled)
            .accessibilityIdentifier("detail.episode.\(id).\(episodeID)")
    }
}

struct MediaShelf: View {
    let catalog: CatalogModel
    let shelf: CatalogModel.Shelf
    let open: (MediaItem) -> Void
    var openDetails: ((MediaItem) -> Void)? = nil
    var playFromMenu: ((MediaItem) -> Void)? = nil
    var remotePlaybackAction: ((MediaItem) -> (() -> Bool)?)? = nil
    var restoresRemotePlaybackFocus = true
    var hideFromContinueWatching: ((MediaItem) -> Void)? = nil
    var canHideFromContinueWatching: (MediaItem) -> Bool = { _ in true }
    var hideFromNextUp: ((MediaItem) -> Void)? = nil
    var seeAll: (() -> Void)? = nil
    var rowStyle = NativeHomeRowsStyle.classic
    var imageType: NativeHomeRowImageType? = nil
    var loadMore: (() -> Void)? = nil
    var loadingMore = false
    var preservesPlaylistOccurrences = false
    var retryingMore = false
    var loadMoreIdentifier = "home.activity.loadMore"
    var hideActionTitle: LocalizedStringKey = "Hide from Continue Watching"
    var onItemFocused: ((String) -> Void)? = nil
    var seeAllCard: NativeHomeRowSeeAll? = nil
    var removeFromFavorites: ((MediaItem) -> Void)? = nil
    var changeLatestFavorite: ((MediaItem, Bool) -> Void)? = nil
    var playHomeItem: ((MediaItem) -> Void)? = nil
    var openSeries: ((MediaItem) -> Void)? = nil
    var markActivityWatched: ((MediaItem) -> Void)? = nil
    var returnFocus: Binding<String?>? = nil
    var scrollReturn: Binding<String?>? = nil
    var detailEpisodeActivity: ((MediaItem) -> DetailEpisodeActivityMenu?)? = nil
    var detailEpisodeReturnFocus: Binding<String?>? = nil
    @Environment(\.kidsModePolicy) private var kidsModePolicy
    #if os(tvOS)
    @Environment(\.tvPlaybackIsPresented) private var tvPlaybackIsPresented
    @FocusState private var remotePlaybackFocus: String?
    @State private var remotePlaybackReturnID: String?
    @State private var contextualCardFocus: String?
    #endif

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(shelf.title)
                    .nativeThemeFont(.title2, weight: .bold)
                    .nativeThemeTextGlow()
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("catalog.shelf.heading.\(shelf.id)")
                if seeAll != nil || loadMore != nil { Spacer() }
                if let loadMore {
                    Button(action: loadMore) {
                        if loadingMore {
                            ProgressView("Loading More")
                        } else if retryingMore {
                            Label("Try Again", systemImage: "arrow.clockwise")
                        } else {
                            Label("Load More", systemImage: "chevron.forward")
                        }
                    }
                    .disabled(loadingMore)
                    .accessibilityIdentifier(loadMoreIdentifier)
                }
                if let seeAll {
                    Button("See All", systemImage: "chevron.forward", action: seeAll)
                        .accessibilityLabel("See All in \(shelf.title)")
                }
            }
            .padding(.horizontal, CatalogLayout.inset)
            if preservesPlaylistOccurrences {
                let entries = PlaylistShelfOccurrence.ordered(shelf.items)
                NativeHomeMediaRow(items: entries, style: rowStyle, prefersWide: shelf.wide,
                    identifier: shelf.id, media: { catalog.resolved($0.item) }, imageType: imageType) { row, wide, artwork in
                    let occurrence = row.id.occurrence
                    tileWithMenu(row.item, wide: wide, artwork: artwork, playlistOccurrence: occurrence == 0 ? nil : occurrence)
                }
            } else {
                NativeHomeMediaRow(items: shelf.items, style: rowStyle, prefersWide: shelf.wide,
                    identifier: shelf.id.replacingOccurrences(of: "builtin:", with: ""), media: catalog.resolved,
                    imageType: imageType, returnFocus: returnFocus, onItemFocused: rowItemFocused,
                    seeAll: seeAllCard, scrollReturn: scrollReturn) { item, wide, artwork in
                    tileWithMenu(item, wide: wide, artwork: artwork)
                }
            }
        }
        #if os(tvOS)
        .focusSection()
        .task(id: tvPlaybackIsPresented) {
            guard let remotePlaybackReturnID else { return }
            guard restoresRemotePlaybackFocus else {
                self.remotePlaybackReturnID = nil
                return
            }
            remotePlaybackFocus = nil
            guard !tvPlaybackIsPresented else { return }
            await Task.yield()
            guard !Task.isCancelled else { return }
            remotePlaybackFocus = remotePlaybackReturnID
            self.remotePlaybackReturnID = nil
        }
        .task(id: detailEpisodeReturnFocus?.wrappedValue) {
            guard let target = detailEpisodeReturnFocus?.wrappedValue,
                  shelf.items.contains(where: { $0.id == target }) else { return }
            remotePlaybackFocus = nil
            await Task.yield()
            guard !Task.isCancelled, detailEpisodeReturnFocus?.wrappedValue == target else { return }
            remotePlaybackFocus = target
            detailEpisodeReturnFocus?.wrappedValue = nil
        }
        #endif
    }

    private var rowItemFocused: ((String) -> Void)? {
        #if os(tvOS)
        if changeLatestFavorite != nil || playHomeItem != nil || openSeries != nil || markActivityWatched != nil {
            return { id in
                contextualCardFocus = id
                onItemFocused?(id)
            }
        }
        #endif
        return onItemFocused
    }

    private func tileWithMenu(_ item: MediaItem, wide: Bool, artwork: NativeHomeRowImageType?,
                              playlistOccurrence: Int? = nil) -> some View {
        let detailActivity = detailEpisodeActivity?(item)
        return tile(item, wide: wide, artwork: artwork, playlistOccurrence: playlistOccurrence,
                    boundsArtworkInteraction: detailActivity != nil)
        .contextMenu {
            if let detailActivity { detailActivity.actions }
            let current = catalog.resolved(item)
            let hasBookmark = (current.userData?.positionTicks ?? 0) > 0 && current.userData?.played != true
            let playbackTitle: LocalizedStringKey = hasBookmark ? "Resume" : "Play"
            if let openDetails {
                Button("Go to Details", systemImage: "info.circle") { openDetails(item) }
                    .accessibilityIdentifier("home.activity.open-details")
            } else if let playFromMenu,
                      let playable = NativeMediaBarActivation.activityPlayableItem(current, policy: kidsModePolicy) {
                Button(playbackTitle, systemImage: "play.fill") { playFromMenu(playable) }
                    .accessibilityIdentifier("home.activity.play")
            }
            #if os(tvOS)
            if let markActivityWatched, contextualCardFocus == item.id, item.type == "Episode",
               catalog.resolved(item).userData?.played != true, let seriesID = item.seriesID,
               !seriesID.isEmpty, seriesID != item.id {
                Button("Mark Watched", systemImage: "eye") {
                    guard contextualCardFocus == item.id else { return }
                    markActivityWatched(item)
                }
                .accessibilityIdentifier(shelf.id == HomeLayout.nextUp ? "home.next-up.mark-watched" : "home.resume.mark-watched")
            }
            #endif
            if let hideFromContinueWatching, canHideFromContinueWatching(item) {
                Button(hideActionTitle, systemImage: "eye.slash") {
                    hideFromContinueWatching(item)
                }
            }
            if let hideFromNextUp, HomeVisibility.canHideFromNextUp(item) {
                Button("Hide from Next Up", systemImage: "eye.slash") { hideFromNextUp(item) }
                    .accessibilityIdentifier("home.activity.hide-next-up")
            }
            #if os(tvOS)
            let focusedCard = contextualCardFocus == item.id
            let playable = focusedCard && playHomeItem != nil
                ? NativeMediaBarActivation.homePlayableItem(current, policy: kidsModePolicy) : nil
            let favoriteState = focusedCard && item.type == "Movie" && changeLatestFavorite != nil
                ? current.userData?.isFavorite : nil
            let showsNamedActions = playable != nil || favoriteState != nil
            #else
            let showsNamedActions = false
            #endif
            if let removeFromFavorites, current.userData?.isFavorite == true, !showsNamedActions {
                Button("Remove from Favorites", systemImage: "heart.slash") { removeFromFavorites(item) }
            }
            #if os(tvOS)
            if showsNamedActions {
                Section(item.name) {
                    if let playHomeItem, let playable {
                        let isFavoriteShelf = shelf.id == HomeSupplement.favoriteMovies.id || shelf.id == HomeSupplement.favoriteEpisodes.id
                        Button(playbackTitle, systemImage: "play.fill") {
                            guard contextualCardFocus == item.id else { return }
                            playHomeItem(playable)
                        }
                        .accessibilityIdentifier(isFavoriteShelf ? "home.favorites.play" : "home.latest.play")
                    }
                    if let changeLatestFavorite, let favoriteState {
                        let label: LocalizedStringKey = favoriteState ? "Remove from Favorites" : "Add to Favorites"
                        Button(label, systemImage: favoriteState ? "heart.slash" : "heart") {
                            guard contextualCardFocus == item.id else { return }
                            changeLatestFavorite(item, !favoriteState)
                        }
                        .accessibilityIdentifier(favoriteState ? "home.latest.remove-favorite" : "home.latest.add-favorite")
                    } else if let removeFromFavorites, current.userData?.isFavorite == true {
                        Button("Remove from Favorites", systemImage: "heart.slash") {
                            guard contextualCardFocus == item.id else { return }
                            removeFromFavorites(item)
                        }
                    }
                    openSeriesAction(for: item)
                }
            } else {
                openSeriesAction(for: item)
            }
            #endif
        }
    }

    #if os(tvOS)
    @ViewBuilder
    private func openSeriesAction(for item: MediaItem) -> some View {
        if let openSeries, contextualCardFocus == item.id, item.type == "Episode",
           let seriesID = item.seriesID, !seriesID.isEmpty, seriesID != item.id {
            Button("Go to Series", systemImage: "tv") {
                guard contextualCardFocus == item.id else { return }
                openSeries(item)
            }
            .accessibilityIdentifier("home.activity.open-series")
        }
    }
    #endif

    @ViewBuilder
    private func tile(_ item: MediaItem, wide: Bool, artwork: NativeHomeRowImageType?, playlistOccurrence: Int?,
                      boundsArtworkInteraction: Bool) -> some View {
        let tile = MediaTile(catalog: catalog, item: item, wide: wide, homeImageType: artwork,
                             playlistOccurrence: playlistOccurrence,
                             boundsArtworkInteraction: boundsArtworkInteraction || changeLatestFavorite != nil
                                 || playHomeItem != nil || openSeries != nil || markActivityWatched != nil,
                             open: open)
        #if os(tvOS)
        if let play = remotePlaybackAction?(item) {
            tile
                .focused($remotePlaybackFocus, equals: item.id)
                .featuredPlaybackAction {
                    if play() { remotePlaybackReturnID = item.id }
                }
        } else {
            tile
        }
        #else
        tile
        #endif
    }
}

enum CatalogLayout {
    static func wideShelfWidth(_ sizeClass: UserInterfaceSizeClass?) -> CGFloat {
        #if os(tvOS)
        370
        #else
        sizeClass == .regular ? 300 : 218
        #endif
    }

    static func posterWidth(_ sizeClass: UserInterfaceSizeClass?) -> CGFloat {
        #if os(tvOS)
        230
        #else
        sizeClass == .regular ? 180 : 126
        #endif
    }

    #if os(tvOS)
    static let inset: CGFloat = 40
    static let spacing: CGFloat = 30
    static let gridMinimum: CGFloat = 200
    #else
    static let inset: CGFloat = 20
    static let spacing: CGFloat = 14
    static let gridMinimum: CGFloat = 105
    #endif
}
