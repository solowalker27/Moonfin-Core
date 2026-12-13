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
                Text(suggestion.name).font(.subheadline.weight(.semibold)).lineLimit(2)
                Text("Request with Seerr").font(.caption).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        #if os(tvOS)
        .buttonStyle(.card)
        #else
        .buttonStyle(.plain)
        #endif
        .accessibilityLabel(suggestion.name)
        .accessibilityHint("Request with Seerr")
        .accessibilityIdentifier("home.seasonal.suggestion.\(suggestion.id)")
    }
}

private struct SeasonalSeerrDestination: View {
    private struct Scope: Equatable {
        let profileRevision: UUID
        let hidesAdultContent: Bool
    }

    private enum Outcome {
        case denied, unavailable, movie(SeerrTitle)
    }

    let suggestion: SeasonalHomeSuggestion
    let navigation: SeerrTitleNavigation
    let accounts: Accounts
    let denied: () -> Void

    @Environment(\.kidsModePolicy) private var kidsModePolicy
    @AppStorage(SeerrDiscoveryPreferences.storageKey) private var seerrDiscoveryData = Data()
    @State private var outcome: (Scope, Outcome)?

    private var owner: ServerSession { navigation.client.server.session }
    private var scope: Scope? {
        guard kidsModePolicy.allows(.requests), accounts.active == owner,
              let context = accounts.featureMoonbaseContext(for: owner), context.companion == navigation.client.companion else { return nil }
        return Scope(profileRevision: accounts.activeProfileRevision,
                     hidesAdultContent: SeerrDiscoveryPreferences(data: seerrDiscoveryData).hidesAdultContent(accountID: owner.accountID))
    }

    var body: some View {
        Group {
            if let scope {
                if let outcome, outcome.0 == scope {
                    switch outcome.1 {
                    case .denied:
                        accessRequired
                    case .unavailable:
                        ContentUnavailableView("Title Unavailable", systemImage: "film",
                                               description: Text("Seerr couldn’t find this movie."))
                    case .movie(let title):
                        SeerrTitleView(client: navigation.client, initial: title,
                                       issueUser: navigation.user, sharedWatchlist: navigation.watchlist)
                    }
                } else {
                    ProgressView("Checking Seerr Access")
                }
            } else {
                accessRequired
            }
        }
        .navigationTitle(suggestion.name)
        .task(id: scope) { await resolve(scope) }
        .onDisappear {
            if let outcome, outcome.0 == scope, case .denied = outcome.1 { denied() }
        }
    }

    private var accessRequired: some View {
        ContentUnavailableView("Seerr Access Required", systemImage: "lock",
                               description: Text("Sign in to Seerr to open this title."))
    }

    private func resolve(_ requested: Scope?) async {
        guard let requested, requested == scope, !Task.isCancelled else { return }
        let client = navigation.client
        let status = try? await client.establishAccount()
        guard requested == scope, !Task.isCancelled else { return }
        guard SeasonalHomeSuggestion.canOpen(status: status, owner: owner, active: accounts.active, allowsRequests: true) else {
            outcome = (requested, .denied)
            return
        }
        do {
            let title = try await suggestion.resolve(policy: .init(hidesAdultContent: requested.hidesAdultContent),
                isCurrent: { requested == scope }, search: { term in
                    try await client.send(.search(term, page: 1), as: SeerrPage.self).media
                }, detail: { id in
                    try await client.send(.detail(kind: .movie, id: id), as: SeerrTitleDetails.self).title
                })
            guard requested == scope, !Task.isCancelled else { return }
            outcome = (requested, title.map(Outcome.movie) ?? .unavailable)
        } catch where requested == scope && !Task.isCancelled {
            outcome = (requested, SeasonalHomeSuggestion.isAccessError(error) ? .denied : .unavailable)
        } catch {}
    }
}
