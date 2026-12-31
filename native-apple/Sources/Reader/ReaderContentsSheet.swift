#if os(iOS)
import SwiftUI

struct ReaderContentsSheet<Locations: View>: View {
    let title: String
    let locationLabel: String
    let savedPlaces: [ReaderSavedPlace]
    let jumpTo: (ReaderSavedPlace) -> Void
    let remove: (ReaderSavedPlace) -> Void
    var highlights: [ReaderHighlight]? = nil
    var jumpToHighlight: (ReaderHighlight) -> Void = { _ in }
    var removeHighlight: (ReaderHighlight) -> Void = { _ in }
    @ViewBuilder let locations: () -> Locations

    @Environment(\.dismiss) private var dismiss
    @Environment(\.readerReadStateContext) private var readState
    @State private var tab: Tab = .locations

    private enum Tab { case locations, bookmarks, highlights }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if let readState {
                    BookReadStateButton(context: readState, identifier: "bookReader.read-state")
                        .padding(.vertical, 4)
                }
                Picker("Contents", selection: $tab) {
                    Text(locationLabel).tag(Tab.locations)
                    Text("Bookmarks").tag(Tab.bookmarks)
                    if highlights != nil { Text("Highlights").tag(Tab.highlights) }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)
                .padding(.vertical, 8)
                switch tab {
                case .locations: List { locations() }
                case .bookmarks: savedPlaceList
                case .highlights: highlightList
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }

    @ViewBuilder private var savedPlaceList: some View {
        if savedPlaces.isEmpty {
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

    @ViewBuilder private var highlightList: some View {
        if let highlights, !highlights.isEmpty {
            List(highlights) { highlight in
                Button(highlight.text) { jumpToHighlight(highlight) }
                    .accessibilityIdentifier("bookReader.highlightEntry")
                    .swipeActions {
                        Button("Delete", systemImage: "trash", role: .destructive) { removeHighlight(highlight) }
                    }
            }
        } else {
            ContentUnavailableView("No Highlights", systemImage: "highlighter")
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
