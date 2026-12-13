import SwiftUI

extension SiloClient {
    func similarTitles(to titleID: String, limit: Int = 20, forProfile profile: ProfileIdentity) async throws -> [SiloTitle] {
        guard !titleID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw SiloClientError.invalidItem }
        let query = [URLQueryItem(name: "limit", value: String(min(50, max(1, limit))))]
        do {
            let response: SiloItems<SiloSimilarCard> = try await decoded(["recommendations", "similar", titleID],
                                                                         query: query, forProfile: profile)
            var seen: Set<String> = [titleID]
            return response.items.compactMap(\.title).filter { $0.kind != .unknown && seen.insert($0.id).inserted }
        } catch SiloClientError.http(403), SiloClientError.http(404) {
            return []
        }
    }
}

private struct SiloSimilarCard: Decodable {
    let title: SiloTitle?

    init(from decoder: Decoder) throws {
        title = try? SiloTitle(from: decoder)
    }
}

struct SiloSimilarTitlesView: View {
    @Environment(\.siloWatchTogetherLobby) private var watchTogether
    let client: SiloClient
    let titles: [SiloTitle]
    let onSessionError: (any Error) -> Bool

    private var cardWidth: CGFloat {
        #if os(tvOS)
        200
        #else
        120
        #endif
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("More Like This").font(.title2.bold()).accessibilityAddTraits(.isHeader)
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 14) {
                    ForEach(titles) { title in
                        NavigationLink {
                            SiloTitleView(client: client, summary: title, onSessionError: onSessionError)
                                .environment(\.siloWatchTogetherLobby, watchTogether)
                        } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                SiloArtwork(url: client.artworkURL(title.poster ?? title.backdrop),
                                            symbol: title.kind.symbol, aspect: 2 / 3)
                                Text(title.title).lineLimit(2)
                            }
                            .frame(width: cardWidth, alignment: .leading)
                        }
                        .accessibilityLabel(title.title)
                        .accessibilityIdentifier("silo.related.\(title.id)")
                    }
                }
            }
            .scrollIndicators(.hidden)
        }
    }
}
