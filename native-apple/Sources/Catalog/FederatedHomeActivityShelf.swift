import SwiftUI

struct FederatedHomeActivityShelf: View {
    @Environment(\.kidsModePolicy) private var kidsModePolicy
    let title: LocalizedStringKey
    let identifier: String
    let hits: [FederatedSearch.Hit]
    let catalog: CatalogModel
    let open: (FederatedSearch.Hit) -> Void
    var openDetails: ((FederatedSearch.Hit) -> Void)? = nil
    var playFromMenu: ((FederatedSearch.Hit) -> Void)? = nil
    var hide: ((MediaItem) -> Void)? = nil
    var canHideFromContinueWatching: (MediaItem) -> Bool = { _ in true }
    var hideFromNextUp: ((MediaItem) -> Void)? = nil
    var rowStyle = NativeHomeRowsStyle.classic
    var imageType: NativeHomeRowImageType? = nil
    var isListeningShelf = false
    var hideListeningHit: ((FederatedSearch.Hit) -> Void)? = nil
    var returnFocus: Binding<FederatedSearch.Hit.ID?>? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title)
                .font(.title2.bold())
                .accessibilityAddTraits(.isHeader)
                .padding(.horizontal, CatalogLayout.inset)
            NativeHomeMediaRow(items: hits, style: rowStyle, prefersWide: !isListeningShelf, identifier: identifier,
                               media: \.item, imageType: imageType, returnFocus: returnFocus) { hit, wide, artwork in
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
                            Button(detailsTitle(for: hit), systemImage: "info.circle") { openDetails(hit) }
                                .accessibilityIdentifier("home.activity.open-details")
                        } else if let playFromMenu, hit.session.kind == .jellyfin,
                                  let playable = NativeMediaBarActivation.activityPlayableItem(hit.item, policy: kidsModePolicy) {
                            let hasBookmark = (playable.userData?.positionTicks ?? 0) > 0 && playable.userData?.played != true
                            let title: LocalizedStringKey = hasBookmark ? "Resume" : "Play"
                            Button(title, systemImage: "play.fill") { playFromMenu(hit) }
                                .accessibilityIdentifier("home.activity.play")
                        }
                        if let hideListeningHit {
                            Button("Hide from Continue Listening", systemImage: "eye.slash") { hideListeningHit(hit) }
                        } else if isLocal, let hide, canHideFromContinueWatching(hit.item) {
                            Button("Hide from Continue Watching", systemImage: "eye.slash") { hide(hit.item) }
                        }
                        if isLocal, let hideFromNextUp, HomeVisibility.canHideFromNextUp(hit.item) {
                            Button("Hide from Next Up", systemImage: "eye.slash") { hideFromNextUp(hit.item) }
                                .accessibilityIdentifier("home.activity.hide-next-up")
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

    private func detailsTitle(for hit: FederatedSearch.Hit) -> LocalizedStringKey {
        #if os(tvOS)
        if catalog.server?.session.kind == .jellyfin, hit.session.kind == .jellyfin { return "Go to Details" }
        #endif
        return "Open Details"
    }
}
