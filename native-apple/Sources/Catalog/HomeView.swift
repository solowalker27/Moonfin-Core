import SwiftUI

struct HomeView: View {
    let catalog: CatalogModel
    let open: (MediaItem) -> Void
    @Environment(\.horizontalSizeClass) private var sizeClass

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
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 24) {
                        if let featured = catalog.featured { hero(featured) }
                        ForEach(catalog.shelves) { shelf in
                            MediaShelf(catalog: catalog, shelf: shelf, open: open)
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
        .task { await catalog.loadHome() }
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
