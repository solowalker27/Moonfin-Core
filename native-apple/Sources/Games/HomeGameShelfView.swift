import SwiftUI

struct HomeGameShelfView: View {
    let shelf: HomeGameShelf
    let games: [MoonbaseGame]
    let client: MoonbaseGamesClient
    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(shelf.title)
                .font(.title2.bold())
                .accessibilityAddTraits(.isHeader)
                .padding(.horizontal, CatalogLayout.inset)
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: CatalogLayout.spacing) {
                    ForEach(games) { game in
                        NavigationLink {
                            MoonbaseGameDetailView(client: client, library: shelf.library, summary: game)
                        } label: {
                            tile(game)
                        }
                        #if os(iOS)
                        .buttonStyle(.plain)
                        #endif
                        .accessibilityIdentifier("home.game.\(shelf.library.id).\(shelf.sort.rawValue).\(game.id)")
                    }
                }
                .scrollTargetLayout()
                .padding(.horizontal, CatalogLayout.inset)
                #if os(tvOS)
                .padding(.vertical, 10)
                #endif
            }
            .scrollIndicators(.hidden)
            .scrollTargetBehavior(.viewAligned)
        }
        #if os(tvOS)
        .focusSection()
        #endif
    }

    private func tile(_ game: MoonbaseGame) -> some View {
        let width = CatalogLayout.posterWidth(sizeClass)
        return VStack(alignment: .leading, spacing: 6) {
            MoonbaseGameArtwork(client: client, libraryID: shelf.library.id, gameID: game.id, maxSize: 480)
                .frame(width: width, height: width * 1.45)
                .clipShape(.rect(cornerRadius: 12))
            Text(game.title)
                .font(.subheadline.weight(.semibold))
                .lineLimit(2)
        }
        .frame(width: width, alignment: .leading)
    }
}
