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
    let label: (Value) -> String

    var body: some View {
        let available = Set(choices).union(selection).sorted()
        if !available.isEmpty {
            Menu(title) {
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
