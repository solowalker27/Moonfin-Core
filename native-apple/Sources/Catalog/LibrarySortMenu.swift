import SwiftUI

struct LibrarySortMenu: View {
    @Binding var selection: LibrarySort
    let supportsCriticRating: Bool

    private var effectiveSelection: LibrarySort { selection.limitingCriticRating(to: supportsCriticRating) }

    var body: some View {
        Menu("Sort By") {
            ForEach(LibrarySort.allCases.filter { !$0.isDirectional }) { sort in
                choice(sort, title: sort.title)
            }
            Menu("Last Played") {
                choice(.lastPlayed, title: "Oldest First")
                choice(.lastPlayedDescending, title: "Most Recent First")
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
