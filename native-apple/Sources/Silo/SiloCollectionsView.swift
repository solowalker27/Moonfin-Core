import SwiftUI

struct SiloCollectionsView: View {
    let client: SiloClient
    let scope: SiloCollection.Scope
    let onSessionError: (any Error) -> Bool
    var expectedProfile: SiloClient.ProfileIdentity? = nil

    @State private var listing: (items: [SiloCollection], profile: SiloClient.ProfileIdentity)?
    @State private var errorMessage: String?
    @State private var revision = 0

    var body: some View {
        Group {
            if let listing {
                if listing.items.isEmpty {
                    ContentUnavailableView("No Collections", systemImage: "rectangle.stack")
                } else {
                    collectionList(listing.items, profile: listing.profile)
                }
            } else if let errorMessage {
                ContentUnavailableView {
                    Label("Couldn’t Load Collections", systemImage: "rectangle.stack")
                } description: {
                    Text(errorMessage)
                } actions: {
                    Button("Try Again") { revision += 1 }
                }
            } else {
                ProgressView("Loading Collections…")
            }
        }
        .navigationTitle(scope == .personal ? "Collections" : "Library Collections")
        .task(id: revision) { await load(revision: revision) }
        .refreshable { await load(revision: revision) }
    }

    private func collectionList(_ collections: [SiloCollection], profile: SiloClient.ProfileIdentity) -> some View {
        List(collections) { collection in
            SiloCollectionLink(client: client, collection: collection, profile: profile, onSessionError: onSessionError)
                .accessibilityIdentifier("silo.collection.\(collection.id.accessibilitySuffix)")
        }
    }

    private func load(revision requested: Int) async {
        guard let profile = await client.activeProfile, !Task.isCancelled,
              expectedProfile == nil || profile == expectedProfile else { return }
        errorMessage = nil
        do {
            let collections = try await client.collections(in: scope, forProfile: profile)
            guard await isCurrent(profile, revision: requested) else { return }
            listing = (collections, profile)
        } catch is CancellationError {
            return
        } catch SiloClientError.http(404) {
            guard await isCurrent(profile, revision: requested) else { return }
            listing = ([], profile)
        } catch {
            guard await isCurrent(profile, revision: requested), !onSessionError(error) else { return }
            listing = nil
            errorMessage = error.localizedDescription
        }
    }

    private func isCurrent(_ profile: SiloClient.ProfileIdentity, revision requested: Int) async -> Bool {
        let active = await client.activeProfile
        return !Task.isCancelled && active == profile && revision == requested
    }
}

struct SiloCollectionLink: View {
    @Environment(\.siloWatchTogetherLobby) private var watchTogether
    let client: SiloClient
    let collection: SiloCollection
    let profile: SiloClient.ProfileIdentity
    let onSessionError: (any Error) -> Bool

    var body: some View {
        NavigationLink {
            SiloCatalogView(client: client, scope: .collection(collection), onSessionError: onSessionError,
                            expectedProfile: profile)
                .navigationTitle(collection.name)
                .environment(\.siloWatchTogetherLobby, watchTogether)
        } label: {
            HStack(spacing: 12) {
                SiloArtwork(url: client.artworkURL(collection.poster ?? collection.backdrop),
                            symbol: "rectangle.stack", aspect: 2 / 3)
                    .frame(width: 44)
                VStack(alignment: .leading, spacing: 3) {
                    Text(collection.name)
                    if let count = collection.itemCountLabel {
                        Text(count).font(.subheadline).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }
}
