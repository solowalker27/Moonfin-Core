import SwiftUI

struct MediaArtwork: View {
    let catalog: CatalogModel
    let item: MediaItem
    var wide = false
    var prominent = false

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            Group {
                if let url = catalog.server?.artwork(for: item, wide: wide) {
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
    let open: (MediaItem) -> Void

    var body: some View {
        let current = catalog.resolved(item)
        let activate = { open(current) }
        Button(action: activate) {
            VStack(alignment: .leading, spacing: 6) {
                Color.clear
                    .aspectRatio(wide ? 16 / 9.0 : aspectRatio, contentMode: .fit)
                    .overlay { MediaArtwork(catalog: catalog, item: current, wide: wide) }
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
                        if current.progress > 0, current.userData?.played != true {
                            ProgressView(value: current.progress)
                                .tint(.white)
                                .padding(8)
                                .accessibilityHidden(true)
                        }
                    }
                    .clipShape(.rect(cornerRadius: 13))
                Text(current.name)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(2)
                    .foregroundStyle(.primary)
                if !current.metadata.isEmpty {
                    Text(current.metadata)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        #if os(tvOS)
        .buttonStyle(.card)
        #else
        .buttonStyle(.plain)
        #endif
        .accessibilityLabel(current.name)
        .accessibilityHint(current.metadata)
        .accessibilityIdentifier("catalog.item.\(current.id)")
        .modifier(RemoteCatalogTileFocus(activate: activate))
    }

    private var aspectRatio: Double {
        ["MusicAlbum", "MusicArtist", "Audio", "Person", "Photo"].contains(item.type) ? 1 : 2.0 / 3
    }
}

struct MediaShelf: View {
    let catalog: CatalogModel
    let shelf: CatalogModel.Shelf
    let open: (MediaItem) -> Void
    var hideFromContinueWatching: ((MediaItem) -> Void)? = nil
    var seeAll: (() -> Void)? = nil
    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(shelf.title)
                    .font(.title2.bold())
                    .accessibilityAddTraits(.isHeader)
                if let seeAll {
                    Spacer()
                    Button("See All", systemImage: "chevron.forward", action: seeAll)
                        .accessibilityLabel("See All in \(shelf.title)")
                }
            }
            .padding(.horizontal, CatalogLayout.inset)
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: CatalogLayout.spacing) {
                    ForEach(shelf.items) { item in
                        MediaTile(catalog: catalog, item: item, wide: shelf.wide, open: open)
                            .frame(width: cardWidth)
                            .contextMenu {
                                if let hideFromContinueWatching {
                                    Button("Hide from Continue Watching", systemImage: "eye.slash") {
                                        hideFromContinueWatching(item)
                                    }
                                }
                            }
                    }
                }
                .scrollTargetLayout()
                .padding(.horizontal, CatalogLayout.inset)
                #if os(tvOS)
                .padding(.vertical, 10)
                #endif
            }
            .scrollIndicators(.hidden)
            .scrollTargetBehavior(.viewAligned)
        }
        #if os(tvOS)
        .focusSection()
        #endif
    }

    private var cardWidth: CGFloat {
        shelf.wide ? CatalogLayout.wideShelfWidth(sizeClass) : CatalogLayout.posterWidth(sizeClass)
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
