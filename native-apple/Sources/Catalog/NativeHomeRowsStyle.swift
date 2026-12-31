import SwiftUI

extension EnvironmentValues {
    @Entry var homeCardPresentation: HomeCardPresentation? = nil
    @Entry var showsHomeUnwatchedCount = false
}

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

struct NativeHomeRowSeeAll {
    let libraryName: String
    let identifier: String
    let returnFocus: Binding<Bool>
    let open: () -> Void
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
    var seeAll: NativeHomeRowSeeAll? = nil
    var scrollReturn: Binding<Item.ID?>? = nil
    @ViewBuilder let tile: (Item, Bool, NativeHomeRowImageType?) -> Tile
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var visible: Item.ID?
    #if os(tvOS)
    @Environment(\.homeCardPresentation) private var localHomeCardPresentation
    @FocusState private var focused: Item.ID?
    @FocusState private var seeAllFocused: Bool
    #endif

    var body: some View {
        let audioTypes: Set<String> = ["Audio", "AudioBook", "MusicAlbum", "MusicArtist"]
        let isAudio = items.allSatisfy { audioTypes.contains(media($0).type) }
        let artwork = style.effectiveImageType(imageType, isAudio: isAudio)
        let presentation = style.presentation(prefersWide: artwork.map { $0 != .poster } ?? prefersWide, isAudio: isAudio)
        #if os(tvOS)
        let placesPanelBesideArtwork = presentation.showsDetails && localHomeCardPresentation != nil
        let layout = placesPanelBesideArtwork
            ? AnyLayout(HStackLayout(alignment: .top, spacing: 12))
            : AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
        layout {
            rowContents(presentation: presentation, artwork: artwork, placesPanelBesideArtwork: placesPanelBesideArtwork)
        }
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
        #else
        VStack(alignment: .leading, spacing: 12) {
            rowContents(presentation: presentation, artwork: artwork, placesPanelBesideArtwork: false)
        }
        #endif
    }

    @ViewBuilder
    private func rowContents(presentation: NativeHomeRowsStyle.Presentation, artwork: NativeHomeRowImageType?,
                             placesPanelBesideArtwork: Bool) -> some View {
        if seeAll != nil || scrollReturn != nil {
            ScrollViewReader { scroll in
                rail(presentation: presentation, artwork: artwork)
                #if os(iOS) || os(tvOS)
                .task(id: scrollReturn?.wrappedValue) {
                    guard let target = scrollReturn?.wrappedValue,
                          items.contains(where: { $0.id == target }) else { return }
                    scroll.scrollTo(target, anchor: .center)
                    #if os(tvOS)
                    await Task.yield()
                    guard !Task.isCancelled, scrollReturn?.wrappedValue == target else { return }
                    focused = target
                    #endif
                    scrollReturn?.wrappedValue = nil
                }
                #endif
                #if os(tvOS)
                .task(id: seeAll?.returnFocus.wrappedValue) {
                    guard let seeAll, seeAll.returnFocus.wrappedValue else { return }
                    scroll.scrollTo(seeAll.identifier, anchor: .trailing)
                    await Task.yield()
                    guard !Task.isCancelled, seeAll.returnFocus.wrappedValue else { return }
                    seeAllFocused = true
                    seeAll.returnFocus.wrappedValue = false
                }
                #endif
            }
        } else {
            rail(presentation: presentation, artwork: artwork)
        }

        if presentation.showsDetails, let item = selectedItem {
            let panel = HomeCarouselTitlePanel(item: media(item), metadata: carouselMetadata?(item))
                .accessibilityIdentifier("home.carousel.\(identifier)")
            if placesPanelBesideArtwork {
                panel
                    .containerRelativeFrame(.horizontal, count: 3, span: 1, spacing: 24)
                    .padding(.trailing, CatalogLayout.inset)
            } else {
                panel.padding(.horizontal, CatalogLayout.inset)
            }
        }
    }

    #if os(tvOS)
    private var returnFocusTarget: Item.ID? {
        guard let target = returnFocus?.wrappedValue, items.contains(where: { $0.id == target }) else { return nil }
        return target
    }
    #endif

    private var selectedItem: Item? {
        #if os(tvOS)
        if seeAllFocused { return items.last }
        let selection = focused ?? selectedPanelID ?? visible
        #else
        let selection = selectedPanelID ?? visible
        #endif
        return items.first { $0.id == selection } ?? items.first
    }

    private func rail(presentation: NativeHomeRowsStyle.Presentation, artwork: NativeHomeRowImageType?) -> some View {
        ScrollView(.horizontal) {
            LazyHStack(alignment: .top, spacing: CatalogLayout.spacing) {
                ForEach(items) { item in
                    card(item, presentation: presentation, artwork: artwork)
                }
                if let seeAll {
                    seeAllCard(seeAll, presentation: presentation, artwork: artwork)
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
    }

    private func seeAllCard(_ action: NativeHomeRowSeeAll, presentation: NativeHomeRowsStyle.Presentation,
                            artwork: NativeHomeRowImageType?) -> some View {
        let aspectRatio = artwork?.aspectRatio ?? (presentation.wide ? 16.0 / 9 : 2.0 / 3)
        return Button(action: action.open) {
            Color.clear
                .aspectRatio(aspectRatio, contentMode: .fit)
                .overlay {
                    Label("See All", systemImage: "square.grid.2x2")
                        .font(.headline)
                }
                .background(.quaternary)
                .nativeThemeCardFrame(defaultCornerRadius: 13)
                .frame(width: cardWidth(presentation: presentation, artwork: artwork))
        }
        #if os(tvOS)
        .buttonStyle(.card)
        .focused($seeAllFocused)
        #else
        .buttonStyle(.plain)
        #endif
        .accessibilityLabel("See All in \(action.libraryName)")
        .accessibilityIdentifier(action.identifier)
        .id(action.identifier)
    }

    private func cardWidth(presentation: NativeHomeRowsStyle.Presentation, artwork: NativeHomeRowImageType?) -> CGFloat {
        let width = presentation.wide ? CatalogLayout.wideShelfWidth(sizeClass) : CatalogLayout.posterWidth(sizeClass)
        return width * (artwork == .banner ? 1.4 : presentation.widthScale)
    }

    @ViewBuilder
    private func card(_ item: Item, presentation: NativeHomeRowsStyle.Presentation,
                      artwork: NativeHomeRowImageType?) -> some View {
        let content = tile(item, presentation.wide, artwork).frame(width: cardWidth(presentation: presentation, artwork: artwork))
        #if os(tvOS)
        if presentation.showsDetails || returnFocus != nil || scrollReturn != nil || onItemFocused != nil {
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
    @Environment(\.homeCardPresentation) private var homeCardPresentation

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
            if homeCardPresentation?.hidesDescription != true, let overview = item.overview, !overview.isEmpty {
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
