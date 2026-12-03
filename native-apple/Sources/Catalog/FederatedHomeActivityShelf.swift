import SwiftUI

struct FederatedHomeActivityShelf: View {
    let title: LocalizedStringKey
    let identifier: String
    let hits: [FederatedSearch.Hit]
    let catalog: CatalogModel
    let open: (FederatedSearch.Hit) -> Void
    var hide: ((MediaItem) -> Void)? = nil
    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title)
                .font(.title2.bold())
                .accessibilityAddTraits(.isHeader)
                .padding(.horizontal, CatalogLayout.inset)
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: CatalogLayout.spacing) {
                    ForEach(hits) { hit in
                        let isLocal = hit.session == catalog.server?.session
                        VStack(alignment: .leading, spacing: 5) {
                            MediaTile(catalog: isLocal ? catalog : CatalogModel(session: hit.session), item: hit.item, wide: true) { _ in
                                open(hit)
                            }
                            .accessibilityHint(hit.session.serverName)
                            .contextMenu {
                                if isLocal, let hide {
                                    Button("Hide from Continue Watching", systemImage: "eye.slash") { hide(hit.item) }
                                }
                            }
                            Text(hit.session.serverName)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .accessibilityHidden(true)
                        }
                        .frame(width: CatalogLayout.wideShelfWidth(sizeClass))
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
            .accessibilityIdentifier(identifier)
        }
        #if os(tvOS)
        .focusSection()
        #endif
    }
}
