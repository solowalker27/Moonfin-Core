import SwiftUI

struct GameSearchResultsGrid: View {
    let results: [NativeGameSearch.Result]
    let client: MoonbaseGamesClient

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Games").font(.title2.bold()).accessibilityAddTraits(.isHeader)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: CatalogLayout.gridMinimum),
                                          spacing: CatalogLayout.spacing, alignment: .top)], spacing: 22) {
                ForEach(results) { result in
                    NavigationLink {
                        MoonbaseGameDetailView(client: client, library: result.library, summary: result.game)
                    } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            MoonbaseGameArtwork(client: client, libraryID: result.library.id, gameID: result.game.id, maxSize: 480)
                                .aspectRatio(2 / 3.0, contentMode: .fit)
                            Text(result.title)
                                .font(.subheadline.weight(.semibold))
                                .lineLimit(2)
                            if let system = result.game.system, !system.isEmpty {
                                Text(system).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    #if os(iOS)
                    .buttonStyle(.plain)
                    #endif
                    .accessibilityLabel(result.title)
                    .accessibilityHint(result.game.system ?? result.library.name)
                    .accessibilityIdentifier("catalog.search.game.\(result.library.id).\(result.game.id)")
                }
            }
        }
        #if os(tvOS)
        .focusSection()
        #endif
    }
}
