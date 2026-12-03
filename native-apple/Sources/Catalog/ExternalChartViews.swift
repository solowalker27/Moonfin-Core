import SwiftUI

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

    init(chart: ExternalChart, client: ExternalChartsClient, initial: [ExternalChartTitle]? = nil) {
        self.chart = chart
        self.client = client
        _page = State(initialValue: initial.map { ExternalChartPage(entries: $0) })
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
                            ExternalChartTitleLink(title: title, client: client, showsUserRatings: chart.showsUserRatings) {
                                HStack(spacing: 12) {
                                    ExternalChartArtwork(title: title).frame(width: 36, height: 52)
                                    ExternalChartTitleLabel(title: title, showsUserRatings: chart.showsUserRatings)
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
                        ExternalChartTitleLink(title: title, client: client, showsUserRatings: chart.showsUserRatings) {
                            VStack(alignment: .leading, spacing: 6) {
                                ExternalChartArtwork(title: title)
                                    .frame(width: width, height: width * 1.5)
                                ExternalChartTitleLabel(title: title, showsUserRatings: chart.showsUserRatings)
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
    }
}

private struct ExternalChartTitleLink<Label: View>: View {
    let title: ExternalChartTitle
    let client: ExternalChartsClient
    let showsUserRatings: Bool
    @ViewBuilder let label: () -> Label

    var body: some View {
        NavigationLink {
            ExternalChartDetails(title: title, client: client, showsUserRatings: showsUserRatings)
        } label: {
            label()
        }
        .accessibilityIdentifier("external-chart.title.\(title.id)")
    }
}

private struct ExternalChartTitleLabel: View {
    let title: ExternalChartTitle
    let showsUserRatings: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title.title).font(.subheadline.weight(.semibold)).lineLimit(2)
            HStack {
                if let year = title.year { Text(year, format: .number.grouping(.never)) }
                if showsUserRatings, let rating = title.userRating { Text(rating) }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }
}

private struct ExternalChartArtwork: View {
    let title: ExternalChartTitle

    var body: some View {
        ReleaseCalendarArtworkView(url: title.posterURL, symbol: title.kind == .tv ? "tv" : "film")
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
                if let item, let libraryDetails {
                    NavigationLink {
                        libraryDetails(item)
                    } label: {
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
