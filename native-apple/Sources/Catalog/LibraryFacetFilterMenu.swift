import SwiftUI

@MainActor @Observable
final class LibraryBrowseFacetOptions {
    private var result: (sources: [LibraryBrowseFacets.Source], values: LibraryBrowseFacets.Values)?

    func choices(for sources: [LibraryBrowseFacets.Source]) -> LibraryBrowseFacets.Values {
        guard let result, result.sources == sources else { return .init() }
        return result.values
    }

    func load(sources: [LibraryBrowseFacets.Source]) async {
        guard !sources.isEmpty else { result = nil; return }
        guard result?.sources != sources,
              let values = try? await LibraryBrowseFacets().available(in: sources, authorized: sources.map(\.session)),
              !Task.isCancelled else { return }
        result = (sources, values)
    }
}

struct LibraryFacetFilterMenu<Value: Comparable & Hashable>: View {
    let title: String
    let choices: [Value]
    @Binding var selection: Set<Value>
    var search: (() -> Void)? = nil
    let label: (Value) -> String

    var body: some View {
        let available = choices + selection.subtracting(choices).sorted()
        if !available.isEmpty {
            Menu(title) {
                if let search { Button("Search", systemImage: "magnifyingglass", action: search) }
                ForEach(available, id: \.self) { value in
                    Toggle(label(value), isOn: Binding(get: { selection.contains(value) }, set: { enabled in
                        if enabled { selection.insert(value) } else { selection.remove(value) }
                    }))
                }
                if !selection.isEmpty {
                    Button("Clear \(title)") { selection.removeAll() }
                }
            }
        }
    }
}

struct LibraryLanguageFilterMenu: View {
    let title: String
    let choices: [LibraryBrowseFacets.Language]
    @Binding var selection: Set<String>

    var body: some View {
        let labels = Dictionary(uniqueKeysWithValues: choices.map { ($0.value, $0.label) })
        LibraryFacetFilterMenu(title: title, choices: choices.map(\.value), selection: $selection) { value in
            labels[value] ?? value
        }
    }
}

struct LibrarySupportedFilterMenu<Value: Comparable & Hashable>: View {
    let title: String
    let choices: [Value]
    @Binding var selection: Set<Value>
    let label: (Value) -> String

    var body: some View {
        let availableSelection = Binding(get: { selection.intersection(choices) }, set: { selection = $0 })
        LibraryFacetFilterMenu(title: title, choices: choices, selection: availableSelection, label: label)
    }
}

struct LibraryVideoFilterMenu: View {
    let qualities: [LibraryVideoQuality]
    let features: [LibraryVideoFeature]
    let sources: [LibraryVideoSource]
    let seriesStatuses: [LibrarySeriesStatus]
    @Binding var filters: LibraryBrowseFilters

    var body: some View {
        if !qualities.isEmpty || !features.isEmpty || !sources.isEmpty || !seriesStatuses.isEmpty {
            Menu("Video") {
                LibrarySupportedFilterMenu(title: "Quality", choices: qualities,
                                           selection: $filters.videoQuality) { $0.title }
                LibrarySupportedFilterMenu(title: "Features", choices: features,
                                           selection: $filters.videoFeatures) { $0.title }
                LibrarySupportedFilterMenu(title: "Source", choices: sources,
                                           selection: $filters.videoSources) { $0.title }
                LibraryChoiceFilterMenu(title: "Series Status", choices: seriesStatuses,
                                        selection: $filters.seriesStatus) { $0.rawValue }
            }
        }
    }
}

struct LibraryRatingFilterMenu: View {
    let contentRatings: [String]
    let myRatings: [LibraryMyRating]
    @Binding var filters: LibraryBrowseFilters

    var body: some View {
        if !contentRatings.isEmpty || !filters.contentRatings.isEmpty || !myRatings.isEmpty {
            Menu("Ratings") {
                LibraryFacetFilterMenu(title: "Content Ratings", choices: contentRatings,
                                       selection: $filters.contentRatings) { $0 }
                LibraryChoiceFilterMenu(title: "My Rating", choices: myRatings, selection: $filters.myRating) { $0.rawValue }
            }
        }
    }
}

private struct LibraryChoiceFilterMenu<Choice: Identifiable & Equatable>: View {
    let title: String
    let choices: [Choice]
    @Binding var selection: Choice
    let label: (Choice) -> String

    var body: some View {
        if let selected = choices.contains(selection) ? selection : choices.first {
            Menu(title) {
                ForEach(choices) { choice in
                    Button {
                        selection = choice
                    } label: {
                        if selected == choice {
                            Label(label(choice), systemImage: "checkmark")
                        } else {
                            Text(label(choice))
                        }
                    }
                    .accessibilityAddTraits(selected == choice ? .isSelected : [])
                }
            }
        }
    }
}

#if os(tvOS)
enum TVLibraryFacetKind: Equatable {
    case tags
    case genres

    var title: String {
        switch self {
        case .tags: "Tags"
        case .genres: "Genres"
        }
    }

    var filter: WritableKeyPath<LibraryBrowseFilters, Set<String>> {
        switch self {
        case .tags: \.tags
        case .genres: \.genres
        }
    }

    func values(in facets: LibraryBrowseFacets.Values) -> [String] {
        switch self {
        case .tags: facets.tags
        case .genres: facets.genres
        }
    }
}

struct TVLibraryFacetPicker: View {
    let kind: TVLibraryFacetKind
    let choices: [String]
    let selected: Set<String>
    let toggle: (String) -> Void

    @Environment(\.locale) private var locale
    @State private var query = ""

    private var matches: [String] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let available = choices + selected.subtracting(choices).sorted()
        guard !trimmed.isEmpty else { return available }
        return available.filter {
            $0.range(of: trimmed, options: [.caseInsensitive, .diacriticInsensitive], locale: locale) != nil
        }
    }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading) {
                TextField("Search", text: $query)
                    .accessibilityIdentifier("catalog.library.facet-query")
                    .frame(maxWidth: 460)
                    .padding(.horizontal, CatalogLayout.inset)
                    .focusSection()
                if matches.isEmpty {
                    ContentUnavailableView.search(text: query)
                } else {
                    List(matches, id: \.self) { value in
                        Button {
                            toggle(value)
                        } label: {
                            if selected.contains(value) {
                                Label(value, systemImage: "checkmark")
                            } else {
                                Text(value)
                            }
                        }
                        .accessibilityLabel(value)
                        .accessibilityAddTraits(selected.contains(value) ? .isSelected : [])
                        .accessibilityIdentifier("catalog.library.facet-option.\(value)")
                    }
                    .focusSection()
                }
            }
            .navigationTitle(kind == .tags ? Text("Tags") : Text("Genres"))
        }
    }
}
#endif
