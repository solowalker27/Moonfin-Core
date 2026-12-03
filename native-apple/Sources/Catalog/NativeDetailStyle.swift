import SwiftUI

enum NativeDetailStyle: String, CaseIterable, Codable, Identifiable {
    case classic
    case modern
    case spotlight
    case nouveau
    case minimalist
    case stage
    case premiere
    case quickLook
    case frost

    var id: String { rawValue }

    var title: Text {
        switch self {
        case .classic: Text("Classic")
        case .modern: Text("Modern")
        case .spotlight: Text("Spotlight")
        case .nouveau: Text("Nouveau")
        case .minimalist: Text("Minimalist")
        case .stage: Text("Stage")
        case .premiere: Text("Premiere")
        case .quickLook: Text("Quick Look")
        case .frost: Text("Frost")
        }
    }

    var hint: Text {
        switch self {
        case .classic: Text("A poster above the title on narrow screens and beside it on wider screens.")
        case .modern: Text("A wide backdrop and tabs for seasons, extras, and related titles.")
        case .spotlight: Text("Artwork and playback above cards that open their own sections.")
        case .nouveau: Text("Wide artwork with sections stacked below.")
        case .minimalist: Text("Artwork, Play, and episodes up front.")
        case .stage: Text("A poster and Play alongside title information on wider screens.")
        case .premiere: Text("Edge-to-edge artwork with the title and actions centered below.")
        case .quickLook: Text("Preview a title over your browsing screen, with full details a tap away.")
        case .frost: Text("A translucent detail panel with playback controls along the bottom.")
        }
    }

    func effective(for itemType: String) -> Self {
        switch itemType {
        case "Movie", "Series", "Season", "Episode", "Video", "MusicVideo", "Recording", "Trailer": self
        case "BoxSet" where self == .modern || self == .spotlight || self == .quickLook: self
        default: .nouveau
        }
    }

    static func premiereHeroHeight(for size: CGSize, fillsViewport: Bool) -> CGFloat {
        fillsViewport ? size.height : min(640, max(360, size.height * 0.62))
    }

    func opensQuickLook(for itemType: String) -> Bool { effective(for: itemType) == .quickLook }

    func fullPage(for itemType: String) -> Self {
        let style = effective(for: itemType)
        return style == .quickLook ? .modern : style
    }
}

struct NativeDetailStylePreferences: Codable {
    static let storageKey = "detailStyleByAccount"
    static let demoAccountID = "demo"

    private var profiles: [String: NativeDetailStyle] = [:]
    private var pending: NativeDetailStyle?

    init(data: Data) {
        if let stored = try? JSONDecoder().decode(Self.self, from: data) { self = stored }
    }

    var data: Data { (try? JSONEncoder().encode(self)) ?? Data() }

    func style(for accountID: String) -> NativeDetailStyle { profiles[accountID] ?? .nouveau }

    mutating func set(_ style: NativeDetailStyle, for accountID: String?) {
        if let accountID { profiles[accountID] = style }
        else { pending = style }
    }

    @discardableResult
    mutating func claimSetupChoice(for accountID: String) -> Bool {
        guard let pending else { return false }
        if profiles[accountID] == nil { profiles[accountID] = pending }
        self.pending = nil
        return true
    }
}

struct NativeTitleStage<Poster: View, Primary: View, Summary: View>: View {
    let posterWidth: CGFloat
    let summaryMinimum: CGFloat
    let poster: Poster
    let primary: Primary
    let summary: Summary
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        TitlePosterLayout(posterWidth: posterWidth, summaryMinimum: summaryMinimum,
                          stacks: dynamicTypeSize.isAccessibilitySize) {
            VStack(spacing: 12) {
                poster
                primary
            }
            summary
        }
    }
}

struct NativeTitleClassic<Poster: View, Summary: View, Actions: View>: View {
    let posterWidth: CGFloat
    let summaryMinimum: CGFloat
    let prefersStacked: Bool
    let poster: Poster
    let summary: Summary
    let actions: Actions
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        VStack(spacing: 18) {
            TitlePosterLayout(posterWidth: posterWidth, summaryMinimum: summaryMinimum,
                              stacks: prefersStacked || dynamicTypeSize.isAccessibilitySize, posterOnTrailingSide: true) {
                poster
                summary
            }
            actions
        }
    }
}

private struct TitlePosterLayout: Layout {
    let posterWidth: CGFloat
    let summaryMinimum: CGFloat
    let stacks: Bool
    var posterOnTrailingSide = false
    private let columnSpacing: CGFloat = 22
    private let rowSpacing: CGFloat = 18

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let proposedWidth = proposal.width ?? minimumColumnWidth
        let width = proposedWidth.isFinite ? max(0, proposedWidth) : minimumColumnWidth
        let columns = usesColumns(in: width)
        let (poster, summary) = proposals(in: width, columns: columns)
        let artwork = subviews[0].sizeThatFits(poster)
        let information = subviews[1].sizeThatFits(summary)
        let height = columns ? max(artwork.height, information.height) : artwork.height + rowSpacing + information.height
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let columns = usesColumns(in: bounds.width)
        let (poster, summary) = proposals(in: bounds.width, columns: columns)
        if columns && posterOnTrailingSide {
            subviews[0].place(at: CGPoint(x: bounds.maxX, y: bounds.maxY), anchor: .bottomTrailing, proposal: poster)
            subviews[1].place(at: CGPoint(x: bounds.minX, y: bounds.maxY), anchor: .bottomLeading, proposal: summary)
        } else if columns {
            subviews[0].place(at: bounds.origin, anchor: .topLeading, proposal: poster)
            subviews[1].place(at: CGPoint(x: bounds.minX + posterWidth + columnSpacing, y: bounds.minY),
                             anchor: .topLeading, proposal: summary)
        } else {
            subviews[0].place(at: CGPoint(x: bounds.midX, y: bounds.minY), anchor: .top, proposal: poster)
            let posterHeight = subviews[0].sizeThatFits(poster).height
            subviews[1].place(at: CGPoint(x: bounds.minX, y: bounds.minY + posterHeight + rowSpacing),
                             anchor: .topLeading, proposal: summary)
        }
    }

    private var minimumColumnWidth: CGFloat { posterWidth + columnSpacing + summaryMinimum }

    private func usesColumns(in width: CGFloat) -> Bool {
        !stacks && width >= minimumColumnWidth
    }

    private func proposals(in width: CGFloat, columns: Bool) -> (ProposedViewSize, ProposedViewSize) {
        (ProposedViewSize(width: min(posterWidth, width), height: nil),
         ProposedViewSize(width: columns ? width - posterWidth - columnSpacing : width, height: nil))
    }
}
