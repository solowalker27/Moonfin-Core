import SwiftUI

enum NativeMediaBarMode: String, CaseIterable, Codable, Identifiable {
    case moonfin, banner, off

    var id: String { rawValue }

    var title: Text {
        switch self {
        case .moonfin: Text("Moonfin")
        case .banner: Text("Banner")
        case .off: Text("Off")
        }
    }

    var hint: Text {
        switch self {
        case .moonfin: Text("Large featured artwork with the title and details over it.")
        case .banner: Text("A shorter banner leaves more room for your Home rows.")
        case .off: Text("Home starts with your rows.")
        }
    }

    func cardHeight(relativeTo fullHeight: CGFloat) -> CGFloat? {
        switch self {
        case .moonfin: fullHeight
        case .banner: fullHeight * 0.58
        case .off: nil
        }
    }
}

struct NativeMediaBarPreferences: Codable {
    static let storageKey = "mediaBarModeByAccount"

    private var profiles: [String: NativeMediaBarMode] = [:]
    private var pending: NativeMediaBarMode?

    init(data: Data) {
        if let stored = try? JSONDecoder().decode(Self.self, from: data) { self = stored }
    }

    var data: Data { (try? JSONEncoder().encode(self)) ?? Data() }

    func mode(for accountID: String) -> NativeMediaBarMode { profiles[accountID] ?? .moonfin }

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

struct NativeMediaBarCard: View {
    let catalog: CatalogModel
    let item: MediaItem
    let mode: NativeMediaBarMode
    let height: CGFloat
    let inset: CGFloat
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        MediaArtwork(catalog: catalog, item: item, wide: true, prominent: true)
            .frame(height: height)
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
                        .font((mode == .banner ? Font.title2 : .largeTitle).bold())
                        .lineLimit(2)
                    if !item.metadata.isEmpty && !(mode == .banner && dynamicTypeSize.isAccessibilitySize) {
                        Text(item.metadata).font(.subheadline.weight(.medium)).foregroundStyle(.white.opacity(0.86))
                    }
                }
                .multilineTextAlignment(.leading)
                .foregroundStyle(.white)
                .padding(inset)
            }
            .clipShape(.rect(cornerRadius: mode == .banner ? 18 : 24))
    }

    private var hasSideTitle: Bool { mode == .banner && !dynamicTypeSize.isAccessibilitySize }
}
