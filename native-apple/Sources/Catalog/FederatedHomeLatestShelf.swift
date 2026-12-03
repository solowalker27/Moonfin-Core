import SwiftUI

struct FederatedHomeLatestShelf: View {
    let row: FederatedHomeLatest.Row
    let catalog: CatalogModel
    var loading = false
    let open: (FederatedSearch.Hit) -> Void
    let browse: () -> Void
    let loadMore: () -> Void
    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(row.title).font(.title2.bold()).accessibilityAddTraits(.isHeader)
                if let source = row.continuation {
                    Spacer()
                    if source.canLoadMore {
                        if loading {
                            ProgressView().accessibilityLabel("Loading \(source.library.name)")
                        } else {
                            Button("Load More", action: loadMore)
                                .accessibilityLabel("Load more in \(source.library.name)")
                        }
                    }
                    Button("See All", systemImage: "chevron.forward", action: browse)
                        .accessibilityLabel("See All in \(source.library.name)")
                }
            }
            .padding(.horizontal, CatalogLayout.inset)
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: CatalogLayout.spacing) {
                    ForEach(row.cards) { card in
                        let hit = card.primary
                        let count = Set(card.copies.map(\.session.accountID)).count
                        let source = count > 1 ? "\(count) servers" : hit.session.serverName
                        VStack(alignment: .leading, spacing: 5) {
                            MediaTile(catalog: hit.session == catalog.server?.session ? catalog : CatalogModel(session: hit.session),
                                      item: hit.item) { _ in open(hit) }
                                .accessibilityHint(source)
                            Text(source).font(.caption).foregroundStyle(.secondary).lineLimit(1).accessibilityHidden(true)
                        }
                        .frame(width: CatalogLayout.posterWidth(sizeClass))
                        .contextMenu {
                            if card.copies.count > 1 {
                                ForEach(card.copies) { copy in
                                    Button("Open on \(copy.session.serverName)", systemImage: "server.rack") { open(copy) }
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
            .accessibilityLabel(row.title)
        }
        #if os(tvOS)
        .focusSection()
        #endif
    }
}
