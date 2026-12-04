import AVFoundation
import SwiftUI

enum NativeMediaBarMode: String, CaseIterable, Codable, Identifiable {
    case moonfin, makd, bookshelf, gallery, banner, aya, off

    var id: String { rawValue }
    var supportsMultipleTitles: Bool { self == .bookshelf || self == .gallery }
    var supportsReleaseBadges: Bool { self != .bookshelf && self != .off }

    var supportsRatings: Bool {
        switch self {
        case .moonfin, .makd, .gallery, .banner: true
        case .bookshelf, .aya, .off: false
        }
    }

    var supportsRatingLabels: Bool { supportsRatings && self != .banner }
    var supportsRatingBadges: Bool { self == .moonfin || self == .makd }

    var title: Text {
        switch self {
        case .moonfin: Text("Moonfin")
        case .makd: Text("MakD")
        case .bookshelf: Text("Bookshelf")
        case .gallery: Text("Gallery")
        case .banner: Text("Banner")
        case .aya: Text("Aya")
        case .off: Text("Off")
        }
    }

    var hint: Text {
        switch self {
        case .moonfin: Text("Large featured artwork with the title and details over it.")
        case .makd: Text("Large artwork with the title logo up front.")
        case .bookshelf: Text("Browse titles by their spines and turn a cover face out.")
        case .gallery: Text("Expand a featured title with more artwork beside it.")
        case .banner: Text("A shorter banner leaves more room for your Home rows.")
        case .aya: Text("Featured artwork in a framed panel above your rows.")
        case .off: Text("Home starts with your rows.")
        }
    }

    func cardHeight(relativeTo fullHeight: CGFloat) -> CGFloat? {
        switch self {
        case .moonfin, .makd, .bookshelf, .gallery: fullHeight
        case .banner: fullHeight * 0.58
        case .aya: fullHeight * 0.84
        case .off: nil
        }
    }
}

struct NativeMediaBarRotation: Codable, Equatable {
    enum Interval: Int, Codable, CaseIterable {
        case fiveSeconds = 5, tenSeconds = 10, fifteenSeconds = 15, thirtySeconds = 30
    }

    private enum CodingKeys: String, CodingKey { case autoAdvance, interval }

    var autoAdvance: Bool
    var interval: Interval

    init(autoAdvance: Bool = true, interval: Interval = .tenSeconds) {
        self.autoAdvance = autoAdvance
        self.interval = interval
    }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        autoAdvance = (try? fields.decode(Bool.self, forKey: .autoAdvance)) ?? true
        interval = (try? fields.decode(Interval.self, forKey: .interval)) ?? .tenSeconds
    }
}

struct NativeMediaBarPreferences: Codable {
    static let storageKey = "mediaBarModeByAccount"

    private var profiles: [String: NativeMediaBarMode] = [:]
    private var pending: NativeMediaBarMode?
    private var rotationByProfile: [String: NativeMediaBarRotation]?
    private var sourcesByProfile: [String: NativeMediaBarSourceSettings]?
    private var previewByProfile: [String: NativeMediaBarPreviewPreferences]?
    private var releaseBadgesByProfile: [String: Bool]?
    private var ratingPresentationByProfile: [String: NativeMediaBarRatingPreferences]?

    init(data: Data) {
        if let stored = try? JSONDecoder().decode(Self.self, from: data) { self = stored }
    }

    var data: Data { (try? JSONEncoder().encode(self)) ?? Data() }

    func mode(for accountID: String) -> NativeMediaBarMode { profiles[accountID] ?? .moonfin }

    func rotation(for accountID: String) -> NativeMediaBarRotation { rotationByProfile?[accountID] ?? .init() }

    mutating func setRotation(_ rotation: NativeMediaBarRotation, for accountID: String) {
        var preferences = rotationByProfile ?? [:]
        preferences[accountID] = rotation
        rotationByProfile = preferences
    }

    func sourceSettings(for accountID: String) -> NativeMediaBarSourceSettings? { sourcesByProfile?[accountID] }

    mutating func setSourceSettings(_ settings: NativeMediaBarSourceSettings, for accountID: String) {
        var sources = sourcesByProfile ?? [:]
        sources[accountID] = settings
        sourcesByProfile = sources
    }

    func preview(for accountID: String) -> NativeMediaBarPreviewPreferences { previewByProfile?[accountID] ?? .init() }

    mutating func setPreview(_ preview: NativeMediaBarPreviewPreferences, for accountID: String) {
        var preferences = previewByProfile ?? [:]
        preferences[accountID] = preview
        previewByProfile = preferences
    }

    func showsReleaseBadges(for accountID: String) -> Bool { releaseBadgesByProfile?[accountID] ?? true }

    mutating func setShowsReleaseBadges(_ enabled: Bool, for accountID: String) {
        var preferences = releaseBadgesByProfile ?? [:]
        preferences[accountID] = enabled
        releaseBadgesByProfile = preferences
    }

    func ratingPresentation(for accountID: String) -> NativeMediaBarRatingPreferences {
        ratingPresentationByProfile?[accountID] ?? .init()
    }

    mutating func setRatingPresentation(_ settings: NativeMediaBarRatingPreferences, for accountID: String) {
        var preferences = ratingPresentationByProfile ?? [:]
        preferences[accountID] = settings
        ratingPresentationByProfile = preferences
    }

    mutating func set(_ mode: NativeMediaBarMode, for accountID: String?) {
        if let accountID { profiles[accountID] = mode }
        else { pending = mode }
    }

    @discardableResult
    mutating func claimSetupChoice(for accountID: String) -> Bool {
        guard let pending else { return false }
        if profiles[accountID] == nil { profiles[accountID] = pending }
        self.pending = nil
        return true
    }
}

struct NativeMediaBarArtwork: View {
    let catalog: CatalogModel
    let slide: NativeMediaBarSlide
    let wide: Bool
    var prominent = false

    var body: some View {
        switch slide {
        case .local(let item):
            MediaArtwork(catalog: catalog, item: item, wide: wide, prominent: prominent)
        case .chart(let title, let backdrop, let owned, _):
            if let owned, owned.backdropImageTags?.contains(where: { !$0.isEmpty }) == true {
                MediaArtwork(catalog: catalog, item: owned, wide: wide, prominent: prominent)
            } else {
                ReleaseCalendarArtworkView(url: wide ? backdrop : title.posterURL ?? backdrop,
                                           symbol: title.kind == .tv ? "tv" : "film")
            }
        }
    }
}

struct NativeMediaBarReleaseLine: View {
    let badge: NativeMediaBarReleaseBadge
    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(badge.title).font(.caption.weight(.semibold))
            if showsDetail, let detail = badge.detail {
                Text(detail).font(.caption2.weight(.medium))
            }
        }
        .foregroundStyle(.white)
        .lineLimit(1)
        .accessibilityHidden(true)
    }

    private var showsDetail: Bool {
        #if os(tvOS)
        true
        #else
        sizeClass == .regular
        #endif
    }
}

struct NativeMediaBarCard: View {
    let catalog: CatalogModel
    let item: NativeMediaBarSlide
    let mode: NativeMediaBarMode
    let height: CGFloat
    let inset: CGFloat
    var previewPlayer: AVPlayer? = nil
    var releaseBadge: NativeMediaBarReleaseBadge? = nil
    var ratings: NativeMediaBarRatingPresentation? = nil
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        switch mode {
        case .moonfin, .banner:
            standardCard
        case .makd:
            NativeMakDMediaBar(catalog: catalog, item: item, height: height, inset: inset, previewPlayer: previewPlayer,
                               releaseBadge: releaseBadge, ratings: ratings)
        case .aya:
            NativeAyaMediaBar(catalog: catalog, item: item, height: height, inset: inset, previewPlayer: previewPlayer,
                               releaseBadge: releaseBadge)
        case .bookshelf, .gallery, .off:
            EmptyView()
        }
    }

    private var standardCard: some View {
        NativeMediaBarArtwork(catalog: catalog, slide: item, wide: true, prominent: true)
            .frame(height: height)
            .mediaBarPreviewVideo(previewPlayer)
            .overlay {
                if hasSideTitle {
                    LinearGradient(colors: [.black.opacity(0.87), .black.opacity(0.18), .clear],
                                   startPoint: .leading, endPoint: .trailing)
                } else {
                    LinearGradient(colors: [.clear, .black.opacity(0.12), .black.opacity(0.9)],
                                   startPoint: .top, endPoint: .bottom)
                }
            }
            .overlay(alignment: hasSideTitle ? .leading : .bottomLeading) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(item.name)
                        .nativeThemeFont(mode == .banner ? .title2 : .largeTitle, weight: .bold)
                        .nativeThemeTextGlow()
                        .lineLimit(2)
                    if let releaseBadge { NativeMediaBarReleaseLine(badge: releaseBadge) }
                    if !item.metadata.isEmpty && !(mode == .banner && dynamicTypeSize.isAccessibilitySize) {
                        Text(item.metadata).nativeThemeFont(.subheadline, weight: .medium).foregroundStyle(.white.opacity(0.86))
                    }
                    if let ratings { NativeMediaBarRatingsRow(presentation: ratings) }
                }
                .multilineTextAlignment(.leading)
                .foregroundStyle(.white)
                .padding(inset)
            }
            .clipShape(.rect(cornerRadius: mode == .banner ? 18 : 24))
    }

    private var hasSideTitle: Bool { mode == .banner && !dynamicTypeSize.isAccessibilitySize }
}
