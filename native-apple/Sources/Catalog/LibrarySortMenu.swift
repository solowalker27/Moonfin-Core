import SwiftUI

struct LibrarySortMenu: View {
    @Binding var selection: LibrarySort
    let supportsCriticRating: Bool
    var activityScope: GenreScope?
    var supportsRandom = false
    var folderOrdering: (selected: Bool, select: () -> Void)?

    private var effectiveSelection: LibrarySort? {
        folderOrdering?.selected == true ? nil :
            selection.limitingCriticRating(to: supportsCriticRating).limitingActivity(to: activityScope)
                .limitingRandom(to: supportsRandom)
    }

    var body: some View {
        Menu("Sort By") {
            if let folderOrdering {
                Button(action: folderOrdering.select) {
                    if folderOrdering.selected { Label("Folders First", systemImage: "checkmark") }
                    else { Text("Folders First") }
                }
                .accessibilityAddTraits(folderOrdering.selected ? .isSelected : [])
            }
            ForEach(LibrarySort.allCases.filter { !$0.isDirectional && ($0 != .random || supportsRandom) }) { sort in
                choice(sort, title: sort.title)
            }
            Menu("Last Played") {
                choice(.lastPlayed, title: "Oldest First")
                choice(.lastPlayedDescending, title: "Most Recent First")
            }
            if activityScope == .movies || activityScope == .shows {
                Menu("Play Count") {
                    choice(.playCount, title: "Lowest First")
                    choice(.playCountDescending, title: "Highest First")
                }
            }
            if activityScope == .shows {
                Menu("Date Episode Added") {
                    choice(.dateEpisodeAdded, title: "Oldest First")
                    choice(.dateEpisodeAddedDescending, title: "Most Recent First")
                }
            }
            Menu("Runtime") {
                choice(.runtime, title: "Shortest First")
                choice(.runtimeDescending, title: "Longest First")
            }
            if supportsCriticRating {
                Menu("Critic Rating") {
                    choice(.criticRating, title: "Lowest First")
                    choice(.criticRatingDescending, title: "Highest First")
                }
            }
        }
    }

    private func choice(_ sort: LibrarySort, title: String) -> some View {
        Button {
            selection = sort
        } label: {
            if sort == effectiveSelection {
                Label(title, systemImage: "checkmark")
            } else {
                Text(title)
            }
        }
        .accessibilityAddTraits(sort == effectiveSelection ? .isSelected : [])
    }
}
