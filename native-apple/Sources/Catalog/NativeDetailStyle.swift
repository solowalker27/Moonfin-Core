import SwiftUI

enum NativeDetailStyle: String, CaseIterable, Codable, Identifiable {
    case nouveau
    case minimalist
    case stage

    var id: String { rawValue }

    var title: Text {
        switch self {
        case .nouveau: Text("Nouveau")
        case .minimalist: Text("Minimalist")
        case .stage: Text("Stage")
        }
    }

    var hint: Text {
        switch self {
        case .nouveau: Text("Wide artwork with sections stacked below.")
        case .minimalist: Text("Artwork, Play, and episodes up front.")
        case .stage: Text("A poster and Play alongside title information on wider screens.")
        }
    }

    func effective(for itemType: String) -> Self {
        switch itemType {
        case "Movie", "Series", "Season", "Episode", "Video", "MusicVideo", "Recording", "Trailer": self
        default: .nouveau
        }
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
        TitleStageLayout(posterWidth: posterWidth, summaryMinimum: summaryMinimum,
                         stacksForAccessibility: dynamicTypeSize.isAccessibilitySize) {
            VStack(spacing: 12) {
                poster
                primary
            }
            summary
        }
    }
}

private struct TitleStageLayout: Layout {
    let posterWidth: CGFloat
    let summaryMinimum: CGFloat
    let stacksForAccessibility: Bool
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
        if columns {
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
        !stacksForAccessibility && width >= minimumColumnWidth
    }

    private func proposals(in width: CGFloat, columns: Bool) -> (ProposedViewSize, ProposedViewSize) {
        (ProposedViewSize(width: min(posterWidth, width), height: nil),
         ProposedViewSize(width: columns ? width - posterWidth - columnSpacing : width, height: nil))
    }
}
