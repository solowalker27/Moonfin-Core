import SwiftUI

private struct ExternalChartArtworkQuery: Equatable {
    let session: ServerSession
    let titles: [ExternalChartTitle]
    var revision = 0
}

@MainActor @Observable
private final class ExternalChartLibraryCopies {
    private var loaded: (ExternalChartArtworkQuery, [String: MediaItem])?

    func item(for title: ExternalChartTitle, query: ExternalChartArtworkQuery?) -> MediaItem? {
        guard let loaded, loaded.0 == query else { return nil }
        return loaded.1[title.id]
    }

    func load(_ query: ExternalChartArtworkQuery?, client: ExternalChartsClient) async {
        guard let query, query.session == client.server.session else { loaded = nil; return }
        guard loaded?.0 != query, let copies = try? await client.ownedTitles(query.titles), !Task.isCancelled else { return }
        loaded = (query, copies)
    }
}

struct ExternalChartDirectory: View {
    let charts: [ExternalChart]
    let client: ExternalChartsClient
    @Environment(\.kidsModePolicy) private var kidsModePolicy

    var body: some View {
        List {
            if kidsModePolicy.allows(.requests) {
                ForEach(ExternalChart.Group.allCases) { group in
                    let rows = charts.filter { $0.group == group }
                    if !rows.isEmpty {
                        Section(LocalizedStringKey(group.rawValue)) {
                            ForEach(rows) { chart in
                                NavigationLink {
                                    ExternalChartView(chart: chart, client: client)
                                } label: {
                                    Text(LocalizedStringKey(chart.title))
                                }
                                .accessibilityIdentifier("external-chart.row.\(chart.id)")
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("External Charts")
    }
}

struct ExternalChartView: View {
    let chart: ExternalChart
    let client: ExternalChartsClient
    @Environment(\.locale) private var locale
    @Environment(\.kidsModePolicy) private var kidsModePolicy
    @AppStorage(HomeLayout.storageKey) private var homeLayout = Data()
    @State private var page: ExternalChartPage?
    @State private var error: String?
    @State private var retry = 0
    @State private var artworkRevision = 0
    @State private var libraryCopies = ExternalChartLibraryCopies()

    init(chart: ExternalChart, client: ExternalChartsClient, initial: [ExternalChartTitle]? = nil) {
        self.chart = chart
        self.client = client
        _page = State(initialValue: initial.map { ExternalChartPage(entries: $0) })
    }

    private var artworkQuery: ExternalChartArtworkQuery? {
        guard kidsModePolicy.allows(.requests), let page, !page.visible.isEmpty else { return nil }
        return .init(session: client.server.session, titles: Array(page.visible), revision: artworkRevision)
    }

    private var pinned: Binding<Bool> {
        let accountID = client.server.session.accountID
        return Binding(
            get: { HomeLayout(data: homeLayout).isEnabled(row: chart.homeRowID, accountID: accountID) },
            set: { enabled in
                var layout = HomeLayout(data: homeLayout)
                layout.setEnabled(enabled, row: chart.homeRowID, accountID: accountID)
                homeLayout = layout.data
            }
        )
    }

    var body: some View {
        List {
            if kidsModePolicy.allows(.requests) {
                Section {
                    Toggle("Show on Home", isOn: pinned)
                        .accessibilityIdentifier("external-chart.pin")
                }
                if let error {
                    ContentUnavailableView {
                        Label("Chart Unavailable", systemImage: "chart.bar.xaxis")
                    } description: {
                        Text(error)
                    } actions: {
                        Button("Try Again") { retry += 1 }
                    }
                }
                if let page, !page.visible.isEmpty {
                    Section {
                        ForEach(page.visible) { title in
                            let local = libraryCopies.item(for: title, query: artworkQuery)
                            ExternalChartTitleLink(title: title, client: client, showsUserRatings: chart.showsUserRatings, local: local) {
                                HStack(spacing: 12) {
                                    ExternalChartArtwork(title: title, local: local, server: client.server).frame(width: 36, height: 52)
                                    ExternalChartTitleLabel(title: title, showsUserRatings: chart.showsUserRatings, local: local)
                                }
                            }
                        }
                        if page.canLoadMore {
                            Button("Load More") { self.page?.loadMore() }
                                .accessibilityIdentifier("external-chart.load-more")
                        }
                    }
                } else if page != nil {
                    ContentUnavailableView("No Titles", systemImage: "chart.bar.xaxis")
                } else if error == nil {
                    ProgressView("Loading Chart")
                }
            }
        }
        .navigationTitle(LocalizedStringKey(chart.title))
        .task(id: retry) {
            if page == nil || retry > 0 { await load(refresh: false) }
        }
        .task(id: artworkQuery) { await libraryCopies.load(artworkQuery, client: client) }
        #if os(iOS)
        .refreshable { await load(refresh: true) }
        #endif
    }

    private func load(refresh: Bool) async {
        guard kidsModePolicy.allows(.requests) else { return }
        let location = ExternalChartLocation(locale)
        do {
            let titles = try await client.load(chart: chart, region: location.region, language: location.language, refresh: refresh)
            guard !Task.isCancelled else { return }
            page = ExternalChartPage(entries: titles)
            artworkRevision += 1
            error = nil
        } catch where !Task.isCancelled {
            self.error = error.localizedDescription
        } catch {}
    }
}

struct ExternalChartShelf: View {
    let chart: ExternalChart
    let entries: [ExternalChartTitle]
    let client: ExternalChartsClient
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.kidsModePolicy) private var kidsModePolicy
    @State private var libraryCopies = ExternalChartLibraryCopies()

    private var artworkQuery: ExternalChartArtworkQuery? {
        guard kidsModePolicy.allows(.requests), !entries.isEmpty else { return nil }
        return .init(session: client.server.session, titles: Array(entries.prefix(18)))
    }

    var body: some View {
        let width = CatalogLayout.posterWidth(sizeClass)
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(LocalizedStringKey(chart.title))
                    .font(.title2.bold())
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                NavigationLink {
                    ExternalChartView(chart: chart, client: client, initial: entries)
                } label: {
                    Label("See All", systemImage: "chevron.forward")
                        .accessibilityLabel("See All in \(chart.title)")
                }
                .accessibilityIdentifier("home.external-chart.\(chart.id)")
            }
            .padding(.horizontal, CatalogLayout.inset)
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: CatalogLayout.spacing) {
                    ForEach(entries.prefix(18)) { title in
                        let local = libraryCopies.item(for: title, query: artworkQuery)
                        ExternalChartTitleLink(title: title, client: client, showsUserRatings: chart.showsUserRatings, local: local) {
                            VStack(alignment: .leading, spacing: 6) {
                                ExternalChartArtwork(title: title, local: local, server: client.server)
                                    .frame(width: width, height: width * 1.5)
                                ExternalChartTitleLabel(title: title, showsUserRatings: chart.showsUserRatings, local: local)
                            }
                            .frame(width: width, alignment: .leading)
                        }
                        #if os(tvOS)
                        .buttonStyle(.card)
                        #else
                        .buttonStyle(.plain)
                        #endif
                    }
                }
                .scrollTargetLayout()
                .padding(.horizontal, CatalogLayout.inset)
            }
            .scrollIndicators(.hidden)
            .scrollTargetBehavior(.viewAligned)
        }
        #if os(tvOS)
        .focusSection()
        #endif
        .task(id: artworkQuery) { await libraryCopies.load(artworkQuery, client: client) }
    }
}

private struct ExternalChartTitleLink<Label: View>: View {
    let title: ExternalChartTitle
    let client: ExternalChartsClient
    let showsUserRatings: Bool
    let local: MediaItem?
    @ViewBuilder let label: () -> Label
    @Environment(\.catalogDetailDestination) private var libraryDetails

    var body: some View {
        Group {
            if let local, libraryDetails != nil {
                CatalogMediaDetailLink(item: local, label: label)
            } else {
                NavigationLink {
                    ExternalChartDetails(title: title, client: client, showsUserRatings: showsUserRatings)
                } label: {
                    label()
                }
            }
        }
        .accessibilityIdentifier("external-chart.title.\(title.id)")
    }
}

private struct ExternalChartTitleLabel: View {
    let title: ExternalChartTitle
    let showsUserRatings: Bool
    let local: MediaItem?

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(local?.name ?? title.title).font(.subheadline.weight(.semibold)).lineLimit(2)
            HStack {
                if let year = local?.productionYear ?? title.year { Text(year, format: .number.grouping(.never)) }
                if showsUserRatings, let rating = title.userRating { Text(rating) }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }
}

private struct ExternalChartArtwork: View {
    let title: ExternalChartTitle
    var local: MediaItem? = nil
    var server: MediaServer? = nil

    var body: some View {
        let artwork = local.flatMap { server?.artwork(for: $0, wide: false) } ?? title.posterURL
        ReleaseCalendarArtworkView(url: artwork, symbol: title.kind == .tv ? "tv" : "film")
    }
}

private struct ExternalChartDetails: View {
    let title: ExternalChartTitle
    let client: ExternalChartsClient
    let showsUserRatings: Bool
    @Environment(\.kidsModePolicy) private var kidsModePolicy
    @Environment(\.catalogDetailDestination) private var libraryDetails
    @State private var item: MediaItem?
    @State private var seerr: SeerrAccountStatus?

    var body: some View {
        Form {
            if kidsModePolicy.allows(.requests) {
                Section {
                    if title.posterURL != nil { ExternalChartArtwork(title: title).frame(width: 112, height: 168) }
                    if let year = title.year { LabeledContent("Year") { Text(year, format: .number.grouping(.never)) } }
                    if let rating = title.rating { LabeledContent("Rating", value: rating) }
                    if showsUserRatings, let rating = title.userRating { LabeledContent("User Rating", value: rating) }
                    if !title.genres.isEmpty { LabeledContent("Genres", value: title.genres.joined(separator: ", ")) }
                    if let overview = title.overview { Text(overview) }
                }
                if let item, libraryDetails != nil {
                    CatalogMediaDetailLink(item: item) {
                        Label("Open in Library", systemImage: "rectangle.stack")
                    }
                    .accessibilityIdentifier("external-chart.open-library")
                } else if let id = title.tmdbID, seerr?.enabled == true, seerr?.authenticated == true {
                    NavigationLink {
                        SeerrTitleView(client: client.seerr, initial: SeerrTitle(tmdbID: id, kind: title.kind, name: title.title))
                    } label: {
                        Label("View in Seerr", systemImage: "sparkle.magnifyingglass")
                    }
                    .accessibilityIdentifier("external-chart.open-seerr")
                }
            }
        }
        .navigationTitle(title.title)
        .task(id: kidsModePolicy.enabled) {
            guard kidsModePolicy.allows(.requests) else { return }
            let matching = try? await client.ownedTitle(title)
            guard !Task.isCancelled else { return }
            item = matching
            if matching == nil, title.tmdbID != nil {
                let status = try? await client.seerr.establishAccount()
                guard !Task.isCancelled else { return }
                seerr = status
            }
        }
    }
}
