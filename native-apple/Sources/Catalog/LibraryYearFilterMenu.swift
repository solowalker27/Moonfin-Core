import SwiftUI

@MainActor @Observable
final class LibraryYearOptions {
    private var result: (sources: [LibraryYearFacets.Source], years: [Int])?

    func choices(for sources: [LibraryYearFacets.Source]) -> [Int] {
        result?.sources == sources ? result?.years ?? [] : []
    }

    func load(sources: [LibraryYearFacets.Source]) async {
        guard !sources.isEmpty else { result = nil; return }
        guard result?.sources != sources,
              let years = try? await LibraryYearFacets().available(in: sources, authorized: sources.map(\.session)),
              !Task.isCancelled else { return }
        result = (sources, years)
    }
}

struct LibraryYearFilterMenu: View {
    let choices: [Int]
    @Binding var selection: Set<Int>

    var body: some View {
        let available = Set(choices).union(selection).sorted()
        if !available.isEmpty {
            Menu("Years") {
                ForEach(available, id: \.self) { year in
                    Toggle(String(year), isOn: Binding(get: { selection.contains(year) }, set: { enabled in
                        if enabled { selection.insert(year) } else { selection.remove(year) }
                    }))
                }
                if !selection.isEmpty {
                    Button("Clear Years") { selection.removeAll() }
                }
            }
        }
    }
}
