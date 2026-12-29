import SwiftUI

struct LocalHomeGenreRoute: Hashable {
    let genre: GenreCategory
    let accountID: String
    let profileRevision: UUID
}

struct HomeGenresShelf: View {
    let snapshot: FederatedHomeGenres.Snapshot
    let accounts: Accounts
    let shared: Bool
    let loading: Bool
    let loadMore: () -> Void

    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var foreign: FederatedHomeGenres.Card?
    @State private var pinRequest: FederatedHomeGenres.Card?
    @State private var openError: String?
    @State private var opening: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Genres").font(.title2.bold())
                Spacer()
                if snapshot.canLoadMore {
                    Button("Load More", action: loadMore)
                        .disabled(loading)
                        .accessibilityLabel("Load more genres")
                }
            }
            .padding(.horizontal, CatalogLayout.inset)
            ScrollView(.horizontal) {
                LazyHStack(spacing: 14) {
                    ForEach(snapshot.cards) { card in
                        if card.session == accounts.active {
                            localLink(card)
                                .accessibilityLabel(label(card))
                        } else {
                            Button {
                                guard accounts.federatedSearchSources.contains(card.session) else { return }
                                foreign = card
                            } label: { tile(card) }
                                .accessibilityLabel(label(card))
                        }
                    }
                }
                #if os(tvOS)
                .buttonStyle(.card)
                #else
                .buttonStyle(.plain)
                #endif
                .padding(.vertical, 5)
            }
            .contentMargins(.horizontal, CatalogLayout.inset, for: .scrollContent)
            .scrollIndicators(.hidden)
            .accessibilityLabel("Genres")
        }
        #if os(tvOS)
        .focusSection()
        #endif
        .confirmationDialog("Switch Server", isPresented: Binding(
            get: { foreign != nil }, set: { if !$0 { foreign = nil } }
        ), titleVisibility: .visible, presenting: foreign) { card in
            Button("Open on \(card.session.serverName)") { open(card) }
        } message: { card in
            Text("Browse \(card.genre.name) using the profile on \(card.session.serverName).")
        }
        .sheet(item: $pinRequest) { card in
            AccountPINUnlockView(account: card.session, accounts: accounts, authorize: {
                try await accounts.openFederatedGenre(card, pin: $0)
            }) {
                pinRequest = nil
            }
        }
        .alert("Couldn’t Open Genre", isPresented: Binding(
            get: { openError != nil }, set: { if !$0 { openError = nil } }
        )) {
            Button("OK", role: .cancel) { openError = nil }
        } message: {
            Text(openError ?? "")
        }
        .onDisappear { opening?.cancel() }
    }

    @ViewBuilder private func localLink(_ card: FederatedHomeGenres.Card) -> some View {
        if let route = localJellyfinRoute(for: card) {
            NavigationLink(value: route) { tile(card) }
        } else {
            NavigationLink(value: card.genre) { tile(card) }
        }
    }

    private func localJellyfinRoute(for card: FederatedHomeGenres.Card) -> LocalHomeGenreRoute? {
        #if os(iOS)
        guard UIDevice.current.userInterfaceIdiom == .phone, card.session.kind == .jellyfin,
              !card.genre.id.isEmpty else { return nil }
        return LocalHomeGenreRoute(genre: card.genre, accountID: card.session.accountID,
                                   profileRevision: accounts.activeProfileRevision)
        #else
        nil
        #endif
    }

    private func label(_ card: FederatedHomeGenres.Card) -> String {
        shared ? "\(card.genre.name) on \(card.session.serverName)" : card.genre.name
    }

    private func tile(_ card: FederatedHomeGenres.Card) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Color.clear
                .aspectRatio(2.0 / 3, contentMode: .fit)
                .overlay {
                    if let url = card.artworkURL {
                        AsyncImage(url: url) { phase in
                            if let image = phase.image {
                                image.resizable().scaledToFill()
                            } else {
                                placeholder
                            }
                        }
                    } else {
                        placeholder
                    }
                }
                .clipShape(.rect(cornerRadius: 13))
                .accessibilityHidden(true)
            Text(card.genre.name)
                .font(.headline)
            if shared {
                Text(card.session.serverName)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .lineLimit(1)
        .frame(width: CatalogLayout.posterWidth(sizeClass), alignment: .leading)
    }

    private var placeholder: some View {
        Rectangle()
            .fill(.quaternary)
            .overlay { Image(systemName: "square.grid.2x2").font(.title2).foregroundStyle(.tint) }
    }

    private func open(_ card: FederatedHomeGenres.Card) {
        guard opening == nil else { return }
        opening = Task {
            defer { opening = nil }
            do {
                if try await accounts.openFederatedGenre(card) == .required { pinRequest = card }
            } catch where Task.isCancelled {
            } catch {
                openError = error.localizedDescription
            }
        }
    }
}
