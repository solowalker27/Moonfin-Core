import SwiftUI

struct SeasonalHomeShelf: View {
    let row: SeasonalHomeRow
    let suggestions: [SeasonalHomeSuggestion]
    let navigation: SeerrTitleNavigation
    let catalog: CatalogModel
    let accounts: Accounts
    let denied: () -> Void
    let open: (MediaItem) -> Void
    let rowStyle: NativeHomeRowsStyle
    var imageType: NativeHomeRowImageType? = nil

    private enum Card: Identifiable {
        case owned(MediaItem)
        case suggestion(SeasonalHomeSuggestion)

        var id: String {
            switch self {
            case .owned(let item): "owned:\(item.id)"
            case .suggestion(let item): "suggestion:\(item.id)"
            }
        }

        var media: MediaItem {
            switch self {
            case .owned(let item): item
            case .suggestion(let item): item.presentationItem
            }
        }
    }

    var body: some View {
        let cards = row.items.map(Card.owned) + suggestions.map(Card.suggestion)
        VStack(alignment: .leading, spacing: 12) {
            Text(row.title)
                .font(.title2.bold())
                .accessibilityAddTraits(.isHeader)
                .padding(.horizontal, CatalogLayout.inset)
            NativeHomeMediaRow(items: cards, style: rowStyle, prefersWide: false, identifier: HomeLayout.seasonal, media: \.media, imageType: imageType) { card, wide, artwork in
                switch card {
                case .owned(let item):
                    MediaTile(catalog: catalog, item: item, wide: wide, homeImageType: artwork, open: open)
                case .suggestion(let suggestion):
                    suggestionLink(suggestion, wide: wide, artwork: artwork)
                }
            }
        }
        #if os(tvOS)
        .focusSection()
        #endif
    }

    private func suggestionLink(_ suggestion: SeasonalHomeSuggestion, wide: Bool, artwork: NativeHomeRowImageType?) -> some View {
        NavigationLink {
            SeasonalSeerrDestination(suggestion: suggestion, navigation: navigation, accounts: accounts, denied: denied)
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                Color.clear
                    .aspectRatio(artwork?.aspectRatio ?? (wide ? 16.0 / 9 : 2.0 / 3), contentMode: .fit)
                    .overlay { ReleaseCalendarArtworkView(url: suggestion.artwork) }
                    .clipShape(.rect(cornerRadius: 13))
                Text(suggestion.title.name).font(.subheadline.weight(.semibold)).lineLimit(2)
                Text("Request with Seerr").font(.caption).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        #if os(tvOS)
        .buttonStyle(.card)
        #else
        .buttonStyle(.plain)
        #endif
        .accessibilityLabel(suggestion.title.name)
        .accessibilityHint("Request with Seerr")
        .accessibilityIdentifier("home.seasonal.suggestion.\(suggestion.id)")
    }
}

private struct SeasonalSeerrDestination: View {
    let suggestion: SeasonalHomeSuggestion
    let navigation: SeerrTitleNavigation
    let accounts: Accounts
    let denied: () -> Void

    @Environment(\.kidsModePolicy) private var kidsModePolicy
    @State private var authorized: Bool?

    private var owner: ServerSession { navigation.client.server.session }
    private var allowsRequests: Bool { kidsModePolicy.allows(.requests) && accounts.active == owner }

    var body: some View {
        Group {
            if !allowsRequests || authorized == false {
                ContentUnavailableView("Seerr Access Required", systemImage: "lock",
                                       description: Text("Sign in to Seerr to open this title."))
            } else if authorized == true {
                SeerrTitleView(client: navigation.client, initial: suggestion.title,
                               issueUser: navigation.user, sharedWatchlist: navigation.watchlist)
            } else {
                ProgressView("Checking Seerr Access")
            }
        }
        .navigationTitle(suggestion.title.name)
        .task {
            guard allowsRequests else { return }
            let status = try? await navigation.client.establishAccount()
            guard !Task.isCancelled else { return }
            let granted = SeasonalHomeSuggestion.canOpen(status: status, owner: owner, active: accounts.active,
                                                        allowsRequests: kidsModePolicy.allows(.requests))
            authorized = granted
        }
        .onDisappear {
            if authorized == false { denied() }
        }
    }
}
