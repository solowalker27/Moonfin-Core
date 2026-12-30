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
                SeerrShortcutBrowseView(title: shortcut.title, kind: shortcut == .movies ? .movie : .tv,
                                       navigation: .init(client: access.client, user: access.user, watchlist: watchlist),
                                       isCurrent: { isCurrent })
            case .requests:
                SeerrRequestsView(client: access.client, initialUser: access.user, watchlist: watchlist)
            case .issues:
                if access.user.canAccessIssues { SeerrIssuesView(client: access.client, user: access.user) }
            }
        } else {
            ContentUnavailableView("Discovery Unavailable", systemImage: "lock")
        }
    }
}

private struct SeerrShortcutBrowseView: View {
    let title: LocalizedStringResource
    let kind: SeerrKind
    let navigation: SeerrTitleNavigation
    let isCurrent: @MainActor () -> Bool

    @State private var options = SeerrBrowseOptions()
    @State private var showsFilters = false
    @State private var resultFilter = SeerrBrowseResultFilter()

    private struct BrowseIdentity: Hashable {
        let options: SeerrBrowseOptions
        let resultFilter: SeerrBrowseResultFilter?
    }

    private var supportsResultFilters: Bool {
        #if os(iOS)
        UIDevice.current.userInterfaceIdiom == .phone && navigation.client.server.session.kind == .jellyfin
        #else
        false
        #endif
    }

    var body: some View {
        let filter = supportsResultFilters ? resultFilter : nil
        SeerrPagedTitlesView(title: String(localized: title), navigation: navigation, kind: kind,
                            moreIdentifier: "seerr.discovery.shortcut.more", browseResultFilter: filter,
                            isCurrent: isCurrent) { page in
            .browse(kind: kind, options: options, page: page)
        }
        .id(BrowseIdentity(options: options, resultFilter: filter))
        #if os(iOS)
        .safeAreaInset(edge: .top, spacing: 0) {
            if supportsResultFilters, isCurrent() { resultFilterControls }
        }
        #endif
        .toolbar {
            if isCurrent() {
                ToolbarItem {
                    Button("Sort and Filter", systemImage: "line.3.horizontal.decrease.circle") {
                        showsFilters = true
                    }
                    .accessibilityIdentifier("seerr.discovery.shortcut.filters")
                }
            }
        }
        .sheet(isPresented: $showsFilters) {
            if isCurrent() {
                SeerrDiscoveryFiltersView(client: navigation.client, kind: kind, options: options) { options = $0 }
            }
        }
    }

    #if os(iOS)
    private var resultFilterControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("Availability", selection: $resultFilter.availability) {
                ForEach(SeerrBrowseResultFilter.Availability.allCases, id: \.self) { option in
                    Text(option.title).tag(option)
                }
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("seerr.discovery.shortcut.availability")
            HStack {
                Picker("Title Starts With", selection: $resultFilter.initial) {
                    Text("Any").tag("")
                    ForEach(LibraryAlphabet.letters, id: \.self) { letter in
                        Text(letter).tag(letter)
                    }
                }
                .pickerStyle(.menu)
                .accessibilityIdentifier("seerr.discovery.shortcut.initial")
                Spacer()
                if resultFilter.isActive {
                    Button("Reset", action: { resultFilter = SeerrBrowseResultFilter() })
                        .accessibilityIdentifier("seerr.discovery.shortcut.resetResults")
                }
            }
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
        .background(.bar)
    }
    #endif
}
