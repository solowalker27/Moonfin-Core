#if os(iOS)
import SwiftUI

struct ReaderContentsSheet<Locations: View>: View {
    let title: String
    let locationLabel: String
    let savedPlaces: [ReaderSavedPlace]
    let jumpTo: (ReaderSavedPlace) -> Void
    let remove: (ReaderSavedPlace) -> Void
    @ViewBuilder let locations: () -> Locations

    @Environment(\.dismiss) private var dismiss
    @State private var tab: Tab = .locations

    private enum Tab { case locations, bookmarks }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("Contents", selection: $tab) {
                    Text(locationLabel).tag(Tab.locations)
                    Text("Bookmarks").tag(Tab.bookmarks)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)
                .padding(.vertical, 8)
                if tab == .locations {
                    List { locations() }
                } else if savedPlaces.isEmpty {
                    ContentUnavailableView("No Bookmarks", systemImage: "bookmark")
                } else {
                    List(savedPlaces) { place in
                        Button { jumpTo(place) } label: {
                            LabeledContent(place.title, value: place.savedAt.formatted(date: .abbreviated, time: .omitted))
                        }
                        .accessibilityIdentifier("bookReader.savedPlace.\(place.index)")
                        .swipeActions {
                            Button("Delete", systemImage: "trash", role: .destructive) { remove(place) }
                        }
                    }
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}

struct ReaderBookmarkButton: View {
    let isSaved: Bool
    let toggle: () -> Void

    var body: some View {
        Button(isSaved ? "Remove Bookmark" : "Add Bookmark", systemImage: isSaved ? "bookmark.fill" : "bookmark", action: toggle)
            .accessibilityIdentifier("bookReader.bookmark")
    }
}
#endif
