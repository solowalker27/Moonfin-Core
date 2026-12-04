import SwiftUI

struct FederatedHomeLatestShelf: View {
    let row: FederatedHomeLatest.Row
    let catalog: CatalogModel
    var loading = false
    let open: (FederatedSearch.Hit) -> Void
    let browse: () -> Void
    let loadMore: () -> Void
    var rowStyle = NativeHomeRowsStyle.classic
    var imageType: NativeHomeRowImageType? = nil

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
                    if source.showsLibraryLink {
                        Button("See All", systemImage: "chevron.forward", action: browse)
                            .accessibilityLabel("See All in \(source.library.name)")
                    }
                }
            }
            .padding(.horizontal, CatalogLayout.inset)
            NativeHomeMediaRow(items: row.cards, style: rowStyle, prefersWide: false, identifier: row.id, media: \.primary.item, imageType: imageType) { card, wide, artwork in
                let hit = card.primary
                let count = Set(card.copies.map(\.session.accountID)).count
                let source = count > 1 ? "\(count) servers" : hit.session.serverName
                VStack(alignment: .leading, spacing: 5) {
                    MediaTile(catalog: hit.session == catalog.server?.session ? catalog : CatalogModel(session: hit.session),
                              item: hit.item, wide: wide, homeImageType: artwork) { _ in open(hit) }
                        .accessibilityHint(source)
                    Text(source).font(.caption).foregroundStyle(.secondary).lineLimit(1).accessibilityHidden(true)
                }
                .contextMenu {
                    if card.copies.count > 1 {
                        ForEach(card.copies) { copy in
                            Button("Open on \(copy.session.serverName)", systemImage: "server.rack") { open(copy) }
                        }
                    }
                }
            }
            .accessibilityLabel(row.title)
        }
        #if os(tvOS)
        .focusSection()
        #endif
    }
}
