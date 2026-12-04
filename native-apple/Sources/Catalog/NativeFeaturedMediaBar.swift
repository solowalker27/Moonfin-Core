import AVFoundation
import SwiftUI

struct FeaturedMediaBarSelection {
    enum Movement { case previous, next, automatic }

    private var selectedID: String?

    static func titles(in items: [MediaItem], limit: NativeMediaBarSourceSettings.ItemCount = .ten) -> [MediaItem] {
        var seen: Set<String> = []
        var featured: [MediaItem] = []
        for item in items where !item.id.isEmpty && (item.type == "Movie" || item.type == "Series") {
            guard seen.insert(item.id).inserted else { continue }
            featured.append(item)
            if featured.count == limit.rawValue { break }
        }
        return featured
    }

    func activeIndex<T: Identifiable>(in titles: [T]) -> Int? where T.ID == String {
        titles.firstIndex { $0.id == selectedID } ?? titles.indices.first
    }

    func active<T: Identifiable>(in titles: [T]) -> T? where T.ID == String { activeIndex(in: titles).map { titles[$0] } }

    func target<T: Identifiable>(_ movement: Movement, in titles: [T], mode: NativeMediaBarMode) -> T? where T.ID == String {
        guard mode != .off, titles.count > 1, let index = activeIndex(in: titles) else { return nil }
        switch movement {
        case .previous:
            return index > 0 ? titles[index - 1] : nil
        case .automatic where mode == .bookshelf && index == titles.count - 1:
            return nil
        case .next, .automatic:
            return titles[(index + 1) % titles.count]
        }
    }

    @discardableResult
    mutating func move<T: Identifiable>(_ movement: Movement, in titles: [T], mode: NativeMediaBarMode) -> Bool where T.ID == String {
        guard let item = target(movement, in: titles, mode: mode) else { return false }
        selectedID = item.id
        return true
    }

    mutating func select<T: Identifiable>(_ id: String, from titles: [T]) where T.ID == String {
        guard titles.contains(where: { $0.id == id }) else { return }
        selectedID = id
    }
}

struct NativeFeaturedMediaBar: View {
    let catalog: CatalogModel
    let titles: [NativeMediaBarSlide]
    let mode: NativeMediaBarMode
    let height: CGFloat
    let inset: CGFloat
    var open: ((NativeMediaBarSlide) -> Void)?
    @Binding var selection: FeaturedMediaBarSelection
    var onFocusChanged: ((Bool) -> Void)? = nil
    var playbackAction: ((NativeMediaBarSlide) -> (() -> Void)?)? = nil
    var previewPlayer: AVPlayer? = nil
    var releaseBadges: [String: NativeMediaBarReleaseBadge] = [:]
    var ratingOptions = NativeMediaBarRatingPreferences()
    var ratingScores: [MediaBarMDBListClient.Title: MediaBarMDBListClient.Scores] = [:]
    @Environment(\.locale) private var locale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    #if os(tvOS)
    @FocusState private var focused: String?
    #endif

    var body: some View {
        GeometryReader { geometry in
            if let active = selection.active(in: titles) {
                ScrollViewReader { reader in
                    ScrollView(.horizontal) {
                        HStack(alignment: .center, spacing: 10) {
                            ForEach(titles) { item in
                                titleButton(item, active: item.id == active.id, viewportWidth: geometry.size.width)
                            }
                        }
                        .padding(.horizontal, inset)
                        .frame(minWidth: geometry.size.width, minHeight: height)
                        .scrollTargetLayout()
                    }
                    .scrollIndicators(.hidden)
                    .scrollTargetBehavior(.viewAligned)
                    .onChange(of: [mode.id, active.id], initial: true) {
                        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.22)) {
                            reader.scrollTo(active.id, anchor: .center)
                        }
                    }
                    #if os(tvOS)
                    .focusSection()
                    .onChange(of: focused) { _, id in
                        if let id { selection.select(id, from: titles) }
                        onFocusChanged?(id != nil)
                    }
                    .onDisappear { onFocusChanged?(false) }
                    #endif
                }
            }
        }
        .frame(height: height)
        .background {
            if mode == .bookshelf {
                RoundedRectangle(cornerRadius: 20)
                    .fill(.thinMaterial)
                    .overlay(alignment: .bottom) {
                        Capsule().fill(.quaternary).frame(height: 4).padding(.horizontal, inset)
                    }
                    .padding(.horizontal, inset)
                    .accessibilityHidden(true)
            }
        }
    }

    private func titleButton(_ item: NativeMediaBarSlide, active: Bool, viewportWidth: CGFloat) -> some View {
        let additional = MediaBarMDBListClient.Title(item).flatMap { ratingScores[$0] } ?? [:]
        let ratings = active ? NativeMediaBarRatingPresentation(slide: item, mode: mode, options: ratingOptions,
                                                                additional: additional) : nil
        return Button {
            if active {
                open?(item)
            } else {
                selection.select(item.id, from: titles)
            }
        } label: {
            if mode == .bookshelf {
                bookshelfTile(item, active: active, viewportWidth: viewportWidth)
            } else {
                galleryTile(item, active: active, viewportWidth: viewportWidth, ratings: ratings)
            }
        }
        #if os(tvOS)
        .buttonStyle(.card)
        .focused($focused, equals: item.id)
        #else
        .buttonStyle(.plain)
        #endif
        .accessibilityLabel(item.name)
        .accessibilityValue(nativeMediaBarAccessibilityValue(release: active ? releaseBadges[item.id] : nil, ratings: ratings,
                                                             playingTrailer: active && previewPlayer != nil, locale: locale))
        .accessibilityHint(active ? "Opens details" : "Shows in Media Bar")
        .accessibilityAddTraits(active ? .isSelected : [])
        .accessibilityIdentifier(active ? "catalog.featured" : "home.mediaBar.\(mode.id).\(item.id)")
        .featuredPlaybackAction(active ? playbackAction?(item) : nil)
    }

    @ViewBuilder
    private func bookshelfTile(_ item: NativeMediaBarSlide, active: Bool, viewportWidth: CGFloat) -> some View {
        let coverHeight = height * 0.88
        if active {
            let width = min(coverHeight * 0.72, max(112, viewportWidth * 0.52))
            titleArtwork(item, wide: false, width: width, height: coverHeight, titleFont: .headline)
                .overlay(alignment: .leading) {
                    LinearGradient(colors: [.black.opacity(0.55), .clear], startPoint: .leading, endPoint: .trailing)
                        .frame(width: 9)
                        .accessibilityHidden(true)
                }
                .clipShape(.rect(cornerRadius: 12))
        } else {
            let spineHeight = coverHeight * 0.88
            RoundedRectangle(cornerRadius: 9)
                .fill(.linearGradient(colors: [.accentColor.opacity(0.52), .accentColor.opacity(0.21), .secondary.opacity(0.3)],
                                      startPoint: .leading, endPoint: .trailing))
                .frame(width: max(44, spineHeight * 0.17), height: spineHeight)
                .overlay {
                    Text(item.name).font(.caption.weight(.semibold)).lineLimit(1)
                        .frame(width: max(44, spineHeight - 18))
                        .rotationEffect(.degrees(-90))
                }
                .clipShape(.rect(cornerRadius: 9))
        }
    }

    private func galleryTile(_ item: NativeMediaBarSlide, active: Bool, viewportWidth: CGFloat,
                             ratings: NativeMediaBarRatingPresentation?) -> some View {
        let available = max(140, viewportWidth - 2 * inset)
        let width = active ? (titles.count == 1 ? available : available * 0.68) : max(68, available * 0.22)
        return titleArtwork(item, wide: true, width: width, height: height * (active ? 0.94 : 0.79),
                            titleFont: active ? .title2 : .caption, previewPlayer: active ? previewPlayer : nil,
                            releaseBadge: active ? releaseBadges[item.id] : nil, ratings: ratings)
            .clipShape(.rect(cornerRadius: active ? 20 : 12))
    }

    private func titleArtwork(_ item: NativeMediaBarSlide, wide: Bool, width: CGFloat, height: CGFloat,
                              titleFont: Font, previewPlayer: AVPlayer? = nil,
                              releaseBadge: NativeMediaBarReleaseBadge? = nil,
                              ratings: NativeMediaBarRatingPresentation? = nil) -> some View {
        NativeMediaBarArtwork(catalog: catalog, slide: item, wide: wide)
            .frame(width: width, height: height)
            .mediaBarPreviewVideo(previewPlayer)
            .overlay {
                LinearGradient(colors: [.clear, .black.opacity(0.2), .black.opacity(0.86)], startPoint: .top, endPoint: .bottom)
                    .accessibilityHidden(true)
            }
            .overlay(alignment: .bottomLeading) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(item.name).font(titleFont.bold()).lineLimit(2)
                    if let releaseBadge { NativeMediaBarReleaseLine(badge: releaseBadge) }
                    if let ratings { NativeMediaBarRatingsRow(presentation: ratings) }
                }
                .foregroundStyle(.white)
                .padding(10)
            }
    }
}
