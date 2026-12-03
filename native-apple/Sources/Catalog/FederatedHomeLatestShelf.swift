import SwiftUI

struct FederatedHomeLatestShelf: View {
    let row: FederatedHomeLatest.Row
    let catalog: CatalogModel
    let open: (FederatedSearch.Hit) -> Void
    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(row.title)
                .font(.title2.bold())
                .accessibilityAddTraits(.isHeader)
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
        }
        #if os(tvOS)
        .focusSection()
        #endif
    }
}
