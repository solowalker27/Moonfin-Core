import SwiftUI

struct FederatedHomeActivityShelf: View {
    let title: LocalizedStringKey
    let identifier: String
    let hits: [FederatedSearch.Hit]
    let catalog: CatalogModel
    let open: (FederatedSearch.Hit) -> Void
    var openDetails: ((FederatedSearch.Hit) -> Void)? = nil
    var hide: ((MediaItem) -> Void)? = nil
    var canHideFromContinueWatching: (MediaItem) -> Bool = { _ in true }
    var rowStyle = NativeHomeRowsStyle.classic
    var imageType: NativeHomeRowImageType? = nil
    var isListeningShelf = false
    var hideListeningHit: ((FederatedSearch.Hit) -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title)
                .font(.title2.bold())
                .accessibilityAddTraits(.isHeader)
                .padding(.horizontal, CatalogLayout.inset)
            NativeHomeMediaRow(items: hits, style: rowStyle, prefersWide: !isListeningShelf, identifier: identifier,
                               media: \.item, imageType: imageType) { hit, wide, artwork in
                let isLocal = hit.session == catalog.server?.session
                VStack(alignment: .leading, spacing: 5) {
                    MediaTile(catalog: isLocal ? catalog : CatalogModel(session: hit.session), item: hit.item, wide: wide, homeImageType: artwork) { _ in
                        open(hit)
                    }
                    .accessibilityHint(isListeningShelf
                        ? [hit.item.metadata, hit.session.serverName].filter { !$0.isEmpty }.joined(separator: " · ")
                        : hit.session.serverName)
                    .contextMenu {
                        if let openDetails {
                            Button("Open Details", systemImage: "info.circle") { openDetails(hit) }
                                .accessibilityIdentifier("home.activity.open-details")
                        }
                        if let hideListeningHit {
                            Button("Hide from Continue Listening", systemImage: "eye.slash") { hideListeningHit(hit) }
                        } else if isLocal, let hide, canHideFromContinueWatching(hit.item) {
                            Button("Hide from Continue Watching", systemImage: "eye.slash") { hide(hit.item) }
                        }
                    }
                    Text(hit.session.serverName)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .accessibilityHidden(true)
                }
            }
            .accessibilityIdentifier(identifier)
        }
        #if os(tvOS)
        .focusSection()
        #endif
    }
}
