import SwiftUI

enum NativeTitleSection: String, Identifiable {
    case overview, items, seasons, episodes, cast, studios, chapters, trailers, extras, collections, related, reviews, details

    var id: String { rawValue }

    var title: Text {
        switch self {
        case .overview: Text("Overview")
        case .items: Text("Titles")
        case .seasons: Text("Seasons")
        case .episodes: Text("Episodes")
        case .cast: Text("Cast")
        case .studios: Text("Studios")
        case .chapters: Text("Chapters")
        case .trailers: Text("Trailers")
        case .extras: Text("Extras")
        case .collections: Text("Collections")
        case .related: Text("Similar")
        case .reviews: Text("Reviews")
        case .details: Text("Details")
        }
    }

    static func available(for style: NativeDetailStyle, itemType: String, loaded: Set<Self>,
                          allowsExpandedInformation: Bool) -> [Self] {
        guard style == .modern || style == .frost || style == .spotlight else { return [] }
        var sections: [Self] = []
        if style == .frost { sections.append(.overview) }
        if style == .spotlight {
            sections += [Self.items, .seasons, .episodes].filter(loaded.contains)
        } else {
            if itemType == "BoxSet" { sections.append(.items) }
            if style == .modern && itemType == "Series" { sections.append(.seasons) }
            if ["Series", "Season", "Episode"].contains(itemType) { sections.append(.episodes) }
        }
        if allowsExpandedInformation {
            if loaded.contains(.cast) { sections.append(.cast) }
            if style != .frost { sections += [Self.studios, .chapters].filter(loaded.contains) }
            sections += [Self.trailers, .extras, .collections, .related, .reviews].filter(loaded.contains)
            if style == .frost || loaded.contains(.details) { sections.append(.details) }
        }
        return sections
    }
}

struct NativeTitleSectionSelection {
    private(set) var selected: NativeTitleSection?

    mutating func select(_ section: NativeTitleSection) {
        selected = section
    }

    mutating func update(_ available: [NativeTitleSection]) {
        selected = resolved(in: available)
    }

    func resolved(in available: [NativeTitleSection]) -> NativeTitleSection? {
        if let selected, available.contains(selected) { return selected }
        return available.first
    }
}

struct NativeTitleSectionTabs: View {
    let sections: [NativeTitleSection]
    let selection: NativeTitleSection?
    let inset: CGFloat
    var peopleTitle: Text? = nil
    let select: (NativeTitleSection) -> Void

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(sections) { section in
                    Button { select(section) } label: { section == .cast ? peopleTitle ?? section.title : section.title }
                        .buttonStyle(.bordered)
                        .tint(section == selection ? .accentColor : nil)
                        .accessibilityAddTraits(section == selection ? .isSelected : [])
                        .accessibilityIdentifier("detail.tabs.\(section.id)")
                }
            }
        }
        .contentMargins(.horizontal, inset, for: .scrollContent)
        .accessibilityIdentifier("detail.tabs")
        #if os(tvOS)
        .focusSection()
        #endif
    }
}
