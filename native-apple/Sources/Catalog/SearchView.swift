import SwiftUI

struct SearchView: View {
    let catalog: CatalogModel
    let open: (MediaItem) -> Void
    @Environment(\.kidsModePolicy) private var kidsModePolicy
    @State private var query = ""
    @State private var results: [MediaItem] = []
    @State private var error: String?
    @State private var loading = false

    private var term: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        let visibleResults = kidsModePolicy.visibleItems(results)
        Group {
            if term.isEmpty {
                ContentUnavailableView("Search Your Libraries", systemImage: "magnifyingglass", description: Text("Find movies, shows, artists, and more."))
            } else if loading {
                ProgressView("Searching")
            } else if let error {
                ContentUnavailableView("Search Unavailable", systemImage: "wifi.exclamationmark", description: Text(error))
            } else if visibleResults.isEmpty {
                ContentUnavailableView.search(text: term)
                    .accessibilityIdentifier("catalog.search.empty")
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: CatalogLayout.gridMinimum), spacing: CatalogLayout.spacing, alignment: .top)], spacing: 22) {
                        ForEach(visibleResults) { item in
                            MediaTile(catalog: catalog, item: item, open: open)
                        }
                    }
                    .padding(CatalogLayout.inset)
                }
                .scrollDismissesKeyboard(.interactively)
            }
        }
        .navigationTitle("Search")
        #if os(tvOS)
        .searchable(text: $query, prompt: "Movies, shows, artists")
        #else
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Movies, shows, artists")
        #endif
        .task(id: term) { await search(term) }
    }

    private func search(_ term: String) async {
        error = nil
        loading = !term.isEmpty
        results = []
        guard !term.isEmpty else { return }
        defer { if !Task.isCancelled { loading = false } }
        do {
            if !catalog.isDemo { try await Task.sleep(for: .milliseconds(250)) }
            let items = try await catalog.search(term)
            try Task.checkCancellation()
            results = items
        } catch where Task.isCancelled {
        } catch {
            self.error = error.localizedDescription
        }
    }
}
