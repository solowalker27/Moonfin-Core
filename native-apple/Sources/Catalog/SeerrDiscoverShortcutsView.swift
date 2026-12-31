import SwiftUI

struct SeerrDiscoverShortcutsView: View {
    let access: SeerrDiscoverShelfAccess
    let watchlist: SeerrWatchlistState
    let accountIsCurrent: @MainActor @Sendable () -> Bool
    let titles: [SeerrTitle]

    @AppStorage(SeerrDiscoveryPreferences.storageKey) private var contentPreferences = Data()
    @Environment(\.kidsModePolicy) private var kidsModePolicy

    private var isCurrent: Bool {
        kidsModePolicy.allows(.requests) && access.isCurrent(accountIsCurrent)
    }

    var body: some View {
        let shortcuts = SeerrDiscoverShortcut.available(for: access.user)
        let policy = SeerrDiscoveryPreferences(data: contentPreferences).contentPolicy(accountID: access.scope.account.accountID)
        let artwork = SeerrDiscoverShortcut.artwork(for: shortcuts, in: titles, policy: policy)
        if isCurrent {
            Section {
                ScrollView(.horizontal) {
                    LazyHStack(spacing: CatalogLayout.spacing) {
                        ForEach(shortcuts) { shortcut in
                            NavigationLink {
                                destination(for: shortcut)
                            } label: {
                                tile(shortcut, artwork: artwork[shortcut])
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(Text(shortcut.title))
                            .accessibilityIdentifier("seerr.discovery.shortcut.\(shortcut.rawValue)")
                        }
                    }
                    .scrollTargetLayout()
                }
                .scrollIndicators(.hidden)
                .scrollTargetBehavior(.viewAligned)
            } header: {
                Text(SeerrDiscoverShelf.shortcuts.title)
                    .accessibilityIdentifier("seerr.discovery.shelf.shortcuts.heading")
            }
            #if os(tvOS)
            .focusSection()
            #endif
        }
    }

    private func tile(_ shortcut: SeerrDiscoverShortcut, artwork: URL?) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Rectangle()
                .fill(.quaternary)
                .overlay {
                    AsyncImage(url: artwork) { phase in
                        if let image = phase.image {
                            image.resizable().scaledToFill()
                        } else {
                            Image(systemName: shortcut.symbol)
                                .font(.title2)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .frame(height: CatalogLayout.gridMinimum * 0.56)
                .clipped()
                .accessibilityHidden(true)
            Text(shortcut.title)
                .font(.callout.weight(.medium))
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
        }
        .frame(width: CatalogLayout.gridMinimum * 1.05, alignment: .leading)
        .background(.fill.tertiary, in: .rect(cornerRadius: 12))
        .clipShape(.rect(cornerRadius: 12))
        .contentShape(.rect(cornerRadius: 12))
    }

    @ViewBuilder
    private func destination(for shortcut: SeerrDiscoverShortcut) -> some View {
        if isCurrent {
            switch shortcut {
            case .movies, .series:
                SeerrFilteredBrowseView(title: String(localized: shortcut.title), kind: shortcut == .movies ? .movie : .tv,
                                       navigation: .init(client: access.client, user: access.user, watchlist: watchlist),
                                       isCurrent: { isCurrent })
            case .requests:
                SeerrRequestsView(client: access.client, initialUser: access.user, watchlist: watchlist,
                                  isCurrent: { isCurrent })
            case .issues:
                if access.user.canAccessIssues { SeerrIssuesView(client: access.client, user: access.user) }
            }
        } else {
            ContentUnavailableView("Discovery Unavailable", systemImage: "lock")
        }
    }
}

struct SeerrFilteredBrowseView: View {
    let title: String
    let navigation: SeerrTitleNavigation
    let isCurrent: @MainActor () -> Bool
    private let genreAnchor: SeerrGenreBrowseAnchor?

    @State private var selection: BrowseSelection
    @State private var showsFilters = false
    @State private var resultFilter = SeerrBrowseResultFilter()

    init(title: String, kind: SeerrKind, navigation: SeerrTitleNavigation,
         genreAnchor: SeerrGenreBrowseAnchor? = nil, isCurrent: @escaping @MainActor () -> Bool) {
        self.title = title
        self.navigation = navigation
        self.genreAnchor = genreAnchor
        self.isCurrent = isCurrent
        _selection = State(initialValue: BrowseSelection(kind: kind, options: .init()))
    }

    private struct BrowseSelection: Hashable {
        let kind: SeerrKind
        let options: SeerrBrowseOptions
    }

    private struct BrowseIdentity: Hashable {
        let selection: BrowseSelection
        let resultFilter: SeerrBrowseResultFilter?
    }

    private var browseIdentity: BrowseIdentity {
        .init(selection: selection, resultFilter: supportsResultFilters ? resultFilter : nil)
    }

    private var supportsResultFilters: Bool {
        #if os(iOS)
        UIDevice.current.userInterfaceIdiom == .phone && navigation.client.server.session.kind == .jellyfin
        #elseif os(tvOS)
        navigation.client.server.session.kind == .jellyfin
        #else
        false
        #endif
    }

    private var browseResults: some View {
        let identity = browseIdentity
        let kind = identity.selection.kind
        let options = genreAnchor?.applying(to: identity.selection.options) ?? identity.selection.options
        return SeerrPagedTitlesView(
            title: title, navigation: navigation, kind: kind,
            moreIdentifier: genreAnchor == nil ? "seerr.discovery.shortcut.more" : "seerr.category.more",
            browseResultFilter: identity.resultFilter,
            isCurrent: { isCurrent() && (genreAnchor == nil || browseIdentity == identity) }
        ) { page in
            .browse(kind: kind, options: options, page: page)
        }
        .id(identity)
    }

    var body: some View {
        browseContent
        .toolbar {
            if isCurrent() {
                ToolbarItem {
                    Button("Sort and Filter", systemImage: "line.3.horizontal.decrease.circle") {
                        showsFilters = true
                    }
                    .accessibilityIdentifier(
                        genreAnchor == nil ? "seerr.discovery.shortcut.filters" : "seerr.discovery.genre.filters"
                    )
                }
            }
        }
        .sheet(isPresented: $showsFilters) {
            if isCurrent() {
                SeerrDiscoveryFiltersView(client: navigation.client, kind: selection.kind, options: selection.options,
                                          genreAnchor: genreAnchor, isCurrent: isCurrent) { kind, options in
                    selection = BrowseSelection(kind: kind, options: options)
                }
            }
        }
    }

    @ViewBuilder
    private var browseContent: some View {
        #if os(tvOS)
        if supportsResultFilters, isCurrent() {
            VStack(spacing: 0) {
                resultFilterControls
                browseResults
            }
            .navigationTitle(Text(verbatim: title))
        } else {
            browseResults
        }
        #elseif os(iOS)
        browseResults.safeAreaInset(edge: .top, spacing: 0) {
            if supportsResultFilters, isCurrent() { resultFilterControls }
        }
        #else
        browseResults
        #endif
    }

    #if os(iOS) || os(tvOS)
    private var resultFilterControls: some View {
        #if os(tvOS)
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 24) {
                ForEach(SeerrBrowseResultFilter.Availability.allCases, id: \.self) { option in
                    tvAvailabilityButton(option)
                }
                if resultFilter.isActive {
                    resetResultsButton
                        .buttonStyle(.bordered)
                }
            }
            .focusSection()
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    tvTitleInitialButton("")
                    ForEach(LibraryAlphabet.letters, id: \.self) { letter in
                        tvTitleInitialButton(letter)
                    }
                }
                .padding(.vertical, 8)
            }
            .scrollIndicators(.hidden)
            .focusSection()
            .accessibilityLabel("Title Starts With")
        }
        .padding(.horizontal, CatalogLayout.inset)
        .padding(.vertical, 8)
        .background(.regularMaterial)
        #else
        VStack(alignment: .leading, spacing: 8) {
            availabilityPicker
            HStack {
                titleInitialPicker
                Spacer()
                if resultFilter.isActive { resetResultsButton }
            }
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
        .background(.bar)
        #endif
    }

    #if os(tvOS)
    private func tvAvailabilityButton(_ option: SeerrBrowseResultFilter.Availability) -> some View {
        let identifier = switch option {
        case .all: "all"
        case .available: "available"
        case .requested: "requested"
        }
        let selected = resultFilter.availability == option
        return Button {
            resultFilter.availability = option
        } label: {
            Text(option.title)
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.bordered)
        .tint(selected ? .accentColor : nil)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("seerr.discovery.shortcut.availability.\(identifier)")
    }

    private func tvTitleInitialButton(_ initial: String) -> some View {
        let selected = resultFilter.initial == initial
        return Button {
            resultFilter.initial = initial
        } label: {
            Text(initial.isEmpty ? LocalizedStringKey("Any") : LocalizedStringKey(initial))
                .frame(minWidth: 40)
        }
        .buttonStyle(.bordered)
        .tint(selected ? .accentColor : nil)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("seerr.discovery.shortcut.initial.\(initial.isEmpty ? "any" : initial)")
    }
    #else
    private var availabilityPicker: some View {
        Picker("Availability", selection: $resultFilter.availability) {
            ForEach(SeerrBrowseResultFilter.Availability.allCases, id: \.self) { option in
                Text(option.title).tag(option)
            }
        }
        .pickerStyle(.segmented)
        .accessibilityIdentifier("seerr.discovery.shortcut.availability")
    }

    private var titleInitialPicker: some View {
        Picker("Title Starts With", selection: $resultFilter.initial) {
            Text("Any").tag("")
            ForEach(LibraryAlphabet.letters, id: \.self) { letter in
                Text(letter).tag(letter)
            }
        }
        .pickerStyle(.menu)
        .accessibilityIdentifier("seerr.discovery.shortcut.initial")
    }
    #endif

    private var resetResultsButton: some View {
        Button("Reset", action: { resultFilter = SeerrBrowseResultFilter() })
            .accessibilityIdentifier("seerr.discovery.shortcut.resetResults")
    }
    #endif
}
