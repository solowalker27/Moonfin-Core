import SwiftUI

struct HomeCustomRowPicker: View {
    let catalog: CatalogModel
    let server: MediaServer
    let accountID: String

    var body: some View {
        List {
            Section("Lists") {
                ForEach(LibraryListKind.allCases) { kind in
                    NavigationLink {
                        HomeCustomRowChoices(title: kind.title, accountID: accountID) {
                            try await LibraryListsClient(server: server).lists(kind).map { item in
                                HomeCustomRow(source: kind == .playlist ? .playlist(item.id) : .collection(item.id), title: item.name)
                            }
                        }
                    } label: {
                        Label(kind.title, systemImage: kind.icon)
                    }
                    .accessibilityIdentifier("home.custom.\(kind.itemType)")
                }
            }
            Section("Library Genres") {
                ForEach(catalog.libraries) { library in
                    if let scope = GenreScope.library(library.collectionType) {
                        NavigationLink(library.name) {
                            HomeCustomRowChoices(title: library.name, accountID: accountID) {
                                try await catalog.genres(parent: library, scope: scope).map { genre in
                                    HomeCustomRow(source: .genre(libraryID: library.id, genreID: genre.id, scope: scope),
                                                  title: genre.name)
                                }
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("Add a Home Row")
    }
}

private struct HomeCustomRowChoices: View {
    let title: String
    let accountID: String
    let load: () async throws -> [HomeCustomRow]
    @AppStorage(HomeLayout.storageKey) private var layoutData = Data()
    @State private var choices: [HomeCustomRow]?
    @State private var error: String?
    @State private var retry = 0

    var body: some View {
        let layout = HomeLayout(data: layoutData)
        let existing = Set(layout.customRows(accountID: accountID).map(\.id))
        Group {
            if let choices, !choices.isEmpty {
                List(choices.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }) { row in
                    let added = existing.contains(row.id)
                    Button(row.title, systemImage: added ? "checkmark.circle" : "plus.circle") {
                        var updated = HomeLayout(data: layoutData)
                        updated.saveCustomRow(row, accountID: accountID)
                        layoutData = updated.data
                    }
                    .disabled(added)
                    .accessibilityValue(added ? "Added" : "")
                }
            } else if choices != nil {
                ContentUnavailableView("No Rows Available", systemImage: "rectangle.stack")
            } else if let error {
                ContentUnavailableView {
                    Label("Rows Unavailable", systemImage: "wifi.exclamationmark")
                } description: {
                    Text(error)
                } actions: {
                    Button("Try Again") { retry += 1 }
                }
            } else {
                ProgressView()
            }
        }
        .navigationTitle(title)
        .task(id: retry) {
            error = nil
            do {
                let loaded = try await load()
                try Task.checkCancellation()
                choices = loaded
            } catch where !Task.isCancelled {
                self.error = error.localizedDescription
            } catch {}
        }
    }
}
