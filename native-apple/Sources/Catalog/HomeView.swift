import SwiftUI

struct HomeView: View {
    let catalog: CatalogModel
    let open: (MediaItem) -> Void
    @Environment(\.horizontalSizeClass) private var sizeClass

    @AppStorage("hiddenHomeTitles") private var hiddenTitles = Data()
    @State private var demoVisibility = HomeVisibility()

    private var accountID: String { catalog.server?.session.accountID ?? "demo" }
    private var visibility: HomeVisibility { catalog.isDemo ? demoVisibility : HomeVisibility(data: hiddenTitles) }

    private var visibleShelves: [CatalogModel.Shelf] {
        catalog.shelves.compactMap { shelf in
            guard shelf.title == "Continue Watching" else { return shelf }
            let titles = visibility.continueWatching(shelf.items, accountID: accountID)
            guard !titles.isEmpty else { return nil }
            return CatalogModel.Shelf(title: shelf.title, items: titles, wide: shelf.wide)
        }
    }

    var body: some View {
        Group {
            if catalog.loadingHome && catalog.shelves.isEmpty {
                ProgressView("Loading Home")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let error = catalog.homeError, catalog.shelves.isEmpty {
                ContentUnavailableView {
                    Label("Home Unavailable", systemImage: "wifi.exclamationmark")
                } description: {
                    Text(error)
                } actions: {
                    Button("Try Again") { Task { await catalog.loadHome(force: true) } }
                }
            } else if catalog.shelves.isEmpty && catalog.featured == nil {
                ContentUnavailableView("Your Library Is Empty", systemImage: "film", description: Text("Add media to your server to see it here."))
            } else if visibleShelves.isEmpty && catalog.featured == nil {
                ContentUnavailableView("No Titles on Home", systemImage: "eye.slash",
                                       description: Text("Restore hidden titles from Home Options."))
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 24) {
                        if let featured = catalog.featured { hero(featured) }
                        ForEach(visibleShelves) { shelf in
                            MediaShelf(catalog: catalog, shelf: shelf, open: open,
                                       hideFromContinueWatching: shelf.title == "Continue Watching" ? hide : nil)
                        }
                    }
                    .padding(.vertical, 8)
                }
                #if os(iOS)
                .refreshable { await catalog.loadHome(force: true) }
                #endif
            }
        }
        .navigationTitle("Home")
        .toolbar {
            if visibility.hasHidden(accountID: accountID) {
                ToolbarItem {
                    Menu("Home Options", systemImage: "ellipsis.circle") {
                        Button("Restore Hidden Titles", systemImage: "eye") {
                            var updated = visibility
                            updated.restore(accountID: accountID)
                            saveVisibility(updated)
                        }
                    }
                    .accessibilityIdentifier("home.options")
                }
            }
        }
        .task { await catalog.loadHome() }
    }

    private func hide(_ item: MediaItem) {
        var updated = visibility
        updated.hide(item, accountID: accountID)
        saveVisibility(updated)
    }

    private func saveVisibility(_ visibility: HomeVisibility) {
        if catalog.isDemo {
            demoVisibility = visibility
        } else {
            hiddenTitles = visibility.data
        }
    }

    private func hero(_ item: MediaItem) -> some View {
        Button {
            open(catalog.resolved(item))
        } label: {
            MediaArtwork(catalog: catalog, item: item, wide: true, prominent: true)
                .frame(height: heroHeight)
                .overlay {
                    LinearGradient(colors: [.clear, .black.opacity(0.12), .black.opacity(0.9)], startPoint: .top, endPoint: .bottom)
                        .accessibilityHidden(true)
                }
                .overlay(alignment: .bottomLeading) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(item.name)
                            .font(.largeTitle.weight(.bold))
                            .lineLimit(2)
                        if !item.metadata.isEmpty {
                            Text(item.metadata).font(.subheadline.weight(.medium)).foregroundStyle(.white.opacity(0.86))
                        }
                    }
                    .multilineTextAlignment(.leading)
                    .foregroundStyle(.white)
                    .padding(CatalogLayout.inset)
                }
                .clipShape(.rect(cornerRadius: 24))
        }
        #if os(tvOS)
        .buttonStyle(.card)
        #else
        .buttonStyle(.plain)
        #endif
        .accessibilityLabel(item.name)
        .accessibilityHint("Opens details")
        .accessibilityIdentifier("catalog.featured")
        .padding(.horizontal, CatalogLayout.inset)
    }

    private var heroHeight: CGFloat {
        #if os(tvOS)
        return 475
        #else
        return sizeClass == .regular ? 390 : 258
        #endif
    }
}
