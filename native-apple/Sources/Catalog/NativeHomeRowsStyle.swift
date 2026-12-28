import SwiftUI

enum NativeHomeRowsStyle: String, CaseIterable, Identifiable {
    static let storageKey = "homeRowsStyle"

    case classic = "v1"
    case modern = "v2"
    case carousel

    var id: String { rawValue }

    var title: Text {
        switch self {
        case .classic: Text("Classic")
        case .modern: Text("Modern")
        case .carousel: Text("Carousel")
        }
    }

    var hint: Text {
        switch self {
        case .classic: Text("Fit more media on screen with compact cards.")
        case .modern: Text("Browse larger posters with titles underneath.")
        case .carousel: Text("See more about the current title as you browse posters.")
        }
    }

    func effectiveImageType(_ desired: NativeHomeRowImageType?, isAudio: Bool) -> NativeHomeRowImageType? {
        self == .classic && !isAudio ? desired : nil
    }

    struct Presentation {
        let wide: Bool
        let widthScale: CGFloat
        let showsDetails: Bool
    }

    func presentation(prefersWide: Bool, isAudio: Bool) -> Presentation {
        Presentation(wide: self == .classic && prefersWide, widthScale: self == .classic ? 1 : 1.18,
                     showsDetails: self == .carousel && !isAudio)
    }
}

struct NativeHomeMediaRow<Item: Identifiable, Tile: View>: View {
    let items: [Item]
    let style: NativeHomeRowsStyle
    let prefersWide: Bool
    let identifier: String
    let media: (Item) -> MediaItem
    var imageType: NativeHomeRowImageType? = nil
    var selectedPanelID: Item.ID? = nil
    var carouselMetadata: ((Item) -> String)? = nil
    var carouselDidScroll: (() -> Void)? = nil
    var returnFocus: Binding<Item.ID?>? = nil
    var onItemFocused: ((Item.ID) -> Void)? = nil
    @ViewBuilder let tile: (Item, Bool, NativeHomeRowImageType?) -> Tile
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var visible: Item.ID?
    #if os(tvOS)
    @FocusState private var focused: Item.ID?
    #endif

    var body: some View {
        let audioTypes: Set<String> = ["Audio", "AudioBook", "MusicAlbum", "MusicArtist"]
        let isAudio = items.allSatisfy { audioTypes.contains(media($0).type) }
        let artwork = style.effectiveImageType(imageType, isAudio: isAudio)
        let presentation = style.presentation(prefersWide: artwork.map { $0 != .poster } ?? prefersWide, isAudio: isAudio)
        VStack(alignment: .leading, spacing: 12) {
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: CatalogLayout.spacing) {
                    ForEach(items) { item in
                        card(item, presentation: presentation, artwork: artwork)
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
            .scrollPosition(id: presentation.showsDetails ? $visible : .constant(nil), anchor: .leading)
            .onChange(of: visible) { _, _ in carouselDidScroll?() }

            if presentation.showsDetails, let item = selectedItem {
                HomeCarouselTitlePanel(item: media(item), metadata: carouselMetadata?(item))
                    .padding(.horizontal, CatalogLayout.inset)
                    .accessibilityIdentifier("home.carousel.\(identifier)")
            }
        }
        #if os(tvOS)
        .onChange(of: focused) { _, id in
            if let id { onItemFocused?(id) }
        }
        .task(id: returnFocusTarget) {
            guard let returnFocusTarget else { return }
            await Task.yield()
            guard !Task.isCancelled else { return }
            focused = returnFocusTarget
            returnFocus?.wrappedValue = nil
        }
        #endif
    }

    #if os(tvOS)
    private var returnFocusTarget: Item.ID? {
        guard let target = returnFocus?.wrappedValue, items.contains(where: { $0.id == target }) else { return nil }
        return target
    }
    #endif

    private var selectedItem: Item? {
        #if os(tvOS)
        let selection = focused ?? selectedPanelID ?? visible
        #else
        let selection = selectedPanelID ?? visible
        #endif
        return items.first { $0.id == selection } ?? items.first
    }

    @ViewBuilder
    private func card(_ item: Item, presentation: NativeHomeRowsStyle.Presentation,
                      artwork: NativeHomeRowImageType?) -> some View {
        let width = presentation.wide ? CatalogLayout.wideShelfWidth(sizeClass) : CatalogLayout.posterWidth(sizeClass)
        let widthScale = artwork == .banner ? 1.4 : presentation.widthScale
        let content = tile(item, presentation.wide, artwork).frame(width: width * widthScale)
        #if os(tvOS)
        if presentation.showsDetails || returnFocus != nil || onItemFocused != nil {
            content.focused($focused, equals: item.id)
        }
        else { content }
        #else
        content
        #endif
    }
}

struct HomeCarouselTitlePanel: View {
    let item: MediaItem
    var metadata: String? = nil

    var body: some View {
        let caption = metadata ?? item.metadata
        VStack(alignment: .leading, spacing: 6) {
            Text(item.name)
                .nativeThemeFont(.headline)
                .nativeThemeTextGlow()
            if !caption.isEmpty {
                Text(caption)
                    .nativeThemeFont(.caption)
                    .foregroundStyle(.secondary)
            }
            if let overview = item.overview, !overview.isEmpty {
                Text(overview)
                    .nativeThemeFont(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background {
            Rectangle().fill(.regularMaterial)
                .nativeThemeCardFrame(defaultCornerRadius: 16)
        }
        .accessibilityElement(children: .combine)
    }
}
