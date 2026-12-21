import SwiftUI

struct HomeReleaseCalendarShelf: View {
    let section: HomeReleaseSection
    let entries: [ReleaseCalendarEntry]
    let options: HomeReleaseCalendarOptions
    let client: ReleaseCalendarClient
    let availability: ReleaseCalendarAvailability
    let libraries: [MediaItem]
    let progress: [String: ReleaseCalendarSeriesProgress]
    let usesSeeAllCard: Bool
    @Environment(\.horizontalSizeClass) private var sizeClass

    private var tileWidth: CGFloat { CatalogLayout.posterWidth(sizeClass) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                if options.merge {
                    Text("Upcoming Releases").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                } else {
                    Text(LocalizedStringKey(section.title)).font(.title2.bold()).accessibilityAddTraits(.isHeader)
                }
                Spacer()
                if !usesSeeAllCard { seeAll }
            }
            .padding(.horizontal, CatalogLayout.inset)

            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 14) {
                    ForEach(entries) { entry in
                        NavigationLink {
                            ReleaseEntryView(client: client, entry: entry, presentation: presentation(for: entry),
                                             supportsReminders: availability.supportsReminders)
                        } label: {
                            Tile(entry: entry, options: options, width: tileWidth)
                        }
                        #if os(iOS)
                        .buttonStyle(.plain)
                        #endif
                        .accessibilityIdentifier("home.calendar.release.\(entry.id)")
                    }
                    if usesSeeAllCard && options.showsSeeAllCard && !entries.isEmpty {
                        seeAll.buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, CatalogLayout.inset)
                #if os(tvOS)
                .padding(.vertical, 10)
                #endif
            }
            .scrollIndicators(.hidden)
        }
        #if os(tvOS)
        .focusSection()
        #endif
    }

    private var seeAll: some View {
        NavigationLink {
            ReleaseCalendarView(client: client, libraries: libraries, availability: availability,
                                opensFullMonth: usesSeeAllCard)
        } label: {
            if usesSeeAllCard {
                Label("See All", systemImage: "calendar")
                    .font(.headline)
                    .frame(width: tileWidth, height: tileWidth * 1.45)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 12))
            } else {
                Label("See All", systemImage: "chevron.forward")
                    .labelStyle(.titleAndIcon)
            }
        }
        .accessibilityIdentifier("home.calendar.all.\(section.id)")
    }

    private func presentation(for entry: ReleaseCalendarEntry) -> ReleaseCalendarPresentation {
        let hidesSpoilers = entry.isEpisode && entry.itemID.flatMap { progress[$0]?.behind } == true
        return entry.presentation(hidingSpoilers: hidesSpoilers)
    }

    private struct Tile: View {
        let entry: ReleaseCalendarEntry
        let options: HomeReleaseCalendarOptions
        let width: CGFloat

        var body: some View {
            VStack(alignment: .leading, spacing: 4) {
                if let artwork = entry.posterURL {
                    ReleaseCalendarArtworkView(url: artwork, width: width, height: width * 1.45)
                } else {
                    RoundedRectangle(cornerRadius: 12)
                        .fill(.quaternary)
                        .overlay { Image(systemName: entry.isEpisode ? "tv" : "film").foregroundStyle(.secondary) }
                        .frame(width: width, height: width * 1.45)
                        .accessibilityHidden(true)
                }
                Text(entry.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                if entry.isEpisode, options.showEpisodeNumbers, let season = entry.season, let episode = entry.episode {
                    Text("S\(season) E\(episode)").font(.caption).foregroundStyle(.secondary)
                }
                if !entry.isEpisode {
                    Text(LocalizedStringKey(entry.release.title)).font(.caption).foregroundStyle(.secondary)
                }
                if entry.isEpisode ? options.showEpisodeDates : options.showMovieDates {
                    Text(entry.date, format: .dateTime.month(.abbreviated).day())
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .frame(width: width, alignment: .leading)
            .accessibilityElement(children: .combine)
        }
    }
}
