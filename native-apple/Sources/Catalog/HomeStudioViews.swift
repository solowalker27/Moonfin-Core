import SwiftUI

struct HomeStudioShelfView: View {
    let cards: [HomeStudioShelf.Card]
    let shared: Bool
    let open: (FederatedSearch.Hit) -> Void
    var returnFocus: Binding<FederatedSearch.Hit.ID?>? = nil

    @Environment(\.horizontalSizeClass) private var sizeClass
    #if os(tvOS)
    @FocusState private var focused: FederatedSearch.Hit.ID?
    #endif

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Studios")
                .font(.title2.bold())
                .accessibilityAddTraits(.isHeader)
                .padding(.horizontal, CatalogLayout.inset)
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: CatalogLayout.spacing) {
                    ForEach(cards) { card in
                        studioButton(card)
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
        .task(id: returnTarget) {
            guard let returnTarget else { return }
            await Task.yield()
            guard !Task.isCancelled else { return }
            focused = returnTarget
            returnFocus?.wrappedValue = nil
        }
        #endif
    }

    #if os(tvOS)
    private var returnTarget: FederatedSearch.Hit.ID? {
        guard let id = returnFocus?.wrappedValue, cards.contains(where: { $0.id == id }) else { return nil }
        return id
    }
    #endif

    @ViewBuilder
    private func studioButton(_ card: HomeStudioShelf.Card) -> some View {
        let button = Button { open(.init(session: card.session, item: card.item)) } label: { tile(card) }
            .accessibilityLabel(shared ? "\(card.item.name) on \(card.session.serverName)" : card.item.name)
        #if os(tvOS)
        if returnFocus != nil {
            button.buttonStyle(.card).focused($focused, equals: card.id)
        } else {
            button.buttonStyle(.card)
        }
        #else
        button.buttonStyle(.plain)
        #endif
    }

    private func tile(_ card: HomeStudioShelf.Card) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Color.clear
                .aspectRatio(16.0 / 9, contentMode: .fit)
                .overlay {
                    AsyncImage(url: card.artwork) { phase in
                        if let image = phase.image {
                            image.resizable().scaledToFit().padding(12)
                        } else {
                            Image(systemName: "building.2").font(.title2).foregroundStyle(.tint)
                        }
                    }
                }
                .background(.quaternary, in: .rect(cornerRadius: 13))
                .clipShape(.rect(cornerRadius: 13))
                .accessibilityHidden(true)
            Text(card.item.name).font(.headline).lineLimit(1)
            if shared {
                Text(card.session.serverName).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .frame(width: CatalogLayout.wideShelfWidth(sizeClass), alignment: .leading)
    }
}

struct HomeStudioSettingsView: View {
    let server: MediaServer
    let accountID: String

    @AppStorage(HomeLayout.storageKey) private var layoutData = Data()

    var body: some View {
        Form {
            Section {
                NavigationLink {
                    HomeStudioSelectionView(browser: StudioBrowser(server: server), accountID: accountID)
                } label: {
                    Label("Select Studios", systemImage: "checklist")
                }
                .accessibilityIdentifier("home.studios.select")
                Picker("Sort By", selection: binding(\.sort)) {
                    ForEach(HomeStudioShelf.Sort.allCases) { Text($0.title).tag($0) }
                }
                Picker("Sort Order", selection: binding(\.descending)) {
                    Text("Ascending").tag(false)
                    Text("Descending").tag(true)
                }
            }
        }
        .navigationTitle("Studios")
    }

    private func binding<Value>(_ keyPath: WritableKeyPath<HomeStudioShelf.Options, Value>) -> Binding<Value> {
        Binding(get: {
            HomeLayout(data: layoutData).studioOptions(accountID: accountID)[keyPath: keyPath]
        }, set: { value in
            var layout = HomeLayout(data: layoutData)
            var options = layout.studioOptions(accountID: accountID)
            options[keyPath: keyPath] = value
            layout.setStudioOptions(options, accountID: accountID)
            layoutData = layout.data
        })
    }
}

private struct HomeStudioSelectionView: View {
    let browser: StudioBrowser
    let accountID: String

    private enum Media: String, CaseIterable, Identifiable {
        case all = "All Media"
        case movie = "Movies"
        case show = "TV Shows"

        var id: Self { self }

        var scope: GenreScope {
            switch self {
            case .all: .moviesAndShows
            case .movie: .movies
            case .show: .shows
            }
        }
    }

    private enum Visibility: String, CaseIterable, Identifiable {
        case all = "All Studios"
        case selected = "Selected"
        case unselected = "Unselected"

        var id: Self { self }
    }

    @AppStorage(HomeLayout.storageKey) private var layoutData = Data()
    @State private var studios: [MediaItem] = []
    @State private var media = Media.all
    @State private var loadedMedia: Media?
    @State private var visibility = Visibility.all
    @State private var search = ""
    @State private var nextOffset: Int?
    @State private var loading = false
    @State private var failed = false
    @State private var nextPage: Task<Void, Never>?

    private var options: HomeStudioShelf.Options { HomeLayout(data: layoutData).studioOptions(accountID: accountID) }

    private var shown: [MediaItem] {
        guard loadedMedia == media else { return [] }
        return studios.filter { studio in
            guard search.isEmpty || studio.name.localizedCaseInsensitiveContains(search) else { return false }
            let selected = options.selected.contains(selection(studio))
            return visibility == .all || (visibility == .selected ? selected : !selected)
        }
    }

    var body: some View {
        List {
            Section {
                Picker("Media", selection: $media) {
                    ForEach(Media.allCases) { Text($0.rawValue).tag($0) }
                }
                Picker("Show", selection: $visibility) {
                    ForEach(Visibility.allCases) { Text($0.rawValue).tag($0) }
                }
            }
            ForEach(shown) { studio in
                Toggle(studio.name, isOn: Binding(
                    get: { options.selected.contains(selection(studio)) },
                    set: { setSelected($0, studio: studio) }
                ))
                .accessibilityIdentifier("home.studios.choice.\(studio.id)")
            }
            if loading {
                ProgressView("Loading Studios")
            } else if failed {
                Button("Try Again") { loadMore(offset: nextOffset ?? 0) }
            } else if let nextOffset {
                Button("Load More", action: { loadMore(offset: nextOffset) })
            } else if shown.isEmpty {
                ContentUnavailableView("No Studios", systemImage: "building.2")
            }
        }
        .searchable(text: $search)
        .navigationTitle("Select Studios")
        .task(id: media) {
            nextPage?.cancel()
            nextPage = nil
            await load(offset: 0, media: media)
        }
        .onDisappear { nextPage?.cancel() }
    }

    private func selection(_ studio: MediaItem) -> HomeStudioShelf.Selection {
        .init(accountID: accountID, studioID: studio.id)
    }

    private func setSelected(_ selected: Bool, studio: MediaItem) {
        var layout = HomeLayout(data: layoutData)
        var options = layout.studioOptions(accountID: accountID)
        if selected {
            options.selected.insert(selection(studio))
            layout.setEnabled(true, row: HomeLayout.studios, accountID: accountID)
        } else {
            options.selected.remove(selection(studio))
        }
        layout.setStudioOptions(options, accountID: accountID)
        layoutData = layout.data
    }

    private func loadMore(offset: Int) { nextPage = Task { await load(offset: offset, media: media) } }

    private func load(offset: Int, media: Media) async {
        loading = true
        failed = false
        if offset == 0 { nextOffset = nil }
        defer { if !Task.isCancelled, media == self.media { loading = false } }
        do {
            let page = try await browser.page(options: .init(), offset: offset, limit: 200, media: media.scope)
            guard !Task.isCancelled, media == self.media else { return }
            let existing = offset == 0 ? [] : studios
            var seen = Set(existing.map(\.id))
            studios = existing + page.studios.filter { seen.insert($0.id).inserted }
            loadedMedia = media
            nextOffset = page.nextOffset
        } catch where !Task.isCancelled && media == self.media {
            failed = true
        } catch {}
    }
}
